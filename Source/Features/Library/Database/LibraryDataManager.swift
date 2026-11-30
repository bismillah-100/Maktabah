//
//  LibraryDataManager.swift
//  maktab
//
//  Created by MacBook on 03/12/25.
//

import Foundation

/// Fasad kompatibilitas yang mendelegasikan tanggung jawab ke `LibraryCatalogStore`,
/// `LibrarySearchCoordinator`, `CoreBookOriginClassifier`, dan `BookUpdateManager`.
final class LibraryDataManager: Sendable {
    static let shared = LibraryDataManager()

    let catalogStore: LibraryCatalogStore
    let searchCoordinator: LibrarySearchCoordinator
    let classifier: CoreBookOriginClassifier
    let updateManager: BookUpdateManager

    var db: DatabaseManager { catalogStore.db }
    var allRootCategories: [CategoryData] { catalogStore.allRootCategories }
    var categoryMap: [Int: CategoryData] { catalogStore.categoryMap }
    var booksById: [Int: BooksData] { catalogStore.booksById }
    var archives: [Int: ArchiveInfo] { catalogStore.archives }
    var authorsCache: [Int: Muallif] { catalogStore.authorsCache }
    var isDataLoaded: Bool { catalogStore.isDataLoaded }

    init(
        catalogStore: LibraryCatalogStore = .shared,
        searchCoordinator: LibrarySearchCoordinator = .shared,
        classifier: CoreBookOriginClassifier = .shared,
        updateManager: BookUpdateManager = .shared
    ) {
        self.catalogStore = catalogStore
        self.searchCoordinator = searchCoordinator
        self.classifier = classifier
        self.updateManager = updateManager
    }

    // MARK: - Catalog & State

    nonisolated func loadData() async {
        await catalogStore.loadData()
    }

    nonisolated func reloadAllData() async {
        await catalogStore.reloadAllData()
    }

    func getAllAuthors() -> [(id: Int, muallif: Muallif)] {
        catalogStore.getAllAuthors()
    }

    func resetState() {
        catalogStore.resetState()
    }

    func updateAuthorInCache(id: Int, muallif: Muallif) {
        catalogStore.updateAuthorInCache(id: id, muallif: muallif)
    }

    func removeAuthorFromCache(id: Int) {
        catalogStore.removeAuthorFromCache(id: id)
    }

    func getAuthorFromCache(id: Int) -> Muallif? {
        catalogStore.getAuthorFromCache(id: id)
    }

    func getAuthor(_ id: Int) -> Muallif? {
        catalogStore.getAuthor(id)
    }

    func getBook(_ ids: [Int]) -> [BooksData] {
        catalogStore.getBook(ids)
    }

    func categoryLevel(for book: BooksData) -> Int? {
        catalogStore.categoryLevel(for: book)
    }

    nonisolated func buildArchive() async {
        await catalogStore.buildArchive()
    }

    func filterContent(
        with searchText: String,
        displayedCategories: inout [CategoryData],
        baseCategories: [CategoryData]? = nil
    ) -> Bool {
        catalogStore.filterContent(
            with: searchText,
            displayedCategories: &displayedCategories,
            baseCategories: baseCategories
        )
    }

    func filterCategory(_ category: CategoryData, searchText: String) -> CategoryData? {
        catalogStore.filterCategory(category, searchText: searchText)
    }

    func filterAuthorHierarchy(_ categories: [CategoryData], searchText: String) -> [CategoryData] {
        catalogStore.filterAuthorHierarchy(categories, searchText: searchText)
    }

    func filterNotIntegrated() -> [CategoryData] {
        catalogStore.filterNotIntegrated()
    }

    func buildAuthorHierarchy() -> [CategoryData] {
        catalogStore.buildAuthorHierarchy()
    }

    func filterByAuthor(_ authorId: Int) -> [CategoryData] {
        catalogStore.filterByAuthor(authorId)
    }

    func filterIntegrated(base: [CategoryData]? = nil) -> [CategoryData] {
        catalogStore.filterIntegrated(base: base)
    }

    func loadBookInfo(_ id: Int, completion: @escaping () -> Void?) {
        catalogStore.loadBookInfo(id, completion: completion)
    }

    #if DEBUG
    func setBookForTesting(_ book: BooksData?, forId id: Int) {
        catalogStore.setBookForTesting(book, forId: id)
    }
    #endif

    func removeBookFromMemory(
        id: Int,
        muallifId: Int,
        archiveId: Int? = nil,
        removeBookFromCatalog: Bool? = nil,
        removeAuthorFromCache: Bool? = nil
    ) {
        catalogStore.removeBookFromMemory(
            id: id,
            muallifId: muallifId,
            archiveId: archiveId,
            removeBookFromCatalog: removeBookFromCatalog,
            removeAuthorFromCache: removeAuthorFromCache
        )
    }

    func applyBookUpdatesToMemory(_ updateResults: [BookUpdateResult]) async throws -> CatalogUpdateDelta {
        try await catalogStore.applyBookUpdatesToMemory(updateResults)
    }

    // MARK: - Classification

    static func isCoreBook(id: Int) -> Bool {
        CoreBookOriginClassifier.shared.isCoreBook(id: id)
    }

    static func shouldRemoveBook(id: Int) -> Bool {
        CoreBookOriginClassifier.shared.shouldRemoveBook(id: id)
    }

    static func shouldRemoveAuthor(muallifId: Int) -> Bool {
        CoreBookOriginClassifier.shared.shouldRemoveAuthor(muallifId: muallifId)
    }

    // MARK: - Search & Connections

    func getDatabasePath(forArchive archiveId: Int) -> String? {
        searchCoordinator.getDatabasePath(forArchive: archiveId)
    }

    func getArchiveConnection(archiveId: Int) -> BookConnection? {
        searchCoordinator.getArchiveConnection(archiveId: archiveId)
    }

    func closeAllArchiveConnections() {
        searchCoordinator.closeAllArchiveConnections()
    }

    func closeArchiveConnection(archiveId: Int) {
        searchCoordinator.closeArchiveConnection(archiveId: archiveId)
    }

    func fetchSingleContent(archive: String, table: String, rowId: Int) async -> BookContent? {
        await searchCoordinator.fetchSingleContent(archive: archive, table: table, rowId: rowId)
    }

    func getCheckedTables(_ items: [Any]) -> Set<String> {
        searchCoordinator.getCheckedTables(items)
    }

    func performSearch(
        params: LibrarySearchParams,
        callbacks: LibrarySearchCallbacks
    ) async {
        await searchCoordinator.performSearch(params: params, callbacks: callbacks)
    }

    // MARK: - Periodic Updates

    func checkBookUpdatesPeriodically(
        force: Bool = false,
        completion: @escaping @MainActor @Sendable (Int) -> Void
    ) {
        updateManager.checkBookUpdatesPeriodically(force: force, completion: completion)
    }
}

extension Notification.Name {
    static let booksChanged = Notification.Name("booksChanged")
    static let bookIntegrated = Notification.Name("bookIntegrated")
    static let bookIdMigrated = Notification.Name("bookIdMigrated")
}

// MARK: - Type-safe Posting Helper

extension NotificationCenter {
    func postBooksChanged(
        insertedBooks: [(categoryId: Int, book: BooksData)],
        updatedBookIds: Set<Int>
    ) {
        let payload = BooksChangedNotification(
            insertedBooks: insertedBooks,
            updatedBookIds: updatedBookIds
        )
        post(name: .booksChanged, object: payload)
    }
}

extension Notification {
    var bookIdMigration: (oldId: Int, newId: Int)? {
        guard let userInfo,
              let oldId = userInfo["oldId"] as? Int,
              let newId = userInfo["newId"] as? Int
        else { return nil }
        return (oldId, newId)
    }
}
