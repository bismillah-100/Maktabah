import SwiftUI
import UIKit

// MARK: - Shared Types

enum LibraryItem: Hashable, @unchecked Sendable {
    case category(CategoryData)
    case book(BooksData)
    case loadMore

    func hash(into hasher: inout Hasher) {
        switch self {
        case let .category(c): hasher.combine("cat"); hasher.combine(c.id)
        case let .book(b): hasher.combine("book"); hasher.combine(b.id)
        case .loadMore: hasher.combine("loadMore")
        }
    }

    static func == (lhs: LibraryItem, rhs: LibraryItem) -> Bool {
        switch (lhs, rhs) {
        case let (.category(a), .category(b)): a.id == b.id
        case let (.book(a), .book(b)): a.id == b.id
        case (.loadMore, .loadMore): true
        default: false
        }
    }
}

// MARK: - Shared Hashable Conformances

extension CategoryData: Hashable {
    public static func == (lhs: CategoryData, rhs: CategoryData) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

extension BooksData: Hashable {
    public static func == (lhs: BooksData, rhs: BooksData) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Controller

class iOSHierarchicalCollectionViewController: BaseHierarchicalListViewController<LibraryItem> {
    private(set) var expandedCategories: Set<Int> = []
    private var previousExpandedCategories: Set<Int> = []
    private var pendingCategories: [CategoryData]?

    var loadMoreCount: Int = 0
    var showLoadMore: Bool = false
    var onLoadMore: (() -> Void)?
    var onShowBookInfo: ((BooksData) -> Void)?

    func makeBookInfoAction(for book: BooksData) -> UIAction {
        UIAction.bookInfo { [weak self] _ in
            self?.onShowBookInfo?(book)
        }
    }

    open func contextMenuActions(for book: BooksData) -> [UIAction] {
        [makeBookInfoAction(for: book)]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.delegate = self
        if let pending = pendingCategories {
            applyCategories(pending)
            pendingCategories = nil
        }
    }

    override func trailingOffset(for item: LibraryItem) -> CGFloat {
        let root: Bool
        let indentationLevel: Int

        switch item {
        case let .category(category):
            root = true
            indentationLevel = category.level
        case let .book(book):
            root = false
            let level = LibraryCatalogStore.shared.categoryLevel(for: book)
            indentationLevel = level == 0 ? 1 : 2
        case .loadMore:
            return 16
        }
        // Menggunakan fungsi kalkulator dari Base Class
        return calculateTrailingOffset(isRoot: root, indentationLevel: indentationLevel)
    }

    // MARK: - Cell Registrations (Wajib di-override subclass seperti iOSSearchFilterViewController)

    func makeCategoryCellRegistration() -> UICollectionView.CellRegistration<UICollectionViewListCell, CategoryData> {
        fatalError("\(type(of: self)) harus override makeCategoryCellRegistration()")
    }

    func makeBookCellRegistration() -> UICollectionView.CellRegistration<UICollectionViewListCell, BooksData> {
        fatalError("\(type(of: self)) harus override makeBookCellRegistration()")
    }

    lazy var loadMoreCellRegistration: UICollectionView.CellRegistration<UICollectionViewListCell, LibraryItem> = UICollectionView.CellRegistration { [weak self] cell, _, item in
        var content = cell.defaultContentConfiguration()
        content.text = "Load More... (\(self?.loadMoreCount ?? 0) remaining)"
        content.textProperties.color = .tintColor
        content.textProperties.alignment = .center
        cell.contentConfiguration = content
        cell.accessories = []
        cell.applyThemeConfigurationUpdateHandler()
    }

    // MARK: - Data Source

    override func configureDataSource() {
        let categoryCellReg = makeCategoryCellRegistration()
        let bookCellReg = makeBookCellRegistration()
        let loadMoreReg = loadMoreCellRegistration

        dataSource = UICollectionViewDiffableDataSource<Int, LibraryItem>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            switch item {
            case let .category(category):
                collectionView.dequeueConfiguredReusableCell(
                    using: categoryCellReg, for: indexPath, item: category
                )
            case let .book(book):
                collectionView.dequeueConfiguredReusableCell(
                    using: bookCellReg, for: indexPath, item: book
                )
            case .loadMore:
                collectionView.dequeueConfiguredReusableCell(
                    using: loadMoreReg, for: indexPath, item: item
                )
            }
        }
        // Note: We handle expand/collapse manually since we use custom chevron instead of outlineDisclosure.
    }

    // MARK: - Data Loading

    func applyCategories(_ categories: [CategoryData]) {
        guard isViewLoaded else {
            pendingCategories = categories
            return
        }

        if dataSource.snapshot().numberOfSections == 0 {
            var rootSnapshot = NSDiffableDataSourceSnapshot<Int, LibraryItem>()
            rootSnapshot.appendSections([0])
            dataSource.apply(rootSnapshot, animatingDifferences: false)
        }

        var sectionSnapshot = NSDiffableDataSourceSectionSnapshot<LibraryItem>()
        buildSnapshot(&sectionSnapshot, from: categories, parent: nil)

        // Add Load More if needed
        if showLoadMore {
            sectionSnapshot.append([.loadMore])
        }

        dataSource.apply(sectionSnapshot, to: 0, animatingDifferences: false)

        // Sync chevrons and update item UI states for all visible items.
        // Needed when applyCategories is called after sorting/filter changes or integration state updates.
        syncVisibleItems()
    }

    private func syncVisibleItems() {
        let visibleItems = collectionView.indexPathsForVisibleItems.compactMap {
            dataSource.itemIdentifier(for: $0)
        }
        guard !visibleItems.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(visibleItems)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func buildSnapshot(
        _ snapshot: inout NSDiffableDataSourceSectionSnapshot<LibraryItem>,
        from categories: [CategoryData],
        parent: LibraryItem?
    ) {
        for category in categories {
            let catItem = LibraryItem.category(category)

            if let parent { snapshot.append([catItem], to: parent) }
            else { snapshot.append([catItem]) }

            if expandedCategories.contains(category.id) {
                snapshot.expand([catItem])
                previousExpandedCategories.insert(category.id)
            }

            var subCats: [CategoryData] = []
            var bookItems: [LibraryItem] = []

            for child in category.children {
                if let subCat = child as? CategoryData { subCats.append(subCat) }
                else if let book = child as? BooksData { bookItems.append(.book(book)) }
            }

            if !subCats.isEmpty { buildSnapshot(&snapshot, from: subCats, parent: catItem) }
            if !bookItems.isEmpty { snapshot.append(bookItems, to: catItem) }
        }
    }

    // MARK: - Expand/Collapse

    /// Toggles the expanded state of a CategoryData and animates the chevron.
    func toggleCategory(_ category: CategoryData) {
        let willBeExpanded = !expandedCategories.contains(category.id)

        if willBeExpanded {
            expandedCategories.insert(category.id)
            previousExpandedCategories.insert(category.id)
        } else {
            expandedCategories.remove(category.id)
            previousExpandedCategories.remove(category.id)
        }

        toggleExpansion(for: .category(category), isExpanding: willBeExpanded)
    }

    // MARK: - Helpers

    func getAllBooks(in category: CategoryData) -> [BooksData] {
        category.allBooks
    }

    func getAllCategories(in category: CategoryData) -> [CategoryData] {
        category.allSubcategories
    }

    func reconfigureCategories(including extraItems: [LibraryItem] = []) {
        var items: [LibraryItem] = collectionView.indexPathsForVisibleItems.compactMap { indexPath in
            guard let item = dataSource.itemIdentifier(for: indexPath),
                  case .category = item
            else {
                return nil
            }
            return item
        }
        items.append(contentsOf: extraItems)
        reconfigureItems(items)
    }

    func reconfigureCategories(includingBook book: BooksData) {
        reconfigureCategories(including: [.book(book)])
    }

    func reconfigureCategories(includingBooks books: [BooksData]) {
        reconfigureCategories(including: books.map { .book($0) })
    }

    // MARK: - Selection Hooks

    open func didSelectBook(_ book: BooksData) {}
    open func didSelectLoadMore() {}
}

// MARK: - UICollectionViewDelegate

extension iOSHierarchicalCollectionViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }

        switch item {
        case let .category(category):
            toggleCategory(category)
        case let .book(book):
            didSelectBook(book)
        case .loadMore:
            didSelectLoadMore()
        }
    }

    func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
        !isGroup(dataSource.itemIdentifier(for: indexPath))
    }

    open func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let item = dataSource.itemIdentifier(for: indexPath),
              case let .book(book) = item
        else { return nil }

        let actions = contextMenuActions(for: book)
        guard !actions.isEmpty else { return nil }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(title: "", children: actions)
        }
    }
}

// MARK: - Book Info Helpers

extension UIAction {
    static func bookInfo(handler: @escaping (UIAction) -> Void) -> UIAction {
        UIAction(
            title: String(localized: .Library.bookInfo),
            image: UIImage(systemName: "info.circle"),
            handler: handler
        )
    }
}

struct BookInfoLabel: View {
    var body: some View {
        Label(String(localized: .Library.bookInfo), systemImage: "info.circle")
    }
}
