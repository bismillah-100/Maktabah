# Dokumentasi Proses Book Import & Offline Import

Proses ini menangani mekanisme impor kitab secara luring (*offline*), penggantian (*replace*) kitab, serta pengubahan identitas kitab (*change book ID*) secara aman tanpa menghilangkan data pengguna yang berharga (seperti anotasi dan *bookmark*). Dokumentasi ini membedah arsitektur secara mendalam (*deep-dive*) untuk memastikan pengembang dapat memahami *pipeline* secara utuh.

## Alur Arsitektur (*Architecture Pipeline*)

Alur kerja untuk memproses buku baru maupun pembaruan melibatkan antarmuka pengguna, lapisan *ViewModel*, dan subsistem sinkronisasi sebelum dieksekusi oleh mesin basis data SQLite.

### Diagram Interaksi Komponen

### 1. Data Pipeline & Persistence

```mermaid
flowchart TD
    View["OfflineImportFormView"] -->|"User Input & File"| VM["BookImportViewModel"]

    VM -->|"Mode 0/1: Import"| BME_Import["BookMutationEngine.importOfflineBook"]
    VM -->|"Mode 2: Change ID"| BME_Change["BookMutationEngine.changeBookId"]
    VM -.->|"Post-Commit Sync"| SyncGrp["UserDataMigratable (Annotations, Results, History)"]

    SyncGrp -->|"Upload Changes"| Cloud["CloudKitSyncManager"]

    BME_Import -->|"1. Prepare & Compress"| Zstd["ArchiveSQLiteEngine + Zstd"]
    Zstd -->|"2. Acquire Lease"| AWC["ArchiveWriteCoordinator"]
    AWC -->|"3. Commit Atomik"| Archive["ArchiveSQLiteEngine & CatalogSQLiteWriter"]

    subgraph Persistence ["Basis Data Target"]
        MainDB[("SQLite Main (main.sqlite)")]
        ArchDB[("SQLite Archive (1-20.sqlite)")]
        FtsDB[("SQLite FTS")]
    end

    Archive -->|"Upsert Metadata"| MainDB
    Archive -->|"Commit Atomik"| ArchDB
    Archive -->|"appendBookToUnifiedFTS"| FtsDB
    BME_Change -->|"Update Metadata"| MainDB
    BME_Change -->|"Rename b{id}, t{id}"| ArchDB
    BME_Change -->|"Update archive_index / Rename b{id}_fts"| FtsDB

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;

    class View ui;
    class VM vm;
    class BME_Change,BME_Import,AWC,SyncGrp,Cloud store;
    class MainDB,ArchDB,FtsDB,Zstd,Archive db;
```

### 2. Event Dispatch & Invalidation

```mermaid
flowchart LR
    subgraph Triggers ["Emitters"]
        BME["BookMutationEngine"]
    end

    subgraph Events ["BookLifecycleBus (@MainActor)"]
        Notif1(["BookLifecycleEvent.integrated"])
        Notif2(["BookLifecycleEvent.idChanged"])
    end

    subgraph Handlers ["Two-Phase Subscribers"]
        Cache["BookCacheCoordinator (Synchronous Invalidation)"]
        Subs1[".domainState (LibraryViewModel, ReaderStateManager, Stores)"]
        Subs2[".presentation (UI ViewControllers / SwiftUI)"]
    end

    BME -->|"Emit"| Notif1
    BME -->|"Emit"| Notif2

    Notif1 --> Cache
    Notif2 --> Cache
    Cache --> Subs1
    Subs1 --> Subs2

    classDef store fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;
    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;

    class BME store;
    class Notif1,Notif2 event;
    class Cache,Subs1,Subs2 ui;
```

### Prinsip Pemisahan Tanggung Jawab (Separation of Concerns)

Sistem pembaruan pustaka Maktabah dirancang dengan batasan tanggung jawab yang ketat:

1. **View Layer (`OfflineImportFormView`)**
    Fokus utama pada antarmuka *SwiftUI*. Menampilkan formulir input, menangani pemilihan berkas (`.fileImporter`), dan menangani interaksi pengguna tanpa logika basis data langsung.

2. **ViewModel Layer (`BookImportViewModel`)**
    Mengelola kondisi tampilan (*state*) dan memvalidasi interaksi. ViewModel menentukan kapan memanggil fungsi penggantian ID versus kapan mengimpor data baru, lalu meminta subsistem sinkronisasi (`CloudKitSyncManager`) untuk mencadangkan hasil mutasi lokal.

3. **Core Mutation & Storage Layer (`BookMutationEngine`, `ArchiveSQLiteEngine`, `CatalogSQLiteWriter`)**
    `BookMutationEngine` bertindak sebagai koordinator mutasi terpadu di bawah `ArchiveWriteLease` (`ArchiveWriteCoordinator`). Operasi SQL tingkat rendah didelegasikan ke `ArchiveSQLiteEngine` (tabel arsip & FTS5) dan `CatalogSQLiteWriter` (`main.sqlite` & `special.sqlite`), sehingga seluruh mutasi berjalan atomik dan dapat di-*rollback*.

### Alur Impor (Import Pipeline)

Proses impor buku dari berkas sistem pengguna berjalan melalui tahapan yang dirancang agar memiliki ketahanan terhadap kegagalan parsial:

**Preflight Izin Penulisan.** `AppDelegate.showOfflineImportWindow()` memanggil `ensureCoreDatabasesWritable()` sebelum `OfflineImportFormView` dibuka. Pada iOS, `LibraryViewModel.openBookImport()` melakukan guard serupa sebelum `showingImportSheet = true`. Pemeriksaan menggunakan `nonWritableCoreDatabaseFiles()` pada Custom Mode; kegagalan menampilkan *alert* izin penulisan dan menghentikan pembukaan formulir, sedangkan Bundle Mode melewati pemeriksaan.

1. **Pemilihan Berkas dan Staging**
    Pengguna memilih berkas SQLite. `OfflineImportFormView` mengamankan akses berkas (`startAccessingSecurityScopedResource`) lalu menyalin berkas ke direktori kerja sementara (*temporary directory*).

2. **Ekstraksi Metadata dan Persiapan (Preparation)**
    `BookMutationEngine.importOfflineBook` dipanggil. Sistem mengekstrak `BookMetadata` langsung dari berkas sumber. Berkas tersebut kemudian disiapkan menjadi berkas arsip (untuk konten dan TOC) serta berkas *FTS Source* (tabel sumber agar mesin FTS dapat membaca teks lengkap).

3. **Kompresi Konten Zstandard (Data Conversion)**
    `ArchiveSQLiteEngine` memindai kolom teks. Setiap teks dikonversi menjadi BLOB menggunakan Zstandard (`ZstdDecompressor`). Tabel sementara (`_zstd`) dibangun lalu namanya dikembalikan menjadi `b{id}`.

4. **Integrasi ke Archive Database (Build & Replace)**
    Di bawah `ArchiveWriteCoordinator.withWriteLease`, `ArchiveSQLiteEngine.upsertStagedBook` dipanggil secara atomik:

    *   `ArchiveWriteCoordinator` menangguhkan (*suspend*) dan menutup koneksi pembaca aktif (`BookConnection`) pada `ArchiveConnectionPool` untuk arsip target sebelum mutasi agar tidak menahan *file lock* atau pemetaan memori bersama (*shared memory*).
    *   Menjalankan `ATTACH DATABASE` untuk `source_db` (asal), `fts_source_db` (teks belum dikompresi), dan `fts_db` (tabel pencarian target).
    *   Tabel data utama (`b{id}`) dan TOC (`t{id}`) disalin dalam satu sesi transaksi (*transaction*).
    *   Teks diindeks ke dalam skema Unified FTS (`archive_fts` dan `archive_index`) menggunakan `ArchiveDatabaseTools.appendBookToUnifiedFTS` (atau tabel *fallback* `b{id}_fts` pada arsip versi lama).

5. **Finalisasi (Checkpoint, Sidecar Cleanup & Lifecycle Event)**
    Sistem merilis (*detach*) basis data, mengeksekusi `PRAGMA wal_checkpoint(TRUNCATE)`, dan mengembalikan *journal mode* ke `DELETE`. Setelah koneksi SQLite ditutup (`sqlite3_close_v2`), sistem membersihkan sisa berkas *sidecar* (`-shm`, `-wal`) pada basis data arsip dan FTS menggunakan `FileManager.default.removeDatabaseSidecars`. Terakhir, *cache* diinvalidasi secara sinkron oleh `BookCacheCoordinator` dan *event* `.integrated` dipancarkan melalui `BookLifecycleBus` (`.domainState` → `.presentation`).

### Metode Manipulasi Database

Terdapat tiga mode operasi utama yang dijalankan tergantung pada nilai `importMode`:

*   **Mode 0 (New) & Mode 1 (Replace)**
    Mengandalkan `BookMutationEngine.importOfflineBook`. Pada mode ini, basis data dimigrasikan secara penuh dan tabel yang sudah ada sebelumnya akan ditimpa. Metode ini mengeksekusi klausa SQL `DROP TABLE IF EXISTS` dan merekonstruksi FTS dari awal.

*   **Mode 2 (Change Book ID)**
    Sistem mengeksekusi `BookMutationEngine.changeBookId(from:to:)`. Mode ini tidak memindahkan teks atau mengubah Zstandard. Operasi DDL (*rename table*) dijalankan oleh `ArchiveSQLiteEngine` dan `CatalogSQLiteWriter` disertai mekanisme *rollback* transaksional lintas basis data:

    *   Tahapan dimulai dengan mengambil lokasi berkas arsip (misalnya `20.sqlite`) di dalam basis data utama.
    *   Mengeksekusi `ALTER TABLE "b{oldId}" RENAME TO "b{newId}";` serta hal yang sama untuk tabel TOC (`t{oldId}`).
    *   Jika gagal di tengah proses, perubahan pada tabel akan dikembalikan ke nama semula (*rollback*).
    *   Jika berhasil, perlakuan FTS disesuaikan dengan skema arsip:
        - **Unified FTS**: Menghapus entri lama `DELETE FROM archive_fts WHERE rowid IN (SELECT rowid FROM archive_index WHERE book_id = \(oldId))` dan `DELETE FROM archive_index WHERE book_id = \(oldId)` lalu memanggil `appendBookToUnifiedFTS` untuk ID kitab yang baru.
        - **Legacy FTS**: Mengubah nama tabel virtual: `ALTER TABLE "b{oldId}_fts" RENAME TO "b{newId}_fts";`.
    *   Terakhir, rekaman sinkronisasi anotasi dan riwayat membaca diperbarui ke ID baru lalu dikirim ke CloudKit.

!!! note "Pemisahan FTS Source"
    Tabel data arsip menyimpan teks dalam format kompresi Zstandard (tipe data BLOB). Namun, mekanisme internal *Full-Text Search* SQLite tidak dapat mengindeks teks yang terkompresi secara langsung. Oleh karena itu, sistem mempertahankan berkas sementara (`fts_source_db`) bertipe teks murni agar mesin FTS dapat membangun indeks *Virtual Table* sebelum berkas sementara tersebut dihapus.

## Bedah Komponen dan Struktur Data

Bagian ini mendokumentasikan tipe objek utama secara rinci.

### 1. View Layer

#### OfflineImportFormView (Struct)

Tampilan utama berbasis form yang kompatibel di macOS dan iOS. Memanfaatkan `@State` untuk membungkus `BookImportViewModel`.

=== "macOS"

    ```swift
    Form {
        bookInformationSection
        authorInformationSection
    }
    .safeAreaInset(edge: .top, spacing: 0) {
        topHeaderView
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
        bottomActionView
    }
    ```

=== "iOS"

    ```swift
    Form {
        Section { headerContent }
        bookInformationSection
        authorInformationSection
        Section { actionButtons }
    }
    ```

Fitur utama tampilan ini adalah *file picker* (`fileImporter`), pengecekan validasi ID interaktif, dan pembaruan antarmuka secara adaptif berdasarkan nilai `importMode`.

### 2. ViewModel Layer

#### BookImportViewModel (Class)

ViewModel berbasis `Observation` (menggunakan makro `@Observable` dan anotasi `@unchecked Sendable`).

```swift
@Observable
final class BookImportViewModel: @unchecked Sendable {
    var sqliteURL: URL? // (1)!
    var isImporting: Bool = false
    var importMode: Int = 0 // (2)!
    var selectedBookId: Int?

    // Identitas Kitab
    var bookName: String = ""
    var categoryId: Int = 0
    var archiveId: Int = 20
    var customBookIdText: String = "" // (3)!

    // Status Pemeriksaan Anotasi
    var newIdAnnotationCount: Int = 0

    // Computed Properties
    var isValid: Bool { get }
}
```

1. Berisi URL dari berkas lokal yang telah disalin ke direktori sementara (*temporary*).
2. Mode operasi: `0` = Buku Baru, `1` = Timpa Buku, `2` = Ganti ID Kitab.
3. ID buku tujuan, ditampung sebagai *string* untuk masukan *TextField* sebelum divalidasi menjadi integer.

* **Validasi ID Kitab & Perlindungan Kitab Inti**:
  Pada properti komputasi `isValid`, formulir memeriksa apakah `customBookIdText` bentrok dengan ID yang sudah ada (`isBookIdTaken`). Jika bentrok dan teridentifikasi sebagai kitab katalog inti melalui `CoreBookOriginClassifier.shared.isCoreBook(id:)` (memeriksa `coreIndexIds` dari `index.json` pada Bundle Mode atau `0bok.oNum != nil` pada Full Mode), sistem mengunci tombol eksekusi dan memunculkan badge `idReservedBySystem` untuk melindungi integritas berkas katalog utama.

ViewModel ini mendelegasikan proses *Change ID* ke `BookMutationEngine.shared.changeBookId(from:to:)`, yang mengorkestrasi mutasi atomik & *rollback*-able lintas SQLite bersama seluruh peserta `UserDataMigratable`:

1. `CatalogSQLiteWriter` & `ArchiveSQLiteEngine` (`main.sqlite`, arsip, dan FTS)
2. `AnnotationMigrationParticipant` (`AnnotationStore`)
3. `ResultsMigrationParticipant` (`ResultsHandler`)
4. `HistoryMigrationParticipant` (`HistoryDatabaseManager`)

Sinkronisasi ke `CloudKitSyncManager` hanya dijalankan setelah seluruh transaksi lokal berhasil (*post-commit*).

### 3. Manager & Database Engine

#### BookUpdateManager (Class)

Manajer tunggal (*singleton*) yang bertanggung jawab atas proses SQL level rendah.

#### StagedBookUpdate (Struct)

*Struct* perantara yang menyatukan artefak pembaruan buku sebelum operasi *replace* atau ekspor dijalankan.

```swift
struct StagedBookUpdate: Sendable {
    let entry: BookIndexEntry // (1)!
    let metadata: BookMetadata // (2)!
    let downloadedBookURL: URL // (3)!
    let ftsSourceURL: URL // (4)!
    let authorContext: AuthorContext? // (5)!
    let workingDirectory: URL
}
```

1. Informasi buku tingkat katalog (nama kitab, kategori, ukuran berkas).
2. Metadata lengkap isi buku (versi, betaka, nama tafsir).
3. URL berkas yang berisi basis data konten Zstandard.
4. URL berkas sekunder untuk indeks FTS teks mentah.
5. Konteks pengarang terkait (bisa bernilai `nil` jika data pengarang sudah ada atau tidak didefinisikan).

#### AuthorContext (Struct)

```swift
struct AuthorContext: Sendable {
    let authId: Int
    let versionName: Int64
    let downloadURL: URL
}
```

*Struct* pembantu untuk mengambil, mengunduh, atau mengonfirmasi keberadaan data pengarang di `special.sqlite` guna mencegah *orphan records*.

#### BookVersionState (Enum)

Representasi status versi buku di basis data lokal:

```swift
enum BookVersionState: Sendable {
    case notInLibrary // (1)!
    case unknownVersion // (2)!
    case version(Int64) // (3)!

    var existsInLibrary: Bool { ... }
    var currentVersion: Int64? { ... }
}
```

1. ID Buku tidak terdaftar di direktori lokal.
2. Buku ada, namun tidak memiliki metadata baris versi (skema lawas).
3. Buku terdaftar bersama versi numeriknya.

### 4. Manajemen Status dan Notifikasi (Notification Events)

Sistem menggunakan `NotificationCenter` untuk mengoordinasikan subsistem setelah mutasi SQLite selesai:

*   `Notification.Name.bookIntegrated`:
    Dipicu dari dalam `BookUpdateManager.replaceArchiveDatabase` dengan *payload* ID buku. Komponen pendengar (`BookPageCache`, UI Library) akan membuang *cache in-memory* dan memuat ulang data terbaru.

*   `Notification.Name.bookIdMigrated`:
    Dipicu dari `BookImportViewModel.performChangeBookId` dengan *dictionary* `oldId` dan `newId`. Fitur Reader yang sedang membuka buku dengan `oldId` akan mendeteksi perubahan ini dan memperbarui posisinya ke ID baru secara otomatis (*hot-reload*).

!!! warning "Peringatan Migrasi CloudKit"
    Ketika `changeBookId` dijalankan, `BookImportViewModel` memicu unggahan anotasi (`CloudKitSyncManager.shared.upload(annotations:)`). Jika perangkat dalam kondisi luring (tanpa koneksi internet), pengelola sinkronisasi akan menyimpan status di antrean sinkronisasi luring (*offline queue / pending sync zone*) agar tidak hilang saat aplikasi ditutup.
