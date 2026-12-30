# Database Download, Archive Integration & Book Update Engine

Sumber kode:

* `Source/Core/Domain/`
    * `BookMutationEngine.swift`
* `Source/Core/Storage/`
    * `ArchiveSQLiteEngine.swift`
    * `CatalogSQLiteWriter.swift`
* `Source/Extensions/`
    * `ByteCountFormat.swift`
* `Source/UI/iOS/Managers/`
    * `iOSNavigationManager.swift`
* `Source/Features/Library/Database/`
    * `BookDownloadManager.swift`
    * `ArchiveWriteCoordinator.swift`
    * `ArchiveConnectionPool.swift`
    * `BookLifecycleBus.swift`
    * `IntegrationCache.swift`
    * `Downloader/`
        * `BookDownloadDelegate.swift`
        * `BulkDownloadProgressTracker.swift`
    * `Updater/`
        * `BookUpdateManager.swift`
        * `BookUpdateMgr+Fetch.swift`
        * `BookUpdateMgr+Metadata.swift`

---

## 1. Masalah Rekayasa & Solusi Arsitektur

Maktabah memiliki katalog lebih dari **8.000 kitab**. Mengunduh arsip monolitik raksasa secara sekaligus tidak efisien untuk *bandwidth* pengguna, sedangkan menyimpan 8.000 berkas `.sqlite` terpisah akan menurunkan performa I/O sistem berkas (*file system*) dan menghambat fitur pencarian lintas kitab (*cross-book search*).

Arsitektur Maktabah menyelesaikan tantangan ini melalui **Tiga Pilar Siklus Data**:

```text
┌────────────────────────────────────────────────────────────────────────┐
│ 1. BookDownloadManager (Network Download & Ingestion)                  │
│    • Mengambil metadata & chunk per-buku dari GitHub Releases          │
│    • SingleFlight Deduplication: 1 HTTP Request per Book ID            │
└───────────────────────────────────┬────────────────────────────────────┘
                                    │ Menghasilkan temporary .sqlite
                                    ▼
┌────────────────────────────────────────────────────────────────────────┐
│ 2. ArchiveWriteCoordinator & ArchiveSQLiteEngine (Storage & FTS)       │
│    • ArchiveWriteCoordinator (Actor): FIFO ArchiveWriteLease per-arsip │
│    • ArchiveSQLiteEngine: Menyuntikkan tabel b{id}, t{id}, & FTS5      │
│    • Suspensi otomatis ArchiveConnectionPool selama mutasi SQLite      │
└───────────────────────────────────┬────────────────────────────────────┘
                                    │ Saat versi baru tersedia di server
                                    ▼
┌────────────────────────────────────────────────────────────────────────┐
│ 3. BookUpdateManager & BookMutationEngine (Staging & Atomic Upgrade)   │
│    • Komparasi versi bver di main.sqlite vs index.json                 │
│    • Unduh pembaruan pengarang, staging working directory terisolasi   │
│    • Transaksi atomik via BookMutationEngine tanpa merusak anotasi     │
└────────────────────────────────────────────────────────────────────────┘
```

---

## 2. BookDownloadManager: Unduhan Asinkron & Deduplikasi

`BookDownloadManager` bertindak sebagai gerbang pengambilan berkas per-buku secara mandiri:

### A. Pola SingleFlight<Key, Value>
Untuk mencegah duplikasi permintaan (*request coalescing*) atau pemanggilan paralel dari beberapa subsistem secara bersamaan ke buku yang sama:

```swift
final class BookDownloadManager: @unchecked Sendable {
    private let singleFlight = SingleFlight<Int, URL>()

    func ensureBookDownloaded(bookId: Int) async throws -> URL {
        if let existing = localBookURL(bookId: bookId) {
            return existing
        }

        // Jika unduhan bookId sudah berlangsung, thread lain akan menumpang
        // pada Task yang sama tanpa membuat koneksi HTTP kedua
        return try await singleFlight.run(key: bookId) {
            try await self.performDownload(bookId: bookId)
        }
    }
}
```

### B. Ketahanan Jaringan & Pembersihan Staging (Cancellation & Lifecycle)
`BookDownloadManager` terhubung langsung ke `NetworkMonitor.shared`. Jika sambungan internet terputus saat proses pengunduhan, seluruh koneksi aktif dibatalkan secara tertib (`cancelAllDownloads()`), dan status parsial dibersihkan agar tidak meninggalkan berkas korup pada penyimpanan lokal.

Pada tingkat *stream* pengunduhan (`URLSession.downloadStream` via `DownloadStreamDelegate`):
* **Pembersihan Dini Berkas Staging**: Berkas unduhan sementara di `NSTemporaryDirectory()` dilacak secara *thread-safe* via `Mutex<URL?>`. Jika `AsyncThrowingStream` dibatalkan oleh pemanggil (`onTermination` dengan alasan `.cancelled`) atau hasil `yield` berstatus `.dropped` / `.terminated`, berkas *staging* langsung dihapus seketika.
* **Jaminan Defer Guard**: `BookDownloadManager` dan `CoreDatabaseDownloader` menggunakan blok `defer` di awal *scope* pemrosesan berkas sementara. Jika iterasi *stream* atau dekompresi zstd melempar galat pembatalan (`CancellationError`) atau kegagalan I/O, berkas *staging* dipastikan terhapus tanpa meninggalkan *orphaned files*.
* **Preservasi Kitab Terunduh Saat Pembatalan Massal**: Pada pengunduhan massal (`BulkDownloadModalCenter`), pembatalan di tengah jalan menghentikan sisa antrean dan membersihkan berkas parsial yang sedang berjalan (*in-flight*). Namun, kitab-kitab yang sudah selesai diunduh dan tersimpan di `Caches/Books/{id}.sqlite` tetap dipertahankan dan diselesaikan integrasinya secara serial.

### C. Pelaporan Ukuran & Progress Terdownload (Byte-Level Progress)

Sistem pengunduhan kitab dilengkapi pelacakan byte berbasis `URLSessionDownloadDelegate` yang mengalirkan progres ukuran nyata (baik untuk satu kitab maupun pengunduhan massal / *bulk download*):

```mermaid
flowchart TD
    subgraph Metadata ["1. Sumber Metadata"]
        IDX["index.json (size_zst)"] --> CACHE["BookDownloadIndexCache"]
        CACHE --> BD["BooksData.compressedDownloadSize"]
    end
```

```mermaid
flowchart TD
    subgraph Engine ["2. Download Engine"]
        BDM["BookDownloadManager\n(URLSessionDownloadDelegate)"]
        BDM -->|bytesWritten, totalExpectedBytes| STREAM["AsyncThrowingStream / Callback"]
    end

    subgraph SingleFlow ["3. Single Book Flow (On-Demand)"]
        BME["BookMutationEngine\n.ensureBookIntegrated"] --> BDM
        STREAM -->|onDownloadProgress| BME
        BME -->|"Update State via DownloadProgressMetrics"| PBD["ProgressBooksDownload / iOSNavigationManager\n(state.detail: '4.2 MB / 12.5 MB'\nstate.progress: 0.34)"]
    end

    subgraph BulkFlow ["4. Bulk Download Flow (Concurrent)"]
        BDMC["BulkDownloadModalCenter / BulkActionLibrary\n(BulkDownloadProgressTracker + DownloadProgressMetrics)"] --> BDM
        STREAM -->|Update Book Progress| BDMC
        BDMC -->|Update Agregat Ukuran| BVC["BulkDownloadVC / iOS State\n('Mengunduh 3 dari 10 kitab (15 MB / 60 MB)')\nprogressBar = bytesDownloaded / totalBytes"]
    end
```

* **Prioritas Penentuan Total Ukuran**:
  1. `HTTPURLResponse.expectedContentLength` dari server (jika > 0).
  2. Fallback ke `expectedSize` pemanggil (`BooksData.compressedDownloadSize`).
  3. Fallback ke `entry.sizeZst` dari `BookDownloadIndexCache`.
* **BulkDownloadProgressTracker**: Aktor pengelola agregat akumulasi byte dan jumlah kitab secara *thread-safe* saat unduhan berlangsung paralel melalui `withTaskGroup`.
* **Metrik Progres Terpusat (`DownloadProgressMetrics`)**: Struct di `Source/Extensions/ByteCountFormat.swift` menerima `written` dan `total` bertipe `Int64`, menormalisasi `safeWritten = max(0, written)`, lalu menghasilkan `detail` (`"4.2 MB / 12.5 MB"` atau hanya ukuran `written` saat `total <= 0`) serta `progress` (`total > 0 ? min(1.0, Double(safeWritten) / Double(total)) : 0`). Struct ini dipakai bersama oleh UI unduhan tunggal dan massal iOS/macOS (`ProgressBooksDownload`, `BulkDownloadVC`, `BulkActionLibrary`, `iOSNavigationManager`) dan diuji di `MaktabahTests/ByteCountFormatTests.swift`.

---

## 3. ArchiveWriteCoordinator & ArchiveSQLiteEngine: Integrasi Tabel & FTS5

Setelah berkas sementara `.sqlite` kitab selesai diunduh, `BookMutationEngine` berkoordinasi dengan `ArchiveWriteCoordinator` dan `ArchiveSQLiteEngine` untuk mengintegrasikan tabel kitab ke dalam salah satu dari 20 berkas arsip induk (`1.sqlite` s.d. `20.sqlite`).

### A. ArchiveWriteCoordinator (Actor) & ArchiveWriteLease (Struct)
Unduhan jaringan berkas sumber kitab berjalan paralel secara independen di luar *write lease*. Namun, penulisan ke basis data SQLite arsip diserialisasi secara deterministik (FIFO) per `archiveId` dan `bookId` untuk mencegah galat `SQLITE_BUSY` (*database is locked*). Selama `ArchiveWriteLease` aktif, `ArchiveConnectionPool` menangguhkan (*suspend*) koneksi baca untuk arsip terkait dan memulihkannya (*resume*) setelah mutasi selesai:

```swift
actor ArchiveWriteCoordinator {
    static let shared = ArchiveWriteCoordinator()

    func runDeduplicatedIntegration<Prepared: Sendable>(
        archiveId: Int,
        bookId: Int,
        prepareBeforeLease: @escaping @Sendable () async throws -> Prepared,
        operation: @escaping @Sendable (Prepared, ArchiveWriteLease) async throws -> Void
    ) async throws

    func withWriteLease<T: Sendable>(
        archiveIds: Set<Int>,
        bookIds: Set<Int>,
        operation: @escaping @Sendable (ArchiveWriteLease) async throws -> T
    ) async throws -> T
}
```

### IntegratePhase (Enum)

Operasi integrasi dibagi menjadi dua fase independen yang dipantau kemajuannya secara deterministik melalui `BundleArchiveDownloadProgressState.updateIntegrationPhase`:

1. **Fase Data (`IntegratePhase.data`)**:
    * Menjalankan `ATTACH DATABASE` berkas buku sementara ke arsip `1-20.sqlite`.
    * Menyalin tabel konten (`b{id}`) dan tabel daftar isi (*Table of Contents* `t{id}`).
    * Menjalankan transaksi cepat agar *lock* basis data segera dilepas.
    * Merefleksikan progres integrasi tahap awal (rentang 0.0 s.d. 0.5).
2. **Fase Indeks (`IntegratePhase.fts`)**:
    * Membaca teks Arab dari tabel `b{id}` yang baru disalin.
    * Melakukan normalisasi teks (penghapusan harakat/tasykil).
    * Memasukkan token teks ke dalam *virtual table* `search_index` (SQLite FTS5) agar kitab tersebut langsung dapat dicari pada fitur pencarian global.
    * Merefleksikan progres integrasi tahap akhir (rentang 0.5 s.d. 1.0).

* **Transisi Halus & Efek Animasi**:
  Antarmuka modal unduhan (`ProgressBooksDownload` di macOS dan `iOSNavigationManager` di iOS) menyematkan jeda penyelesaian bertahap (*completion pause*) dan efek simbol berdenyut (*pulsing symbol effect*) untuk mencegah kedipan atau reset mendadak saat status berpindah dari unduhan jaringan ke integrasi basis data.
* **Ekstraksi Alur Integrasi Kitab Tunggal iOS**:
  *Callback* `onDownloadProgress`, `onIntegrating`, dan `onProgress` dari `BookMutationEngine.ensureBookIntegrated` dipisahkan ke `iOSNavigationManager.makeSingleBookCallbacks(for:manager:)`. `handleSingleIntegration` menyimpan *task* per state di `singleIntegrationTasks[state.id]` agar dapat dibatalkan saat data perpustakaan direset (`clearAllTabs()`), sementara konfirmasi unduhan yang tertunda tetap dipertahankan saat pengguna membuka kitab lain.
* **Sentralisasi Format Ukuran & Metrik Progres (`ByteCountFormat.swift`)**:
  Konversi ukuran byte di seluruh modul perpustakaan, jendela pembaruan, dan bilah progres disentralisasi menggunakan ekstensi `BinaryInteger.formattedByteCount` berbasis `ByteCountFormatter` native. Perhitungan `detail` dan `progress` unduhan dipusatkan pada `DownloadProgressMetrics` agar unduhan tunggal dan massal di iOS maupun macOS memakai rumus yang sama.

### C. IntegrationCache (Class) & Status Persistence (v2)

Status apakah sebuah kitab sudah terintegrasi ke dalam arsip disimpan dalam berkas JSON per-arsip di `<archiveBasePath>/integration_cache_v2/<archiveId>.json`. Hal ini membuat pengecekan status menjadi operasi $O(1)$ di memori tanpa perlu membuka koneksi SQLite.

Sebelumnya, terdapat kendala regresi di mana unduhan serentak menimpa status unduhan kitab lain di arsip yang sama:

```mermaid
flowchart TD
    A["finalizeIntegration(book)"] --> B["DatabaseManager.invalidateArchiveCache"]
    B --> C["IntegrationCache.invalidate: hapus JSON + state archive"]
    A --> D["IntegrationCache.markIntegrated"]
    D --> E["ensureLoaded: JSON tidak ada -> build()"]
    E --> F["scanIntegratedBookIds: cari tabel bN_fts"]
    F --> G["Unified FTS (archive_fts) -> bN_fts tidak ada -> hasil []"]
    G --> H["JSON = [bookId terakhir saja]"]
    H --> I["Buku lain di archive yang sama -> 'belum terunduh'"]
```

**Solusi Arsitektural**:
1. **Pemisahan Cache**: `DatabaseManager.invalidateArchiveCache` hanya membersihkan ketersediaan berkas arsip dan tidak lagi menghapus status `IntegrationCache`.
2. **Unified FTS Scanner**: Pemindaian `scanIntegratedBookIds` membaca `archive_index` pada skema Unified FTS (`SELECT DISTINCT book_id FROM archive_index;`) dengan *fallback* ke `bN_fts` untuk basis data lama.
3. **Atomic Mutex I/O**: Penulisan JSON dilindungi `Mutex` (`ioLock`) untuk mencegah *race condition* saat penulisan konkuren.
4. **Bounded Bulk Download & Mekanisme Stop**: Unduhan massal menggunakan `BoundedBulkDownloader` dengan pembatasan paralelisme ($N=4$) dan ketahanan terhadap galat jaringan. Saat pengguna menekan tombol Stop, *closure* `isCancelled` membatalkan *in-flight task* seketika dan mencegah penjadwalan unduhan baru, sehingga alur langsung beralih mengintegrasikan kitab-kitab yang sudah berhasil diunduh secara serial.

---

## 4. BookUpdateManager: Staging & Pembaruan Atomik

Ketika naskah kitab direvisi, dikoreksi salah ketiknya, atau bertambah jilidnya di server, `BookUpdateManager` menangani proses pembaruan secara mulus (*seamless*).

### A. Deteksi Status Versi (BookVersionState)
Sistem memeriksa kolom versi (`bver` atau `bVer`) di `main.sqlite`:

```swift
enum BookVersionState: Sendable {
    case notInLibrary
    case unknownVersion
    case version(Int64)
}
```

Jika versi server di `index.json` lebih tinggi daripada `currentVersion`, buku tersebut ditandai dengan status *Update Available*.

### B. Isolasi Berkas Sementara (*Staging Workflow*)
Pembaruan buku tidak langsung menimpa data yang sedang dibaca. Sistem menggunakan mekanisme *Staging Directory*:

```swift
struct StagedBookUpdate: Sendable {
    let entry: BookIndexEntry
    let metadata: BookMetadata
    let downloadedBookURL: URL
    let ftsSourceURL: URL
    let authorContext: AuthorContext?
    let workingDirectory: URL
}
```

1. **Unduh ke Direktori Kerja Terisolasi**: Berkas buku baru dan data biografi pengarang diunduh ke direktori kerja sementara (`workingDirectory`).
2. **Validasi Skema**: Struktur tabel diverifikasi kelengkapannya sebelum menyentuh basis data utama.
3. **Pembaruan Konteks Pengarang**: Jika pengarang kitab tersebut memiliki revisi biografi, metadata di `special.sqlite` ikut diperbarui secara sinkron.
4. **Eksekusi Atomik (*Transaction Replace*)**:
    * Memperbarui baris metadata di `main.sqlite`.
    * Menimpa tabel `b{id}` di arsip `1-20.sqlite`.
    * Membangun ulang indeks FTS5 untuk ID kitab tersebut.
5. **Pembersihan (*Cleanup*)**: Direktori sementara dihapus setelah transaksi berhasil di-*commit*.

---

## 5. Pertimbangan Integritas Data & Transaksi

| Skenario Risiko | Mekanisme Pertahanan Maktabah |
| :--- | :--- |
| **Aplikasi dimatikan paksa saat proses unduh** | `SingleFlight` membersihkan berkas sementara; basis data utama tidak terpengaruh sebelum tahap *commit*. |
| **Dua buku dalam arsip yang sama selesai diunduh bersamaan** | `ArchiveWriteCoordinator` memastikan buku kedua mengantre melalui `ArchiveWriteLease` hingga buku pertama selesai menulis ke berkas arsip. |
| **Pengguna membuka kitab lain saat unduhan tunggal selesai** | Bila pembaca sedang aktif, penyelesaian dicatat di `backgroundDownloadCandidates` dan ditambahkan sebagai tab non-aktif; intent auto-open dibatalkan saat membuka kitab lain atau berpindah tab. |
| **Pengguna menutup semua tab saat unduhan berjalan** | `closeAllTabs()` mempertahankan `activeIntegrationStates`; hanya `clearAllTabs()` yang membatalkan unduhan aktif dan mereset state unduhan. |
| **Pembaruan buku saat pengguna sedang membaca kitab terkait** | Mode `WAL` (*Write-Ahead Logging*) di SQLite memungkinkan pembaca mengakses *snapshot* lama hingga koneksi disegarkan oleh *event* `.booksChanged`. |
| **Fragmentasi ruang kosong akibat pembaruan berulang** | `ArchiveSQLiteEngine` mencatat ID arsip ke `PendingVacuumArchiveIds` (`UserDefaults`) untuk menjadwalkan operasi `VACUUM` melalui `BookMutationEngine.vacuumPendingArchives()`. |
