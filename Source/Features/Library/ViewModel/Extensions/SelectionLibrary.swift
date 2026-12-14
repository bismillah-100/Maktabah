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

    func isCategorySelected(_ category: CategoryData) -> Bool {
        let books = getAllBooks(in: category)
        return !books.isEmpty && books.allSatisfy { selectedBookIds.contains($0.id) }
    }

    func isCategoryPartiallySelected(_ category: CategoryData) -> Bool {
        let books = getAllBooks(in: category)
        guard !books.isEmpty else { return false }
        return books.contains { selectedBookIds.contains($0.id) } && books.contains { !selectedBookIds.contains($0.id) }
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

    var selectedDeleteBooks: [BooksData] {
        booksForSelectedIds(in: displayedCategories).filter { book in
            if AppConfig.isUsingBundleMode {
                isBookDownloaded(book) || CoreBookOriginClassifier.shared.shouldRemoveBook(id: book.id)
            } else {
                CoreBookOriginClassifier.shared.shouldRemoveBook(id: book.id)
            }
        }
    }

    var selectedDeleteCount: Int {
        selectedDeleteBooks.count
    }

    var selectedDownloadBooks: [BooksData] {
        booksForSelectedIds(in: displayedCategories).filter {
            !isBookDownloaded($0) && CoreBookOriginClassifier.shared.isCoreBook(id: $0.id)
        }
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
        let books = selectedDeleteBooks
        guard !books.isEmpty else { return }
        Task { [weak self] in
            try? await BookMutationEngine.shared.deleteBooks(books)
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
