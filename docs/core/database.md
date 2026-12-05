# Database

Dokumen ini membedah secara mendalam komponen dan arsitektur pengelolaan basis data pada aplikasi Maktabah. Seluruh lapisan, mulai dari pengelolaan koneksi tingkat rendah SQLite hingga sinkronisasi CloudKit dan dekompresi Zstandard, dibahas secara komprehensif.

## Alur Arsitektur (*Architecture Pipeline*)

!!! note "Interaksi Komponen"
    Diagram berikut menggambarkan bagaimana modul Basis Data bertindak sebagai jembatan antara lapisan presentasi, mesin pencari, dan berkas SQLite yang mendasarinya pada *disk*.

```mermaid
flowchart TD
    UI["UI Views (AppKit / SwiftUI)"] --> VM["ViewModels & Presentation Managers"]
    
    VM ~~~ MGR
    
    subgraph MGR ["Managers & Koneksi"]
        DM["DatabaseManager"]
        BC["BookConnection"]
        FTS["FtsMigrationManager"]
        CDD["CoreDatabaseDownloader"]
    end
    
    VM --> DM
    VM --> BC
    VM --> FTS
    VM --> CDD
    
    DM ~~~ DB_FILES
    BC ~~~ DB_FILES
    
    subgraph DB_FILES ["Berkas SQLite & Storage"]
        SQLiteMain[("main.sqlite (Katalog Kitab)")]
        SQLiteSpecial[("special.sqlite (Metadata & Perawi)")]
        SQLiteArchive[("archive_X.sqlite (Konten Buku)")]
    end
    
    DM --> SQLiteMain
    DM --> SQLiteSpecial
    BC --> SQLiteArchive
    
    DB_FILES ~~~ LOW_LEVEL
    
    subgraph LOW_LEVEL ["Low-Level Engine (C API)"]
        SQLiteEngine["SQLiteDatabase (libsqlite3)"]
        Zstd["ZstdDecompressor (libzstd)"]
    end
    
    SQLiteMain -.-> SQLiteEngine
    SQLiteSpecial -.-> SQLiteEngine
    SQLiteArchive -.-> SQLiteEngine
    BC --> Zstd
    CDD --> Zstd

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class UI ui;
    class VM vm;
    class DM,BC,FTS,CDD,SQLiteEngine,Zstd store;
    class SQLiteMain,SQLiteSpecial,SQLiteArchive db;
```

### Penjelasan Mekanisme Mutex & Locking

Aplikasi Maktabah sangat menekankan *thread-safety* untuk menghindari *race condition* saat membaca dan menulis basis data dari berbagai antrean (*queues*).

```mermaid
mindmap
  root((Sinkronisasi & Kunci))
    Mutex
      DatabaseManager["Proteksi thread-safe singleton db, dbSpecial & cache (Sendable)"]
      BookConnection["Proteksi isolasi memori instance SQLiteDatabase (Sendable)"]
      FeatureRepositories["AnnotationRepository, ResultsHandler, HistoryDatabaseManager"]
      CoreDatabaseDownloader["Sinkronisasi state respons versi unduhan"]
    NSRecursiveLock
      SQLiteDatabase["Dukungan transaksi bersarang (nested transactions)"]
    Actor
      SingleFlight["Isolasi otomatis kumpulan task konkurensi"]
```

- `Mutex<T>` (dari *Synchronization framework* macOS 15+ / iOS 18+): Menjadi mekanisme penguncian standar modern di lapisan persistensi Maktabah. Digunakan pada `DatabaseManager` (mengenkapsulasi *state* koneksi `db`, `dbSpecial`, `shortsCache`, dan `archiveAvailabilityCache` ke dalam struktur `Sendable`), `BookConnection`, serta repositori fitur (`AnnotationRepository`, `ResultsHandler`, `HistoryDatabaseManager`). Hal ini memungkinkan seluruh *manager* dan *repository* mengadopsi protokol `Sendable` secara langsung dan aman tanpa anotasi `@unchecked` atau `nonisolated(unsafe)`.
- `NSRecursiveLock`: Digunakan pada `class` `SQLiteDatabase`. `NSRecursiveLock` memungkinkan satu *thread* untuk mengunci (*lock*) *resource* secara berulang tanpa menyebabkan *deadlock* pada *thread* yang sama. Hal ini sangat penting untuk *nested transactions* SQLite ketika metode pembungkus (*wrapper*) memanggil metode lain yang juga meminta kunci *lock*.
- `actor`: Digunakan pada `SingleFlight` untuk secara otomatis mengisolasi *state* (kumpulan *running tasks*), menghindari *data race* pada level konkurensi tugas (*task concurrency*).

### Prinsip Pemisahan Tanggung Jawab (*Separation of Concerns*)

Sistem basis data dirancang secara modular agar tidak terjadi tumpang tindih peran:

- **DatabaseManager**: Berperan sebagai pengelola basis data pusat (katalog buku, penulis, metadata utama). Modul ini tidak menangani isi buku, melainkan fokus pada pengelolaan lokasi berkas, status ketersediaan arsip, dan pemuatan *cache*.
- **CatalogSQLiteWriter & ArchiveSQLiteEngine**: Lapisan tulis (*writer*) tingkat rendah yang terpisah untuk operasi mutasi atomik pada `main.sqlite` / `special.sqlite` (`CatalogSQLiteWriter`) serta berkas arsip buku dan indeks FTS5 (`ArchiveSQLiteEngine`), yang diorkestrasi oleh `BookMutationEngine`.
- **BookCacheCoordinator**: Koordinator terpusat untuk menutup koneksi arsip (`ArchiveConnectionPool`) dan menginvalidasi *cache* *runtime* (`BookPageCache`, `BookConnection`, `DatabaseManager`, `IntegrationCache`, `BookDownloadManager`, dan `SearchHitResolver`) secara presisi per buku/arsip.
- **SQLiteDatabase**: Merupakan *wrapper* tingkat rendah ke C-API SQLite (`libsqlite3`). Modul ini murni bertanggung jawab untuk eksekusi kueri, *prepared statements*, manajemen *locking*, dan abstraksi tingkat rendah.
- **BookConnection**: Menangani interaksi langsung dengan basis data arsip buku khusus (*archive*). Bertugas mengambil konten buku, memproses struktur daftar isi / TOC (*Table of Contents*), mendelegasikan dekompresi teks Zstandard (Zstd), serta mengelola `BookPageCache`.
- **CoreDatabaseDownloader**: Modul *standalone* yang memisahkan logika pengunduhan berkas (`main.sqlite` dan `special.sqlite`) dari GitHub Releases, ekstraksi dekompresi Zstd, serta pembaruan versi.
- **FtsMigrationManager & ArchiveDatabaseTools**: Dikhususkan untuk migrasi skema tabel *Full-Text Search* (FTS) di latar belakang (*background*), terpisah dari logika antarmuka dan pembacaan.

---

## Bedah Komponen Teknis

Berikut adalah perincian setiap *struct*, *class*, dan *enum* yang berada di dalam subsistem antarmuka basis data.

### SQLiteDatabase (Class)

*Class* `SQLiteDatabase` membungkus interaksi dengan pustaka C SQLite agar berstatus *thread-safe* serta *Sendable*.

```swift
class SQLiteDatabase: @unchecked Sendable {
    let dbPointer: OpaquePointer // (1)!
    private let lock = NSRecursiveLock()
    private var savepointCounter: Int
    private var statementCache: [String: OpaquePointer] // (2)!
    private var cacheKeys: [String]
    private let maxCacheSize = 100
}
```

1. Mendeklarasikan *raw pointer* menuju koneksi `sqlite3`.
2. LRU Cache untuk menyimpan *prepared statements* agar kueri yang dieksekusi berulang kali tidak perlu diuraikan kembali oleh mesin SQLite.

- **Fungsi Utama**:
    - `transaction(_ block: () throws -> Void)`: Menjalankan transaksi aman atau menggunakan `SAVEPOINT` bila dipanggil di dalam transaksi yang sedang berjalan (*nested transaction*).
    - `execute(query: String, parameters: [Any])`: Menjalankan kueri modifikasi tanpa pengembalian baris data.
    - `fetch<T>(query: String, parameters: [Any], mapping: (SQLiteRow) throws -> T)`: Menjalankan *statement* `SELECT` dan memetakannya menjadi *array* objek model.
    - **Ekstensi OpaquePointer**: Memuat fungsi pembantu untuk *bind parameters*, membaca teks UTF-8 (`columnString`), hingga mengekstraksi *blob* Zstd dan melakukan dekompresi otomatis (`columnTextOrDecompressedBlob`).
    - **Statement Reset (`defer { sqlite3_reset(stmt) }`)**: Pada fungsi eksekusi *prepared statement* berparameter (`withBoundStatement`), penyetelan ulang *statement* dipanggil seketika dalam blok `defer` setelah iterasi atau pembacaan baris selesai. Hal ini menjamin *shared read locks* SQLite segera dilepas kembali ke *connection pool*.

### DatabaseManager (Class)

Merupakan *singleton* utama penampung data katalog Maktabah.

```swift
final class DatabaseManager: Sendable {
    static let shared: DatabaseManager
    private struct DatabaseState: Sendable {
        var db: SQLiteDatabase?
        var dbSpecial: SQLiteDatabase?
        var shortsCache: [String: ShortsMapping] = [:]
        var archiveAvailabilityCache: [Int: Bool] = [:]
    }
    private let state: Mutex<DatabaseState>
    private let configProvider: any ConfigurationProviding
}
```

- **Properti Utama**:
    - `db`: Koneksi ke `main.sqlite` untuk mendapatkan daftar kategori, penulis, dan daftar pustaka.
    - `dbSpecial`: Koneksi ke `special.sqlite` yang menyimpan informasi relasi (misalnya tabel penulis `Auth` atau tabel singkatan teks `shorts`).
- **Logika Sistem**:
    - `setupFolders()`: Membuka koneksi `db` dan `dbSpecial` sesuai *path* konfigurasi aplikasi. Apabila berkas tidak ditemukan, eksekusi dialihkan ke *mode read-only* atau memicu pengunduhan.
    - Fungsi *Fetch*: `fetchAllCategories()`, `fetchAllBooksGroupedByCategory()`, `fetchBook(byId:)`, yang memetakan baris hasil `SQLiteRow` ke *struct* model aplikasi.

### BookConnection (Class)

Mengelola akses basis data masing-masing arsip buku berdasarkan pola *lazy loading*.

```swift
final class BookConnection: Sendable {
    private struct ConnectionState {
        var archiveId: Int?
        var db: SQLiteDatabase?
    }

    private let _state = Mutex<ConnectionState>(ConnectionState())

    var db: SQLiteDatabase? {
        _state.withLock { $0.db }
    }

    var currentArchiveId: Int? {
        _state.withLock { $0.archiveId }
    }

    nonisolated(unsafe) static let tocTreeCache: NSCache<NSNumber, NSArray>
    nonisolated(unsafe) static let totalPartsCache: NSCache<NSString, NSNumber>
}
```

- **Logika Internal**:
    - `connect(archive: Int, force: Bool = false)`: Memastikan ketersediaan arsip buku di sistem berkas dan membuat *instance* `SQLiteDatabase`. Jika parameter `force` bernilai `false` dan arsip yang sama sudah terhubung, eksekusi langsung keluar (*early return* idempoten) tanpa membuka ulang koneksi, mencegah *teardown* koneksi saat navigasi daftar isi (TOC).
    - `getContent(bkid:contentId:quran:)`: Mengambil rekaman data buku dari tabel `b{bkid}` (contoh `b1442`). Fungsi ini secara otomatis memeriksa status kompresi dan membaca konten melalui blok Zstd (bila berupa *blob*) lalu menyimpannya ke `BookPageCache`.
    - `buildTOCTree(from:bookId:)`: Memproses baris linier daftar isi menjadi hierarki *parent-child* `[TOCNode]` melalui algoritma *multiple-pass*. Menggunakan `tocTreeCache` agar performa pemuatan daftar isi tetap responsif.

### SingleFlight (Actor)

Mencegah pemanggilan fungsi *async* yang sama persis bila operasi sebelumnya masih berjalan (menerapkan pola *request coalescing*).

```swift
actor SingleFlight<Key: Hashable, Value: Sendable> {
    private var runningTasks: [Key: Task<Value, Error>] = [:]
}
```

- **Cara Kerja**:
    - Saat metode `run(key:operation:)` dipanggil, pengecekan awal dilakukan pada *dictionary* `runningTasks`.
    - Jika *key* sudah ada, pemanggil akan menunggu hasil eksekusi *task* yang sedang berjalan (`await existingTask.value`).
    - Jika *key* belum terdaftar, *task* baru dibuat, disimpan, dan dieksekusi hingga selesai untuk mendistribusikan hasilnya ke seluruh pemanggil.

### ZstdDecompressor (Enum) & ZSTDContextWrapper (Class)

Modul manajer khusus yang membungkus pustaka C Zstandard (`libzstd`) tingkat rendah secara *thread-safe* di platform Apple.

```swift
final class ZSTDContextWrapper: @unchecked Sendable {
    let dctx: OpaquePointer
}

enum ZstdDecompressor {
    static func decompressData(from ptr: UnsafeRawBufferPointer?) -> String
    static func compressData(_ text: String, level: Int32 = 10) -> Data?
}
```

- **ZSTDContextWrapper**: Pembungkus konteks dekompresi C-API (`ZSTD_DCtx`) yang disimpan per-*thread* (`Thread.current.threadDictionary`) untuk menghindari *overhead* alokasi ulang *context* pada pembacaan baris teks basis data.
- **Decompressor**:
    - Jika memori berupa *blob* Zstd dikenali (melalui parameter *frame* pada `ZSTD_getFrameContentSize`), data dialokasikan langsung dari pembungkus ke `String` Swift menggunakan `String(unsafeUninitializedCapacity:...)`. Ini merupakan optimasi performa tinggi tanpa penyalinan memori perantara (*zero-copy intermediate*).

### CoreDatabaseDownloader (Class)

Komponen yang mengelola pemeriksaan pembaruan dan pengunduhan berkas basis data berukuran besar dari GitHub Releases.

```swift
final class CoreDatabaseDownloader: NSObject, Sendable {
    func areCoreFilesReady() -> Bool
    func fetchTotalDownloadSize() async -> Int64
    func startDownload(onProgress:onCompletion:)
}
```

- Menggunakan arsitektur `AsyncThrowingStream` yang dibungkus di dalam `class` delegasi pembantu (`CoreDownloadDelegate: URLSessionDownloadDelegate`).
- Mengekstrak dan mengonversi berkas arsip Zstandard (`.zst`) menjadi basis data `.sqlite` secara langsung (*on-the-fly*).
- **Resolusi Direktori & Fallback Jalur**: Saat mengeksekusi `downloadSingleFile`, sistem memeriksa direktori tujuan melalui `AppConfig.coreDatabasePath`. Jika belum tersedia atau bernilai `nil`, sistem menerapkan *fallback* aman ke `AppConfig.archiveCachePath`. Eksistensi direktori dibuat secara eksplisit menggunakan `fileManager.createDirectory(atPath: destDir, withIntermediateDirectories: true)` sebelum pengunduhan dan penulisan berkas diproses.

!!! note "Modal Pengunduhan Spesifik Platform"
    Modul pengunduhan memiliki subkomponen antarmuka bernama `CoreDownloadModalCenter` yang beradaptasi terhadap karakteristik masing-masing platform.

    === "macOS"
        Pada macOS, `class` `CoreDownloadModalCenter` menggunakan implementasi kontrol `NSApp.runModal(for: window!)` serta *sheet modal* (`NSWindow.beginSheet(_:)`) untuk memblokir interaksi secara sinkron ketika arsip diunduh paksa akibat tidak ditemukannya basis data bawaan.

    === "iOS"
        Pada iOS, antarmuka ini dialihkan menggunakan komponen SwiftUI sehingga referensi `NSWindow` ditiadakan. Implementasi jendela modal tersebut hanya dikompilasi pada target macOS melalui makro kompilasi.

### FtsMigrationManager (Class) & ArchiveDatabaseTools

Modul internal untuk memigrasikan skema basis data lama atau tabel pencarian (*Full-Text Search*) dari skema per-kitab (`b{id}_fts`) menuju skema **Unified FTS5** (`archive_fts` + `archive_index`).

```swift
@Observable @MainActor
final class FtsMigrationManager {
    var isMigrating = false
    var progress: Double = 0.0
    func performMigration() async throws
}
```

- **Mekanisme Latar Belakang**: Memanfaatkan tugas latar belakang tingkat OS (`UIBackgroundTaskIdentifier` pada iOS dan `withBackgroundTask` yang menonaktifkan sleep sementara).
- **Throttling & Concurrency MainActor**: Pengecekan pembatalan dievaluasi secara *nonisolated* di setiap buku via `Task.isCancelled` (0 *context switch*). Pembaruan status teks dan akumulasi jumlah buku selesai dibatasi (*throttled*) ke `@MainActor` dengan batas interval waktu $\ge 250$ms atau akumulasi $\ge 10$ buku guna mencegah stutter pada antarmuka pengguna.
- **ArchiveDatabaseTools**:
  - `createUnifiedFTS(db:ftsSchema:)`: Menginisialisasi tabel B-Tree `archive_index(rowid, book_id, page, id, part)` dan tabel virtual FTS5 `archive_fts(nass_clean, content='', contentless_delete=1, tokenize='unicode61')`.
  - `appendBookFast(...)`: Metode performa tinggi untuk migrasi massal menggunakan *prepared statement* yang dapat digunakan kembali (`insertIndexStmt`, `insertFtsStmt`), tanpa pengecekan DDL redundan ataupun pemindaian `DELETE` per-buku.
  - `appendBookToUnifiedFTS(...)`: Digunakan untuk penambahan/pemutakhiran buku tunggal secara mandiri, membersihkan entri buku lama di `archive_fts` dan `archive_index`, lalu menyisipkan baris buku baru dengan *bitwise packed rowid* `(bookId << 32) | pageRowId` dan teks yang dinormalisasi (`stemArabicLight10()`).
- **Penyetelan Pragma & Transaksi Atomik**:
  - Arsip utama (`main`) dibuka secara langsung dalam mode *read-only* dengan `PRAGMA main.mmap_size` (64 MB di iOS, 256 MB di macOS) tanpa overhead duplikasi berkas sementara.
  - Basis data indeks yang di-*attach* (`fts_db`) dikonfigurasi dengan *schema-scoped pragmas*: `synchronous = OFF`, `journal_mode = MEMORY`, `temp_store = MEMORY`, dan `cache_size = -32000` (iOS / 32 MB) atau `-64000` (macOS / 64 MB).
  - Seluruh buku dalam satu arsip dibungkus dalam 1 transaksi atomik (`BEGIN TRANSACTION` ... `COMMIT`) untuk mencegah penggabungan segmen FTS berulang (*segment merge thrashing*). Optimasi berkas indeks diakhiri dengan `VACUUM` mandiri pada berkas `fts_db` terpisah.
- **Pelacakan Versi Skema**: Skema FTS dipantau melalui tabel `archive_metadata(fts_version INTEGER)`. Versi 2 menandakan arsip telah sepenuhnya menggunakan Unified FTS.
- **Standalone High-Speed CLI Migration Tool**:
  Untuk migrasi massal di luar aplikasi tanpa beban antarmuka pengguna, disediakan skrip terkompilasi `Scripts/migrate_unified_fts.swift`:
  - Dikompilasi dengan `swiftc -O -lzstd -lsqlite3`.
  - Menggunakan 1 transaksi atomik (`BEGIN TRANSACTION` ... `COMMIT`) per arsip untuk menghindari *segment merge thrashing* pada SQLite FTS5.
  - Alokasi *cache* memori tinggi (`PRAGMA cache_size = -1048576` / 1GB RAM dan `PRAGMA mmap_size = 1GB`).
  - Dilengkapi *dashboard* terminal multi-baris berbasis ANSI tanpa efek *flickering* atau teks bertumpuk.

---

## Enum dan Error Types

Seluruh notifikasi galat yang ditimbulkan subsistem ini distandarisasi dengan *custom error enum* menggunakan *protocol* `LocalizedError`.

### ArchiveError (Enum)

Menggambarkan permasalahan status sistem berkas pada repositori buku (arsip berkas SQLite 1–20).

```swift
enum ArchiveError: LocalizedError {
    case archiveNotAvailable(archiveId: Int)
    case ftsDatabaseNotAvailable(archiveId: Int)
    case archiveIncomplete(archiveId: Int)
    case databasePathNotAvailable
    case fileAlreadyExists(path: String)
    case fileNotReadable(path: String)
    case invalidPath(String)
    case connectionFailed(String)
}
```

### DatabaseError (Enum)

Pengecualian (*exception*) spesifik ketika terjadi kendala kueri pada manajer utama.

```swift
enum DatabaseError: Error, LocalizedError {
    case noConnection
    case authorNotFound(Int)
    case bookNotFound(Int)
    case other(String)
}
```

### DBConnectionType (Protocol)

*Protocol* `Sendable` standar yang berfungsi sebagai antarmuka abstrak bagi pembungkus SQLite agar komponen data tidak bergantung langsung pada `class` konkret.

```swift
protocol DBConnectionType: Sendable {
    func queryRows(sql: String, params: [SQLValue]) throws -> [[String: Any?]]
    func queryMapped<T>(sql: String, params: [SQLValue], mapper: (OpaquePointer) -> T) throws -> [T]
    func queryInts(sql: String, params: [SQLValue]) throws -> [Int]
    func execute(query: String) throws
    func attachDatabase(path: String, as schema: String) throws
    func queryContents(sql: String, params: [SQLValue]) throws -> [BookContent]
    func queryTarjamah(sql: String, params: [SQLValue], isIsoName: Bool) throws -> [TarjamahMen]
    func querySingleNass(sql: String, params: [SQLValue]) throws -> String?
}
```

!!! warning "Konteks Transaksi (Transaction Context)"
    Metode modifikasi tabel seperti `execute(query:)` tidak secara otomatis membungkus pemanggilan transaksi (`BEGIN TRANSACTION`). Transaksi tulis (*write*) harus dibuka dan ditutup dari sisi pemanggil dengan memanfaatkan `ArchiveDatabaseTools.withTransaction(db:)` atau menggunakan fitur `.transaction { }` dari `SQLiteDatabase`.
