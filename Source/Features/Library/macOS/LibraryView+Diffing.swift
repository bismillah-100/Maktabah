//
//  LibraryView+Diffing.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 03/09/26.
//

import Cocoa

extension LibraryViewManager {
    func setupNotificationObservers() {
        NotificationCenter.default.publisher(for: .historyDidChange)
            .debounce(for: .seconds(3), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshActiveFlatList()
            }
            .store(in: &cancellables)

        lifecycleSubscriptions.append(
            BookLifecycleBus.shared.subscribe(phase: .presentation) { [weak self] event in
                self?.handleBookLifecycleEvent(event)
            }
        )
    }

    private func handleBookLifecycleEvent(_ event: BookLifecycleEvent) {
        switch event {
        case let .integrated(bookIds, _, insertedByCategory):
            handleIntegratedLifecycleEvent(bookIds: bookIds, insertedByCategory: insertedByCategory)

        case let .updated(bookIds, _, _):
            if viewModel.isFlatMode {
                refreshActiveFlatList()
            }
            if !bookIds.isEmpty {
                reloadUpdatedBooks(bookIds)
            }

        case let .deleted(bookIds, _, removedFromCatalog):
            for bookId in bookIds {
                viewModel.selectedBookIds.remove(bookId)
                if viewModel.showOnlyDownloaded || removedFromCatalog.contains(bookId) || dataManager.booksById[bookId] == nil {
                    removeBookFromDisplayed(bookId: bookId)
                } else {
                    reloadParentCategory(ofBookId: bookId)
                }
            }

        case .idChanged, .libraryFolderChanged, .bundledDataCleaned:
            break
        }
    }

    private func handleIntegratedLifecycleEvent(bookIds: Set<Int>, insertedByCategory: [Int: [Int]]) {
        guard !insertedByCategory.isEmpty else {
            for bookId in bookIds {
                reloadParentCategory(ofBookId: bookId)
            }
            return
        }
        if viewModel.isFlatMode {
            refreshActiveFlatList()
        }
        var handledInsertedIds = Set<Int>()
        var insertedPairs: [(Int, BooksData)] = []
        for (categoryId, ids) in insertedByCategory {
            for id in ids {
                if let book = dataManager.booksById[id] {
                    insertedPairs.append((categoryId, book))
                    handledInsertedIds.insert(id)
                }
            }
        }
        if !insertedPairs.isEmpty {
            handleInsertedBooks(insertedPairs)
        }
        for bookId in bookIds where !handledInsertedIds.contains(bookId) {
            reloadParentCategory(ofBookId: bookId)
        }
    }

    func updateFlatList(
        for mode: LibraryFilterMode,
        newBooks: [BooksData],
        categoryId: Int,
        categoryName: String
    ) {
        guard viewModel.isFlatMode, viewModel.filterMode == mode else { return }

        let baseCategory = CategoryData(id: categoryId, name: categoryName, level: 1, order: 0)
        baseCategory.children = newBooks
        viewModel.baseCategories = [baseCategory]

        let query = viewModel.searchQuery.trimmingCharacters(in: .whitespaces)
        let booksToDisplay: [BooksData]
        if query.isEmpty {
            booksToDisplay = newBooks
        } else {
            let normalizedQuery = query.normalizeArabic()
            booksToDisplay = newBooks.filter { book in
                book.normalizedBook.contains(normalizedQuery)
            }
        }

        updateFlatListIncrementally(
            newBooks: booksToDisplay,
            fallbackCategoryId: categoryId,
            fallbackCategoryName: categoryName
        )
    }

    func updateFlatListIncrementally(
        newBooks: [BooksData],
        fallbackCategoryId: Int,
        fallbackCategoryName: String
    ) {
        applyOutlineIndentation()
        guard let firstCat = viewModel.displayedCategories.first else {
            viewModel.displayedCategories = newBooks.isEmpty ? [] : [{
                let cat = CategoryData(id: fallbackCategoryId, name: fallbackCategoryName, level: 1, order: 0)
                cat.children = newBooks
                return cat
            }()]
            outlineView.reloadData()
            if viewModel.isFlatMode, let selectedBookId = viewModel.selectedBookId {
                restoreFlatSelection(byBookId: selectedBookId)
            }
            return
        }

        let oldBooks = firstCat.children.compactMap { $0 as? BooksData }
        let newIds = newBooks.map(\.id)

        var currentBooks = oldBooks
        isUpdatingOutline = true
        outlineView.beginUpdates()

        let newIdSet = Set(newIds)
        for (index, oldBook) in currentBooks.enumerated().reversed() where !newIdSet.contains(oldBook.id) {
            outlineView.removeItems(at: IndexSet(integer: index), inParent: nil, withAnimation: [.slideUp])
            currentBooks.remove(at: index)
        }

        firstCat.children = currentBooks

        for (newIndex, newBook) in newBooks.enumerated() {
            if let oldIndex = currentBooks.firstIndex(where: { $0.id == newBook.id }) {
                if oldIndex != newIndex {
                    outlineView.moveItem(at: oldIndex, inParent: nil, to: newIndex, inParent: nil)
                    let movedBook = currentBooks.remove(at: oldIndex)
                    currentBooks.insert(movedBook, at: newIndex)
                    firstCat.children = currentBooks
                }

                if currentBooks[newIndex] !== newBook, currentBooks[newIndex].book != newBook.book {
                    outlineView.removeItems(at: IndexSet(integer: newIndex), inParent: nil, withAnimation: [])
                    currentBooks[newIndex] = newBook
                    firstCat.children = currentBooks
                    outlineView.insertItems(at: IndexSet(integer: newIndex), inParent: nil, withAnimation: [])
                }
            } else {
                currentBooks.insert(newBook, at: newIndex)
                firstCat.children = currentBooks
                outlineView.insertItems(at: IndexSet(integer: newIndex), inParent: nil, withAnimation: [.slideDown])
            }
        }

        outlineView.endUpdates()
        isUpdatingOutline = false

        if viewModel.isFlatMode, let selectedBookId = viewModel.selectedBookId {
            restoreFlatSelection(byBookId: selectedBookId)
        }
    }

    private func refreshActiveFlatList() {
        guard viewModel.isFlatMode else { return }
        historyManager.loadBooksData()
        switch viewModel.filterMode {
        case .history:
            updateFlatList(
                for: .history,
                newBooks: historyManager.historyBooks,
                categoryId: -2,
                categoryName: String(localized: .Library.history)
            )
        case .favorites:
            updateFlatList(
                for: .favorites,
                newBooks: historyManager.favoriteBooks,
                categoryId: -1,
                categoryName: String(localized: .Library.favorites)
            )
        default:
            break
        }
    }

    private func handleInsertedBooks(_ insertedBooks: [(Int, BooksData)]) {
        if viewModel.showOnlyDownloaded {
            for (_, book) in insertedBooks {
                reloadParentCategory(ofBookId: book.id)
            }
            return
        }

        for (categoryId, book) in insertedBooks {
            insertHierarchicalBook(book, inCategory: categoryId)
        }
    }

    private func insertHierarchicalBook(_ book: BooksData, inCategory categoryId: Int) {
        guard let category = findCategoryInDisplayed(categoryId) else { return }
        viewModel.bookLookup[book.id] = (category, book)

        guard viewModel.searchQuery.isEmpty else {
            refreshSearchFilterAfterInsertion()
            return
        }

        let isExpanded = outlineView.isItemExpanded(category)
        if isExpanded, let insertIndex = category.children.firstIndex(where: { ($0 as? BooksData)?.id == book.id }) {
            isUpdatingOutline = true
            outlineView.insertItems(at: IndexSet(integer: insertIndex), inParent: category, withAnimation: [.slideDown])
            isUpdatingOutline = false
        } else {
            outlineView.expandItem(category, expandChildren: false)
        }

        let row = outlineView.row(forItem: book)
        if row >= 0 {
            outlineView.scrollRowToVisible(row)
        }
    }

    private func refreshSearchFilterAfterInsertion() {
        let currentQuery = viewModel.searchQuery
        let base = viewModel.baseCategories.isEmpty ? viewModel.displayedCategories : viewModel.baseCategories
        var filtered: [CategoryData] = []
        _ = dataManager.filterContent(
            with: currentQuery,
            displayedCategories: &filtered,
            baseCategories: base
        )
        viewModel.displayedCategories = filtered
        outlineView.reloadData()
    }

    private func reloadUpdatedBooks(_ bookIds: Set<Int>) {
        var needsTreeRebuild = false
        var categoriesToReload: [CategoryData] = []
        for bookId in bookIds {
            guard let book = dataManager.booksById[bookId] else { continue }
            applyUpdatedBook(
                book,
                bookId: bookId,
                needsTreeRebuild: &needsTreeRebuild,
                categoriesToReload: &categoriesToReload
            )
            if needsTreeRebuild { break }
        }

        if !needsTreeRebuild, !categoriesToReload.isEmpty {
            var reloadedIds = Set<Int>()
            for category in categoriesToReload where reloadedIds.insert(category.id).inserted {
                outlineView.reloadItem(category, reloadChildren: true)
            }
            if !reloadedIds.isEmpty,
               let selectedBookId = viewModel.selectedBookId,
               let selectedCategory = viewModel.bookLookup[selectedBookId]?.category,
               reloadedIds.contains(selectedCategory.id),
               outlineView.isItemExpanded(selectedCategory),
               !outlineView.selectedRowIndexes.contains(where: {
                   (outlineView.item(atRow: $0) as? BooksData)?.id == selectedBookId
               })
            {
                restoreSelection(byBookId: selectedBookId)
            }
        }

        if needsTreeRebuild {
            viewModel.applyFilter(viewModel.filterMode)
        }
    }

    private func reloadParentCategory(ofBookId bookId: Int) {
        if viewModel.showOnlyDownloaded {
            handleIntegratedBookUpdate(bookId)
            return
        }
        guard let parent = findParentCategory(ofBookId: bookId, in: viewModel.displayedCategories) else { return }

        if downloadView || viewModel.isDownloadModal {
            removeBookFromDisplayed(bookId: bookId)
            if !parent.children.isEmpty {
                outlineView.reloadItem(parent, reloadChildren: false)
            }
        } else {
            if let book = parent.children.first(where: { ($0 as? BooksData)?.id == bookId }) {
                outlineView.reloadItem(book, reloadChildren: false)
            }
        }
    }

    private func handleIntegratedBookUpdate(_ bookId: Int) {
        guard let book = dataManager.booksById[bookId] else {
            removeBookFromDisplayed(bookId: bookId)
            return
        }
        if IntegrationCache.shared.isBookIntegrated(book) {
            let query = viewModel.searchQuery.trimmingCharacters(in: .whitespaces)
            if !query.isEmpty {
                let normalizedQuery = query.normalizeArabic()
                guard book.normalizedBook.contains(normalizedQuery) else { return }
            }
            insertIntegratedBookIntoDisplayed(book)
        } else if viewModel.showOnlyDownloaded {
            removeBookFromDisplayed(bookId: bookId)
        }
    }

    private func cleanEmptyCategory(_ category: CategoryData) {
        guard category.children.isEmpty else { return }

        if let parent = outlineView.parent(forItem: category) as? CategoryData {
            if let index = parent.children.firstIndex(where: { ($0 as? CategoryData) === category }) {
                parent.children.remove(at: index)
                outlineView.removeItems(at: IndexSet(integer: index), inParent: parent, withAnimation: [.slideUp])
                cleanEmptyCategory(parent)
            }
        } else if let index = viewModel.displayedCategories.firstIndex(where: { $0 === category }) {
            viewModel.displayedCategories.remove(at: index)
            if viewModel.searchQuery.isEmpty {
                viewModel.baseCategories.removeAll { $0 === category || $0.id == category.id }
            }
            outlineView.removeItems(at: IndexSet(integer: index), inParent: nil, withAnimation: [.slideUp])
        }
    }

    private func removeBookFromBaseCategories(bookId: Int) {
        if viewModel.searchQuery.isEmpty {
            viewModel.baseCategories = viewModel.displayedCategories
        } else if let baseParent = findParentCategory(ofBookId: bookId, in: viewModel.baseCategories),
                  let baseIndex = baseParent.children.firstIndex(where: { ($0 as? BooksData)?.id == bookId })
        {
            baseParent.children.remove(at: baseIndex)
            if baseParent.children.isEmpty {
                viewModel.baseCategories.removeAll { $0 === baseParent || $0.id == baseParent.id }
            }
        }
    }

    private func applyUpdatedBook(
        _ book: BooksData,
        bookId: Int,
        needsTreeRebuild: inout Bool,
        categoriesToReload: inout [CategoryData]
    ) {
        var foundInLookup = false
        var matchedCategory: CategoryData?
        var positionChanged = false
        var isNewInstance = false
        if let value = viewModel.bookLookup[bookId] {
            foundInLookup = true
            isNewInstance = value.book !== book
            let currentIndex = value.category.children.firstIndex { ($0 as? BooksData)?.id == bookId }
            if isNewInstance, let currentIndex {
                value.category.children[currentIndex] = book
            }
            let outlineRow = outlineView.row(forItem: value.book)
            let outlineIndex = outlineRow >= 0 ? outlineView.childIndex(forItem: value.book) : -1
            positionChanged = currentIndex != nil && outlineIndex >= 0 && currentIndex != outlineIndex
            viewModel.bookLookup[bookId] = (value.category, book)
            if value.category.id != book.catId {
                needsTreeRebuild = true
            } else {
                matchedCategory = value.category
            }
        }
        guard !needsTreeRebuild else { return }
        if let matchedCategory {
            if positionChanged || isNewInstance {
                categoriesToReload.append(matchedCategory)
            } else {
                outlineView.reloadItem(book, reloadChildren: false)
            }
        } else if !foundInLookup {
            if viewModel.showOnlyDownloaded {
                reloadParentCategory(ofBookId: bookId)
            } else {
                outlineView.reloadItem(book, reloadChildren: false)
            }
        }
    }

    func removeBookFromDisplayed(bookId: Int) {
        viewModel.selectedBookIds.remove(bookId)

        let lookupEntry = viewModel.bookLookup.removeValue(forKey: bookId)
        if let existingBook = lookupEntry?.book {
            deselectAndClearLookup(for: existingBook)
        }

        let (parent, parentItem) = resolveParentForRemoval(bookId: bookId, lookupEntry: lookupEntry)
        guard let parent else {
            outlineView.reloadData()
            removeBookFromBaseCategories(bookId: bookId)
            return
        }

        if removeDirectChild(bookId: bookId, from: parent, parentItem: parentItem) {
            removeBookFromBaseCategories(bookId: bookId)
            return
        }

        if removePreMutatedChild(bookId: bookId, parent: parent, parentItem: parentItem) {
            removeBookFromBaseCategories(bookId: bookId)
            return
        }

        if viewModel.isFlatMode {
            parent.children.removeAll { ($0 as? BooksData)?.id == bookId }
            if parent.children.isEmpty {
                viewModel.displayedCategories.removeAll { $0 === parent }
            }
        }
        outlineView.reloadData()
        viewModel.buildBookLookup()
        removeBookFromBaseCategories(bookId: bookId)
    }

    private func deselectAndClearLookup(for book: BooksData) {
        let row = outlineView.row(forItem: book)
        if row >= 0, outlineView.isRowSelected(row) {
            outlineView.deselectRow(row)
        }
        if viewModel.selectedBookId == book.id {
            viewModel.selectedBookId = nil
        }
    }

    private func resolveParentForRemoval(
        bookId: Int,
        lookupEntry: (category: CategoryData, book: BooksData)?
    ) -> (CategoryData?, Any?) {
        if viewModel.isFlatMode {
            return (viewModel.displayedCategories.first, nil)
        }
        let foundParent = lookupEntry?.category
            ?? findParentCategory(ofBookId: bookId, in: viewModel.displayedCategories)
        return (foundParent, foundParent)
    }

    private func removeDirectChild(bookId: Int, from parent: CategoryData, parentItem: Any?) -> Bool {
        guard let childIndex = parent.children.firstIndex(where: { ($0 as? BooksData)?.id == bookId }) else {
            return false
        }

        isUpdatingOutline = true
        outlineView.beginUpdates()
        parent.children.remove(at: childIndex)
        outlineView.removeItems(at: IndexSet(integer: childIndex), inParent: parentItem, withAnimation: [.slideUp])
        if !viewModel.isFlatMode {
            cleanEmptyCategory(parent)
        }
        outlineView.endUpdates()
        isUpdatingOutline = false

        if viewModel.selectedBookId == bookId {
            viewModel.selectedBookId = nil
        }
        return true
    }

    /// In All Books mode, displayedCategories shares CategoryData instances with allRootCategories,
    /// which removeBookFromMemory already mutated before emitting the lifecycle event.
    private func removePreMutatedChild(bookId: Int, parent: CategoryData, parentItem: Any?) -> Bool {
        guard !viewModel.isFlatMode,
              !parent.children.isEmpty,
              outlineView.row(forItem: parent) != -1
        else { return false }

        let outlineChildCount = outlineView.numberOfChildren(ofItem: parentItem)
        guard outlineChildCount == parent.children.count + 1,
              let outlineIndex = (0 ..< outlineChildCount).first(where: {
                  (outlineView.child($0, ofItem: parentItem) as? BooksData)?.id == bookId
              })
        else { return false }

        isUpdatingOutline = true
        outlineView.beginUpdates()
        outlineView.removeItems(at: IndexSet(integer: outlineIndex), inParent: parentItem, withAnimation: [.slideUp])
        outlineView.endUpdates()
        isUpdatingOutline = false
        return true
    }

    private func findParentCategory(ofBookId bookId: Int, in categories: [CategoryData]) -> CategoryData? {
        findPathToBook(bookId: bookId, in: categories)?.last
    }

    private func findPathToBook(bookId: Int, in categories: [CategoryData]) -> [CategoryData]? {
        for category in categories {
            for child in category.children {
                if let b = child as? BooksData, b.id == bookId { return [category] }
                if let sub = child as? CategoryData,
                   let path = findPathToBook(bookId: bookId, in: [sub]) { return [category] + path }
            }
        }
        return nil
    }

    @discardableResult
    private func insertBook(
        _ book: BooksData,
        originalCategory: CategoryData,
        targetCategory: CategoryData
    ) -> Int? {
        if targetCategory.children.contains(where: { ($0 as? BooksData)?.id == book.id }) {
            return nil
        }
        return targetCategory.insertBookSorted(book)
    }

    @discardableResult
    private func insertCategory(_ category: CategoryData, into list: inout [CategoryData]) -> Int {
        let insertIndex = list.firstIndex { $0.order > category.order } ?? list.count
        list.insert(category, at: insertIndex)
        return insertIndex
    }

    @discardableResult
    private func insertCategory(_ category: CategoryData, into children: inout [Any]) -> Int {
        let firstBookIndex = children.firstIndex { $0 is BooksData } ?? children.count
        let categoryIndex = children.enumerated().first { _, element in
            guard let existing = element as? CategoryData else { return false }
            return existing.order > category.order
        }?.offset ?? firstBookIndex
        let insertIndex = min(categoryIndex, firstBookIndex)
        children.insert(category, at: insertIndex)
        return insertIndex
    }

    private func insertIntegratedBookIntoDisplayed(_ book: BooksData) {
        guard let path = findPathToBook(bookId: book.id, in: dataManager.allRootCategories),
              let originalLeaf = path.last else { return }

        var currentParent: CategoryData?
        for category in path {
            if let parent = currentParent {
                if let existing = parent.children.compactMap({ $0 as? CategoryData }).first(where: { $0.id == category.id }) {
                    currentParent = existing
                } else {
                    let clone = category.copy()
                    clone.children = []
                    let insertIndex = insertCategory(clone, into: &parent.children)
                    outlineView.insertItems(at: IndexSet(integer: insertIndex), inParent: parent, withAnimation: [.slideDown])
                    currentParent = clone
                }
            } else {
                if let existing = viewModel.displayedCategories.first(where: { $0.id == category.id }) {
                    currentParent = existing
                } else {
                    let clone = category.copy()
                    clone.children = []
                    var list = viewModel.displayedCategories
                    let insertIndex = insertCategory(clone, into: &list)
                    viewModel.displayedCategories = list
                    outlineView.insertItems(at: IndexSet(integer: insertIndex), inParent: nil, withAnimation: [.slideDown])
                    currentParent = clone
                }
            }
        }

        guard let leaf = currentParent else { return }

        let insertIndex = insertBook(book, originalCategory: originalLeaf, targetCategory: leaf)

        if let insertIndex {
            isUpdatingOutline = true
            outlineView.insertItems(at: IndexSet(integer: insertIndex), inParent: leaf, withAnimation: [.slideDown])
            isUpdatingOutline = false
        }

        viewModel.bookLookup[book.id] = (leaf, book)

        if viewModel.searchQuery.isEmpty {
            viewModel.baseCategories = viewModel.displayedCategories
        }

        if let bookId = viewModel.selectedBookId {
            restoreSelection(byBookId: bookId)
        }
    }

    func findCategoryInDisplayed(_ categoryId: Int) -> CategoryData? {
        func search(_ category: CategoryData) -> CategoryData? {
            if category.id == categoryId { return category }
            for child in category.children {
                if let sub = child as? CategoryData, let found = search(sub) { return found }
            }
            return nil
        }
        for root in viewModel.displayedCategories {
            if let found = search(root) { return found }
        }
        return nil
    }
}
