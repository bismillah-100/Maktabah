//
//  LibraryCatalogStore.swift
//  Maktabah
//

import Foundation
import OSLog
import Synchronization

struct CatalogUpdateDelta: Sendable {
    let insertedBooks: [(categoryId: Int, book: BooksData)]
    let updatedBookIds: Set<Int>
}

/// Penyimpanan state katalog in-memory (kategori, kitab, pengarang, arsip) beserta filter hierarki.
final class LibraryCatalogStore: Sendable {
    static let shared = LibraryCatalogStore()

    private let db: DatabaseManager
    private let configProvider: any ConfigurationProviding
    private let integrationCache: IntegrationCache
    private let indexCache: BookDownloadIndexCache
    private let injectedClassifier: CoreBookOriginClassifier?

    private struct LibraryState: Sendable {
        var allRootCategories: [CategoryData] = []
        var categoryMap: [Int: CategoryData] = [:]
        var booksById: [Int: BooksData] = [:]
        var archives: [Int: ArchiveInfo] = [:]
        var archivesBuiltFromFullData: Bool = false
        var authorsCache: [Int: Muallif] = [:]
        var isDataLoaded = false
        var isAuthorsLoaded = false
        var loadingTask: Task<Void, Never>?
    }

    private let state = Mutex(LibraryState())

    var allRootCategories: [CategoryData] {
        state.withLock { $0.allRootCategories }
    }

    var categoryMap: [Int: CategoryData] {
        state.withLock { $0.categoryMap }
    }

    var booksById: [Int: BooksData] {
        state.withLock { $0.booksById }
    }

    var archives: [Int: ArchiveInfo] {
        state.withLock { $0.archives }
    }

    var authorsCache: [Int: Muallif] {
        state.withLock { $0.authorsCache }
    }

    var isDataLoaded: Bool {
        state.withLock { $0.isDataLoaded }
    }

    init(
        databaseManager: DatabaseManager = .shared,
        configProvider: any ConfigurationProviding = LiveConfigurationProvider(),
        integrationCache: IntegrationCache = .shared,
        indexCache: BookDownloadIndexCache = .shared,
        classifier: CoreBookOriginClassifier? = nil
    ) {
        db = databaseManager
        self.configProvider = configProvider
        self.integrationCache = integrationCache
        self.indexCache = indexCache
        injectedClassifier = classifier
    }

    private func resolvedClassifier() -> CoreBookOriginClassifier {
        if let injectedClassifier {
            return injectedClassifier
        }
        return CoreBookOriginClassifier(
            configProvider: configProvider,
            indexCache: indexCache,
            databaseManager: db,
            catalogBookLookup: { [weak self] id in self?.booksById[id] }
        )
    }

    nonisolated func loadData() async {
        let taskToAwait: Task<Void, Never>? = state.withLock { state in
            if state.isDataLoaded {
                return nil
            }
            if let existing = state.loadingTask {
                return existing
            }

            let newTask = Task { [self] in
                await performDataLoad()
                self.state.withLock { $0.loadingTask = nil }
            }
            state.loadingTask = newTask
            return newTask
        }

        if let task = taskToAwait {
            await task.value
        }
    }

    private struct DatabaseCatalogData: Sendable {
        let rootCategories: [CategoryData]
        let categoryMap: [Int: CategoryData]
        let booksById: [Int: BooksData]
    }

    private nonisolated func performDataLoad() async {
        do {
            let results = try await fetchDatabaseCategoriesAndBooks()
            state.withLock { state in
                state.allRootCategories = results.rootCategories
                state.categoryMap = results.categoryMap
                state.booksById = results.booksById
            }

            await applyBundleDownloadMetadataIfNeeded()

            state.withLock { state in
                state.isDataLoaded = true
            }

            let cache = integrationCache
            Task.detached(priority: .background) {
                cache.buildAllIfNeeded()
            }
        } catch {
            Logger.library.error("Error loading data: \(error.localizedDescription, privacy: .public)")
        }
    }

    private nonisolated func fetchDatabaseCategoriesAndBooks() async throws -> DatabaseCatalogData {
        try await Task.detached(priority: .userInitiated) { [self] in
            let allCategories = try db.fetchAllCategories()
            let (localRootCats, localCategoryMap) = buildCategoryHierarchy(from: allCategories)
            let localBooksById = try loadBooksAndIndex(for: allCategories)
            return DatabaseCatalogData(
                rootCategories: localRootCats,
                categoryMap: localCategoryMap,
                booksById: localBooksById
            )
        }.value
    }

    nonisolated func reloadAllData() async {
        state.withLock { state in
            state.isDataLoaded = false
            state.archivesBuiltFromFullData = false
        }
        await loadData()
    }

    // MARK: - Helpers for loading data

    private func buildCategoryHierarchy(from allCategories: [CategoryData]) -> (
        rootCats: [CategoryData], categoryMap: [Int: CategoryData]
    ) {
        var localCategoryMap: [Int: CategoryData] = [:]
        var localRootCats: [CategoryData] = []
        var currentRoot: CategoryData?

        // Build hierarki berdasarkan level dan urutan
        for cat in allCategories {
            localCategoryMap[cat.id] = cat

            if cat.level == 0 {
                localRootCats.append(cat)
                currentRoot = cat
            } else if cat.level == 1, let root = currentRoot {
                root.children.append(cat)
            }
        }

        return (localRootCats, localCategoryMap)
    }

    private func loadBooksAndIndex(for allCategories: [CategoryData]) throws
        -> [Int: BooksData]
    {
        var localBooksById: [Int: BooksData] = [:]

        // Fetch all books grouped by category to avoid N+1 query
        let allBooksGrouped = try db.fetchAllBooksGroupedByCategory()

        // Assign buku untuk setiap kategori
        for cat in allCategories {
            let books = allBooksGrouped[cat.id] ?? []
            cat.children.append(contentsOf: books)
            for book in books where localBooksById[book.id] == nil {
                localBooksById[book.id] = book
            }
        }

        return localBooksById
    }

    private func applyBundleDownloadMetadataIfNeeded() async {
        let config = configProvider.current
        guard config.isUsingBundleMode,
              let indexURL = config.bookIndexURL else { return }

        do {
            let entries = try await indexCache.entries(
                indexURL: indexURL,
                urlSession: URLSession.shared
            )

            state.withLock { state in
                for (bookId, entry) in entries {
                    guard let book = state.booksById[bookId] else { continue }
                    book.downloadFilename = entry.filename
                    book.compressedDownloadSize = entry.sizeZst
                }
            }
        } catch {
            Logger.library.error("Failed to apply bundle download metadata: \(error.localizedDescription, privacy: .public)")
        }
    }

    func getAllAuthors() -> [(id: Int, muallif: Muallif)] {
        let (isLoaded, cachedRes) = state.withLock { state in
            if state.isAuthorsLoaded {
                return (true, state.authorsCache.map { (id: $0.key, muallif: $0.value) })
            }
            return (false, [])
        }

        if isLoaded {
            return cachedRes
        }

        let fetched = db.fetchAllAuthors()

        state.withLock { state in
            for author in fetched {
                state.authorsCache[author.id] = author.muallif
            }
            state.isAuthorsLoaded = true
        }
        return fetched
    }

    func resetState() {
        let taskToCancel = state.withLock { state -> Task<Void, Never>? in
            let task = state.loadingTask
            state.loadingTask = nil
            state.isDataLoaded = false
            state.isAuthorsLoaded = false
            state.allRootCategories.removeAll()
            state.categoryMap.removeAll()
            state.authorsCache.removeAll()
            state.booksById.removeAll()
            state.archives.removeAll()
            state.archivesBuiltFromFullData = false
            return task
        }
        taskToCancel?.cancel()
    }

    func updateAuthorInCache(id: Int, muallif: Muallif) {
        state.withLock {
            $0.authorsCache[id] = muallif
        }
    }

    func removeAuthorFromCache(id: Int) {
        state.withLock {
            $0.authorsCache[id] = nil
        }
    }

    func getAuthorFromCache(id: Int) -> Muallif? {
        state.withLock {
            $0.authorsCache[id]
        }
    }

    func getAuthor(_ id: Int) -> Muallif? {
        if let cached = getAuthorFromCache(id: id) {
            return cached
        }
        guard let author = db.fetchAuthor(byId: id) else {
            return nil
        }
        updateAuthorInCache(id: id, muallif: author)
        return author
    }

    func getBook(_ ids: [Int]) -> [BooksData] {
        guard !ids.isEmpty else { return [] }

        let (cached, idsToFetch): ([BooksData]?, [Int]) = state.withLock { state in
            var found: [BooksData] = []
            found.reserveCapacity(ids.count)
            var missing: [Int] = []

            for id in ids {
                if let book = state.booksById[id] {
                    found.append(book)
                } else {
                    missing.append(id)
                }
            }

            if missing.isEmpty {
                return (found, [])
            }
            return (nil, Array(Set(missing)))
        }

        if let cached {
            return cached
        }

        do {
            let fetchedBooks = try db.fetchBooks(byIds: idsToFetch)
            state.withLock { state in
                for book in fetchedBooks {
                    state.booksById[book.id] = book
                }
            }
        } catch {
            Logger.library.error("Failed to fetch books: \(error.localizedDescription, privacy: .public)")
        }

        return state.withLock { state in
            ids.compactMap { state.booksById[$0] }
        }
    }

    func bookTitle(forId bookId: Int) -> String {
        state.withLock { $0.booksById[bookId]?.book ?? "" }
    }

    func bookTitlesSnapshot(for tableNames: Set<String> = []) -> [Int: String] {
        guard !tableNames.isEmpty else {
            return state.withLock { $0.booksById.mapValues(\.book) }
        }
        return state.withLock { state in
            var titles: [Int: String] = [:]
            titles.reserveCapacity(tableNames.count)
            for tableName in tableNames {
                let idString = tableName.hasPrefix("b") ? tableName.dropFirst() : Substring(tableName)
                guard let bookId = Int(idString),
                      let title = state.booksById[bookId]?.book
                else { continue }
                titles[bookId] = title
            }
            return titles
        }
    }

    func archiveInfo(for archiveId: Int) -> ArchiveInfo? {
        state.withLock { $0.archives[archiveId] }
    }

    func archiveTablesByArchiveId(for tables: Set<String>) -> [Int: Set<String>] {
        state.withLock { state in
            var allowedByArchive: [Int: Set<String>] = [:]
            for tableName in tables {
                let bookId = Int(tableName.dropFirst()) ?? 0
                if let book = state.booksById[bookId] {
                    allowedByArchive[book.archive, default: []].insert(tableName)
                }
            }
            return allowedByArchive
        }
    }

    func categoryLevel(for book: BooksData) -> Int? {
        guard let catId = book.catId else { return nil }
        return state.withLock { $0.categoryMap[catId]?.level }
    }

    nonisolated func buildArchive() async {
        let (built, isLoaded, rootCats) = state.withLock {
            ($0.archivesBuiltFromFullData, $0.isDataLoaded, $0.allRootCategories)
        }
        if built || !isLoaded {
            return
        }

        // gunakan var lokal agar thread-safe selama build
        var archives: [Int: ArchiveInfo] = [:]
        var seenTables = Set<String>() // untuk menghindari duplikat

        /// Kumpulkan buku dalam urutan hierarki secara efisien menggunakan array tunggal untuk menghindari overhead alokasi O(N^2)
        func collectBooks(from node: Any, into result: inout [BooksData]) {
            if let book = node as? BooksData {
                result.append(book)
            } else if let cat = node as? CategoryData {
                for child in cat.children {
                    collectBooks(from: child, into: &result)
                }
            }
        }

        // iterasi semua root category dan kumpulkan buku dari seluruh subtree
        for root in rootCats {
            var books: [BooksData] = []
            collectBooks(from: root, into: &books)

            for book in books {
                let archiveId = book.archive
                // LEWATI SEMUA ARCHIVE = 0
                if archiveId == 0 {
                    continue
                }
                let tableName = "b\(book.id)"

                // hindari memasukkan tabel yang sama berkali-kali
                if seenTables.contains("\(archiveId)|\(tableName)") {
                    continue
                }
                seenTables.insert("\(archiveId)|\(tableName)")

                if archives[archiveId] == nil {
                    archives[archiveId] = ArchiveInfo(tables: [], books: [])
                }

                archives[archiveId]?.tables.append(tableName)
                archives[archiveId]?.books.append(book)
            }
        }

        state.withLock { state in
            state.archives = archives
            state.archivesBuiltFromFullData = true
        }
    }

    // MARK: - Generic Hierarchy Filtering logic

    func filterContent(
        with searchText: String,
        displayedCategories: inout [CategoryData],
        baseCategories: [CategoryData]? = nil
    ) -> Bool {
        let trimmed = searchText.trimmingCharacters(in: .whitespaces)
        let normalizedSearchText = trimmed.normalizeArabic()

        let base = baseCategories ?? state.withLock { $0.allRootCategories }

        if trimmed.isEmpty {
            // Tampilkan semua (sesuai base)
            displayedCategories = base
        } else {
            // Filter dari base
            displayedCategories = base.compactMap { rootCategory in
                filterCategory(rootCategory, searchText: normalizedSearchText)
            }
        }

        return !trimmed.isEmpty
    }

    /// Filter hierarchy untuk search (category mode)
    func filterCategory(_ category: CategoryData, searchText: String) -> CategoryData? {
        let normalizedSearch = searchText.normalizeArabic()
        return filterCategoryNormalized(category, normalizedSearch: normalizedSearch)
    }

    private func filterCategoryNormalized(_ category: CategoryData, normalizedSearch: String) -> CategoryData? {
        let categoryMatches = category.normalizedName.contains(normalizedSearch)

        // Jika kategori sendiri cocok, tampilkan semua children-nya tanpa filter
        // (misalnya: author "Imam Nawawi" cocok → semua bukunya ditampilkan)
        if categoryMatches {
            let cloned = category.copyShallow()
            cloned.children = category.children
            return cloned
        }

        // Jika kategori tidak cocok, filter children secara rekursif
        let filteredChildren = category.children.compactMap { child -> Any? in
            if let childCategory = child as? CategoryData {
                return filterCategoryNormalized(childCategory, normalizedSearch: normalizedSearch)
            } else if let book = child as? BooksData {
                if book.normalizedBook.contains(normalizedSearch) {
                    return book
                }
            }
            return nil
        }

        // Jika ada children yang cocok, return kategori dengan children yang terfilter
        if !filteredChildren.isEmpty {
            let cloned = category.copyShallow()
            cloned.children = filteredChildren
            return cloned
        }

        return nil
    }

    /// Filter author hierarchy untuk search (author mode) - optimized version
    func filterAuthorHierarchy(_ categories: [CategoryData], searchText: String) -> [CategoryData] {
        let trimmed = searchText.trimmingCharacters(in: .whitespaces)
        let normalizedSearch = trimmed.normalizeArabic()

        // First: find exact author name matches (fast path)
        var matchedAuthors: [CategoryData] = []

        for category in categories where category.normalizedName.contains(normalizedSearch) {
            // Author name matches - return ALL books under this author
            let cloned = category.copyShallow()
            cloned.children = category.children
            matchedAuthors.append(cloned)
        }

        // If we found exact matches, return them immediately
        if !matchedAuthors.isEmpty {
            return matchedAuthors
        }

        // Second: no exact match - search in book titles within each author
        var result: [CategoryData] = []
        for category in categories {
            let matchingBooks = category.children.compactMap { child -> Any? in
                if let book = child as? BooksData {
                    if book.normalizedBook.contains(normalizedSearch) {
                        return book
                    }
                }
                return nil
            }

            if !matchingBooks.isEmpty {
                let cloned = category.copyShallow()
                cloned.children = matchingBooks
                result.append(cloned)
            }
        }

        return result
    }

    /// Fungsi helper utama untuk memfilter hierarchy berdasarkan kondisi buku dan kategori.
    private func applyHierarchyFilter(
        to category: CategoryData,
        bookCondition: (BooksData) -> Bool,
        includeCategoryIfEmpty: (CategoryData) -> Bool = { _ in false }
    ) -> CategoryData? {
        let filteredChildren: [Any] = category.children.compactMap { child in
            if let book = child as? BooksData {
                return bookCondition(book) ? book : nil
            } else if let subCategory = child as? CategoryData {
                return applyHierarchyFilter(
                    to: subCategory,
                    bookCondition: bookCondition,
                    includeCategoryIfEmpty: includeCategoryIfEmpty
                )
            }
            return nil
        }

        // Tentukan apakah kategori ini harus disertakan
        let shouldInclude =
            !filteredChildren.isEmpty || includeCategoryIfEmpty(category)

        if shouldInclude {
            let cloned = category.copyShallow()
            cloned.children = filteredChildren
            return cloned
        }

        return nil
    }

    private func archiveIdsSnapshot(from state: LibraryState) -> Set<Int> {
        if state.archivesBuiltFromFullData {
            return Set(state.archives.keys)
        }
        var ids = Set<Int>()
        for book in state.booksById.values {
            ids.insert(book.archive)
        }
        return ids
    }

    /// Kembalikan salinan hierarchy yang hanya berisi kitab yang belum terintegrasi.
    func filterNotIntegrated() -> [CategoryData] {
        guard configProvider.isUsingBundleMode else { return [] }
        let (rootCats, archiveIds) = state.withLock {
            ($0.allRootCategories, archiveIdsSnapshot(from: $0))
        }
        let isIntegrated = integrationCache.makeIntegratedBookPredicate(forArchiveIds: archiveIds)
        return rootCats.compactMap { root in
            applyHierarchyFilter(to: root) {
                !isIntegrated($0)
            }
        }
    }

    /// Bangun hierarchy berdasarkan Author (Muallif)
    /// Root = Author, Children = BooksData yang ditulis oleh author tersebut
    func buildAuthorHierarchy() -> [CategoryData] {
        let authors = db.fetchAuthorNames()

        let allBooks: [BooksData] = state.withLock {
            Array($0.booksById.values)
        }

        let (booksByAuthor, booksWithNoAuthor) = groupBooksByAuthor(allBooks: allBooks)

        var authorCategories: [CategoryData] = []
        var processedAuthorIds: Set<Int> = []

        // First pass: authors that exist in the Auth table
        for (authorId, authorName) in authors {
            let books = booksByAuthor[authorId] ?? []
            guard !books.isEmpty else { continue }

            processedAuthorIds.insert(authorId)
            authorCategories.append(createAuthorCategory(id: authorId, name: authorName, books: books, order: authorId))
        }

        // Second pass: authors not in Auth table but have books
        let unprocessedBooks = booksByAuthor.filter { !processedAuthorIds.contains($0.key) }
        for (authorId, books) in unprocessedBooks.sorted(by: { $0.key < $1.key }) {
            guard !books.isEmpty else { continue }
            authorCategories.append(createAuthorCategory(id: authorId, name: "Unknown Author (\(authorId))", books: books, order: authorId))
        }

        // Third pass: books with muallif = 0
        if !booksWithNoAuthor.isEmpty {
            authorCategories.append(createAuthorCategory(id: 0, name: "---", books: booksWithNoAuthor, order: Int.max))
        }

        if let index = authorCategories.firstIndex(where: { $0.id == 0 }), index != authorCategories.count - 1 {
            let noAuthor = authorCategories.remove(at: index)
            authorCategories.append(noAuthor)
        }

        return authorCategories
    }

    private func groupBooksByAuthor(allBooks: [BooksData]) -> (booksByAuthor: [Int: [BooksData]], booksWithNoAuthor: [BooksData]) {
        var booksByAuthor: [Int: [BooksData]] = [:]
        var booksWithNoAuthor: [BooksData] = []

        for book in allBooks {
            if book.muallif == 0 {
                booksWithNoAuthor.append(book)
            } else {
                booksByAuthor[book.muallif, default: []].append(book)
            }
        }
        return (booksByAuthor, booksWithNoAuthor)
    }

    private func createAuthorCategory(id: Int, name: String, books: [BooksData], order: Int) -> CategoryData {
        let authorCategory = CategoryData(
            id: id,
            name: name,
            level: 0,
            order: order
        )
        authorCategory.children = books.sorted { $0.book < $1.book }
        return authorCategory
    }

    func filterByAuthor(_ authorId: Int) -> [CategoryData] {
        let rootCats = state.withLock { $0.allRootCategories }
        return rootCats.compactMap { root in
            applyHierarchyFilter(to: root) {
                $0.muallif == authorId
            }
        }
    }

    func filterIntegrated(base: [CategoryData]? = nil) -> [CategoryData] {
        let rootCats = base ?? state.withLock { $0.allRootCategories }
        guard configProvider.isUsingBundleMode else { return rootCats }
        let archiveIds = state.withLock { archiveIdsSnapshot(from: $0) }
        let isIntegrated = integrationCache.makeIntegratedBookPredicate(forArchiveIds: archiveIds)
        return rootCats.compactMap { root in
            applyHierarchyFilter(to: root, bookCondition: isIntegrated)
        }
    }

    func loadBookInfo(_ id: Int, completion: @escaping () -> Void?) {
        defer { completion() }
        guard let book = booksById[id],
              book.info.isEmpty, book.bithoqoh.isEmpty,
              let info = db.fetchBooksInfo(bookId: id)
        else { return }
        book.bithoqoh = info.bithoqoh
        book.info = info.info
    }

    #if DEBUG
    func setBookForTesting(_ book: BooksData?, forId id: Int) {
        state.withLock { $0.booksById[id] = book }
    }
    #endif

    func removeBookFromMemory(
        id: Int,
        muallifId: Int,
        archiveId: Int? = nil,
        removeBookFromCatalog: Bool? = nil,
        removeAuthorFromCache: Bool? = nil
    ) {
        let activeClassifier = resolvedClassifier()
        let shouldDropBook = removeBookFromCatalog ?? activeClassifier.shouldRemoveBook(id: id)
        let shouldDropAuthor = removeAuthorFromCache ?? activeClassifier.shouldRemoveAuthor(muallifId: muallifId)
        let isAuthorUnused = shouldDropAuthor && !db.isAuthorUsed(authorId: muallifId)
        let tableName = "b\(id)"

        state.withLock { state in
            let targetArchiveId = archiveId ?? state.booksById[id]?.archive ?? 0
            if targetArchiveId > 0, state.archives[targetArchiveId] != nil {
                state.archives[targetArchiveId]?.tables.removeAll { $0 == tableName }
                state.archives[targetArchiveId]?.books.removeAll { $0.id == id }
            }

            if shouldDropBook {
                state.booksById.removeValue(forKey: id)
                for root in state.allRootCategories {
                    removeBookFromHierarchy(root, bookId: id)
                }
            }
            if isAuthorUnused {
                state.authorsCache.removeValue(forKey: muallifId)
            }
        }
    }

    private func removeBookFromHierarchy(_ category: CategoryData, bookId: Int) {
        category.children.removeAll { ($0 as? BooksData)?.id == bookId }
        for child in category.children {
            if let sub = child as? CategoryData {
                removeBookFromHierarchy(sub, bookId: bookId)
            }
        }
    }

    private struct InPlaceBookUpdate {
        let existing: BooksData
        let fetched: BooksData
        let oldCatId: Int?
        let oldArchive: Int
        let oldTitle: String
    }

    /// Update atau insert books berdasarkan BookUpdateResult
    func applyBookUpdatesToMemory(_ updateResults: [BookUpdateResult]) async throws -> CatalogUpdateDelta {
        let activeResults = updateResults.filter { $0.action != .skipped }
        guard !activeResults.isEmpty else {
            return CatalogUpdateDelta(insertedBooks: [], updatedBookIds: [])
        }

        let fetchedList = try db.fetchBooks(byIds: activeResults.map(\.bookId))
        let fetchedById = Dictionary(uniqueKeysWithValues: fetchedList.map { ($0.id, $0) })

        var inPlacePairs: [InPlaceBookUpdate] = []
        var insertedBooks: [(categoryId: Int, book: BooksData)] = []
        var updatedBookIds: Set<Int> = []
        var booksForArchiveSync: [BooksData] = []

        state.withLock { state in
            for result in activeResults {
                guard let fetched = fetchedById[result.bookId] else { continue }
                switch result.action {
                case .inserted:
                    state.booksById[result.bookId] = fetched
                    if let category = state.categoryMap[result.catId] {
                        category.insertBookSorted(fetched)
                        insertedBooks.append((result.catId, fetched))
                    }
                    booksForArchiveSync.append(fetched)

                case .updated:
                    if let existing = state.booksById[result.bookId] {
                        inPlacePairs.append(InPlaceBookUpdate(
                            existing: existing,
                            fetched: fetched,
                            oldCatId: existing.catId,
                            oldArchive: existing.archive,
                            oldTitle: existing.book
                        ))
                        booksForArchiveSync.append(existing)
                    } else {
                        state.booksById[result.bookId] = fetched
                        if let newCatId = fetched.catId, let targetCat = state.categoryMap[newCatId] {
                            targetCat.insertBookSorted(fetched)
                        }
                        booksForArchiveSync.append(fetched)
                    }
                    updatedBookIds.insert(result.bookId)

                case .skipped:
                    break
                }
            }
        }

        if !inPlacePairs.isEmpty {
            await applyInPlaceBookUpdates(inPlacePairs)
        }

        updateArchiveForBooks(booksForArchiveSync)

        return CatalogUpdateDelta(insertedBooks: insertedBooks, updatedBookIds: updatedBookIds)
    }

    private func applyInPlaceBookUpdates(_ inPlacePairs: [InPlaceBookUpdate]) async {
        await MainActor.run {
            for pair in inPlacePairs {
                pair.existing.applyMetadata(from: pair.fetched)
            }
        }

        state.withLock { state in
            for pair in inPlacePairs {
                let bookId = pair.existing.id
                if pair.oldCatId != pair.fetched.catId || pair.oldTitle != pair.fetched.book {
                    for root in state.allRootCategories {
                        removeBookFromHierarchy(root, bookId: bookId)
                    }
                    if let newCatId = pair.fetched.catId, let targetCat = state.categoryMap[newCatId] {
                        targetCat.insertBookSorted(pair.existing)
                    }
                }

                if pair.oldArchive != pair.fetched.archive, pair.oldArchive > 0 {
                    let tableName = "b\(bookId)"
                    state.archives[pair.oldArchive]?.tables.removeAll { $0 == tableName }
                    state.archives[pair.oldArchive]?.books.removeAll { $0.id == bookId }
                }
            }
        }
    }

    /// Update archive untuk beberapa buku
    private func updateArchiveForBooks(_ books: [BooksData]) {
        state.withLock { state in
            for book in books {
                let archiveId = book.archive
                guard archiveId != 0 else { continue }

                let tableName = "b\(book.id)"

                if state.archives[archiveId] == nil {
                    state.archives[archiveId] = ArchiveInfo(tables: [], books: [])
                }

                // Remove old entry if exists
                if let index = state.archives[archiveId]?.tables.firstIndex(of: tableName) {
                    state.archives[archiveId]?.tables.remove(at: index)
                    if let booksCount = state.archives[archiveId]?.books.count, index < booksCount {
                        state.archives[archiveId]?.books.remove(at: index)
                    }
                }

                // Add new entry
                state.archives[archiveId]?.tables.append(tableName)
                state.archives[archiveId]?.books.append(book)
            }
        }
    }
}
