import SwiftUI
import UIKit

// MARK: - View Controller

class iOSSearchFilterViewController: iOSHierarchicalCollectionViewController {
    var selectedBookIds: Set<Int> = []

    var onSelectionChanged: ((Set<Int>) -> Void)?

    private var bookCache: [Int: [BooksData]] = [:] // key: category.id
    private var fullCategories: Set<Int> = [] // Cache untuk kategori yang semua bukunya terpilih

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.delegate = self
    }

    /// Reset cache saat categories berubah
    override func applyCategories(_ categories: [CategoryData]) {
        bookCache.removeAll()
        super.applyCategories(categories)
    }

    // MARK: - Cell Registrations

    override func makeCategoryCellRegistration() -> UICollectionView.CellRegistration<UICollectionViewListCell, CategoryData> {
        UICollectionView.CellRegistration { [weak self] cell, _, category in
            guard let self else { return }

            let isExpanded = expandedCategories.contains(category.id)

            let books = cachedBooks(for: category)
            let checkboxState = checkboxState(for: books)
            let leadingAccessory: LeadingAccessoryType = .checkbox(checkboxState)

            let config = ListContentConfiguration(
                text: category.name,
                font: font,
                leadingAccessory: leadingAccessory,
                isExpanded: isExpanded,
                root: true,
                indentationLevel: category.level
            )
            cell.contentConfiguration = config
            cell.accessories = []

            // Wire up checkbox tap handler
            if let listContentView = cell.contentView as? ListContentView {
                listContentView.onCheckboxTap = { [weak self] in
                    guard let self else { return }
                    let currentBooks = cachedBooks(for: category)
                    let allSelected = currentBooks.allSatisfy { [weak self] in
                        guard let self else { return false }
                        return selectedBookIds.contains($0.id)
                    }

                    var newSelection = selectedBookIds
                    if allSelected {
                        currentBooks.forEach { newSelection.remove($0.id) }
                    } else {
                        currentBooks.forEach { newSelection.insert($0.id) }
                    }

                    selectedBookIds = newSelection
                    onSelectionChanged?(selectedBookIds)
                    reconfigureCategories(includingBooks: currentBooks)
                }
            }

            cell.applyThemeConfigurationUpdateHandler()
        }
    }

    override func makeBookCellRegistration() -> UICollectionView.CellRegistration<UICollectionViewListCell, BooksData> {
        UICollectionView.CellRegistration { [weak self] cell, _, book in
            guard let self else { return }
            let isSelected = selectedBookIds.contains(book.id)
            let indentationLevel = LibraryCatalogStore.shared.categoryLevel(for: book)
            let config = ListContentConfiguration(
                text: book.book,
                font: font,
                leadingAccessory: .checkbox(isSelected ? .checked : .unchecked),
                isExpanded: false,
                root: false,
                indentationLevel: indentationLevel == 0 ? 1 : 2
            )
            cell.contentConfiguration = config
            cell.accessories = []

            // Wire up checkbox tap handler
            if let listContentView = cell.contentView as? ListContentView {
                listContentView.onCheckboxTap = { [weak self] in
                    self?.toggleBookSelection(book)
                }
            }

            cell.applyThemeConfigurationUpdateHandler()
        }
    }

    private func toggleBookSelection(_ book: BooksData) {
        if selectedBookIds.contains(book.id) {
            selectedBookIds.remove(book.id)
        } else {
            selectedBookIds.insert(book.id)
        }
        onSelectionChanged?(selectedBookIds)
        reconfigureCategories(includingBook: book)
    }

    func cachedBooks(for category: CategoryData) -> [BooksData] {
        if let cached = bookCache[category.id] { return cached }
        let books = getAllBooks(in: category)
        bookCache[category.id] = books
        return books
    }

    private func checkboxState(for books: [BooksData]) -> CheckboxState {
        guard !books.isEmpty else { return .unchecked }
        var hasSelected = false
        var hasUnselected = false
        for book in books {
            if selectedBookIds.contains(book.id) {
                hasSelected = true
            } else {
                hasUnselected = true
            }
            if hasSelected, hasUnselected {
                return .partial
            }
        }
        return hasSelected ? .checked : .unchecked
    }

    override func didSelectBook(_ book: BooksData) {
        toggleBookSelection(book)
    }

    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let listCell = cell as? UICollectionViewListCell,
              var config = listCell.contentConfiguration as? ListContentConfiguration,
              let item = dataSource.itemIdentifier(for: indexPath)
        else { return }

        let expectedAccessory: LeadingAccessoryType
        switch item {
        case let .category(category):
            expectedAccessory = .checkbox(checkboxState(for: cachedBooks(for: category)))
        case let .book(book):
            expectedAccessory = .checkbox(selectedBookIds.contains(book.id) ? .checked : .unchecked)
        case .loadMore:
            return
        }

        if config.leadingAccessory != expectedAccessory {
            config.leadingAccessory = expectedAccessory
            listCell.contentConfiguration = config
        }
    }
}

// MARK: - SwiftUI Wrapper

struct SearchFilterUIKitView: UIViewControllerRepresentable {
    @Bindable var viewModel: SearchViewModel
    var displayedCategories: [CategoryData]
    var updateTrigger: Int = 0
    var onTap: () -> Void = {}
    var onShowBookInfo: ((BooksData) -> Void)?

    func makeUIViewController(context: Context) -> iOSSearchFilterViewController {
        let vc = iOSSearchFilterViewController()
        vc.selectedBookIds = viewModel.selectedBookIds
        vc.onSelectionChanged = { ids in
            viewModel.setSelectedBooks(ids)
        }
        vc.onShowBookInfo = onShowBookInfo
        vc.additionalSafeAreaInsets.bottom = 50

        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap)
        )
        tap.cancelsTouchesInView = false
        vc.view.addGestureRecognizer(tap)

        // Terapkan kategori awal
        context.coordinator.lastTrigger = updateTrigger
        vc.applyCategories(displayedCategories)

        return vc
    }

    func updateUIViewController(_ uiViewController: iOSSearchFilterViewController, context: Context) {
        uiViewController.onShowBookInfo = onShowBookInfo
        context.coordinator.onTap = onTap

        let structureChanged = context.coordinator.hasChanged(trigger: updateTrigger)

        if structureChanged {
            uiViewController.selectedBookIds = viewModel.selectedBookIds
            uiViewController.applyCategories(displayedCategories)
        } else if uiViewController.selectedBookIds != viewModel.selectedBookIds {
            uiViewController.selectedBookIds = viewModel.selectedBookIds
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    // MARK: - Coordinator

    class Coordinator {
        var lastTrigger: Int = -1
        var onTap: () -> Void

        init(onTap: @escaping () -> Void) {
            self.onTap = onTap
        }

        @objc func handleTap() {
            onTap()
        }

        func hasChanged(trigger: Int) -> Bool {
            if trigger != lastTrigger {
                lastTrigger = trigger
                return true
            }
            return false
        }
    }
}
