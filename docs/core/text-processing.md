# Pemrosesan Teks & Ekstensi String

Subsistem pemrosesan teks di Maktabah berfokus pada normalisasi teks Arab, pembersihan harakat (*tashkeel*), kalkulasi pemetaan rentang (*range mapping*), serta perenderan tipografi teks. Logika ini sebagian besar terpusat di dalam `Source/Core/TextProcessing/` melalui *extension* `String` bawaan.

---

## 1. Arsitektur Rendering & State Teks

Maktabah memisahkan antara kondisi pengaturan (*state* font, ukuran, tema warna) dan mesin perender (*NSAttributedString builder*).

```mermaid
flowchart TD
    UI["UI Layer (Reader / Search)"]
    TVS["TextViewState (Singleton: Ukuran, Tema, Harakat)"]
    ATR["ArabicTextRenderer (NSAttributedString Builder)"]

    UI -->|"Baca Pengaturan"| TVS
    UI -->|"Kirim Teks Mentah"| ATR
    TVS -.->|"Injeksi Atribut Tipografi"| ATR
    ATR -->|"Return Rendered Text"| UI

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class UI ui;
    class TVS,ATR store;
```

* **`TextViewState`**: *Singleton* yang menyimpan konfigurasi *font* Arab (KFGQPC Uthmanic, dll.), ukuran *font*, tema warna, warna sorotan pembaca (`readerHighlightColor` dari aset `ReaderHighlightColor`), sakelar (*toggle*) visibilitas harakat, serta preferensi *pull-to-navigate* (`pullToNavigateEnabled` dan `pullToNavigateRequireEdgeStart`, memposting `.didChangePullToNavigate` saat berubah).
* **`ArabicTextRenderer`**: Bertugas menghasilkan `NSAttributedString` dengan mengonversi teks mentah SQLite berdasarkan atribut dari `TextViewState`, termasuk perataan teks kanan-ke-kiri (RTL) secara *native*. Nilai default `highlightColor` bersumber dari `TextViewState.shared.readerHighlightColor`.

---

## 2. Pembersihan & Pemetaan Teks (`String+TextCleaning.swift`)

Data kitab dari Shamela sering kali memuat pemformatan bawaan (seperti tag `<span class="footnote">`, kode singkatan, atau tag HTML khusus). Pembersihan teks tidak boleh merusak indeks letak anotasi yang telah dibuat oleh pengguna.

### Konversi Rentang Relatif (*Delta Events*)

Ketika teks dibersihkan dari harakat atau elemen HTML, panjang karakter (*string length*) mengalami perubahan. Maktabah menggunakan pola **TextCleanDeltaEvent** dan **HonorificReplacementEvent** untuk melacak setiap karakter yang dihapus atau diganti sehingga kalkulasi rentang (*range*) anotasi tetap presisi.

```mermaid
graph TD
    SRC["Teks Sumber SQLite (Dengan Harakat, Span, Teks Doa)"] -->|"Pembersihan & Penggantian Ligatur"| ARR["ArabicRenderResult"]
    
    subgraph CoordinateMapping ["Bidirectional Range Mapping"]
        ARR -->|"HonorificReplacementEvent<br/>(oldRange, newLength)"| CALC["ArabicRangeCalculator / Remapper"]
        CALC -->|"sourceOffset &larr;&rarr; displayedOffset"| AFF["HonorificBoundaryAffinity<br/>(.leading / .trailing)"]
    end
    
    ARR -->|"Rendered AttributedString"| READER["UI Reader (IbarotTextView)"]
    READER -->|"User Drag Selection (Display Coords)"| CALC
    CALC -->|"Translate to Raw Coords"| DB[(SQLite Annotation Table)]

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class READER ui;
    class ARR,CALC store;
    class SRC,DB db;
    class AFF event;
```

### 1. Penggantian Frasa Doa / Ligatur (`HonorificReplacementEvent`)
Dalam teks turats Islam, frasa doa umum seperti:
- `"صلى الله عليه وسلم"`
- `"رضي الله عنه"`
- `"رحمه الله"`
- `"عز وجل"`

Sering kali dirender menjadi satu glif kaligrafi (*calligraphic ligatures*) pada *font* khusus seperti KFGQPC Uthmanic Script. Penggantian frasa sepanjang 18 karakter menjadi satu glif kaligrafi tunggal menyebabkan pergeseran koordinat (*length delta*) yang signifikan:

```swift
struct HonorificReplacementEvent {
    let oldRange: NSRange
    let newLength: Int
}

enum HonorificBoundaryAffinity {
    case leading
    case trailing
}
```

### 2. Kalkulasi Koordinat Dua Arah (`ArabicRenderResult`)
Struktur `ArabicRenderResult` menyediakan fungsi translasi dua arah antara sistem koordinat sumber (*source offset* di basis data) dan koordinat tampilan (*displayed offset* di TextKit):

- **`displayedOffset(forSourceOffset:affinity:)`**: Menghitung pergeseran kumulatif $\Delta = \sum (\text{newLength} - \text{oldRange.length})$ untuk memposisikan sorotan teks (*highlight*) yang sedang ditampilkan di layar.
- **`sourceOffset(forDisplayedOffset:affinity:)`**: Menerjemahkan kembali seleksi kursor pengguna pada teks bertampilan ligatur menjadi rentang absolut pada teks mentah di basis data SQLite.
- **`HonorificBoundaryAffinity`**: Menentukan apakah seleksi kursor yang jatuh tepat di batas frasa ligatur condong ke awal (`.leading`) atau ke akhir (`.trailing`) teks asli, guna mencegah terpotongnya sorotan (*highlight*) pada kata tersebut.

### 3. Pembersihan Tag HTML & Kode Hadis
* `cleanedTextWithRanges(mapping:)`: Menghapus harakat dan menggeser rentang (`NSRange`) anotasi secara matematis agar sorotan teks (*highlight*) selalu menandai kata yang sama, baik saat harakat ditampilkan maupun disembunyikan.
* `stripSpanTagsWithRanges()`: Menghapus tag `span` HTML dari basis data terdahulu (*legacy database*) dan mengekstrak posisinya (misalnya untuk pewarnaan judul atau catatan kaki).
* `replaceKutubCodes()`: Menerjemahkan kode numerik kitab rujukan hadis (*kutub codes*) menjadi singkatan teks (misalnya: "خ" untuk Shahih Bukhari).

---

## 3. Pencarian & Cuplikan Teks (`String+Search.swift`)

Mesin pencari memerlukan normalisasi khusus untuk menyorot kata kunci dalam bahasa Arab di tengah teks panjang. Normalisasi kueri FTS dan normalisasi *snippet* tidak sama:

* `FtsQueryParser.extractCleanTerms`: Menerapkan `precomposedStringWithCompatibilityMapping`, menghapus token `NEAR` serta tanda baca, lalu memanggil `stemArabicLight10()` untuk membentuk kueri FTS5.
* `FtsQueryParser.extractKeywords`: Menggunakan normalisasi kompatibilitas yang sama, menghapus token `NEAR` serta tanda baca tertentu, tetapi hanya memanggil `removingHarakat()` tanpa *stemming* agar kata kunci sesuai dengan teks *snippet*.
* `SearchHitResolver` dan `Search+SavedResults.swift`: Menerapkan `precomposedStringWithCanonicalMapping.removingHarakat()` pada teks tampilan sebelum `snippetAround` atau `snippetNear` mencari kata kunci. Digit Arab dikonversi terlebih dahulu sesuai konfigurasi kitab.

* **Normalisasi Skalar (`NormalizedArabicScalarMap`)**: Memetakan huruf Arab yang bentuk dasarnya sama tetapi kode Unicode-nya berbeda (seperti *alif*, *alif maksura*, *ya*, *hamza*) agar pencocokan kueri tahan terhadap variasi penulisan.
* **`snippetAround(keywords:)`**: Mengekstrak hingga tiga window kecocokan yang tidak saling tumpang tindih. Window dipilih berdasarkan cakupan keyword dan panjang konteks adaptif.
* **`snippetNear(keywords:nearDistance:)`**: Mengekstrak dan memberi peringkat klaster kecocokan berdasarkan cakupan keyword, prioritas exact/proclitic match, dan jarak antarkata. Mode ini memakai word index untuk menghitung jarak tanpa memecah string berulang kali.
* **`SnippetResult`**: Mengembalikan teks snippet bersama `remainingCount`, yaitu jumlah kecocokan yang tidak masuk ke window terpilih.
* **`highlightedAttributedText()`**: Menyuntikkan atribut warna latar belakang ke dalam `NSAttributedString` untuk setiap kemunculan kata kunci (*keywords*).
* **Pencocokan Judul TOC (`findTOCMatchingRange(title:)`)**: Algoritma pelacak rentang (*range*) judul bab pada teks halaman aktif untuk navigasi daftar isi (TOC). Menerapkan strategi bertingkat (*multi-priority tiers*):
    1. *Prioritas 1*: Pencocokan persis pada awal paragraf (`onlyParagraphStart: true`).
    2. *Prioritas 2*: Pencocokan persis di posisi mana pun pada halaman aktif.
    3. *Prioritas 3*: Pencocokan bertahap awalan (*prefix fallback*) 3 kata, kemudian 2 kata di awal paragraf untuk judul bab yang panjang atau memiliki variasi teks lanjutan.

---

## 4. Analisis Morfologi Arab (`String+Arabic.swift`)

Berisi fungsionalitas manipulasi *string* teks Arab:

* `normalizeArabic(_ removeDiacritics:)`: Standardisasi konversi Unicode karakter Arab.
* `convertToArabicDigits()`: Mengonversi digit desimal ("123") ke digit Arab ("١٢٣").
* **Stemmer Light10 (`stemArabicLight10`)**: Implementasi algoritma morfologi (*stemming*) *Light10* yang dioptimalkan untuk membuang awalan (*prefixes*) seperti "ال", "وال", "بال", dan akhiran (*suffixes*) dari kata Arab, meningkatkan relevansi pencarian FTS5 dan normalisasi kueri.

---

## 5. String Interning Pool (`StringInterner.swift`)

Untuk menghemat konsumsi memori saat ribuan baris teks dan nama kitab dimuat berulang kali, `StringInterner` menyediakan mekanisme deduplikasi *string* global (*string interning*).

```swift
import Foundation
import Synchronization

public final class StringInterner: Sendable {
    private let pool: Mutex<[String: String]> = .init([:])
    public static let shared: StringInterner = .init()

    public func intern(_ value: String) -> String {
        guard !value.isEmpty else { return value }
        return pool.withLock { dict in
            if let existing = dict[value] {
                return existing
            }
            dict[value] = value
            return value
        }
    }
}
```

* **Sinkronisasi via Mutex**: Menggunakan `Synchronization.Mutex` untuk menjamin operasi `intern` sepenuhnya *thread-safe* di lingkungan konkurensi Swift 6.
* **Kesesuaian `Sendable` Penuh**: Memungkinkan `StringInterner.shared` dibagikan lintas *actor* dan *thread pool* tanpa menggunakan `nonisolated(unsafe)`.

---

## 6. Resolusi Tata Letak TextKit 2 (`TextStorage.swift` & `IbarotTextView.swift`)

Pada dokumen kitab dengan puluhan ribu baris, memicu penataan letak (*layout calculation*) secara menyeluruh dapat membebani CPU dan menyebabkan *frame drop*.

### NSTextLayoutManager (Class)

Menyediakan komputasi tata letak parsial (*lazy layout*):

* **`ensureLayout(for: NSRange)`**: Mengonversi `NSRange` menjadi `NSTextRange` valid, lalu hanya mengevaluasi fragmen tata letak (*text layout fragments*) yang melingkupi rentang target tersebut tanpa memaksa komputasi seluruh dokumen.
* **`ensureLayout(for: [NSRange])`**: Iterasi *batch* efisien untuk beberapa rentang sekaligus (misalnya seluruh hasil sorotan pencarian halaman).
* **`ensureFullDocumentLayout()`**: Menghitung seluruh fragmen dokumen dari awal hingga akhir sebagai jalur cadangan (*fallback*) khusus saat operasi cetak atau ekspor.

### Layout Fragmen Pendahulu saat Navigasi Lompat (Jump Navigation)

Pada dokumen panjang dengan teks Arab RTL (khususnya berharakat) atau paragraf campuran RTL/LTR, evaluasi *lazy layout* TextKit 2 mengestimasi tinggi fragmen yang belum dihitung di atas *viewport*. Ketika pengguna menggulir ke atas, komputasi on-demand pada fragmen pendahulu dapat menghasilkan deviasi tinggi signifikan (melampaui 1.500–2.000 pt), menggeser origin dokumen dan memicu sentakan tampilan (*scroll jitter / viewport snap*).

Untuk mencegah distorsi ini, `IbarotTextView.scrollAndShowFindIndicator` memicu kalkulasi layout mencakup seluruh rentang pendahulu sejak awal dokumen hingga batas akhir target:

```swift
let totalLength = textStorage?.length ?? 0
let targetEnd = min(range.location + range.length, totalLength)
textLayoutManager?.ensureLayout(for: NSRange(location: 0, length: targetEnd))
```

---

## 7. Deteksi Arah Penulisan Otomatis & Pre-Truncation (`StringExt.swift`)

Untuk menyajikan teks dwibahasa dan cuplikan kutipan secara efisien pada antarmuka anotasi (macOS & iOS):

### AutoDirectionStyleCache (Enum)

Menyediakan *instance* `NSParagraphStyle` statis yang *immutable* (`rtlStyle`, `ltrStyle`) untuk mengeliminasi alokasi objek *paragraph style* berulang kali pada *hotpath* perenderan baris tabel/koleksi.

### Deteksi Arah Paragraf (`isParagraphRTL`)

* Menentukan arah penulisan teks (*base writing direction*) dan perataan teks (*natural alignment*) per paragraf.
* Menggunakan *fast-path integer check* pada rentang kode karakter (ASCII, Latin, Arab) guna menghindari *overhead* pemanggilan ICU / `getParagraphExecProperties` pada karakter-karakter umum.
* Menyediakan helper `applyAutoDirectionAlignments` dan `autoDirectedAttributedString` untuk menghasilkan attributed string berarah alami dalam satu lintasan (*single-pass*).

### Pre-Truncation Sel Teks (`truncatedForCellDisplay`)

Sebelum teks catatan atau kutipan diproses oleh TextKit / CoreText untuk kalkulasi tinggi baris, `String.truncatedForCellDisplay(maxCharacters:maxLines:)` memotong teks mentah pada batas *grapheme cluster* dan batas maksimal baris baru (*newline*). Hal ini mengeliminasi *frame drop* dan menghemat komputasi *text shaping* pada baris yang memiliki teks sangat panjang.

