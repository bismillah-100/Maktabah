//
//  SelectionLibrary.swift
//  Maktabah
//

import Foundation

extension LibraryViewModel {
    // MARK: - Selection Operations

    func enterSelectionMode(selecting book: BooksData? = nil) {
        isSelectionMode = true
        if let book {
            toggleBookSelection(book)
        }
    }

    func exitSelectionMode() {
        isSelectionMode = false
        selectedBookIds.removeAll()
    }

    func isBookSelected(_ book: BooksData) -> Bool {
        selectedBookIds.contains(book.id)
    }

    func toggleBookSelection(_ book: BooksData) {
        if selectedBookIds.contains(book.id) {
            selectedBookIds.remove(book.id)
        } else {
            selectedBookIds.insert(book.id)
        }
    }

    enum CategorySelectionState {
        case none
        case partial
        case all
    }

    func categorySelectionState(for category: CategoryData) -> CategorySelectionState {
        var hasSelected = false
        var hasUnselected = false

        func traverse(_ cat: CategoryData) -> Bool {
            for child in cat.children {
                if let book = child as? BooksData {
                    if selectedBookIds.contains(book.id) {
                        hasSelected = true
                    } else {
                        hasUnselected = true
                    }
                    if hasSelected, hasUnselected {
                        return true
                    }
                } else if let sub = child as? CategoryData {
                    if traverse(sub) {
                        return true
                    }
                }
            }
            return false
        }

        _ = traverse(category)
        if hasSelected, hasUnselected { return .partial }
        return hasSelected ? .all : .none
    }

    func isCategorySelected(_ category: CategoryData) -> Bool {
        categorySelectionState(for: category) == .all
    }

    func isCategoryPartiallySelected(_ category: CategoryData) -> Bool {
        categorySelectionState(for: category) == .partial
    }

    func toggleCategorySelection(_ category: CategoryData) {
        let books = getAllBooks(in: category)
        guard !books.isEmpty else { return }
        var currentSelection = selectedBookIds
        if books.allSatisfy({ currentSelection.contains($0.id) }) {
            books.forEach { currentSelection.remove($0.id) }
        } else {
            books.forEach { currentSelection.insert($0.id) }
        }
        selectedBookIds = currentSelection
    }

    func selectAllBook(state: Bool) {
        if state {
            var newSelection = selectedBookIds
            for category in displayedCategories {
                let books = getAllBooks(in: category)
                books.forEach { newSelection.insert($0.id) }
            }
            selectedBookIds = newSelection
        } else {
            selectedBookIds.removeAll()
        }
    }

    // MARK: - Helpers

    func getAllBooks(in category: CategoryData) -> [BooksData] {
        category.allBooks
    }

    private func selectedBooksInMemory(orderedByDisplay: Bool) -> [BooksData] {
        guard !selectedBookIds.isEmpty else { return [] }
        let booksById = dataManager.booksById
        guard orderedByDisplay else {
            return selectedBookIds.compactMap { booksById[$0] }
        }

        var result: [BooksData] = []
        var seenIds = Set<Int>()
        result.reserveCapacity(selectedBookIds.count)

        for book in booksForSelectedIds(in: displayedCategories) where seenIds.insert(book.id).inserted {
            result.append(book)
        }

        if seenIds.count < selectedBookIds.count {
            for id in selectedBookIds.subtracting(seenIds).sorted() {
                if let book = booksById[id] {
                    result.append(book)
                }
            }
        }
        return result
    }

    private func selectedDeletePredicate(for selected: [BooksData]) -> (BooksData) -> Bool {
        let shouldRemove = CoreBookOriginClassifier.shared.makeShouldRemoveBookPredicate()
        guard AppConfig.isUsingBundleMode else {
            return shouldRemove
        }
        let archiveIds = Set(selected.map(\.archive))
        let isIntegrated = IntegrationCache.shared.makeIntegratedBookPredicate(forArchiveIds: archiveIds)
        return { book in isIntegrated(book) || shouldRemove(book) }
    }

    private func selectedDeleteBooks(orderedByDisplay: Bool) -> [BooksData] {
        let selected = selectedBooksInMemory(orderedByDisplay: orderedByDisplay)
        guard !selected.isEmpty else { return [] }
        return selected.filter(selectedDeletePredicate(for: selected))
    }

    var selectedDeleteBooks: [BooksData] {
        selectedDeleteBooks(orderedByDisplay: false)
    }

    var selectedDeleteCount: Int {
        let selected = selectedBooksInMemory(orderedByDisplay: false)
        guard !selected.isEmpty else { return 0 }
        return selected.count(where: selectedDeletePredicate(for: selected))
    }

    private func selectedDownloadBooks(orderedByDisplay: Bool) -> [BooksData] {
        guard AppConfig.isUsingBundleMode else { return [] }
        let selected = selectedBooksInMemory(orderedByDisplay: orderedByDisplay)
        guard !selected.isEmpty else { return [] }

        let isCore = CoreBookOriginClassifier.shared.makeIsCoreBookPredicate()
        let archiveIds = Set(selected.map(\.archive))
        let isIntegrated = IntegrationCache.shared.makeIntegratedBookPredicate(forArchiveIds: archiveIds)
        return selected.filter { book in
            !isIntegrated(book) && isCore(book)
        }
    }

    var selectedDownloadBooks: [BooksData] {
        selectedDownloadBooks(orderedByDisplay: false)
    }

    func orderedSelectedDownloadBooks() -> [BooksData] {
        selectedDownloadBooks(orderedByDisplay: true)
    }

    func orderedSelectedDeleteBooks() -> [BooksData] {
        selectedDeleteBooks(orderedByDisplay: true)
    }

    nonisolated static func deleteConfirmationMessage(
        for books: [BooksData],
        classifier: CoreBookOriginClassifier = .shared
    ) -> String {
        guard !books.isEmpty else { return "" }
        if books.count == 1, let book = books.first {
            return classifier.shouldRemoveBook(id: book.id)
                ? String(localized: .Library.deleteCustomSingleConfirmation(book.book))
                : String(localized: .Library.deleteDownloadedSingleConfirmation(book.book))
        }

        let customCount = books.count(where: { classifier.shouldRemoveBook(id: $0.id) })
        let coreCount = books.count - customCount
        let sections = [
            customCount > 0 ? String(localized: .Library.deleteCustomMultipleConfirmation(customCount)) : nil,
            coreCount > 0 ? String(localized: .Library.deleteDownloadedMultipleConfirmation(coreCount)) : nil,
        ].compactMap(\.self)

        return sections.count == 1
            ? sections[0]
            : String(localized: .Library.deleteMixedConfirmationHeader) + "\n\n" + sections.map { "• \($0)" }.joined(separator: "\n")
    }

    var selectedDownloadCount: Int {
        selectedDownloadBooks.count
    }

    func booksForSelectedIds(in categories: [CategoryData]) -> [BooksData] {
        categories.flatMap { getAllBooks(in: $0).filter { selectedBookIds.contains($0.id) } }
    }

    // MARK: - Actions

    func handleBookSelection(book: BooksData) {
        if selectedBookName == book.book {
            return
        }
        selectedBookName = book.book
        historyManager.addBookToHistory(book.id)
    }

    func startBulkDeletion(onFinished: @escaping @Sendable () -> Void) {
        let books = orderedSelectedDeleteBooks()
        guard !books.isEmpty else { return }
        Task { [weak self] in
            _ = try? await BookMutationEngine.shared.deleteBooks(books)
            self?.exitSelectionMode()
            onFinished()
        }
    }

    nonisolated func deleteSingleBook(_ book: BooksData) async {
        do {
            _ = try await BookMutationEngine.shared.deleteBook(book)
            await MainActor.run {
                selectedBookIds.remove(book.id)
                if selectedBookName == book.book {
                    selectedBookName = nil
                }
            }
        } catch {
            // Failure leaves UI selection intact
        }
    }

    func restoreSelectionEntry(byBookName bookName: String) -> (category: CategoryData, book: BooksData)? {
        bookLookup[bookName]
    }
}
