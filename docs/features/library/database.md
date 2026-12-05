# Database & Persistensi Katalog

Modul Library telah didekomposisi dari `LibraryDataManager` menjadi beberapa komponen terfokus dengan tanggung jawab tunggal:

* **`LibraryCatalogStore`**: Penyimpanan *state* katalog *in-memory* (kategori, kitab, pengarang, arsip) beserta filter hierarki yang dilindungi `Mutex`.
* **`CoreBookOriginClassifier`**: Klasifikasi kitab dan pengarang bawaan vs. impor/kustom agar aturan penghapusan dapat diuji secara terisolasi.
* **`ArchiveConnectionPool` & `ArchiveWriteCoordinator`**: *Connection pool* `BookConnection` yang *thread-safe* dengan suspensi *write-lease* (`ArchiveWriteLease`) berbasis `actor` agar pembaca tidak membuka ulang arsip saat mutasi SQLite berjalan.
* **`BookLifecycleBus`**: Bus peristiwa dua fase pada `@MainActor` (`.domainState` → `.presentation`) yang menjamin invalidasi *cache* sinkron melalui `BookCacheCoordinator` sebelum *ViewModel* dan *UI* diperbarui.
* **`LibrarySearchCoordinator`**: Mengorkestrasi pencarian lintas arsip FTS dan resolusi konten/koneksi pembaca.
* **`BookMutationEngine`**: Titik masuk tunggal mutasi kitab (*offline import*, *staged online update*, penghapusan, dan migrasi ID kitab lintas basis data) yang berkoordinasi dengan `ArchiveSQLiteEngine` dan `CatalogSQLiteWriter`.

---

## Ketergantungan LibraryCatalogStore dan DatabaseManager

`LibraryCatalogStore` bertindak sebagai *store* katalog *in-memory* untuk UI dan ViewModel, sedangkan eksekusi kueri baca awal didelegasikan ke koneksi yang dikelola oleh `DatabaseManager.shared`.

### Peran DatabaseManager
`DatabaseManager` merupakan komponen inti (*Core*) yang mengelola siklus hidup koneksi SQLite terhadap basis data korpus utama:

- `main.sqlite`: Menyimpan katalog buku, kategori, dan metadata inti.
- `special.sqlite`: Menyimpan data sekunder seperti daftar pengarang (*muallif*) dan singkatan.

Koneksi-koneksi ini dilindungi `Mutex` di dalam `DatabaseManager` untuk menjamin keamanan konkurensi (*thread-safe*) dan mencegah akses bersamaan yang berpotensi memicu *database lock*.

### Alur Eksekusi
Setiap kali `LibraryCatalogStore` perlu memuat atau menyegarkan (*refresh*) data katalog dari disk, komponen ini menggunakan *instance* `SQLiteDatabase` aktif dari `DatabaseManager`:

```mermaid
flowchart TD
    VM["LibraryViewModel"] -->|"Panggil loadData()"| LCS["LibraryCatalogStore"]
    
    subgraph Core ["Core Persistence"]
        DBM["DatabaseManager.shared"]
        SQL_Main[("main.sqlite<br/>(Katalog & Kategori)")]
        SQL_Special[("special.sqlite<br/>(Pengarang & Singkatan)")]
    end
    
    LCS -.->|"Minta Koneksi DB"| DBM
    DBM -->|"Eksekusi Query"| SQL_Main
    DBM -->|"Eksekusi Query"| SQL_Special
    
    LCS -->|"Return Models (BooksData, CategoryData)"| VM

    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;

    class VM vm;
    class LCS,DBM store;
    class SQL_Main,SQL_Special db;
```

### Mutex & Thread-Safety di LibraryCatalogStore
Karena data katalog sering diakses dari berbagai *thread* (misalnya dari UI saat *scrolling*, dari `LibrarySearchCoordinator` untuk pencarian judul buku, atau saat mutasi data), `LibraryCatalogStore` mengenkapsulasi *state cache in-memory* internalnya di balik proteksi `Mutex` untuk pencarian $O(1)$ yang *thread-safe*.

```swift
private struct LibraryState: Sendable {
    var allRootCategories: [CategoryData] = []
    var categoryMap: [Int: CategoryData] = [:]
    var booksById: [Int: BooksData] = [:]
    var archives: [Int: ArchiveInfo] = [:]
    var archivesBuiltFromFullData: Bool = false
    var authorsCache: [Int: Muallif] = [:]
    var isDataLoaded = false
    var isAuthorsLoaded = false
    var loadingTask: Task<Void, Never>?
}

private let state = Mutex(LibraryState())
```

Dengan pola pemisahan ini:

1. **`DatabaseManager`** bertanggung jawab penuh atas manajemen koneksi SQLite baca (*read-only*/*shared* *runtime caches*).
2. **`LibraryCatalogStore`** bertanggung jawab atas struktur hierarki dan *cache* model katalog di RAM yang *thread-safe* via `Mutex`.
3. **`CatalogSQLiteWriter` & `ArchiveSQLiteEngine`** bertanggung jawab atas penulisan atomik ke disk di bawah koordinasi `BookMutationEngine` dan `ArchiveWriteCoordinator`.

---

## Klasifikasi & Penghapusan Buku Non-Katalog (Bundle Mode vs Full Mode)

Untuk membedakan kitab katalog inti dari kitab tambahan (hasil **Import Manual** maupun **Pembaruan Buku**) tanpa tabel pelacak ekstra maupun batas ID *hardcoded*, `CoreBookOriginClassifier` menerapkan strategi dua mode berdasarkan `ConfigurationProviding.isUsingBundleMode`:

- **Bundle Mode (`true`)**: Menggunakan *cache* `coreIndexIds` (`Mutex<(books: Set<Int>, authors: Set<Int>)?>`) pada `BookDownloadIndexCache` yang diisi otomatis saat `index.json` dimuat (`bkid` dan `authno`), bersifat *fail-closed* bila belum tersedia.
- **Full Library Mode (`false`, 100% offline)**: Menggunakan kolom bawaan Shamela `oNum` pada tabel `0bok` (`BooksData.oNum != nil` menandakan kitab katalog inti) dan `Auth.oNum IS NULL` + pengecekan `!isAuthorUsed` untuk membersihkan pengarang yatim di `special.sqlite`.

```mermaid
flowchart TD
    Check["CoreBookOriginClassifier.isCoreBook(id:) / shouldRemoveAuthor(muallifId:)"] --> Mode{"configProvider.isUsingBundleMode?"}
    Mode -->|"true (Bundle Mode)"| Index["BookDownloadIndexCache<br/>coreIndexIds (index.json: bkid + authno)"]
    Mode -->|"false (Full Mode - Offline)"| SQLite["0bok.oNum != nil (BooksData in-memory)<br/>Auth.oNum IS NULL (special.sqlite)"]
    Index --> Actions["Import Form Validation · Context Menu · Bulk Selection · Delete Alert"]
    SQLite --> Actions
    Actions --> Remove["BookMutationEngine.deleteBooks(...)<br/>Acquire ArchiveWriteLease → ArchiveSQLiteEngine & CatalogSQLiteWriter → BookLifecycleBus (.deleted)"]
```
