//
//  LibraryViewModel.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 18/06/26.
//

import Combine
import Foundation
import Observation
import Synchronization

@Observable
final class LibraryViewModel: ViewModelBase {
    // MARK: - Shared

    let dataManager: LibraryCatalogStore = .shared
    let historyManager: HistoryViewModel = .shared

    // MARK: - State Properties

    var displayedCategories: [CategoryData] = []
    var filterMode: LibraryFilterMode = .all
    var isFlatMode: Bool = false
    var selectedBookId: Int?
    var rootCategories: [CategoryData] = []
    var selectedBookIds: Set<Int> = []
    var isSelectionMode = false
    var isBulkDownloading = false
    var isDownloadModal = false
    var singleBookToDelete: BooksData?
    let reloadTask = Mutex<Task<Void, Never>?>(nil)
    var availableUpdateCount: Int = 0

    var onStateChanged: ((ViewModelState) -> Void)?
    var state: ViewModelState = .loading {
        didSet {
            onStateChanged?(state)
        }
    }

    var isApplyingFilter = false

    var showOnlyDownloaded: Bool = UserDefaults.standard.integer(forKey: "filterSegmentIndex") == 1 {
        didSet {
            #if os(iOS)
            UserDefaults.standard.set(showOnlyDownloaded ? 1 : 0, forKey: "filterSegmentIndex")
            #endif
            guard !isApplyingFilter else { return }
            #if os(iOS)
            guard showOnlyDownloaded != oldValue else { return }
            applyFilter(showOnlyDownloaded ? .downloaded : .all)
            #else
            resetAuthorPagination()
            updateDisplayedCategories()
            #endif
        }
    }

    var searchQuery: String = "" {
        didSet {
            guard searchQuery != oldValue else { return }
            searchTask?.cancel()
            searchTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.3))
                guard !Task.isCancelled else { return }
                self?.performSearch(self?.searchQuery ?? "")
            }
        }
    }

    var searchTask: Task<Void, Never>?

    var viewMode: LibraryViewMode = .init(
        rawValue: UserDefaults.standard.integer(forKey: "libraryViewMode")
    ) ?? .category {
        didSet {
            #if os(iOS)
            UserDefaults.standard.set(viewMode.rawValue, forKey: "libraryViewMode")
            #endif
            if viewMode == .author, !_hasBuiltAuthorHierarchy {
                _authorHierarchy = dataManager.buildAuthorHierarchy()
                _hasBuiltAuthorHierarchy = true
            }
            resetAuthorPagination()
            updateDisplayedCategories()
        }
    }

    var showingDeleteConfirmation = false
    var showingImportSheet = false
    var showingUpdateSheet = false
    var importErrorMessage: String?
    var showImportSuccessAlert = false
    var nonWritableCoreDatabaseFiles: [String] = []
    var showWritePermissionAlert = false

    private let nonWritableCoreDatabaseFilesProvider: @Sendable () -> [String]

    #if os(macOS)
    let updateSubject = PassthroughSubject<LibraryUpdate, Never>()
    #endif

    // MARK: - Internal Trackers & Subscriptions

    var updateTrigger: Int = 0

    var selectedAuthorId: Int? {
        didSet {
            resetAuthorPagination()
            updateDisplayedCategories()
        }
    }

    var baseCategories: [CategoryData] = []
    var bookLookup: [Int: (category: CategoryData, book: BooksData)] = [:]
    let lookupQueue = SerialTaskQueue()

    var hasLoadedLibrary = false
    var _cachedDisplayedCategories: [CategoryData] = []
    var _authorHierarchy: [CategoryData] = []
    var _hasBuiltAuthorHierarchy = false
    let authorPageSize = 100
    var _displayedAuthorCount: Int = 0
    var _allFilteredAuthors: [CategoryData] = []
    var _displayedFilteredCount: Int = 0

    let refreshSubject = PassthroughSubject<Void, Never>()
    var bulkDownloadTask: Task<Void, Never>?

    // MARK: - Init

    init(
        nonWritableCoreDatabaseFilesProvider: @escaping @Sendable () -> [String] = {
            AppConfig.nonWritableCoreDatabaseFiles()
        }
    ) {
        self.nonWritableCoreDatabaseFilesProvider = nonWritableCoreDatabaseFilesProvider
        super.init()
        #if os(iOS)
        filterMode = showOnlyDownloaded ? .downloaded : .all
        #endif
        MainActor.assumeIsolated {
            setupObservers()
        }
    }

    func openBookUpdates() {
        guard ensureCoreDatabasesWritable() else { return }
        showingUpdateSheet = true
    }

    func openBookImport() {
        guard ensureCoreDatabasesWritable() else { return }
        showingImportSheet = true
    }

    private func ensureCoreDatabasesWritable() -> Bool {
        let files = nonWritableCoreDatabaseFilesProvider()
        guard !files.isEmpty else { return true }
        nonWritableCoreDatabaseFiles = files
        showWritePermissionAlert = true
        return false
    }

    // MARK: - Shared Helpers

    func isBookDownloaded(_ book: BooksData) -> Bool {
        IntegrationCache.shared.isBookIntegrated(book)
    }

    // MARK: - Data Preparation (Unified)

    func prepareData() {
        // Digunakan oleh macOS saat data pertama kali dimuat
        rootCategories = dataManager.allRootCategories
        setBaseCategories(rootCategories, reload: false)
    }

    func loadLibrary() async {
        if hasLoadedLibrary {
            return
        }
        await load()
    }

    func refreshLibrary() async {
        state = .loading
        hasLoadedLibrary = false
        dataManager.resetState()
        await dataManager.reloadAllData()
        await load()
        applyFilter(filterMode)
    }

    private func load() async {
        state = .loading
        await dataManager.loadData()
        rootCategories = dataManager.allRootCategories
        if viewMode == .author {
            _authorHierarchy = dataManager.buildAuthorHierarchy()
            _hasBuiltAuthorHierarchy = true
        }

        /* Revert jules commit cause `OptionSearchVC` load
         all books without filter only downloaded books.
         */
        setBaseCategories(rootCategories, reload: false)
        resetAuthorPagination()
        updateDisplayedCategories()
        state = .loaded
        hasLoadedLibrary = dataManager.isDataLoaded
    }

    func setBaseCategories(_ categories: [CategoryData], reload: Bool) {
        baseCategories = categories
        #if os(macOS)
        buildBookLookup()
        #endif
    }

    func buildBookLookup() {
        #if os(macOS)
        lookupQueue.cancelAll()
        lookupQueue.enqueue { @MainActor [weak self] in
            guard let self else { return }
            var newLookup: [Int: (category: CategoryData, book: BooksData)] = [:]

            func traverse(_ category: CategoryData) {
                for child in category.children {
                    if let book = child as? BooksData {
                        newLookup[book.id] = (category, book)
                    } else if let sub = child as? CategoryData {
                        traverse(sub)
                    }
                }
            }

            for category in displayedCategories {
                traverse(category)
            }

            bookLookup = newLookup
        }
        #endif
    }

    // MARK: - Migration Support

    func migrateBookId(from oldId: Int, to newId: Int) {
        if selectedBookIds.contains(oldId) {
            selectedBookIds.remove(oldId)
            selectedBookIds.insert(newId)
        }
        if selectedBookId == oldId {
            selectedBookId = newId
        }
        if let entry = bookLookup.removeValue(forKey: oldId),
           let migratedBook = dataManager.booksById[newId]
        {
            bookLookup[newId] = (entry.category, migratedBook)
        }
        if singleBookToDelete?.id == oldId {
            singleBookToDelete = dataManager.getBook([newId]).first
        }

        // Reload all data references from the database manager (which was already reloaded in LibraryDataManager)
        rootCategories = dataManager.allRootCategories
        _hasBuiltAuthorHierarchy = false
        if viewMode == .author {
            _authorHierarchy = dataManager.buildAuthorHierarchy()
            _hasBuiltAuthorHierarchy = true
        }

        // Apply the filter to rebuild baseCategories, displayedCategories, and bookLookup
        #if os(iOS)
        applyFilter(showOnlyDownloaded ? .downloaded : filterMode)
        #else
        applyFilter(filterMode)
        #endif
    }

    func isNetworkFailure(_ error: Error) -> Bool {
        BookDownloadManager.isNetworkFailure(error)
    }

    // MARK: - Periodic Book Update Check

    func checkBookUpdatesPeriodically(force: Bool = false) {
        BookUpdateManager.shared.checkBookUpdatesPeriodically(
            force: force
        ) { [weak self] count in
            self?.availableUpdateCount = count
        }
    }
}
