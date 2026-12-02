import SwiftUI
import UIKit

// MARK: - View Controller

@MainActor
class iOSLibraryViewController: iOSHierarchicalCollectionViewController {
    var viewModel: LibraryViewModel?
    var onBookSelected: ((BooksData) -> Void)?
    var onSelectionChanged: (() -> Void)?
    var onDeleteBook: ((BooksData) -> Void)?
    var onDownloadBook: ((BooksData) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.delegate = self
    }

    // MARK: - Cell Registrations

    override func makeCategoryCellRegistration() -> UICollectionView.CellRegistration<UICollectionViewListCell, CategoryData> {
        UICollectionView.CellRegistration { [weak self] cell, _, category in
            guard let self else { return }

            let isExpanded = expandedCategories.contains(category.id)
            let isSelectionMode = viewModel?.isSelectionMode == true

            let config = ListContentConfiguration(
                text: category.name,
                font: font,
                leadingAccessory: categoryLeadingAccessory(for: category, isSelectionMode: isSelectionMode),
                isExpanded: isExpanded,
                root: true,
                indentationLevel: category.level
            )
            cell.contentConfiguration = config
            cell.accessories = []

            // Wire up checkbox tap handler for selection mode
            if let listContentView = cell.contentView as? ListContentView {
                listContentView.onCheckboxTap = isSelectionMode
                    ? { [weak self] in self?.handleCategorySelectionToggle(category) }
                    : nil
            }

            cell.applyThemeConfigurationUpdateHandler()
        }
    }

    override func makeBookCellRegistration() -> UICollectionView.CellRegistration<UICollectionViewListCell, BooksData> {
        UICollectionView.CellRegistration { [weak self] cell, _, book in
            guard let self else { return }

            let isDownloaded = viewModel?.isBookDownloaded(book) == true
            let isSelectionMode = viewModel?.isSelectionMode == true

            let isAuthorMode = viewModel?.viewMode == .author
            let indentationLevel: Int = if isAuthorMode {
                1
            } else {
                (LibraryCatalogStore.shared.categoryLevel(for: book) ?? 0) == 0 ? 1 : 2
            }

            let config = ListContentConfiguration(
                text: book.book,
                font: font,
                isDownloaded: isDownloaded && isSelectionMode,
                leadingAccessory: bookLeadingAccessory(for: book, isDownloaded: isDownloaded, isSelectionMode: isSelectionMode),
                isExpanded: false,
                root: false,
                indentationLevel: indentationLevel
            )
            cell.contentConfiguration = config
            cell.accessories = []

            // Wire up checkbox tap handler for selection mode
            if let listContentView = cell.contentView as? ListContentView {
                listContentView.onCheckboxTap = isSelectionMode
                    ? { [weak self] in self?.handleBookSelectionToggle(book) }
                    : nil
            }

            cell.applyThemeConfigurationUpdateHandler()
        }
    }

    private func categoryLeadingAccessory(for category: CategoryData, isSelectionMode: Bool) -> LeadingAccessoryType {
        guard isSelectionMode else {
            return .icon(viewModel?.viewMode == .author ? "person.fill" : "folder.fill")
        }
        return switch viewModel?.categorySelectionState(for: category) ?? .none {
        case .none: .checkbox(.unchecked)
        case .partial: .checkbox(.partial)
        case .all: .checkbox(.checked)
        }
    }

    private func bookLeadingAccessory(for book: BooksData, isDownloaded: Bool, isSelectionMode: Bool) -> LeadingAccessoryType {
        guard isSelectionMode else {
            return .icon(isDownloaded ? "book.fill" : "icloud.and.arrow.down")
        }
        return .checkbox(viewModel?.isBookSelected(book) == true ? .checked : .unchecked)
    }

    private func handleCategorySelectionToggle(_ category: CategoryData) {
        viewModel?.toggleCategorySelection(category)
        onSelectionChanged?()
        reconfigureCategories(includingBooks: getAllBooks(in: category))
    }

    private func handleBookSelectionToggle(_ book: BooksData) {
        viewModel?.toggleBookSelection(book)
        onSelectionChanged?()
        reconfigureCategories(includingBook: book)
    }

    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let viewModel,
              let listCell = cell as? UICollectionViewListCell,
              var config = listCell.contentConfiguration as? ListContentConfiguration,
              let item = dataSource.itemIdentifier(for: indexPath)
        else { return }

        let isSelectionMode = viewModel.isSelectionMode
        let expectedAccessory: LeadingAccessoryType
        let expectedIsDownloaded: Bool
        let expectedTapHandler: (() -> Void)?

        switch item {
        case let .category(category):
            expectedIsDownloaded = false
            expectedAccessory = categoryLeadingAccessory(for: category, isSelectionMode: isSelectionMode)
            expectedTapHandler = isSelectionMode
                ? { [weak self] in self?.handleCategorySelectionToggle(category) }
                : nil
        case let .book(book):
            let isDownloaded = viewModel.isBookDownloaded(book)
            expectedIsDownloaded = isDownloaded && isSelectionMode
            expectedAccessory = bookLeadingAccessory(for: book, isDownloaded: isDownloaded, isSelectionMode: isSelectionMode)
            expectedTapHandler = isSelectionMode
                ? { [weak self] in self?.handleBookSelectionToggle(book) }
                : nil
        case .loadMore:
            return
        }

        if config.leadingAccessory != expectedAccessory || config.isDownloaded != expectedIsDownloaded {
            config.leadingAccessory = expectedAccessory
            config.isDownloaded = expectedIsDownloaded
            listCell.contentConfiguration = config
        }
        if let listContentView = listCell.contentView as? ListContentView {
            listContentView.onCheckboxTap = expectedTapHandler
        }
    }

    override func didSelectBook(_ book: BooksData) {
        if viewModel?.isSelectionMode == true {
            handleBookSelectionToggle(book)
        } else {
            onBookSelected?(book)
        }
    }

    override func didSelectLoadMore() {
        viewModel?.loadMoreAuthors()
    }

    // MARK: - Context Menu Actions

    override func contextMenuActions(for book: BooksData) -> [UIAction] {
        guard let viewModel, !viewModel.isSelectionMode else { return [] }

        let infoAction = makeBookInfoAction(for: book)

        let selectAction = UIAction(
            title: String(localized: "Select") + "...",
            image: UIImage(systemName: "checkmark.circle")
        ) { [weak self] _ in
            viewModel.enterSelectionMode(selecting: book)
            self?.onSelectionChanged?()
        }

        let isDownloaded = viewModel.isBookDownloaded(book)
        let isCustomBook = CoreBookOriginClassifier.shared.shouldRemoveBook(id: book.id)
        let mainAction: UIAction? = if AppConfig.isUsingBundleMode {
            if isDownloaded || isCustomBook {
                UIAction(
                    title: String(localized: .Library.deleteDownload),
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { [weak self] _ in
                    self?.onDeleteBook?(book)
                }
            } else {
                UIAction(title: String(localized: "Download"), image: UIImage(systemName: "icloud.and.arrow.down")) { [weak self] _ in
                    self?.onDownloadBook?(book)
                }
            }
        } else if isCustomBook {
            UIAction(
                title: String(localized: .Library.deleteDownload),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.onDeleteBook?(book)
            }
        } else {
            nil
        }

        return [infoAction, mainAction, selectAction].compactMap(\.self)
    }
}
