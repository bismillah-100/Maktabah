# State Management & Reactive Workflows

`ReaderViewModel` adalah konduktor utama yang menjembatani data inti (*Database* dan *Cache*) ke *View Layer* (AppKit di macOS dan SwiftUI di iOS). Komponen ini beroperasi sepenuhnya di bawah isolasi `@MainActor` untuk menjamin keamanan mutasi antarmuka.

---

## 1. Arsitektur Lintas Platform (Callbacks vs `@Observable`)

Salah satu keputusan arsitektural terpenting dalam modul *Reader* adalah penanganan reaktivitas yang berbeda antara macOS dan iOS untuk mengompromikan kebutuhan *rendering* `NSTextView` dan `UITextView`.

### Mengapa macOS Memanfaatkan *Callbacks* Sinkron?

Meskipun `ReaderViewModel` ditandai dengan `@Observable`, **macOS (AppKit)** sengaja mem-*bypass* observasi langsung untuk pembaruan teks dan lebih memilih pendekatan **Callbacks**.

Karakteristik AppKit dan **Tuntutan Sinkronisasi Thread**:

1. AppKit (`NSTextView`) membutuhkan eksekusi sinkron langsung pada *Main Thread* (bukan *dispatched async*) saat memodifikasi `NSTextStorage` atau merestorasi *scroll position*.
2. Apabila menggunakan *binding* reaktif dari `@Observable`, notifikasi sistem sering kali di-*dispatch* secara asinkron (*RunLoop deferral*). Hal ini memicu masalah visual pada dokumen berskala besar, seperti *flickering* (layar berkedip), kursor yang melompat (*cursor jumping*), dan bentrokan *layout pass*.
3. Oleh karena itu, macOS menyuntikkan fungsi *callback* (misalnya: `onContentReady()`, `onHighlightRequested()`) ke *ViewModel* agar begitu data terdekompresi, antarmuka dapat dieksekusi secara seketika (*blocking execution* pada *Main Thread*).

### iOS Menggunakan `@Observable`

**iOS** menggunakan reaktivitas murni dari `@Observable` melalui *bindings* SwiftUI.

1. Layar iOS dibalut sepenuhnya oleh *View* deklaratif (`iOSReaderView`). SwiftUI dirancang untuk meredam dan menyinkronkan pembaruan *state* secara aman di `@MainActor` sebelum dikirim ke jembatan `UIViewRepresentable` (`iOSIbarotTextView`).
2. `UIViewRepresentable` memanfaatkan metode siklus hidup `updateUIView(_:context:)` yang menjamin bahwa mutasi teks dari *ViewModel* diinjeksikan tepat pada siklus pembaruan tata letak (*layout cycle*) yang aman, sehingga terhindar dari *flickering*.

```mermaid
flowchart TD
    subgraph Data_Layer ["Data Layer & Compression"]
        DB[("BookConnection<br/>(LZString/Zstd Archive)")] -->|"Blob Decompression"| Cache[("BookPageCache<br/>(LRU Cache)")]
    end

    Data_Layer ~~~ State_Layer

    subgraph State_Layer ["State Management"]
        Cache -->|"BookContent"| VM["ReaderViewModel<br/>(@Observable @MainActor)"]
    end

    State_Layer ~~~ Presentation_Layer

    subgraph Presentation_Layer ["Presentation Layer"]
        macOS["macOS: IbarotTextVC<br/>(AppKit NSTextView)"]
        iOS["iOS: iOSReaderView<br/>(SwiftUI + UIViewRepresentable)"]
    end

    %% Alur macOS
    VM -->|"1. Synchronous Callbacks (Immediate Execution)"| macOS
    macOS -->|"2. Explicit Fetch"| VM

    %% Alur iOS
    VM -.->|"1. @Observable Binding (RunLoop Deferred)"| iOS
    iOS -.->|"2. State Mutation"| VM

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class macOS,iOS ui;
    class VM vm;
    class DB,Cache db;
```

---

## 2. Manajemen Konkurensi & *Task Cancellation*

Saat memuat halaman (terutama ketika pengguna melakukan *fast-scrolling* dengan cepat), Maktabah wajib mencegah lonjakan memori (*memory spike*) atau tumpukan (*backlog*) operasi disk.

*   **Task Cancellation**: `ReaderViewModel` menyimpan referensi *task* pemuatan dalam `currentLoadTask`. Jika pengguna berpindah halaman sebelum halaman saat ini selesai dimuat, *task* sebelumnya langsung dibatalkan (`currentLoadTask?.cancel()`).
*   **Debouncing Pagination**: Perpindahan halaman melalui *slider* di-*debounce* selama beberapa milidetik. Pemuatan basis data FTS atau dekompresi *Zstandard* (zstd) tidak akan terpicu hingga pengguna berhenti menggeser tuas *slider*.
*   **Offloading Kueri Pagination (`jumpToPage`)**: Eksekusi pengambilan konten basis data pada navigasi *slider* didelegasikan ke *background thread* melalui `Task.detached`. Pendekatan ini memisahkan kueri I/O disk SQLite dari isolasi `@MainActor`, menjamin antarmuka pengguna tidak mengalami *stutter* saat pergeseran halaman cepat.

```mermaid
stateDiagram-v2
    [*] --> Idle: Reader Diam
    Idle --> Sliding: User Menggeser Slider
    Sliding --> Debouncing: Tunggu Debounce (ms)
    Sliding --> Sliding: Geser Lagi (Reset Timer)
    Debouncing --> CancelTask: currentLoadTask?.cancel()
    CancelTask --> Loading: Decompress & Fetch Page
    Loading --> Idle: Render Teks Selesai
```

## 3. Komponen Status Utama (State Properties)

| Properti | Tipe Data | Peran |
| :--- | :--- | :--- |
| `currentPage` | `Int` | Mengatur logika navigasi pembaca (ditautkan langsung ke Slider di iOS). |
| `contentText` | `String` | Teks mentah/konten halaman dari basis data yang akan dirender melalui `ArabicTextRenderer`. |
| `currentAnnotations` | `[Annotation]` | Array *highlight* dan *underline* murni dari `AnnotationStore` yang disuntikkan ke teks. |
| `searchEvent` | `ReaderHighlightEvent?` | Event pemicu sorotan kata kunci hasil pencarian berbasis UUID unik di iOS; dipertahankan saat pindah tab dan saat konten yang sama dibuka tanpa event baru. |
| `annotationEvent` | `ReaderAnnotationEvent?` | Event pemicu *scroll-to-target* otomatis dan animasi sorotan pada anotasi yang dipilih di iOS. |
| `bookAnnotationsViewModel` | `BookAnnotationsViewModel?` | Menyimpan *instance* status pencarian dan navigasi lembar anotasi buku di iOS. |
| `needsScrollRestore` | `Bool` | Penanda kebutuhan restorasi posisi gulir saat layar pembaca muncul kembali. |
| `id` | `UUID` | Identitas ViewModel untuk mendeteksi pergantian tab/ViewModel pada `iOSIbarotTextView` dan `iOSReaderView`. |
| `handledSearchEventId` | `UUID?` | ID event pencarian terakhir yang sudah dianimasikan; de-duplikasi berada di level ViewModel agar tidak ditelan *background tab*. |
| `stateClosureOwnerId` | `UUID?` | Menandai `Coordinator` yang saat ini memiliki closure `fetchScrollPosition` dan `fetchSelectedRange` pada ViewModel. |

> [!NOTE]
> **Siklus Hidup Event & Perpindahan Halaman:**
> Pada metode `updateContentState(with:)`, jika halaman berpindah ke `content.id` yang berbeda dari `searchEvent?.contentId` atau `annotationEvent?.annotation.contentId`, kedua event tersebut otomatis dinetralkan (`nil`). Hal ini menjamin halaman berikutnya tetap bersih dari residu sorotan pencarian. `selectTab(id:)`, `openBook`, dan `didSelectAnnotation` tidak lagi mengosongkan `searchEvent`; sorotan dipertahankan selama pengguna berada pada konten yang sama. De-duplikasi event pencarian disimpan pada `viewModel.handledSearchEventId`, sedangkan event anotasi dikelola pada *instance* `Coordinator` di `iOSIbarotTextView` dengan verifikasi jendela aktif.
>
> **Kepemilikan Closure State:**
> `Coordinator` mencatat `ownerId` ke `viewModel.stateClosureOwnerId` saat memasang closure `fetchScrollPosition`/`fetchSelectedRange`. Saat `dismantleUIView` atau `viewModel.id` berubah, `flushStateToCurrentViewModel()` mengalirkan posisi gulir dan rentang seleksi lalu closure hanya dikosongkan bila `stateClosureOwnerId == ownerId` aktif, sehingga view pembaca lama tidak menghapus closure milik view baru pada transisi tab.

> [!NOTE]
> **Format Subtitle Lintas Platform (`makeSubtitle`):**
> `ReaderViewModel.makeSubtitle(book:page:part:includeAuthor:compact:)` menyusun komponen subtitle berurutan: halaman, juz (`part`), lalu nama pengarang di akhir. Angka dikonversi ke digit Arab. Mode `compact: true` memakai awalan `ص`/`ج`, sedangkan mode panjang memakai `الصفحة`/`الجزء`; nilai `part == -1` diabaikan. Jika tidak ada komponen yang valid, fungsi mengembalikan `صفحة`. `statusSubtitle` memakai format compact untuk iOS, sedangkan subtitle jendela macOS memakai format panjang. Parameter `includeAuthor: false` dipakai tombol navigasi toolbar bawah iOS.

---

## 4. Manajemen Status Lembar Anotasi iOS

Untuk mengisolasi alur pencarian dan penyaringan anotasi per-kitab pada lembar modal iOS (`iOSBookAnnotationsView`), sistem menyediakan *class* pembantu terdedikasi:

### BookAnnotationsViewModel (Class)

Objek ini dikelola di bawah isolasi `@Observable @MainActor` dan diretensi langsung oleh `ReaderViewModel.bookAnnotationsViewModel`:

```swift
@Observable @MainActor
final class BookAnnotationsViewModel {
    var bookId: Int?
    var bookAnnotations: [Annotation] = []
    var filteredAnnotations: [Annotation] = []
    var scrollPositionId: Int64?
    private(set) var hasLoaded: Bool = false
    var searchText: String = ""
    // ...
}
```

*   **Penyaringan Ber-debounce (*Debounced Search*)**: Modifikasi pada `searchText` membatalkan `searchDebounceTask` yang sedang berjalan dan menerapkan jeda 0,5 detik (`Task.sleep(for: .seconds(0.5))`).
*   **Normalisasi Teks Arab**: Pencarian mencocokkan kueri terhadap catatan (`note`) maupun konteks kutipan (`context`) dengan normalisasi harakat (`normalizeArabic(false)`).
*   **Offloading Kueri Pohon Anotasi**: Pembacaan data dari `AnnotationTreeBuilder` atau `AnnotationStore` dieksekusi secara asinkron menggunakan `Task.detached(priority: .userInitiated)` agar tidak membebani aktor utama (*main actor*).
*   **Sinkronisasi Reaktif**: Mengamati mutasi data secara global melalui langganan Combine pada `AnnotationStore.shared.events` untuk memicu pemuatan ulang otomatis saat anotasi ditambah, disunting, atau dihapus.
*   **Preservasi Status Sheet**: Retensi *instance* di dalam `ReaderViewModel` menjamin riwayat kueri pencarian dan posisi baris yang disorot (`scrollPositionId`) tetap terjaga saat lembar modal ditutup dan dibuka kembali.
