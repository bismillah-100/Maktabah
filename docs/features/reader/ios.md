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
    TABS_UI["TabsView (UIViewRepresentable)<br/>TabContainer → TabCapsule / TabTitle"]
    IRV["iOSReaderView (Active Page Reader)"]
    
    TAB --> IRV
    IRV --> TOP_BAR
    TOP_BAR --> TABS_UI
    IRV --> BOT_TB["iOSReaderBottomToolbarModifier<br/>.readerBottomToolbar(viewModel:)"]
    IRV --> ITVR["iOSIbarotTextView (UIViewRepresentable)"]
    IRV <-->|"State Binding"| RVM["ReaderViewModel (@Observable)"]
    
    ITVR --> COORD["Coordinator (UITextViewDelegate)"]
    COORD --> UTV["UITextView (Native Text Container)"]

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class TAB,IRV,TOP_BAR,TABS_UI,BOT_TB,ITVR,COORD,UTV ui;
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
`iOSReaderView` mengontrol lembar modal utama melalui variabel `@State` boolean terdedikasi, sedangkan lembar yang dipicu toolbar bawah (`showingNavigation`, `showingTOC`, `showingAnnotationsList`) dikelola oleh `iOSReaderBottomToolbarModifier`:

| Variabel State | Komponen Sheet | Fungsi Utama |
| :--- | :--- | :--- |
| `showingTOC` | `iOSTOCView` | Menampilkan struktur hierarki bab (*outline*) kitab. |
| `showingOptions` | `ViewOptionsView` | Mengonfigurasi ukuran font Arab, famili font, visibilitas harakat, dan tema latar belakang (`BackgroundColor`: Sepia, Dark Sepia, Gray, Black, White). Disajikan sebagai *sheet* berdetent tinggi 500pt (`presentationDetents([.height(500)])`) dengan indikator geser. |
| `showingSearch` | `iOSBookSearchView` | Pencarian teks cepat khusus di dalam halaman-halaman kitab aktif. |
| `showingAnnotationsList` | `iOSBookAnnotationsView` | Menampilkan seluruh penanda dan catatan teks yang tersimpan untuk kitab ini. |
| `showingBookInfo` | `iOSBookInfoView` | Kartu informasi bibliografi, penerbit, nomor cetakan, dan tahun wafat pengarang. |
| `showingAnnotationActionSheet` | `iOSAnnotationEditorSheet` | Panel modal penyuntingan isi catatan (*note*), pergantian warna sorotan, atau penghapusan anotasi. |
| `showingNavigation` | `iOSReaderNavigationPopoverView` | *Popover* navigasi cepat berisi *toggle* gestur *pull-to-navigate* dan *slider* halaman/juz. |

> [!NOTE]
> **Adaptasi Menu Overflow Toolbar:**
> Aksi *menu overflow* (`overflowMenuContent`: View Options dan Book Info) dibagikan oleh dua implementasi toolbar. Pada iOS 27+ dengan compiler Swift 6.4+, `iOSReaderView` memakai `ToolbarOverflowMenu`; selain itu (termasuk build pre-Swift 6.4) `overflowToolbarItem` menyediakan *fallback* tombol ellipsis `Menu`.

> [!NOTE]
> **Pembersihan Lembaran saat Ganti ViewModel:**
> Saat `viewModel.id` berubah, `iOSReaderView` menutup `showingBookInfo`, `showingOptions`, `showingSearch`, `showingAnnotationActionSheet`, dan `tappedAnnotationId`, lalu mengosongkan `isShowingOptionsPopover` serta `isShowingNavigationPopover` milik ViewModel lama. `iOSReaderBottomToolbarModifier` juga mereset `showingNavigation`, `showingTOC`, dan `showingAnnotationsList` pada perubahan `viewModel.id`, serta memasang `.toolbar`, `.sheet`, dan `.onChange` pada konten host. Mekanisme ini mencegah lembar modal atau *popover* tab lama tertinggal saat pengguna berpindah tab.

> [!NOTE]
> **Sentralisasi Daftar Tab Kompak (`showingTabsList`):**
> Variabel status `showingTabsList` yang menyajikan `iOSReaderTabsPopoverView` pada tata letak kompak dipindahkan dari `@State` lokal `iOSReaderView` ke `iOSNavigationManager.showingTabsList`. Lembar ini dipusatkan di tingkat root `iOSMainView` guna mencegah tumpang-tindih hierarki modal dan mempertahankan isolasi *view*. Tombol chevron di `TabContainer` memakai state lokal UIKit dan menyajikan *view* daftar tab yang sama melalui `TabsView.Coordinator.showAllTabs(from:)` sebagai *popover* adaptif.

### B. Jembatan iOSIbarotTextView (UIViewRepresentable) & Isolasi Layout
Mengintegrasikan `UITextView` UIKit ke dalam arsitektur deklaratif SwiftUI dengan perlindungan tata letak TextKit 2:

* **`makeUIView`**: Menginisialisasi `UITextView` kustom (`iOSCustomIbarotTextView`) dengan properti *non-editable*, *selectable*, serta mendukung perpindahan per halaman (*paging mode*) maupun pengguliran kontinu (*continuous scrolling*).
* **`updateUIView`**: Menerima injeksi `NSAttributedString` baru dari `ReaderViewModel`. Pada metode ini, lapisan warna anotasi dan sorotan kata kunci pencarian diterapkan secara dinamis berdasarkan kalkulasi rentang teks. Mutasi `textAlignment` dan atribut semantik teks diproteksi dengan guard nilai saat ini guna mencegah pembatalan hierarki tata letak TextKit 2 yang berat pada halaman panjang. Penulisan `attributedText` dibungkus guard `isRestoringSelection` agar perubahan teks tidak dianggap seleksi pengguna.
* **Sinkronisasi Warna Latar Host (`IbarotContainerView.syncHostBackgroundColor()`)**: `applyBackgroundColor(_:to:textView:)` mengatur warna latar `IbarotContainerView` dan `iOSCustomIbarotTextView` langsung dari `state.backgroundColor.nsColor`. Saat warna kontainer berubah dan tampilan terpasang di jendela, `syncHostBackgroundColor()` meneruskan warna tersebut ke `UIViewController` host beserta `topViewController` milik navigation controller agar area *safe area* dan *chrome* sekitarnya ikut selaras. Warna asli host disimpan dan dikembalikan saat host berubah atau tampilan dilepas dari jendela.
* **Toolbar Bawah Berikon dan Berteks**: Tombol daftar anotasi dan daftar isi di `iOSReaderBottomToolbarModifier` memakai `Label` sehingga ikon dan teks tampil bersama dengan `help` terlokalisasi. Tombol navigasi menampilkan subtitle hasil `makeSubtitle(..., includeAuthor: false, compact: true)` dengan `lineLimit(1)`, pemotongan ekor, dan lebar maksimum 150pt; pada iOS 26 dengan `horizontalSizeClass == .compact`, tombol ini memakai `Label` berikon saja. Tombol halaman sebelumnya/berikutnya memakai `chevron.up`/`chevron.down` dengan *shortcut* keyboard `upArrow`/`downArrow`.
* **Isolasi Render Lembar Modal (`_ReaderTextContentView: Equatable`)**: Tampilan pembaca dibungkus dalam *struct* terisolasi yang mengadopsi `Equatable`. Perbandingan memprioritaskan field murah lebih dahulu (`viewModel ===`, `currentContentId`, flag `needsScrollRestore`, event, dan preferensi tampilan) sebelum membandingkan `currentAnnotations` dan `contentText` yang lebih berat. Hal ini mencegah SwiftUI mengevaluasi ulang *Text View* ketika status *sheet* (seperti TOC atau opsi tampilan) dimutasi oleh kontainer induk.
* **Stabilisasi Posisi Scroll & Caching Coordinator**:
  - **Offset Dokumen Murni**: Posisi gulir dikalkulasi relatif terhadap dokumen aktual (`liveDocY = max(0, contentOffset.y + effectiveTopInset)`), mengompensasi penyesuaian dinamis `adjustedContentInset.top` saat *safe area* berubah.
  - **Guard `isRestoringScroll`**: Variabel penanda pada `iOSCustomIbarotTextView` memblokir delegasi gulir pengguna selama fase restorasi berlangsung, mencegah pembaruan status liar (*stale scroll state*) saat TextKit 2 menghitung fragmen tata letak.
  - **Penangguhan Restorasi (`pendingRestoreOffset`)**: Penerapan offset ditangguhkan hingga tata letak teks dan batas kontainer (*bounds*) mapan di `layoutSubviews()`, kemudian dieksekusi secara presisi melalui `applyPendingScrollRestore()`.
  - **Retensi Caching Coordinator**: Objek `Coordinator` menyimpan `lastKnownScrollPosition` pada setiap event delegasi gulir (`scrollViewDidScroll`, `scrollViewDidEndDecelerating`, dll.). Saat tampilan bertransisi atau belum terpasang di jendela (`window == nil`), fungsi `fetchScrollPosition` mengembalikan nilai cache ini sehingga posisi bacaan tidak pernah hilang (*zero scroll loss*).
* **Restorasi Rentang Seleksi (`pendingRestoreSelectedRange`)**: `textViewDidChangeSelection` menyinkronkan `lastKnownSelectedRange` dan `readerState.selectedRange` hanya saat tampilan terpasang di jendela, memiliki tinggi, dan tidak sedang memulihkan gulir/seleksi. Rentang tersimpan diterapkan ditunda melalui `applyPendingSelectionRestore()` di `didMoveToWindow()` dan `layoutSubviews()`; aktivasi first responder ditangguhkan hingga transisi *dismiss* selesai (`activateSelectionIfNeeded(for:)`). Bila konten baru tidak memiliki rentang tersimpan, `clearSelection()` membersihkan seleksi lama.
* **Kepemilikan Closure State (`stateClosureOwnerId`)**: Setiap `Coordinator` memiliki `ownerId`; `setupViewModelClosure` mencatat pemilik closure `fetchScrollPosition` dan `fetchSelectedRange` pada `viewModel.stateClosureOwnerId`. Saat `dismantleUIView` atau pergantian `viewModel.id`, state dialirkan via `flushStateToCurrentViewModel()` lalu closure hanya dikosongkan bila pemiliknya masih `ownerId` aktif dan `book`/`contentId` cocok. Ini mencegah view pembaca yang keluar menghapus closure milik view baru pada transisi tab.
* **`Coordinator` (`UITextViewDelegate`)**: Menangani interaksi seleksi teks untuk menu *highlight/underline*, mencegat ketukan anotasi (`onTapAnnotation`), serta mengelola animasi event. De-duplikasi event pencarian disimpan pada `viewModel.handledSearchEventId`, sedangkan event anotasi (`lastHandledAnnotationEventId`) dan kepemilikan state dikelola per *instance*. `cancelAnimation()` membatalkan *task* animasi, mereset ID event anotasi, dan memanggil `removeActivePopupOverlay()`; overlay animasi memakai *capture* weak dan selalu menggantikan overlay aktif sebelumnya. Aksi menu lama `UIMenuController` telah dihapus sehingga menu anotasi hanya berasal dari `editMenuForTextIn` (iOS 18+).
* **Pencegahan Reset Gulir (*Scroll Reset*) pada Halaman Aktif**: Pemuatan konten (`fetchContentById` dan `iOSNavigationManager.openBookInActiveTab`) memverifikasi apakah *tab* aktif telah menampilkan buku dan `contentId` yang dituju. Jika identik, sistem melewati pemuatan ulang dan *layout pass*, mencegah posisi gulir teks pembaca melompat kembali ke atas saat berinteraksi dengan anotasi pada halaman aktif.

### C. Penanganan Toolbar Host & Geometri Layar

* **Mode Toolbar Host (`isReaderTabView`)**: Saat dirender sebagai anak `iOSReaderTabView` (`isReaderTabView == true`), `iOSReaderView` menempatkan `ToolbarItem(placement: .principal)` sendiri: `ReaderTabsView` ditampilkan bila `openTabs.count > 1`, atau judul kitab bila hanya satu tab. Pada mode standalone (`isReaderTabView == false`), tombol jumlah tab di sisi *trailing* membuka `showingTabsList` global, dan `navigationTitle` menampilkan judul kitab.
* **Subtitle Navigasi Kompak**: Pada iOS 26+, `navigationSubtitleIfAvailable(_:)` menampilkan `viewModel.statusSubtitle` hanya saat `horizontalSizeClass == .compact`; pada `horizontalSizeClass == .regular`, subtitle dikosongkan. `statusSubtitle` memakai `makeSubtitle(book:page:part:compact: true)` dengan urutan halaman, juz, lalu nama pengarang di akhir.
* **Toolbar Bawah sebagai ViewModifier**: `iOSReaderBottomToolbarModifier` dipasang melalui `.readerBottomToolbar(viewModel:)`. Pada iOS 26+, toolbar disusun dari `ToolbarItem` dan `ToolbarItemGroup` terpisah dengan `ToolbarSpacer(.flexible, placement: .bottomBar)`; sebelum iOS 26 seluruh tombol berada dalam satu `ToolbarItemGroup` dengan `Spacer()`. Spacer awal hanya tampil pada `horizontalSizeClass == .regular`. Modifier ini juga mengelola state sheet/popover dan memasang `.onChange`/`.sheet` pada konten host.
* **Geometri Layar & Rotasi**: Saat orientasi perangkat diputar (*Portrait* $\leftrightarrow$ *Landscape*), tata letak UIKit menyesuaikan *safe area insets* dan melakukan pemulihan posisi gulir (*scroll position restoration*) serta rentang seleksi agar paragraf yang sedang dibaca tidak bergeser. `iPhoneLayout` juga memakai `readerBinding(for:)` sehingga hanya tab aktif yang dapat mendorong `iOSReaderView`; tab non-aktif tidak boleh menimpa closure bersama pada `ReaderViewModel`.

### D. Arsitektur Navigasi Multi-Tab iOS (`ReaderTabsView`)

Navigasi multi-tab pada `iOSReaderTabView` dikelola melalui `iOSNavigationManager.openTabs`, `activeTabId`, `tabStripScrollPositionId`, dan `tabStripScrollAnchor`, lalu dirender oleh `ReaderTabsView` di principal toolbar `iOSReaderView`. Sejak pembaruan terbaru, *tab strip* memakai implementasi UIKit kustom, bukan lagi `ScrollView`/`ScrollViewReader` SwiftUI:

* **Komposisi Tab Bar UIKit (`TabsView`)**: `ReaderTabsView` adalah *wrapper* SwiftUI tipis yang memanggil `TabsView` (`UIViewRepresentable`) dengan lingkungan `.layoutDirection = .rightToLeft` dan `frame(minHeight: 44)`. `TabsView` membuat `TabContainer` yang memuat `TabStripScrollView` (`UIScrollView`), `UIStackView` horizontal, serta *cell* tab `TabCapsule` (`UIView`). Setiap `TabCapsule` memuat `TabTitle` (`UIControl`) dan `HitExpandedCloseButton` (`UIButton`). `TabsView.sizeThatFits` mengembalikan lebar konten pilihan (`preferredContentWidth()`) yang dibatasi proposal lebar.
* **Pengguliran, Auto-Scroll, dan Restorasi Posisi**: `TabContainer` membandingkan *signature* `(id, title)` tab untuk memperbarui `TabCapsule` yang sudah ada tanpa membuat ulang seluruh *strip*. Posisi gulir diingat lewat `onRememberPosition` yang menulis `tabStripScrollPositionId` dan `tabStripScrollAnchor` ke `iOSNavigationManager`; saat tab aktif berganti, tab aktif dijaga tetap terlihat (`ensureTabVisible(_:animated:)`) dan posisi tersimpan dipulihkan saat *view* dibuat kembali.
* **Sinkronisasi Layout Scroll Tab Strip**: `TabStripScrollView.layoutSubviews` memanggil callback `onLayout` untuk memicu `TabContainer.syncScrollLayoutIfReady()`. Fungsi ini memakai guard re-entrancy `isSyncingScrollLayout` dan menunda `updateScrollabilityAndClamp()` serta `performInitialPositioningIfReady()` sampai `scrollView.contentSize.width` selaras dengan `contentContainerView.bounds.width` (toleransi `0.5`) dan semua arranged subview tab tersembunyi atau memiliki lebar > 0. `performInitialPositioningIfReady()` hanya berjalan setelah `lastTabSignatures` terisi, sehingga `isScrollEnabled` tidak terkunci `false` dan posisi awal tidak terbuang di `minX` saat transisi ke `.regular`.
* **Tombol Semua Tab**: Tombol chevron turun berada di `menuContainer` milik `TabContainer` dan memanggil `onShowAll`; `TabsView.Coordinator.showAllTabs(from:)` mencari `UIViewController` penyaji, lalu mempresentasikan `UIHostingController` berisi `iOSReaderTabsPopoverView` bergaya `.popover` dengan *adaptive sheet* `.medium`/`.large` berukuran preferensi 400×420. Tidak ada lagi state lokal `showingAllTabs` di SwiftUI. Pada iOS 27+, area menu memakai `UIScrollEdgeElementContainerInteraction`; iOS sebelumnya memakai *inset* kiri pada `TabStripScrollView`.
* **Ukuran, Status Aktif, dan Aksesibilitas**: `TabCapsule` memiliki tinggi tetap 36pt dengan `cornerRadius = bounds.height / 2` (sudut kontinu). Tombol tutup hanya tampil pada tab aktif; `HitExpandedCloseButton` memperluas area sentuh di luar batas visual. `TabTitle` dibatasi lebar maksimum 250pt, satu baris, pemotongan ekor (*tail truncation*), mendukung Dynamic Type melalui `UIFontMetrics`, dan memakai `semanticContentAttribute = .forceRightToLeft`.
* **Stabilisasi Slot Toolbar & Reset Principal Width**: `iOSReaderTabView` tidak mendeklarasikan principal toolbar sendiri; `iOSReaderView` menempatkan toolbar utama saat `isReaderTabView == true`. Pada iPhone dengan lebih dari satu tab, `iOSReaderView` mengukur `detailWidth` via `onGeometryChange`, lalu setelah jeda *debounce* 350 ms menaikkan `principalRevision` dan memberi `.id(principalRevision)` pada `ReaderTabsView`. Ini memaksa `UINavigationBar` melepas lebar `.principal` basi setelah transisi `.compact -> .regular` atau penutupan *sidebar*.
* **Preservasi State Antar-Tab**: `.id(activeTab.id)` dihapus dari `iOSReaderTabView` dan `.id(tab?.id)` dihapus dari `adaptiveReaderPush`, sehingga `iOSCustomIbarotTextView` beserta `Coordinator` tetap hidup saat tab berganti. State bacaan disimpan pada `ReaderViewModel` per tab: `searchEvent` tidak dibersihkan saat `selectTab(id:)` atau `openBook`, sorotan pencarian dipertahankan bila konten yang sama dibuka tanpa event baru, animasi sorotan tertunda dibatalkan saat ViewModel berganti, dan `readerState.scrollPosition`/`selectedRange` dialirkan hanya oleh *owner* closure yang masih aktif.
* **Aksi Tutup Semua Tab**: `iOSReaderTabsPopoverView` menambahkan tombol destruktif `Label(.closeAll, systemImage: "rectangle.stack.badge.minus")` di toolbar yang memanggil `closeAllTabs()` lalu menutup *popover*. Aksi ini menutup tab sambil mempertahankan progres unduhan aktif; pembatalan unduhan hanya terjadi melalui `clearAllTabs()`.
* **Snapshot State Popover**: `iOSReaderTabsPopoverView` memanfaatkan snapshot lokal (`highlightedTabId`) saat `.onAppear` untuk mengeliminasi kedipan indikator seleksi visual (*selection flicker*) saat pengguna memilih tab baru.

---

### E. Gestur Pull-to-Navigate & Pengaturan Popover Navigasi

* **Ekstraksi `PullNavigationIndicatorView`**: Komponen indikator arah tarik (`Source/UI/iOS/Wrappers/PullNavigationIndicatorView.swift`) dipisahkan dari `iOSIbarotTextView.swift` dan berbagi tipe `PullDirection`, `PullNavigationStyle`, serta `PullNavigationConfig.IOS` dari `PullNavigation.swift`. Kontainer memakai batasan `heightAnchor >= PullNavigationStyle.indicatorHeight` dan `PullNavigationStyle.edgePadding`.
* **Pengaturan di `iOSReaderNavigationPopoverView`**:
  * Menambahkan dua `Toggle` yang terikat ke `TextViewState.shared`: `.scrollGestureToNavigatePages` (`pullToNavigateEnabled`) dan `.gestureOnlyAtTopBottom` (`pullToNavigateRequireEdgeStart`). *Toggle* kedua dinonaktifkan (`.disabled`) saat `pullToNavigateEnabled == false`.
  * Lebar ideal *popover* disesuaikan menjadi `400` pt dengan tipografi label bagian/halaman `.headline` dan nilai min/maks `.subheadline`.
* **Validasi Gestur di `iOSIbarotTextView.Coordinator`**: Membaca `pullToNavigateEnabled` dan `pullToNavigateRequireEdgeStart` dari `TextViewState.shared`, melacak `gestureStartedAtTop` / `gestureStartedAtBottom` untuk mode wajib mulai dari tepi, dan memicu navigasi halaman sebelumnya/berikutnya saat ambang batas `PullNavigationConfig.IOS.threshold` (`80`) tercapai.

