# State Management

Manajemen *state* di modul Search ditangani oleh `SearchViewModel`, yang dioptimalkan dengan makro `@Observable` (Swift 5.9+) untuk integrasi reaktif dengan antarmuka SwiftUI maupun *binding* data ke UIKit dan AppKit (melalui Combine atau Observation).

## Komponen `SearchViewModel`

ViewModel ini mengoordinasikan antrean *multithread* dari `SearchEngine`, menyangga hasil melalui `SearchResultBuffer`, dan menyiapkannya untuk dikonsumsi oleh lapisan presentasi (UI) secara *lazy* menggunakan `SearchHitResolver`.

### State Utama

*   `query`: Teks atau kata kunci yang dicari.
*   `searchMode`: Mode pencarian (Frasa, Mengandung, OR, Jarak/Near).
*   `nearDistance`: Jarak maksimal kata untuk mode *Near*.
*   `results`: Kumpulan data `SearchResultItem` yang dipancarkan ke antarmuka pengguna.
*   `isSearching` & `isPaused`: Indikator status siklus hidup (*lifecycle*) pencarian yang sedang aktif.
*   **Indikator Progress:** Properti `totalTables`, `completedTables`, `totalRowsInTable`, dan `completedRowsInTable` digunakan untuk memandu bilah kemajuan (*progress bar*). Pada mode Unified FTS, `completedRowsInTable` / `totalRowsInTable` merefleksikan alur *streaming* baris hasil secara adaptif dengan animasi reaktif (`SearchProgressView` di iOS dan `progressTable` di macOS).

---

## Komponen Penyangga & Resolusi Viewport

### 1. SearchResultBuffer (Class)

Untuk mencegah *freezing* antarmuka pengguna saat kueri FTS menghasilkan ribuan hingga ratusan ribu kecocokan dalam hitungan milidetik, `SearchResultBuffer` bertindak sebagai penyangga (*buffer*) adaptif dengan perlindungan `Mutex`:

```swift
final class SearchResultBuffer: Sendable {
    private let state = Mutex(BufferState())
    private let batchSize: Int // Nilai bawaan: 50 item
    private let flushInterval: Duration // Nilai bawaan: 100ms
    private let onFlush: @Sendable ([SearchResultItem]) -> Void
}
```

- **Mekanisme Adaptive Flush**:
  Item hasil pencarian ditampung di dalam memori penyangga. Pengiriman hasil ke `SearchViewModel` (`onFlush`) dipicu ketika salah satu dari dua kondisi terpenuhi:
  1. Jumlah item yang tertampung mencapai ambang batas `batchSize` (50 item).
  2. Interval waktu `flushInterval` (100 ms) berakhir.
- Pendekatan ini meratakan beban *main-thread render* sehingga antarmuka tetap berjalan mulus pada 60/120 fps.

### 2. SearchHitResolver (Class)

Merupakan *singleton* berstatus `@MainActor` yang menyelesaikan payload hasil secara *lazy* sesuai kebutuhan sel yang terlihat di layar. Payload disimpan sebagai `CachedSearchHit`, bukan hanya `NSAttributedString`:

```swift
@MainActor
final class SearchHitResolver {
    static let shared = SearchHitResolver()
    private let cache = NSCache<NSString, CachedSearchHit>() // Batas kapasitas: 1000 entri
    private var cacheGeneration = 0
    private var inFlightTasks: [String: Task<CachedSearchHit?, Never>] = [:]

    func clearCache() {
        cacheGeneration &+= 1
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
        cache.removeAllObjects()
    }
    
    func resolveHit(
        for item: SearchResultItem,
        keywords: [String],
        mode: SearchMode,
        nearDistance: Int
    ) async -> CachedSearchHit?
}
```

- **Alur Resolusi**:
  1. Memeriksa *cache* `NSCache` menggunakan kunci unik `item.id`.
  2. Jika belum tersedia, membaca baris teks dan judul bab melalui `LibrarySearchCoordinator.shared.fetchSingleContentAndChapter`.
  3. Membersihkan teks Arab (`cleaningLineBreaks`, `stripSpanTags`), menormalisasi angka (`convertToArabicDigits`), lalu menerapkan `precomposedStringWithCanonicalMapping.removingHarakat()` sebelum `snippetAround` atau `snippetNear` mencari rentang kata kunci. Kata kunci tetap tidak di-*stem* saat diekstrak oleh `FtsQueryParser.extractKeywords`.
  4. Menyimpan `CachedSearchHit` berisi `snippet`, `chapterTitle`, dan `remainingCount` ke dalam *cache* 1000 item.

`cacheGeneration` melindungi *cache* dari `Task` lama. `clearCache()` menaikkan generasi, membatalkan *task* yang sedang berjalan, dan mengosongkan *cache*; *task* lama tidak menulis hasil atau menghapus entri *in-flight* dari generasi baru.

Hasil pencarian dapat dihapus melalui `removeResults(withIds:)`. Method ini menjaga `SearchViewModel.results` tetap sinkron dengan baris yang dihapus UI.

---

## Sub-Komponen (Ekstensi)

Fungsionalitas `SearchViewModel` didistribusikan ke dalam beberapa berkas ekstensi untuk memelihara prinsip *Separation of Concerns*:

### 1. Execution (`Search+Execution.swift`)

Menangani siklus pencarian seperti eksekusi awal (`startSearch`), jeda/lanjutkan (*pause/resume*), dan penghentian *task* (`stopSearch`). Eksekusi dialihkan ke *background thread* melalui `Task.detached` dengan penguncian `Mutex` pada referensi `Task` untuk mencegah akses konkuren ganda.
Di AppKit (macOS), ekstensi ini memanfaatkan *Combine Publishers* seperti `searchDidInitialize` atau `searchProgressDidUpdate`.

* **Sentralisasi Cooldown Penyelesaian (`handleSearchCompletion`)**: Penutupan indikator pencarian dan pengiriman sinyal selesai disentralisasi ke dalam view model dengan jeda waktu terukur (0.5 detik di iOS dan 1.0 detik di macOS via `completionDismissTask` yang diproteksi `Mutex`). Mekanisme ini mengeliminasi *race condition* pada `OptionSearchVC` saat kueri menghasilkan 0 baris kecocokan, memastikan bilah progres ditutup dan tombol pencarian di-reset secara konsisten.

### 2. Library (`Search+Library.swift`)

Bertindak sebagai adapter dan delegator menuju `LibrarySearchCoordinator` dan `LibraryCatalogStore` untuk melacak tabel SQLite (*resolve*) terhadap pustaka kitab terkait.

### 3. Observers (`Search+Observers.swift`)

Memantau siaran internal (*NotificationCenter*). Jika direktori penyimpanan basis data perpustakaan diubah, modul ini mereset dan memuat ulang instrumen pencarian secara mandiri.

### 4. Restoration (`Search+Restoration.swift`)

Membaca dan menyimpan cadangan sesi pencarian (`ReaderState`). Mekanisme ini memulihkan hasil pencarian terakhir ketika pengguna membuka kembali kotak dialog tanpa harus melakukan komputasi ulang.

### 5. Saved Results (`Search+SavedResults.swift`)

Memuat riwayat hasil tersimpan (*Saved Results*) melalui `ResultBuffer` (*batching*) dan menyelesaikan *snippet* sebagai `NSAttributedString`. Kueri serta mode pencarian dipulihkan dari item pertama. Normalisasi *snippet* menggunakan `precomposedStringWithCanonicalMapping.removingHarakat()` sehingga selaras dengan resolusi *snippet* pada `SearchHitResolver`.

Pembacaan arsip berhenti saat `Task.isCancelled`. Jika `archiveId` tidak dapat dikonversi menjadi `Int`, item arsip tersebut dilewati dengan `continue` tanpa menghentikan arsip berikutnya; galat koneksi arsip juga dilewati agar sisa *Saved Results* tetap dimuat.

### 6. Ekstensi Spesifik Platform

Memuat abstraksi terisolasi bagi masing-masing platform:

*   **iOS (`Search+iOS.swift`)**: Penerapan *debounce filter* (melalui Combine), pencatatan histori pencarian (*search history*), serta penyesuaian hierarki kategori perpustakaan.
*   **macOS (`Search+macOS.swift`)**: Penyesuaian sinkronisasi pemuatan data ke dalam manajer pustaka macOS.
