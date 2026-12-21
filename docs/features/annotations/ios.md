# Antarmuka Pengguna iOS Anotasi

Implementasi antarmuka anotasi di iOS dan iPadOS mengadopsi arsitektur hibrida (*hybrid*) yang menggabungkan paradigma deklaratif SwiftUI untuk level kontainer dan UIKit modern (`UICollectionViewCompositionalLayout` & `UICollectionViewDiffableDataSource`) untuk performa tinggi daftar hierarki teks Arab.

## Arsitektur Hibrida & Diagram Alur Data

Alur rendering dan pembagian tanggung jawab antarkomponen diatur sebagai berikut:

```mermaid
flowchart TD
    ALV["AnnotationListView (SwiftUI Root)"]
    AVW["AnnotationViewControllerWrapper"]
    
    ALV --> AVW
    
    AVW ~~~ VC
    
    VC["iOSAnnotationViewController (UIKit)"]
    DS["UICollectionViewDiffableDataSource"]
    SS["NSDiffableDataSourceSectionSnapshot"]
    CV["UICollectionView"]
    
    AVW -->|"Injeksi VC & Callbacks"| VC
    VC --> DS
    DS --> SS
    DS --> CV
    
    CV ~~~ NM
    
    NM["iOSNavigationManager"]
    VM["AnnotationViewModel"]
    
    VM -->|"Data Updates"| AVW
    VC -->|"onAnnotationSelected"| AVW
    AVW -->|"handleSelection"| NM

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class ALV,AVW,VC,DS,SS,CV ui;
    class VM vm;
    class NM store;
```

### Routing Interaksi Gestur & Aksi Baris

```mermaid
flowchart TD
    GESTURE(["Pengguna Berinteraksi pada Sel Anotasi"]) --> CHECK{"Jenis Aksi?"}

    CHECK -->|"Ketuk Baris"| NAV["Buka Kitab pada Halaman Target"]
    NAV --> CALL_NAV["iOSNavigationManager.openBook()"]

    CHECK -->|"Trailing Swipe (Hapus)"| DEL["Hapus Anotasi dari Basis Data"]
    DEL --> DB_MUTATE[("Annotations.sqlite")]

    CHECK -->|"Trailing Swipe (Sunting Tag/Warna)"| EDIT["Buka Lembar Editor"]
    EDIT --> MODAL["Tampilkan iOSAnnotationEditorSheet"]

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class GESTURE event;
    class CHECK,NAV,EDIT,MODAL ui;
    class CALL_NAV,DEL store;
    class DB_MUTATE db;
```

### Pembagian Tanggung Jawab Komponen

1.  **`AnnotationListView` (SwiftUI Root Container)**:
    *   Mengatur *toolbar* atas: Menu pengelompokan (*Group By: Book, Tag, Timeline*) dan pengurutan (*Sort By & Order*).
    *   Mengintegrasikan pencarian bawaan via modifier `.searchable` dengan *placement* `.navigationBarDrawer(displayMode: .always)` serta pemilih cakupan `.searchScopes($viewModel.searchScope)` untuk seluruh kasus `AnnotationSearchScope` (`all`, `book`, `context`, `note`, `tag`).
    *   Menangani ekspor dan impor JSON melalui modifier `.fileExporter` dan `.fileImporter` (`AnnotationJsonDocument`).
    *   Menampilkan dialog konfirmasi penggantian saat impor (*overwrite duplicate confirmation dialog*).
    *   Menangkap notifikasi `.annotationMissingBook` untuk memunculkan modal peringatan jika buku belum terunduh di perangkat.
2.  **`AnnotationViewControllerWrapper` (Bridge Layer)**:
    *   Menghubungkan *state* dan *callback* `AnnotationViewModel` (`onIncrementalUpdate`, `onTreeUpdate`, `onTagsChanged`) ke metode di `iOSAnnotationViewController`.
    *   Memiliki `Coordinator` yang menangani delegasi seleksi anotasi dan memicu `iOSNavigationManager.openBook(..., options:)`.
    *   Mengatur integrasi *pull-to-refresh* menuju `CloudKitSyncManager.shared.fetchChanges()`.
3.  **`iOSAnnotationViewController` (UIKit Presentation Layer)**:
    *   Mengelola tampilan koleksi hierarki, *expandable snapshot* per grup, *header tag chips*, dan pembaruan visual inkremental.

## Diffing Snapshot Data

Untuk menyajikan daftar anotasi yang dinamis, aplikasi memanfaatkan `UICollectionViewDiffableDataSource` yang dikombinasikan dengan `NSDiffableDataSourceSectionSnapshot`.

*   **Pembaruan Skala Penuh (*Full Rebuild*)**:
    Saat pengguna mengganti mode pengelompokan (*Grouping Mode*) atau memuat data awal, kontroler membuat ulang seluruh *snapshot*. Daftar *section* diterapkan langsung ke tingkat *root*, kemudian `NSDiffableDataSourceSectionSnapshot` dibuat untuk setiap grup, memasukkan *parent node* beserta *child nodes* anotasinya.

*   **Pembaruan Inkremental (*Incremental Update*)**:
    Untuk pembaruan seperti penambahan, pengubahan, atau penghapusan tunggal, sistem tidak memuat ulang seluruh data:
    *   Jika anotasi dihapus, elemen tersebut dicari di seluruh *section snapshot*, lalu dihapus secara terarah.
    *   Jika pembaruan menyebabkan sebuah grup menjadi kosong, grup tersebut akan dihapus dari tingkat *root* secara otomatis.

## Pencarian Scope & Pembaruan Snapshot

Pada iOS, pencarian anotasi terhubung secara reaktif antara SwiftUI dan UIKit:

1. **Integrasi SwiftUI Searchable**: `AnnotationListView` memasang modifier `.searchable` dan `.searchScopes` yang terikat (*two-way binding*) ke `viewModel.searchText` dan `viewModel.searchScope`.
2. **Auto-Expand Hasil Pencarian**: Ketika teks pencarian aktif, `iOSAnnotationViewController` secara otomatis membuka seluruh grup (*section snapshot*) dengan memanggil `snapshot.expand(snapshot.rootItems)` sebelum menerapkan data ke `dataSource`. Hal ini menjamin seluruh item anotasi yang cocok langsung terlihat tanpa mengharuskan pengguna membuka grup satu per satu.
3. **Penyaringan Reaktif**: Setiap pergantian cakupan (*scope*) atau kata kunci memicu `AnnotationTreeFilter` melalui `viewModel.applyFilter()`, yang kemudian memancarkan pembaruan pohon hierarki melalui *closure* `onTreeUpdate`.

## Mode Pengelompokan & Filter Tag Chip

Antarmuka mendukung tata letak dinamis yang disesuaikan berdasarkan dua konsep:

*   **Mode Pengelompokan (*Grouping Mode*)**:
    Pengguna dapat mengelompokkan anotasi berdasarkan Buku (*Book*), Label (*Tag*), atau Linimasa (*Timeline*). Komponen `AnnotationContentConfiguration` menerima status mode ini untuk menentukan teks sekunder:
    *   Bila diurutkan berdasarkan Tag atau Linimasa, tampilan daftar anotasi menonjolkan judul buku.
    *   Saat dikelompokkan berdasarkan Buku, tampilan menonjolkan daftar tag yang terkait.

*   **Filter Tag Chip**:
    Komponen `iOSTagFilterHeaderView` disematkan sebagai *header* koleksi (*Collection Header*).
    *   Menampilkan deretan *chips* yang dapat digulir secara horizontal.
    *   Memiliki mode pergantian logika (AND/OR) yang ditandai dengan perubahan ikon.
    *   Diperbarui secara asinkron sehingga elemen baru disisipkan pada indeks yang tepat tanpa mengganggu status gulir elemen lainnya.

## Penanganan Arah Teks, Auto RTL/LTR & Pre-Truncation

Aplikasi Maktabah dirancang untuk mengakomodasi teks Arab sehingga secara alami memakai orientasi Kanan-ke-Kiri (RTL). Namun, penataan arah teks dilakukan secara dinamis dan kontekstual:

*   **Deteksi Arah Paragraf Otomatis (RTL/LTR)**:
    Pada `AnnotationContentView`, bilah alat pembaca `iOSBookAnnotationsView`, serta lembar penyunting `iOSAnnotationEditorSheet`, teks kutipan (`context`) dan catatan pengguna (`note`) dievaluasi per paragraf menggunakan `applyAutoDirectionAlignments`. Paragraf berbahasa Arab otomatis dialokasikan ke kanan (RTL), sedangkan catatan Latin/Indonesia diselaraskan ke kiri (LTR) secara alami.
*   **Pre-Truncation untuk Performa 120 FPS**:
    Sebelum teks kutipan dan catatan dirender ke dalam `UICollectionViewCell`, teks dipotong terlebih dahulu (*pre-truncated*) melalui helper `truncatedForCellDisplay`: dibatasi hingga 200 karakter untuk konteks dan 350 karakter untuk catatan. Hal ini meringankan alokasi memori TextKit dan komputasi ukuran sel pada layar ProMotion.
*   **Sinkronisasi Editor Lembar (`iOSAnnotationEditorSheet`)**:
    Menyinkronkan `typingAttributes` saat kursor berpindah ke baris kosong baru dan menjaga integritas teks tertanda (*marked text*) saat mengetik bahasa Arab/Latin. Kolom tag mempertahankan perataan alami tanpa merusak `layoutDirection` kontainer induk.
*   **Manipulasi Semantik Kontainer (Force LTR)**:
    Pada `AnnotationContentView`, kontainer bawah yang memuat label nomor halaman diatur secara spesifik:
    ```swift
    bottomStack.semanticContentAttribute = .forceLeftToRight
    ```
    Konfigurasi ini memastikan posisi indikator halaman tetap konsisten di pojok kiri.

*   **Inversi Gulir Matriks**:
    Pada *header* filter tag di dalam `UIScrollView`:
    ```swift
    chipsScrollView.transform = CGAffineTransform(scaleX: -1, y: 1)
    chipsStackView.transform = CGAffineTransform(scaleX: -1, y: 1)
    ```
    Inversi ganda ini menukar sumbu horizontal tanpa membalik teks, sehingga arah gulir bekerja harmonis dalam antarmuka RTL.

## Interaksi Seleksi, Navigasi Reader & Kitab Belum Terunduh

Ketika pengguna mengetuk item di `UICollectionView`:

1.  **Pembedaan Grup vs. Node Anotasi (`didSelectItemAt`)**:
    *   **Baris Grup**: Memanggil `toggleGroup(_:)`. Indeks *section snapshot* dibuka (*expand*) atau ditutup (*collapse*), serta statusnya dicatat dalam `expandedGroups`.
    *   **Item Anotasi**: Memancarkan *callback* `onAnnotationSelected(node)`.
2.  **Navigasi Reader via Coordinator**:
    `AnnotationViewControllerWrapper.Coordinator` menerima anotasi terpilih:
    *   Memeriksa apakah data kitab telah terpasang melalui `LibraryCatalogStore.shared.getBook([ann.bkId])`.
    *   Jika kitab ditemukan, memanggil `navigationManager.openBook(book, options: OpenBookOptions(contentId: Int(ann.contentId), annotationEvent: ReaderAnnotationEvent(annotation: ann)))` untuk membuka halaman dan menyorot teks pada `iOSReaderView`.
    *   Jika kitab belum diunduh, memancarkan notifikasi `Notification.Name.annotationMissingBook`.
3.  **Peringatan Kitab Belum Terunduh (*Missing Book Alert*)**:
    `AnnotationListView` di lapisan SwiftUI mengamati notifikasi tersebut melalui `.onReceive(NotificationCenter.default.publisher(for: .annotationMissingBook))` dan memunculkan dialog peringatan bahwa kitab terkait perlu diunduh terlebih dahulu.

## Aksi Geser Hapus (*Trailing Swipe Action*)

Daftar mengadopsi kemampuan aksi geser bawaan melalui `UICollectionLayoutListConfiguration.trailingSwipeActionsConfigurationProvider`:

```swift
listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
    guard let self, let dataSource,
          let item = dataSource.itemIdentifier(for: indexPath),
          case let .annotation(node) = item
    else { return nil }

    let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, _ in
        guard let self else { return }
        var snap = dataSource.snapshot()
        snap.deleteItems([item])
        dataSource.apply(snap, animatingDifferences: true)
        onAnnotationDeleted?(node)
    }
    delete.image = UIImage(systemName: "trash")
    return UISwipeActionsConfiguration(actions: [delete])
}
```

*   **Filter Tipe Item**: Aksi geser hanya disematkan pada baris *leaf node* anotasi (`case let .annotation(node)`), sedangkan baris *header* grup tidak dapat digeser.
*   **Animasi Cepat & Sinkronisasi**: Item langsung dihapus dari *snapshot* lokal secara visual (`snap.deleteItems([item])`), kemudian pemicu `onAnnotationDeleted?(node)` diteruskan ke `viewModel.deleteAnnotation(id:)`.

## Mekanisme Pengeditan Anotasi di iOS

*   **Menu Konteks Interaktif & Aksi Geser (Swipe)**:
    Pengguna dapat mengelola anotasi langsung dari daftar baris melalui dua jalur:
    - **Aksi Geser (*Swipe Action*)**: Menggeser sel ke kiri (*trailing edge*) memunculkan tombol hapus destruktif instan.
    - **Menu Konteks Tekan-Lama (`UIContextMenuConfiguration`)**: Menekan lama pada sel anotasi di [`iOSAnnotationViewController`](file:///Volumes/Dokumen/Downloads/Shamela/Repositories/Maktabah/Source/Features/Annotations/iOS/iOSAnnotationViewController.swift#L557) atau pada daftar anotasi buku [`iOSBookAnnotationsView`](file:///Volumes/Dokumen/Downloads/Shamela/Repositories/Maktabah/Source/Features/Reader/iOS/Toolbar/iOSBookAnnotationsView.swift#L77) memunculkan menu konteks dengan aksi:
      * **"Edit Anotasi" (`pencil`)**: Membuka lembar modal [`iOSAnnotationEditorSheet`](file:///Volumes/Dokumen/Downloads/Shamela/Repositories/Maktabah/Source/Features/Annotations/iOS/iOSAnnotationEditorSheet.swift) untuk menyunting teks catatan (*note*), warna sorotan, gaya garis bawah (*underline*), dan tag.
      * **"Hapus" (`trash`, destruktif)**: Menghapus anotasi dari penyimpanan `AnnotationStore`.
*   **Pengeditan Langsung di Reader (`iOSAnnotationEditorSheet`)**:
    Selain dari daftar, pengeditan juga dapat dipicu dari dalam tampilan membaca (`iOSReaderView`) saat teks beranotasi diketuk. Pemilihan warna beradaptasi secara dinamis dengan status toggle *underline*: menyajikan palet warna teks (`.label` / *dynamic text color*) dan warna garis bawah terdedikasi saat *underline* aktif. Nilai kosong, hitam, putih, dan warna `UIColor.label` dipandang sebagai pilihan bawaan dan disimpan sebagai `#000000`; `PlatformColor.effectiveAnnotationColor` juga memetakan hitam atau putih ke warna *label* agar *underline* tetap terlihat. Penyimpanan otomatis memperbarui `recentUnderlineColors` di `UserDefaults`.
*   **Menu Seleksi Teks & Palette SF Symbol**:
    Aksi *underline* pada menu seleksi teks (`UIAction` di `iOSIbarotTextView`) dikonfigurasi menggunakan SF Symbol dengan `UIImage.SymbolConfiguration(paletteColors:)` sesuai warna terakhir dari `recentUnderlineColors` (fallback ke `.label`).

### Alur Persistensi Warna Anotasi iOS (Highlight & Underline)

```mermaid
flowchart TD
    UI_Menu["iOSIbarotTextView<br>(UIMenu Underline Action dengan palette symbol)"] -->|"onAddAnnotation(.underline)"| ReaderVM["ReaderViewModel"]
    UI_Sheet["iOSAnnotationEditorSheet<br>(Palet Warna Adaptif & Toggle)"] -->|"saveAnnotation"| ReaderVM
    
    ReaderVM -->|"recentUnderlineColors.first"| Coord["AnnotationCoordinator.saveHighlight"]
    Coord --> Store["AnnotationStore"]
    ReaderVM -->|"updateAnnotation"| Store
    
    Store --> Push["pushRecentColor()"]
    Push -->|"type == .highlight"| TVS_H["TextViewState.pushRecentHighlightColor"]
    Push -->|"type == .underline"| TVS_U["TextViewState.pushRecentUnderlineColor"]
    
    TVS_H --> UD_H[("UserDefaults: recentHighlightColors")]
    TVS_U --> UD_U[("UserDefaults: recentUnderlineColors")]
```

## Modal Sheet Filter Tag (TagFilterSelectionView)

Saat tombol filter pada `iOSTagFilterHeaderView` diketuk:

1. Fungsi `presentTagFilterSheet()` menginisialisasi tampilan SwiftUI `TagFilterSelectionView`.
2. Tampilan dibungkus ke dalam `UIHostingController` dan dikonfigurasi menggunakan `UISheetPresentationController`:
    ```swift
    sheet.detents = [.medium(), .large()]
    sheet.prefersGrabberVisible = true
    ```
3. Pengguna dapat mencari tag secara instan, memilih mode relasi logika (AND/OR), serta memilih atau mengosongkan tag secara massal (*Select All / Deselect All*).

## Sinkronisasi CloudKit & Pull-to-Refresh

* `iOSAnnotationViewController` menyematkan komponen `UIRefreshControl` pada `collectionView`.
* Saat pengguna melakukan gestur tarik-untuk-memperbarui (*pull-to-refresh*), pemicu `onRefreshRequested` memanggil `CloudKitSyncManager.shared.fetchChanges()`.
* Animasi penyegaran dihentikan secara otomatis setelah proses penarikan data selesai melalui `endRefreshing()`.
