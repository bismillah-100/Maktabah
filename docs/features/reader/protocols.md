## Gambaran Umum (Overview)

Sistem Reader memisahkan logika antarmuka dan presentasi menggunakan *protocol* komunikasi. Alih-alih antarmuka langsung memanggil fungsi ke dalam komponen *Text Engine* milik UIKit atau AppKit, UI dan ViewModel dijembatani oleh abstraksi formal. 

## Spesifikasi Teknis & Parameter (Technical Specifications)

*Protocol* utama yang aktif digunakan dalam sistem pembacaan Maktabah adalah `TextViewRenderable`.

### TextViewRenderable (Protocol)

*Protocol* ini diadopsi (*conformed*) oleh komponen Text View (seperti `IbarotTextView` di macOS atau representasi koordinasi pada iOS). *Protocol* beroperasi di bawah isolasi `@MainActor` untuk menjamin bahwa seluruh mutasi visual dieksekusi secara aman pada *Main Thread*.

```swift
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor
protocol TextViewRenderable: AnyObject {
    /// Merender string teks mentah berdasarkan parameter gaya spesifik.
    func loadIbarotText(
        _ text: String,
        options: IbarotTextOptions
    )

    /// Melompat ke judul bab daftar isi (TOC) dan memberikan efek visual sorotan sekilas.
    func scrollToTOC(title: String) async

    /// Melompat ke koordinat spesifik (scroll to offset).
    func scrollTo(_ scrollPos: CGPoint) async
    
    /// Menggulir dokumen lalu memberi sorotan visual pada rentang teks spesifik.
    func highlightAndScrollToText(_ searchText: String, mode: SearchMode?, nearDistance: Int) async

    /// Memberi sorotan visual pada rentang teks spesifik tanpa menggulir dokumen (mis. saat *state restore*).
    func highlightText(_ text: String, mode: SearchMode?, nearDistance: Int) async

    /// Memulihkan rentang seleksi teks tersimpan.
    func restoreSelectedRange(_ range: NSRange) async
    
    /// Memfokuskan pengguliran dan penyorotan kepada objek anotasi tertentu.
    func highlightAndScrollToAnns(_ ann: Annotation) async
}
```

### SidebarDelegate (Protocol)

*Protocol* delegasi navigasi bilah sisi (*sidebar*) daftar isi atau biografi perawi pada platform macOS:

```swift
@MainActor
protocol SidebarDelegate: AnyObject {
    func didSelectItem(_ id: Int)
    func didSelectItem(_ id: Int, title: String)
}
```

* **`didSelectItem(_:title:)`**: Meneruskan seleksi bab daftar isi beserta teks judul bab (`title`) menuju *controller* pembaca. Hal ini memungkinkan `IbarotTextVC` memicu pencarian rentang fuzzy judul di halaman target via `scrollToTOC(title:)`. Protocol extension menyediakan fallback otomatis yang memanggil `didSelectItem(id)`.

## Alur Implementasi & Contoh Kode (Implementation)

Penggunaan `TextViewRenderable` memungkinkan abstraksi bagi komponen pengarah navigasi dan pencarian (Search/TOC) untuk memerintah teks UI agar melompat ke blok yang tepat tanpa mengetahui apakah target platform adalah macOS (AppKit) atau iOS (UIKit).

ViewModel menangkap *instance* objek tersebut lalu memanggil fungsi asinkron (misalnya: saat *deep linking* dari layar Bookmark):

```swift
// Pemanggilan dari sisi ViewController atau Coordinator
class ReaderCoordinator {
    weak var textRenderable: TextViewRenderable?
    
    func userDidSelectSearchResult(keyword: String) {
        Task {
            // Memicu scrolling lintas platform
            await textRenderable?.highlightAndScrollToText(keyword, mode: .exact, nearDistance: 0)
        }
    }
}
```

## Penanganan Edge Cases & Batasan (Edge Cases & Limitations)

- **Isolasi MainActor**: Karena `TextViewRenderable` ditandai dengan `@MainActor`, seluruh pemanggilan fungsi asinkron (`async`) dari *background thread* akan otomatis di-*dispatch* ke *Main Thread*. Menjalankan operasi komputasi berat (misalnya kalkulasi rentang regex di dalam `highlightAndScrollToText`) dapat memblokir UI jika tidak secara khusus diisolasi (*detached*) pada lapisan implementasi View.
