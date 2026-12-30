# Reader iOS Implementation (SwiftUI & UIKit)

Implementasi antarmuka layar pembaca pada platform iOS menggunakan integrasi antara arsitektur deklaratif **SwiftUI** (sebagai pengelola kontainer, *toolbar*, dan lembar modal) dan **UIKit** (`UITextView` melalui `UIViewRepresentable`) demi stabilitas tipografi teks Arab berharakat serta performa *rendering* yang tinggi.

Sumber kode: `Source/Features/Reader/iOS/`

---

## 1. Arsitektur Komponen Visual

Arsitektur antarmuka pembaca iOS mengombinasikan orkestrasi modal deklaratif SwiftUI dengan *rendering engine* UIKit:

### A. Hierarki Kontainer Pembaca

```mermaid
flowchart TD
    TAB["iOSReaderTabView (Tabs Host Container)"]
    TOP_BAR["Principal Toolbar<br/>(ReaderTabsView / Judul Kitab)"]
    IRV["iOSReaderView (Active Page Reader)"]
    
    TAB --> IRV
    IRV --> TOP_BAR
    IRV --> BOT_TB["iOSReaderBottomToolbarView"]
    IRV --> ITVR["iOSIbarotTextView (UIViewRepresentable)"]
    IRV <-->|"State Binding"| RVM["ReaderViewModel (@Observable)"]
    
    ITVR --> COORD["Coordinator (UITextViewDelegate)"]
    COORD --> UTV["UITextView (Native Text Container)"]

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class TAB,IRV,TOP_BAR,BOT_TB,ITVR,COORD,UTV ui;
    class RVM vm;
```

### B. Taksonomi Lembaran Modal (*Toolbar Sheets*)

```mermaid
mindmap
  root((Sheets iOSReaderView))
    Navigasi & Konten
      TOCView["showingTOC (Daftar Isi Bab)"]
      PageJumpSheet["showingNavigation (Lompat Halaman & Juz)"]
      TabsPopover["showingTabsList (iOSReaderTabsPopoverView)"]
    Pencarian & Catatan
      SearchInBookSheet["showingSearch (Cari Dalam Kitab)"]
      AnnotationListView["showingAnnotationsList (Daftar Anotasi Kitab)"]
      AnnotationEditorSheet["showingAnnotationActionSheet (Editor Catatan)"]
    Preferensi & Informasi
      AppearanceSheet["showingOptions (ViewOptionsView sheet)"]
      BookInfoSheet["showingBookInfo (Informasi Bibliografi Kitab)"]
```

---

## 2. Alur Interaksi: Dari Aksi Klik Toolbar / Sheet ke TextView

Ketika pengguna memilih bab dari Daftar Isi (TOC), melompat ke halaman tertentu, atau mengetuk hasil pencarian dalam kitab:

```mermaid
flowchart TD
    USER(["Pengguna Memilih di Sheet / Toolbar"]) --> LOAD_PAGE["ReaderViewModel.loadPage(contentId:)"]
    
    LOAD_PAGE --> CACHE_CHECK{"Cek BookPageCache?"}
    CACHE_CHECK -->|"Hit (Cache)"| CACHE_GET["Ambil BookContent dari LRU Cache"]
    CACHE_CHECK -->|"Miss"| DB_GET[("BookConnection.getContent()")]
    DB_GET --> CACHE_SAVE["Simpan ke BookPageCache"]
    
    CACHE_GET --> RENDER["ArabicTextRenderer.render()"]
    CACHE_SAVE --> RENDER
    
    RENDER --> OBS_UPDATE["@Observable ReaderViewModel.contentText"]
    OBS_UPDATE --> BRIDGE_UPDATE["iOSIbarotTextView.updateUIView()"]
    
    BRIDGE_UPDATE --> TV_SET["UITextView.attributedText = renderedText"]
    TV_SET --> TV_SCROLL["UITextView.restoreScrollPosition()"]
    TV_SCROLL --> DISMISS(["Sheet Ditutup"])

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class USER,DISMISS event;
    class CACHE_CHECK,BRIDGE_UPDATE,TV_SET,TV_SCROLL ui;
    class CACHE_GET,CACHE_SAVE,RENDER store;
    class LOAD_PAGE,OBS_UPDATE vm;
    class DB_GET db;
```

---

## 3. Bedah Komponen & Logika Antarmuka

### A. Ekosistem Lembaran Toolbar (*Toolbar Sheets Manager*)
`iOSReaderView` mengontrol visibilitas tampilan modal melalui variabel `@State` boolean terdedikasi:

| Variabel State | Komponen Sheet | Fungsi Utama |
| :--- | :--- | :--- |
| `showingTOC` | `iOSTOCView` | Menampilkan struktur hierarki bab (*outline*) kitab. |
| `showingOptions` | `ViewOptionsView` | Mengonfigurasi ukuran font Arab, famili font, visibilitas harakat, dan tema latar belakang (`BackgroundColor`: Sepia, Dark Sepia, Gray, Black, White). Disajikan sebagai *sheet* berdetent tinggi 500pt (`presentationDetents([.height(500)])`) dengan indikator geser. |
| `showingSearch` | `iOSBookSearchView` | Pencarian teks cepat khusus di dalam halaman-halaman kitab aktif. |
| `showingAnnotationsList` | `iOSBookAnnotationsView` | Menampilkan seluruh penanda dan catatan teks yang tersimpan untuk kitab ini. |
| `showingBookInfo` | `iOSBookInfoView` | Kartu informasi bibliografi, penerbit, nomor cetakan, dan tahun wafat pengarang. |
| `showingAnnotationActionSheet` | `iOSAnnotationEditorSheet` | Panel modal penyuntingan isi catatan (*note*), pergantian warna sorotan, atau penghapusan anotasi. |
| `showingNavigation` | `PageJumpSheet` | Bilah geser (*slider*) cepat dan kolom masukan nomor halaman/juz. |

> [!NOTE]
> **Adaptasi Menu Overflow Toolbar:**
> Aksi *menu overflow* (`overflowMenuContent`: View Options dan Book Info) dibagikan oleh dua implementasi toolbar. Pada iOS 27+ dengan compiler Swift 6.4+, `iOSReaderView` memakai `ToolbarOverflowMenu`; selain itu (termasuk build pre-Swift 6.4) `overflowToolbarItem` menyediakan *fallback* tombol ellipsis `Menu`.

> [!NOTE]
> **Sentralisasi Daftar Tab Kompak (`showingTabsList`):**
> Variabel status `showingTabsList` yang menyajikan `iOSReaderTabsPopoverView` pada tata letak kompak dipindahkan dari `@State` lokal `iOSReaderView` ke `iOSNavigationManager.showingTabsList`. Lembar ini dipusatkan di tingkat root `iOSMainView` guna mencegah tumpang-tindih hierarki modal dan mempertahankan isolasi *view*. Deretan tab `ReaderTabsView` juga menyediakan tombol chevron yang menyajikan *view* daftar tab yang sama melalui state lokal `showingAllTabs` (`.popover` adaptif).

### B. Jembatan iOSIbarotTextView (UIViewRepresentable) & Isolasi Layout
Mengintegrasikan `UITextView` UIKit ke dalam arsitektur deklaratif SwiftUI dengan perlindungan tata letak TextKit 2:

* **`makeUIView`**: Menginisialisasi `UITextView` kustom (`iOSCustomIbarotTextView`) dengan properti *non-editable*, *selectable*, serta mendukung perpindahan per halaman (*paging mode*) maupun pengguliran kontinu (*continuous scrolling*).
* **`updateUIView`**: Menerima injeksi `NSAttributedString` baru dari `ReaderViewModel`. Pada metode ini, lapisan warna anotasi dan sorotan kata kunci pencarian diterapkan secara dinamis berdasarkan kalkulasi rentang teks. Mutasi `textAlignment` dan atribut semantik teks diproteksi dengan guard nilai saat ini guna mencegah pembatalan hierarki tata letak TextKit 2 yang berat pada halaman panjang.
* **Sinkronisasi Warna Latar Host (`IbarotContainerView.syncHostBackgroundColor()`)**: `applyBackgroundColor(_:to:textView:)` mengatur warna latar `IbarotContainerView` dan `iOSCustomIbarotTextView` langsung dari `state.backgroundColor.nsColor`. Saat warna kontainer berubah dan tampilan terpasang di jendela, `syncHostBackgroundColor()` meneruskan warna tersebut ke `UIViewController` host beserta `topViewController` milik navigation controller agar area *safe area* dan *chrome* sekitarnya ikut selaras. Warna asli host disimpan dan dikembalikan saat host berubah atau tampilan dilepas dari jendela.
* **Label Toolbar Berikon dan Berteks**: Tombol daftar anotasi dan daftar isi di `iOSReaderBottomToolbarView` memakai `Label` sehingga ikon dan teks tampil bersama; `accessibilityLabel` dan `help` tetap terlokalisasi.
* **Isolasi Render Lembar Modal (`ReaderTextContentView: Equatable`)**: Tampilan pembaca dibungkus dalam *struct* terisolasi yang mengadopsi `Equatable`. Hal ini mencegah SwiftUI mengevaluasi ulang *Text View* ketika status *sheet* (seperti TOC atau opsi tampilan) dimutasi oleh kontainer induk.
* **Stabilisasi Posisi Scroll & Caching Coordinator**:
  - **Offset Dokumen Murni**: Posisi gulir dikalkulasi relatif terhadap dokumen aktual (`liveDocY = max(0, contentOffset.y + effectiveTopInset)`), mengompensasi penyesuaian dinamis `adjustedContentInset.top` saat *safe area* berubah.
  - **Guard `isRestoringScroll`**: Variabel penanda pada `iOSCustomIbarotTextView` memblokir delegasi gulir pengguna selama fase restorasi berlangsung, mencegah pembaruan status liar (*stale scroll state*) saat TextKit 2 menghitung fragmen tata letak.
  - **Penangguhan Restorasi (`pendingRestoreOffset`)**: Penerapan offset ditangguhkan hingga tata letak teks dan batas kontainer (*bounds*) mapan di `layoutSubviews()`, kemudian dieksekusi secara presisi melalui `applyPendingScrollRestore()`.
  - **Retensi Caching Coordinator**: Objek `Coordinator` menyimpan `lastKnownScrollPosition` pada setiap event delegasi gulir (`scrollViewDidScroll`, `scrollViewDidEndDecelerating`, dll.). Saat tampilan bertransisi atau belum terpasang di jendela (`window == nil`), fungsi `fetchScrollPosition` mengembalikan nilai cache ini sehingga posisi bacaan tidak pernah hilang (*zero scroll loss*).
* **`Coordinator` (`UITextViewDelegate`)**: Menangani interaksi seleksi teks untuk menu *highlight/underline*, mencegat ketukan anotasi (`onTapAnnotation`), serta mengisolasi status de-duplikasi animasi event pencarian dan anotasi (`lastHandledSearchEventId`, `lastHandledAnnotationEventId`) per *instance* aktif.
* **Pencegahan Reset Gulir (*Scroll Reset*) pada Halaman Aktif**: Pemuatan konten (`fetchContentById` dan `iOSNavigationManager.openBookInActiveTab`) memverifikasi apakah *tab* aktif telah menampilkan buku dan `contentId` yang dituju. Jika identik, sistem melewati pemuatan ulang dan *layout pass*, mencegah posisi gulir teks pembaca melompat kembali ke atas saat berinteraksi dengan anotasi pada halaman aktif.

### C. Penanganan Toolbar Host & Geometri Layar

* **Mode Toolbar Host (`isReaderTabView`)**: Saat dirender sebagai anak `iOSReaderTabView` (`isReaderTabView == true`), `iOSReaderView` menempatkan `ToolbarItem(placement: .principal)` sendiri: `ReaderTabsView` ditampilkan bila `openTabs.count > 1`, atau judul kitab bila hanya satu tab. Pada mode standalone (`isReaderTabView == false`), tombol jumlah tab di sisi *trailing* membuka `showingTabsList` global, dan `navigationTitle` menampilkan judul kitab.
* **Geometri Layar & Rotasi**: Saat orientasi perangkat diputar (*Portrait* $\leftrightarrow$ *Landscape*), tata letak UIKit menyesuaikan *safe area insets* dan melakukan pemulihan posisi gulir (*scroll position restoration*) agar paragraf yang sedang dibaca tidak bergeser.

### D. Arsitektur Navigasi Multi-Tab iOS (`ReaderTabsView`)

Navigasi multi-tab pada `iOSReaderTabView` dikelola melalui `iOSNavigationManager.openTabs` dan `activeTabId`, lalu dirender oleh `ReaderTabsView` di principal toolbar `iOSReaderView`:

* **Pengguliran Horizontal & Auto-Scroll (`ScrollViewReader`)**: Komponen `ReaderTabsView` menggunakan `ScrollView(.horizontal)` yang dibungkus `ScrollViewReader`. Ketika tab aktif berganti, sistem secara otomatis menganimasikan pengguliran ke tab tersebut (`proxy.scrollTo(id, anchor: .center)`).
* **Tombol Semua Tab (`allTabsMenu`)**: Tombol chevron turun di samping *tab strip* membuka `iOSReaderTabsPopoverView` (*popover* pada regular width, *sheet* pada compact) agar semua tab dapat dilihat dan ditutup tanpa menggulir *strip*. Pada iOS 27+, *tab strip* memakai `scrollEdgeEffectStyle(.soft, for: .horizontal)` dan `safeAreaBar(edge: .trailing)`; versi iOS sebelumnya memakai `HStack` dengan `allTabsMenu` di sisi kanan.
* **Ukuran Stabil**: `ReaderTabsView` memakai `frame(minHeight: 44)`, sedangkan `ReaderTabItemView` memakai tinggi minimum 36pt dengan `clipShape(.capsule)`. Variasi tinggi berbasis `verticalSizeClass` pada mode kompak dihapus.
* **Pembatasan Lebar & Truncation**: Setiap item tab (`ReaderTabItemView`) dibatasi lebarnya maksimal 250pt dengan pemotongan teks berekor (*tail truncation*) agar judul kitab yang panjang tidak mendominasi layar.
* **Stabilisasi Slot Toolbar**: `iOSReaderTabView` tidak lagi mendeklarasikan principal toolbar atau memeriksa `horizontalSizeClass`; `iOSReaderView` menerima `isReaderTabView: true` dan menempatkan toolbar utama di dalam dirinya. Slot toolbar tetap stabil saat root layout beralih antara compact dan regular, sementara deteksi layout tab memakai `isReaderTabView` alih-alih `horizontalSizeClass`.
* **Aksi Tutup Semua Tab**: `iOSReaderTabsPopoverView` menambahkan tombol destruktif `Label(.closeAll, systemImage: "rectangle.stack.badge.minus")` di toolbar yang memanggil `closeAllTabs()` lalu menutup *popover*. Aksi ini menutup tab sambil mempertahankan progres unduhan aktif; pembatalan unduhan hanya terjadi melalui `clearAllTabs()`.
* **Preservasi Scroll Offset Antar-Tab**: `.id(activeTab.id)` pada `iOSReaderTabView` memisahkan identitas halaman per tab, sedangkan toolbar utama tetap berada di `iOSReaderView` sehingga pergantian tab tidak merusak susunan toolbar dan menjaga posisi gulir teks pembaca.
* **Snapshot State Popover**: `iOSReaderTabsPopoverView` memanfaatkan snapshot lokal (`highlightedTabId`) saat `.onAppear` untuk mengeliminasi kedipan indikator seleksi visual (*selection flicker*) saat pengguna memilih tab baru.

