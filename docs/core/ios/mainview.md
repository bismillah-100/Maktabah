# Dokumentasi iOS Core UI (iOSMainView)

Dokumen ini membedah arsitektur dan implementasi antarmuka utama (*Core UI*) untuk platform iOS pada aplikasi Maktabah yang berpusat pada `iOSMainView`.

## Arsitektur & Interaksi Komponen

Aliran data dan navigasi dimulai dari titik masuk aplikasi (`MaktabahApp`) menuju `iOSMainView`, yang kemudian membagi tata letak berdasarkan kelas ukuran layar (*Size Class*) antara iPhone dan iPad.

### A. Hierarki Penentuan Tata Letak (*Layout Router*)

```mermaid
flowchart TD
    App["MaktabahApp (@main)"] --> Main["iOSMainView"]
    
    NavMgr["iOSNavigationManager"]
    CloudKit["CloudKitSyncManager"]
    Main <-->|"Environment"| NavMgr
    Main -->|"Background Sync"| CloudKit
    
    NavMgr ~~~ SizeCheck
    
    Main --> SizeCheck{"horizontalSizeClass?"}
    SizeCheck -->|"compact (iPhone)"| iPhone["iPhoneLayout (TabView)"]
    SizeCheck -->|"regular (iPad)"| iPad["iPadLayout (NavigationSplitView)"]
    
    iPhone ~~~ Target
    iPad ~~~ Target
    
    Target["Target: iOSReaderTabView / Sheet Destinations"]
    iPhone --> Target
    iPad --> Target

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class App,Main,iPhone,iPad,Target ui;
    class NavMgr,CloudKit store;
    class SizeCheck event;
```

### B. Taksonomi Tab Navigasi (`iOSTab`)

```mermaid
mindmap
  root((iOSTab))
    Viewer
      icon["books.vertical.fill"]
      desc["Katalog pustaka & buku"]
    Search
      icon["magnifyingglass"]
      desc["Pencarian teks FTS global"]
    Author
      icon["person.2.fill"]
      desc["Daftar pengarang kitab"]
    Annotations
      icon["note.text"]
      desc["Catatan, sorotan, & penanda"]
    History
      icon["clock.fill"]
      desc["Riwayat bacaan & buku favorit"]
```

### C. Siklus Transisi Tata Letak Responsif

```mermaid
stateDiagram-v2
    [*] --> DetectSizeClass: Launch iOSMainView
    DetectSizeClass --> CompactMode: sizeClass == .compact (iPhone)
    DetectSizeClass --> RegularMode: sizeClass == .regular (iPad/Mac Catalyst)
    
    state CompactMode {
        [*] --> RenderTabView
        RenderTabView --> SwitchTabs
        SwitchTabs --> OpenReaderFullscreen
    }
    
    state RegularMode {
        [*] --> RenderNavigationSplitView
        RenderNavigationSplitView --> TwoColumnLayout
        TwoColumnLayout --> SidebarNavigation
        TwoColumnLayout --> EmbeddedReaderDetail
    }
```

## Komponen Inti: iOSMainView

`iOSMainView` adalah kontainer utama yang merespons perubahan *environment* dan menentukan tata letak yang sesuai.

### iOSMainView (Struct)

Tanggung jawab utama `iOSMainView`:

- **Routing Berbasis Lingkungan**: Memeriksa `horizontalSizeClass`. Jika bernilai `.regular` (iPad / Mac Catalyst), sistem merender `iPadLayout`. Jika bernilai `.compact` (iPhone), sistem merender `iPhoneLayout`.
- **Manajemen State Global**: Mengelola `@State` untuk navigasi (`iOSNavigationManager`), tab yang dipilih (`selectedTab`), visibilitas kolom iPad, serta status tampilan *sheet* (Pengaturan / Donasi). Nilai awal `selectedTab` dibaca dari `UserDefaults.standard.integer(forKey: "lastSelectedTab")` sehingga tab terakhir yang aktif langsung dipulihkan saat peluncuran; `iPhoneLayout` menyimpan perubahan tab melalui `@AppStorage("lastSelectedTab")` tanpa menimpa pilihan pada `.onAppear`. Observer pada `iOSNavigationManager` (`.bookIntegrated` dan `.libraryFolderChanged`) menggunakan referensi `[weak self]` guna mencegah siklus retensi (*retain cycle*) memori saat navigasi tab berpindah.
- **Sentralisasi Lembaran Modal (*Modal Sheet Centralization*)**:
  Memusatkan presentasi modal pada tingkat kontainer tertinggi guna mencegah konflik hierarki tampilan deklaratif SwiftUI:
  * `.sheet(item: $bManager.selectedBookForInfo)`: Menyajikan `iOSBookInfoView` saat pengguna memicu aksi "Informasi Kitab" dari berbagai layar (katalog perpustakaan, lembar filter pencarian, maupun kartu riwayat/favorit).
  * `.sheet(isPresented: $bManager.showingTabsList)`: Menyajikan `iOSReaderTabsPopoverView` untuk mengelola daftar tab pembaca aktif di iPhone, dipindahkan dari *local state* `iOSReaderView` ke `iOSNavigationManager` terpusat. Deretan tab `ReaderTabsView` kini memakai *tab bar* UIKit melalui `TabsView`; tombol chevron di `TabContainer` mempresentasikan `iOSReaderTabsPopoverView` lewat `TabsView.Coordinator.showAllTabs(from:)` sebagai *popover* adaptif (sheet pada compact) dengan state lokal UIKit, bukan `bManager.showingTabsList` atau state SwiftUI `showingAllTabs`.
- **Deep Linking**: Menangani `.onOpenURL` untuk membuka anotasi tertentu atau riwayat bacaan berdasarkan URL WidgetKit.
- **Siklus Hidup (*Lifecycle*)**: Memantau perubahan `scenePhase`. Saat bernilai `.active`, sistem memicu sinkronisasi `CloudKitSyncManager` dan mencatat aktivasi aplikasi pada `DonationManager`.

!!! note "Lifecycle"
    `iOSMainView` bereaksi pada fase *scene* `.active` untuk menyerap perubahan sinkronisasi CloudKit dan memperbarui status donasi secara otomatis.

### iOSNavigationManager (Class)

`iOSNavigationManager` adalah `@MainActor @Observable class` yang memegang state navigasi, tab pembaca, dan orkestrasi unduhan iOS. `iOSMainView` menyinkronkan `isSplitViewActive` dari `horizontalSizeClass == .regular` melalui `.onChange(of: horizontalSizeClass, initial: true)`. Status mode logis `currentMode` dan metode `switchToMode(_:)` telah dihapus karena tidak ada pembaca yang memakainya; navigasi pembaca diturunkan dari `selectedBook` dan tab aktif.

- **Model Tab Pembaca (`ReaderTab`)**: Setiap tab menyimpan `id: UUID`, `book`, `initialContentId`, dan `viewModel: ReaderViewModel`. `openTabs` dan `activeTabId` menjadi sumber kebenaran tab aktif, sedangkan `tabStripScrollPositionId` dan `tabStripScrollAnchor` menyimpan posisi gulir *tab bar* UIKit antar-*update*. `presentReader(_:options:activate:)` memakai ulang tab dengan `book.id` yang sama atau membuat tab baru; pembaruan event dilakukan langsung pada `tab.viewModel`, dan sorotan pencarian yang sudah ada dipertahankan bila konten yang dibuka sama dan tidak ada `searchEvent` baru.
- **Navigasi & Penutupan Tab**:
  - `openBook(_:options:)` menjalankan `openBookAsync`; bila mode bundel belum terintegrasi, sistem menampilkan konfirmasi unduhan.
  - `selectTab(id:)` menyimpan state tab aktif sebelumnya, membersihkan `pendingAutoOpenDownloadIds`, mempertahankan `searchEvent` aktif, lalu menandai tab tujuan untuk restorasi gulir.
  - `closeTab(id:)` menyimpan state tab aktif bila tab tersebut ditutup, memilih tab terakhir yang tersisa atau mengosongkan `selectedBook` dan `selectedContentId`; menutup tab non-aktif tidak menghapus `selectedBook`.
  - `closeAllTabs()` menutup semua tab dan menghapus kandidat unduhan latar belakang, tetapi mempertahankan `activeIntegrationStates` (progres unduhan). Sebaliknya, `clearAllTabs()` membatalkan *task* integrasi tunggal dan unduhan massal aktif lalu mereset state unduhan; metode ini dipanggil pada event `.libraryFolderChanged` dan `.bundledDataCleaned`.
- **Orkestrasi Unduhan Tunggal**:
  - `confirmPendingBookIntegration(state:)` memasukkan `state.id` ke `pendingAutoOpenDownloadIds` dan menjalankan `handleSingleIntegration`, dengan *task* disimpan di `singleIntegrationTasks[state.id]`.
  - *Callback* `onDownloadProgress`, `onIntegrating`, dan `onProgress` dipisahkan di `makeSingleBookCallbacks(for:manager:)`; progres byte dihitung melalui `DownloadProgressMetrics`.
  - Konfirmasi unduhan yang belum dikonfirmasi tidak dihapus saat pengguna membuka kitab lain. `shouldActivateCompletedDownload(for:)` membedakan intent pengguna: pada Split View (`isSplitViewActive`) unduhan hanya membuka tab aktif jika id state tercatat di `pendingAutoOpenDownloadIds`; pada iPhone kompak kitab tetap membuka tab aktif selama `selectedBook == nil`.
  - Penyelesaian unduhan latar belakang dicatat di `backgroundDownloadCandidates` bersama urutannya. Jika tidak ada pembaca aktif, hanya unduhan tunggal terakhir yang dipilih yang diaktifkan; penyelesaian sebelumnya tetap menjadi tab latar belakang non-aktif. Bila unduhan tunggal terakhir gagal atau dibatalkan, kandidat latar belakang terbaru diaktifkan.
- **Sinkronisasi Lifecycle Katalog**: Event `.updated`, `.integrated`, `.idChanged`, dan `.deleted` memperbarui `ReaderTab`, `selectedBook`, `selectedBookForInfo`, serta `backgroundDownloadCandidates` agar tetap menunjuk metadata kitab terbaru.

### iOSTab (Enum)

Enum `iOSTab` mendefinisikan menu navigasi utama dengan 5 pilihan:

- `viewer` (Perpustakaan)
- `search` (Pencarian)
- `author` (Perawi / *Narrators*)
- `annotations` (Anotasi)
- `history` (Riwayat & Favorit)

Setiap *case* memiliki properti pendukung:

- `id`: Nilai integer unik berbasis `rawValue`.
- `title`: Teks judul terlokalisasi.
- `icon`: Nama ikon *SF Symbols*.
- `appMode`: Pemetaan ke tipe `AppMode` global.

## Navigasi dan Tata Letak

Pendekatan antarmuka Maktabah bersifat adaptif dengan memisahkan alur navigasi antara iPhone dan iPad:

=== "iPhone (TabView)"

    ### iPhoneLayout (Struct)

    Pada iPhone, aplikasi menggunakan bilah tab (**TabView**) di bagian bawah layar. `iPhoneLayout` membungkus setiap menu tab dengan `NavigationStack` tersendiri sehingga navigasi subhalaman di satu tab tidak memengaruhi tab lainnya.

    Fitur utama:

    - **Penyimpanan State Tab**: Menggunakan `@AppStorage("lastSelectedTab")` agar aplikasi mempertahankan tab terakhir yang aktif saat dibuka kembali. Nilai awal `selectedTab` di `iOSMainView` membaca `UserDefaults` dengan kunci yang sama sehingga tab terpilih langsung benar saat peluncuran tanpa penimpaan pada `.onAppear`.
    - **Pemilihan Tab (*Tab Selection*)**: Blok `.onChange(of: selectedTab)` menyimpan tab baru ke `savedSelectedTab`; tidak ada lagi `switchToMode(_:)` atau `currentMode` pada `iOSNavigationManager`.
    - **Scope Navigasi per Tab Aktif (`readerBinding(for:)`)**: Setiap `NavigationStack` memakai *binding* yang hanya membaca dan menulis `bManager.selectedBook` saat tab tersebut aktif (`selectedTab == tab`). Tab non-aktif mengabaikan penulisan sehingga tidak mendorong `iOSReaderView` duplikat yang dapat menimpa closure bersama (`fetchScrollPosition`, `fetchSelectedRange`, `restoreSelection`) pada `ReaderViewModel`.
    - **Pencarian Terintegrasi**: Setiap `NavigationStack` mengimplementasikan modifier `.searchable(...)` yang terikat (*binding*) ke teks pencarian pada ViewModel masing-masing.

    Struktur Tab:

    - **Library (Viewer)**: Memanggil `iOSLibraryView()`.
    - **Search**: Memanggil `SearchModeView()`.
    - **Author**: Memanggil `AuthorModeView()`.
    - **Annotations**: Memanggil `AnnotationListView()` dengan dukungan `.searchScopes`.
    - **History**: Memanggil `iOSHistoryView()` dan menyertakan tombol `HomeToolbarItems` untuk menambah favorit.

=== "iPad (Sidebar)"

    ### iPadLayout (Struct)

    Pada iPad, aplikasi menggunakan **NavigationSplitView** (tata letak 2–3 kolom) untuk memaksimalkan area layar lebar. Navigasi ditempatkan pada *sidebar* (kolom kiri) dan pembaca buku (*Reader*) pada kolom detail (kanan).

    Fitur utama:

    - **Sidebar (Master)**: Menampilkan menu navigasi dalam format `List` dengan `ThemeList`.
    - **Integrasi Riwayat & Favorit**: Pada iPad, bagian Riwayat dan Favorit langsung dimuat di dalam *sidebar* (menggunakan `HistorySection` dan `FavoritesSection`).
    - **Filter Sidebar Lokal**: *Sidebar* memiliki kolom pencarian khusus (`sidebarSearchText`) untuk menyaring daftar buku favorit dan riwayat secara langsung (`filterSidebarBooks`).
    - **Tujuan Navigasi (*Destination*)**: Memilih item *sidebar* akan memicu `.navigationDestination` untuk memperbarui area konten dengan tampilan yang sesuai (`libraryDestination`, `searchDestination`, dll.).
    - **Reader Persisten**: Kolom detail kanan menampilkan `iOSReaderTabView()` secara persisten sehingga perpindahan menu pada *sidebar* tidak menutup buku yang sedang dibaca.
    - **Tema Konsisten**: `iPadLayout` menerapkan `.themeTint()` pada `NavigationSplitView` agar warna aksen mengikuti tema pada *horizontal size class* regular.

    Saat buku dibuka dari Riwayat atau Favorit, `iPadLayout` memanggil `bManager.openBook(...)` dengan ID konten terakhir.

## Komponen UI Tambahan

Beberapa ekstensi dan struktur pembantu digunakan untuk menyeragamkan presentasi antarmuka:

- **Modifier `adaptiveReaderPush`**:
    Ekstensi pada `View` yang mendeklarasikan `.navigationDestination(item: ...)` untuk membuka layar pembaca (`iOSReaderView`). Modifier ini secara cerdas mencari tab yang sudah terbuka di `iOSNavigationManager` guna mempertahankan status ViewModel dan riwayat bacaan. Identitas `iOSReaderView` tidak lagi diberi `.id(tab?.id)` agar perpindahan tab tidak me-*reset* state UIKit; `readerBinding(for:)` di `iPhoneLayout` membatasi *push* hanya pada tab aktif.

- **Modifier `toolbarGeneral`**:
    Menambahkan tombol ikon pengaturan (*gear*) pada sisi *leading* *toolbar* di semua halaman tab.

- **`CustomToolbarSpacer`**:
    Komponen pembantu `ToolbarContent` yang membungkus `ToolbarSpacer` bawaan untuk memberikan spasi *toolbar* pada `.topBarLeading`.

- **`HomeToolbarItems`**:
    Kumpulan kontrol *toolbar* pada `iPhoneLayout.swift` yang memuat tombol Pengaturan (kiri) dan tombol Tambah Favorit (kanan).
