# History & Favorites iOS Implementation (SwiftUI & UIKit)

Berbeda dengan macOS yang menyisipkan data riwayat ke dalam tampilan *Library* yang sudah ada, ekosistem iOS/iPadOS Maktabah memakai komponen SwiftUI yang didedikasikan untuk History di dalam folder `Source/Features/History/iOS/`. Daftar riwayat horizontal menyajikan *carousel* berbasis UIKit (`UICollectionView`) melalui `HistoryCollectionView` (`UIViewRepresentable`), sedangkan daftar favorit dan pembungkus seksi tetap deklaratif dengan SwiftUI.

Sumber kode: `Source/Features/History/iOS/`

---

## 1. Arsitektur Komponen Visual

Struktur tata letak riwayat bacaan dan buku favorit pada platform iOS dirancang reaktif dengan SwiftUI dan *bridge* UIKit.

### A. Hierarki Kontainer Riwayat

```mermaid
flowchart TD
    HV["iOSHistoryView (SwiftUI Root)"]
    TL["ThemeList"]
    HVM["HistoryViewModel.shared"]

    HV --> TL
    HV <-->|"Data Bindings"| HVM

    TL --> HSEC["HistorySection"]
    TL --> FAV["FavoritesSection"]
    TL --> DON["DonationCardSection"]
    TL --> EMPTY["HistoryEmptyState"]

    HSEC --> HCV["HistoryCollectionView (UIViewRepresentable)"]
    HCV --> LAY["HistoryHorizontalLayout"]
    HCV --> DS["UICollectionViewDiffableDataSource"]
    HCV --> CELL["HistoryBookCell"]
    FAV --> CARD["BookCard"]

    HCV -->|"onOpen(book)"| NM["iOSNavigationManager"]
    CARD -->|"action / onOpen(book)"| NM
    NM --> RV["iOSReaderView"]
    RV --> ITV["iOSIbarotTextView"]

    classDef ui fill:#e040fb26,stroke:#c026d3,stroke-width:2px;
    classDef vm fill:#3b82f626,stroke:#2563eb,stroke-width:2px;
    classDef store fill:#22c55e26,stroke:#16a34a,stroke-width:2px;
    classDef db fill:#f9731626,stroke:#ea580c,stroke-width:2px;
    classDef event fill:#be185d26,stroke:#9d174d,stroke-width:2px,color:#9d174d;

    class HV,TL,HSEC,FAV,DON,EMPTY,HCV,CELL,CARD,RV,ITV ui;
    class HVM vm;
    class NM store;
```

### B. Taksonomi Komponen & Susunan Tata Letak

```mermaid
mindmap
  root((iOSHistoryView))
    Carousel Horizontal
      HistoryCollectionView["UIViewRepresentable + UICollectionView"]
      HistoryHorizontalLayout["Layout multi-baris proporsional"]
      HistoryGridMetrics["Metrik kartu, jarak, dan inset"]
      HistoryBookCell["Kartu judul dinamis + tombol favorit"]
    Daftar Vertikal
      HistorySection["Pembungkus carousel riwayat"]
      FavoritesSection["Daftar kitab favorit"]
      HistoryEmptyState["Status kosong"]
      DonationCardSection["Bagian kartu donasi"]
      BookCard["Kartu favorit dengan popover tekan-lama"]
    Jembatan Pembaca
      iOSNavigationManager["Navigasi & lembar informasi kitab"]
      openBook["Membuka kitab pada riwayat terakhir"]
```

---

## 2. Alur Interaksi: Dari Aksi Klik Kartu Riwayat ke TextView

Ketika pengguna mengetuk salah satu kartu riwayat di `HistoryCollectionView` atau kartu favorit di `BookCard`:

```mermaid
sequenceDiagram
    autonumber

    actor User as Pengguna
    participant Hist as HistoryCollectionView
    participant Coord as Coordinator
    participant Nav as iOSNavigationManager
    participant Rdr as iOSReaderView

    User->>+Hist: Ketuk kartu riwayat
    Hist->>+Coord: didSelectItemAt(indexPath)
    Coord->>+Nav: parent.onOpen(book)
    Nav->>Nav: openBook(book, options: contentId: lastContentId)
    Nav->>+Rdr: Tampilkan lembar pembaca (SwiftUI)
    deactivate Rdr
    deactivate Nav
    deactivate Coord
    deactivate Hist
```

```mermaid
sequenceDiagram
    autonumber

    participant Rdr as iOSReaderView
    participant VM as ReaderViewModel
    participant DB as BookConnection
    participant TV as iOSIbarotTextView

    Rdr->>+VM: loadContent(contentId: lastContentId)
    VM->>+DB: getContent(contentId)
    DB-->>-VM: sourceText (LZString/Zstd)
    VM->>VM: ArabicTextRenderer.render()
    VM-->>-Rdr: State diperbarui (@Observable contentText)

    Rdr->>+TV: updateUIView(attributedText)
    TV->>TV: UITextView.attributedText = renderedText
    TV->>TV: restoreScrollPosition()
    deactivate TV
```

---

## 3. Bedah Komponen & Logika Antarmuka

### iOSHistoryView (Struct)

Sebagai kontainer beranda (*root view*) ketika pengguna memilih menu "History & Favorites" di `iPhoneLayout` atau bilah samping `iPadLayout`, `iOSHistoryView` mengombinasikan carousel riwayat, kartu donasi, daftar favorit, dan status kosong di dalam `ThemeList`:

```swift
struct iOSHistoryView: View {
    var viewModel = HistoryViewModel.shared
    @Environment(iOSNavigationManager.self) private var navigationManager: iOSNavigationManager
    var donationManager = DonationManager.shared

    var body: some View {
        let filteredFavorites = viewModel.filteredFavorites
        let filteredHistory = viewModel.filteredHistory

        ThemeList {
            if !filteredHistory.isEmpty {
                HistorySection(books: filteredHistory, viewModel: viewModel)
            }
            if showsDonationPrompt {
                DonationCardSection(topPad: 26, btmPad: 4)
            }
            if !filteredFavorites.isEmpty {
                FavoritesSection(
                    books: filteredFavorites,
                    viewModel: viewModel,
                    onOpen: { book in ... }
                )
            }
            if filteredHistory.isEmpty, filteredFavorites.isEmpty {
                HistoryEmptyState(searchText: viewModel.searchText)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            if showsExtraDonationCard {
                DonationCardSection(topPad: 12, btmPad: 24)
            }
        }
        .refreshable {
            await CloudKitSyncManager.shared.fetchChangesAsync()
        }
    }
}
```

* `showsDonationPrompt` mengikuti `donationManager.shouldShowDonation`.
* `showsExtraDonationCard` bernilai `true` pada build `DEBUG`; pada rilis hanya tampil bila `historyBooks.count > 10`, `favoriteBooks.count > 5`, dan kartu donasi utama tidak sedang tampil.
* Refresh memakai `CloudKitSyncManager.shared.fetchChangesAsync()` sehingga tidak ada `Task.sleep` artifisial di dalam handler `.refreshable`.
* Seluruh penyaringan data tetap dikelola lapisan logika `HistoryViewModel` melalui properti `@Observable`.

### HistorySection (Struct)

`HistorySection` membungkus `HistoryCollectionView` di dalam `Section(header: Text(.Library.history))`:

* Tinggi frame dihitung dengan `HistoryGridMetrics.totalHeight(for: rowCount)` dan berubah dengan animasi `.snappy(duration: 0.3)` saat `rowCount` berubah.
* Lingkungan SwiftUI menerapkan `.environment(\.layoutDirection, .rightToLeft)` agar arah *carousel* konsisten.
* Callback diteruskan ke kolektor: `onOpen` mengambil `lastContentId` dari `viewModel.entriesByBookId`, `onToggleFavorite` memanggil `viewModel.toggleFavorite`, `onShowInfo` mengisi `navigationManager.selectedBookForInfo`, dan `onRemoveHistory` memanggil `viewModel.removeHistory(for:)`.
* Modifier baris daftar (`listRowSeparator`, `listRowBackground`, `listRowInsets`) diletakkan di dalam `Section` setelah `HistoryCollectionView`, bukan pada `Section` itu sendiri. Dengan begitu header seksi tetap memakai padding bawaan sistem.

### FavoritesSection (Struct)

`FavoritesSection` menyajikan daftar favorit vertikal dengan `BookCard`. Setiap kartu meneruskan aksi buka buku ke `iOSNavigationManager` dengan `lastContentId` dari `viewModel.entriesByBookId`. Bagian ini tidak memakai `HistoryCollectionView` karena daftar favorit tetap berupa baris vertikal.

### HistoryCollectionView (Struct)

`HistoryCollectionView` adalah `UIViewRepresentable` yang menggantikan pendekatan lama `HistoryHorizontalGrid`/`SyncedScrollRow`/`ScrollState`. Satu `UICollectionView` kini menangani seluruh baris horizontal sekaligus:

```swift
func makeUIView(context: Context) -> UICollectionView {
    let layout = HistoryHorizontalLayout()
    layout.cardHeight = HistoryGridMetrics.cardHeight
    layout.cardSpacing = HistoryGridMetrics.cardSpacing
    layout.rowCount = rowCount
    ...
}
```

**Konfigurasi dasar:**

* `UICollectionView` memakai `HistoryHorizontalLayout` dan `UICollectionViewDiffableDataSource<Int, Int>` dengan item key berupa `book.id`.
* RTL dipaksakan dengan `semanticContentAttribute = .forceRightToLeft`, `traitOverrides.layoutDirection = .rightToLeft`, serta lingkungan SwiftUI `.rightToLeft`.
* `contentInset` berasal dari `HistoryGridMetrics.contentInset`; `contentOffset` awal diletakkan di leading inset.
* `Delegate` menangani `didSelectItemAt` (membuka kitab) dan menu konteks melalui API kolektor iOS 16+: `contextMenuConfigurationForItemsAt:point:` dengan `highlightPreviewForItemAt`/`dismissalPreviewForItemAt` yang membentuk *targeted preview* berbentuk kapsul mengikuti `cornerRadius` sel.

**Sinkronisasi data (`Coordinator`):**

* `extractBooksState(from:previousBooksById:)` membuang duplikat ID, menyimpan `[Int: BooksData]`, dan mendeteksi perubahan judul.
* `updateData(parent:animated:)` menggabungkan beberapa panggilan SwiftUI menjadi satu *apply*; untuk perubahan beranimasi, *apply* ditunda satu tick via `DispatchQueue.main.async` agar tidak ditekan transaksi tanpa animasi milik SwiftUI.
* Perubahan favorit dan judul tanpa perubahan urutan hanya memanggil `snapshot.reconfigureItems` tanpa *reload* seluruh data.
* Perubahan urutan mencatat `latestUpdateToken`, memanggil `layout.beginBatchUpdate(targetProgress: oldProgress, in:)`, lalu menerapkan snapshot diffable. Animasi dimatikan saat daftar lama kosong, jendela belum terpasang, atau `UIAccessibility.isReduceMotionEnabled` aktif.
* `handleOrderChangeCompletion` memeriksa token terbaru dan referensi layout yang masih hidup, membersihkan state batch, serta memulihkan offset ke progres lama hanya bila kolektor tidak sedang di-*drag* atau menurun (*decelerate*).

### HistoryHorizontalLayout (Class)

`HistoryHorizontalLayout` adalah `UICollectionViewLayout` kustom untuk *carousel* multi-baris:

* Item dibagi ke baris secara interleaved dengan `row = item % rowCount`. Setiap baris mengalir horizontal; lebar item berasal dari `widthProvider` (`HistoryBookCell.fittingWidth` dibatasi `minCardWidth`–`maxCardWidth`).
* `HistoryGridMetrics` mengatur tinggi kartu, jarak antar-kartu, jumlah baris (1–3), dan lazimnya *content inset*.
* `pinShortRowsToLeading` menentukan perilaku baris pendek: `true` menempelkan baris pada tepi awal, sedangkan `false` ikut menggeser baris agar ujung akhirnya sejajar dengan baris terpanjang.
* Arah RTL ditangani oleh `flipsHorizontallyInOppositeLayoutDirection = true` dengan `developmentLayoutDirection = .leftToRight`; kode tidak lagi melakukan inversi offset/progres manual agar tidak terjadi pembalikan ganda.
* Metode bantu `viewportWidth(for:)`, `maxScrollDistance(in:)`, `contentOffsetX(forProgress:in:clamped:)`, dan `scrollProgress(in:clamped:)` menyatukan matematika gulir. `contentSize` memakai lebar baris terpanjang atau lebar viewport minimum.
* `shiftX(forRow:progress:collectionView:)` menghitung pergeseran tiap baris secara proporsional; `layoutAttributesForElements(in:)` memprakuantum pergeseran baris sekali per *pass* agar pemanggilan atribut tidak mengulang kalkulasi.
* Saat update batch, `beginBatchUpdate` menyimpan salinan atribut yang sudah digeser, `prepare(forCollectionViewUpdates:)` mencatat item insert/delete/move untuk atribut transisi (termasuk `initialLayoutAttributesForAppearingItem` dan `finalLayoutAttributesForDisappearingItem`), dan `targetContentOffset(forProposedContentOffset:)` mengembalikan offset yang mempertahankan progres gulir lama.

### HistoryGridMetrics (Enum)

`HistoryGridMetrics` memusatkan seluruh angka tata letak agar tidak terduplikasi antar-komponen:

```swift
enum HistoryGridMetrics {
    static let cardHeight: CGFloat = 50
    static let cardSpacing: CGFloat = 10
    static let maxCardWidth: CGFloat = 250
    static let minCardWidth: CGFloat = 84
    static let contentInset = UIEdgeInsets(top: 4, left: 16, bottom: 4, right: 16)
    static let titleFont = UIFont(name: ArabicFont.kfgqpcUthmanTahaNaskh.rawValue, size: 20)

    static func rowCount(for bookCount: Int) -> Int
    static func totalHeight(for rowCount: Int) -> CGFloat
}
```

* Jumlah baris: 1 baris untuk 0–4 kitab, 2 baris untuk 5–8 kitab, dan 3 baris untuk 9 kitab atau lebih.
* `totalHeight(for:)` menghitung tinggi total dari `cardHeight`, `cardSpacing`, dan `rowCount`.

### HistoryBookCell (Class)

`HistoryBookCell` adalah `UICollectionViewCell` dengan judul kitab dan tombol favorit:

* Lebar dihitung melalui `fittingWidth(for:font:)` yang memperhitungkan padding horizontal, jarak item, ukuran tombol bintang, dan toleransi *fitting* teks.
* `layoutSubviews()` menghitung `layer.cornerRadius = bounds.height / 2` secara dinamis dan memperbarui *shadow path* kapsul.
* `starHitInset` memperluas area sentuh tombol bintang (`hitTest(_:with:)`) tanpa memperbesar tampilan visual.
* `configure(title:font:isFavorite:)` mengisi judul, status favorit, dan meneruskan aksi `onToggleFavorite`.

### BookCard (Struct)

`BookCard` adalah kartu kitab favorit di daftar vertikal `FavoritesSection`:

#### Popover Tekan-Lama (*Long-Press Context Popover*)

* **Aksi Ketuk Utama**: Membuka kitab melalui `navigationManager.openBook(book, options: ...)`.
* **Tombol Favorit**: Memanggil `viewModel.toggleFavorite(book.id)` dengan ikon bintang penuh/kosong.
* **Popover Tekan-Lama (*Long-Press Context Popover*)**:
  * Menggunakan `.onLongPressGesture(minimumDuration: 0.5)` untuk menampilkan *popover*.
  * **Informasi Kitab (`BookInfoLabel`)**: Menyetel `navigationManager.selectedBookForInfo = book` yang memunculkan lembar informasi bibliografi di tingkat root `iOSMainView`.
  * **Hapus dari Riwayat (Destruktif)**: Menandai `isDeleted`, menutup *popover*, lalu menghapus entri melalui `viewModel.removeHistory(for:)` pada `.onDisappear`.

### iOSAddFavoriteSheet (Struct)

`iOSAddFavoriteSheet` dipindahkan ke berkas terpisah `iOSAddFavoriteSheet.swift`. Lembar ini memakai `SearchFilterUIKitView` di dalam `NavigationStack` untuk memilih kitab favorit:

* `onAppear` mengisi pilihan awal dari `Set(viewModel.favoriteBookIds)`.
* Perubahan pilihan dihitung sebagai selisih himpunan lalu dipetakan ke `viewModel.toggleFavorite` saat tombol *Done* ditekan.
* Tombol *Cancel* menutup lembar tanpa perubahan; lembar menerapkan `.themeTint()`.

### DonationCardSection (Struct)

`DonationCardSection` diekstrak dari `iOSHistoryView` dan dipakai bersama oleh `iOSHistoryView` serta `iPadLayout`:

* Membungkus `DonationHistoryButton` di dalam `Section` dengan `listRowInsets(top:leading:bottom:trailing:)`, `listRowSeparator(.hidden)`, dan latar bersih.
* Tombol menyalakan `donationManager.showDonationSheet`.
* Parameter `topPad`/`btmPad` menjaga perbedaan jarak pada posisi kartu donasi utama dan tambahan.

### HistoryEmptyState (Struct)

`HistoryEmptyState` tampil hanya ketika `filteredHistory` dan `filteredFavorites` sama-sama kosong. Penerapannya di `iOSHistoryView` menambahkan `.listRowSeparator(.hidden)` dan latar bersih agar status kosong menyatu dengan latar `ThemeList`; kondisi ini tidak lagi bergantung pada `else if` yang sebelumnya tertaut ke seksi favorit.
