import Foundation
import SwiftUI
import UIKit

/// Manages the navigation and current mode for the iOS application.
@MainActor
@Observable
class iOSNavigationManager {
    struct AlertMessage: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    struct ReaderTab: Identifiable, Equatable {
        let id: UUID
        let book: BooksData
        var initialContentId: Int?
        var viewModel: ReaderViewModel

        static func == (lhs: ReaderTab, rhs: ReaderTab) -> Bool {
            lhs.id == rhs.id
        }
    }

    var currentMode: AppMode = .viewer
    var isSplitViewActive: Bool = false
    var selectedBook: BooksData?
    var selectedBookForInfo: BooksData?
    var selectedContentId: Int?
    var searchText: String = ""
    var showViewOptions: Bool = false
    var activeIntegrationStates: [BundleArchiveDownloadProgressState] = []
    var alertMessage: AlertMessage?

    var libraryViewModel = LibraryViewModel()
    var searchViewModel = SearchViewModel()
    var authorViewModel = NarratorViewModel()
    var annotationViewModel = AnnotationViewModel()

    var openTabs: [ReaderTab] = []
    var activeTabId: UUID?
    var showingTabsList: Bool = false

    private struct BackgroundDownloadCandidate {
        let order: Int
        let book: BooksData
        let contentId: Int?
    }

    private var lifecycleSubscription: LifecycleSubscription?
    private var nextSingleDownloadOrder = 0
    private var singleDownloadOrders: [UUID: Int] = [:]
    private var pendingAutoOpenDownloadIds: Set<UUID> = []
    private var singleIntegrationTasks: [UUID: Task<Void, Never>] = [:]
    private var backgroundDownloadCandidates: [BackgroundDownloadCandidate] = []

    init() {
        setupObservers()
    }

    private func setupObservers() {
        lifecycleSubscription = BookLifecycleBus.shared.subscribe(phase: .presentation) { [weak self] event in
            self?.handleBookLifecycleEvent(event)
        }
    }

    private func handleDeletedBooks(_ bookIds: Set<Int>, removedFromCatalog: Set<Int>) {
        let ldm = LibraryCatalogStore.shared
        let isBookGone: (BooksData) -> Bool = { book in
            removedFromCatalog.contains(book.id)
                || (AppConfig.isUsingBundleMode && !IntegrationCache.shared.isBookIntegrated(book))
                || ldm.booksById[book.id] == nil
        }

        let tabsToClose = openTabs.filter { tab in
            bookIds.contains(tab.book.id) && isBookGone(tab.book)
        }
        for tab in tabsToClose {
            closeTab(id: tab.id)
        }
        backgroundDownloadCandidates.removeAll { candidate in
            bookIds.contains(candidate.book.id) && isBookGone(candidate.book)
        }
        if let infoBook = selectedBookForInfo, bookIds.contains(infoBook.id), isBookGone(infoBook) {
            selectedBookForInfo = nil
        }
    }

    private func handleBookLifecycleEvent(_ event: BookLifecycleEvent) {
        switch event {
        case let .deleted(bookIds, _, removedFromCatalog):
            handleDeletedBooks(bookIds, removedFromCatalog: removedFromCatalog)

        case let .updated(bookIds, _, _), let .integrated(bookIds, _, _):
            let ldm = LibraryCatalogStore.shared
            for i in 0 ..< openTabs.count where bookIds.contains(openTabs[i].book.id) {
                if let freshBook = ldm.booksById[openTabs[i].book.id] {
                    let oldTab = openTabs[i]
                    openTabs[i] = ReaderTab(
                        id: oldTab.id,
                        book: freshBook,
                        initialContentId: oldTab.initialContentId,
                        viewModel: oldTab.viewModel
                    )
                    if selectedBook?.id == freshBook.id {
                        selectedBook = freshBook
                    }
                    if selectedBookForInfo?.id == freshBook.id {
                        selectedBookForInfo = freshBook
                    }
                }
            }
            updateBackgroundDownloadCandidates(matching: bookIds) { ldm.booksById[$0] }

        case let .idChanged(oldId, newId, _, _):
            handleBookIdMigrated(oldId: oldId, newId: newId)

        case .libraryFolderChanged, .bundledDataCleaned:
            clearAllTabs(persistActiveState: false)
        }
    }

    private func handleBookIdMigrated(oldId: Int, newId: Int) {
        let ldm = LibraryCatalogStore.shared
        guard let newBookData = ldm.booksById[newId] else { return }

        for i in 0 ..< openTabs.count where openTabs[i].book.id == oldId {
            let oldTab = openTabs[i]
            openTabs[i] = ReaderTab(
                id: oldTab.id,
                book: newBookData,
                initialContentId: oldTab.initialContentId,
                viewModel: oldTab.viewModel
            )
        }

        updateBackgroundDownloadCandidates(matching: [oldId]) { _ in newBookData }

        if selectedBook?.id == oldId {
            selectedBook = newBookData
        }
        if selectedBookForInfo?.id == oldId {
            selectedBookForInfo = newBookData
        }
    }

    private func updateBackgroundDownloadCandidates(
        matching bookIds: Set<Int>,
        using resolver: (Int) -> BooksData?
    ) {
        for i in backgroundDownloadCandidates.indices {
            let oldCandidate = backgroundDownloadCandidates[i]
            guard bookIds.contains(oldCandidate.book.id),
                  let freshBook = resolver(oldCandidate.book.id)
            else { continue }
            backgroundDownloadCandidates[i] = BackgroundDownloadCandidate(
                order: oldCandidate.order,
                book: freshBook,
                contentId: oldCandidate.contentId
            )
        }
    }

    func switchToMode(_ mode: AppMode) {
        currentMode = mode
    }

    func openBook(_ book: BooksData, options: OpenBookOptions = .init()) {
        Task {
            await openBookAsync(book, options: options)
        }
    }

    func closeTab(id: UUID) {
        if let index = openTabs.firstIndex(where: { $0.id == id }) {
            let tab = openTabs[index]
            if activeTabId == id {
                tab.viewModel.saveCurrentState()
            }

            openTabs.remove(at: index)
            if activeTabId == id {
                activeTabId = openTabs.last?.id
                if let nextTabId = activeTabId, let nextTab = openTabs.first(where: { $0.id == nextTabId }) {
                    nextTab.viewModel.annotationEvent = nil
                    nextTab.viewModel.needsScrollRestore = true
                    if selectedBook != nil {
                        selectedBook = nextTab.book
                    }
                    selectedContentId = nextTab.viewModel.currentContentId
                } else {
                    selectedBook = nil
                    selectedContentId = nil
                }
            }

            if openTabs.isEmpty {
                showingTabsList = false
            }
        }
    }

    func closeAllTabs(persistActiveState: Bool = true) {
        if persistActiveState {
            for tab in openTabs where activeTabId == tab.id {
                tab.viewModel.saveCurrentState()
            }
        }
        openTabs.removeAll()
        activeTabId = nil
        selectedBook = nil
        selectedBookForInfo = nil
        selectedContentId = nil
        backgroundDownloadCandidates.removeAll()
        showingTabsList = false
    }

    func clearAllTabs(persistActiveState: Bool = true) {
        cancelActiveDownloads()
        closeAllTabs(persistActiveState: persistActiveState)
        activeIntegrationStates.removeAll()
        singleDownloadOrders.removeAll()
        pendingAutoOpenDownloadIds.removeAll()
    }

    func selectTab(id: UUID) {
        guard activeTabId != id else { return }
        pendingAutoOpenDownloadIds.removeAll()
        if let activeId = activeTabId, let currentTab = openTabs.first(where: { $0.id == activeId }) {
            currentTab.viewModel.saveCurrentState()
        }
        activeTabId = id
        if let nextTab = openTabs.first(where: { $0.id == id }) {
            nextTab.viewModel.annotationEvent = nil
            nextTab.viewModel.needsScrollRestore = true
            selectedBook = nextTab.book
            selectedContentId = nextTab.viewModel.currentContentId
        }
    }

    func confirmPendingBookIntegration(state: BundleArchiveDownloadProgressState) {
        guard let pendingData = state.pendingData else { return }

        switch pendingData {
        case .bulk:
            handleBulkIntegration(state: state)
        case let .single(book, initialContentId):
            pendingAutoOpenDownloadIds.insert(state.id)
            handleSingleIntegration(state: state, book: book, initialContentId: initialContentId)
        }
    }

    private func handleBulkIntegration(state: BundleArchiveDownloadProgressState) {
        state.mode = .downloading
        libraryViewModel.startBulkDownload(progressState: state) { [weak self] message in
            self?.activeIntegrationStates.removeAll { $0.id == state.id }
            self?.libraryViewModel.exitSelectionMode()

            if let message {
                self?.alertMessage = AlertMessage(
                    title: String(localized: .Library.downloadBook),
                    message: message
                )
            }
        }
    }

    private func handleSingleIntegration(
        state: BundleArchiveDownloadProgressState,
        book: BooksData,
        initialContentId: Int?
    ) {
        state.mode = .downloading
        state.message = String(localized: .Library.downloadingBookFromServer)
        state.detail = ""
        state.progress = 0

        let callbacks = Self.makeSingleBookCallbacks(for: state, manager: self)
        let task = Task { [weak self] in
            defer { self?.singleIntegrationTasks.removeValue(forKey: state.id) }
            do {
                try await BookMutationEngine.shared.ensureBookIntegrated(book, callbacks: callbacks)

                withAnimation(.easeInOut(duration: 0.15)) {
                    state.progress = 1.0
                }
                await Task.yield()

                guard let self, activeIntegrationStates.contains(where: { $0.id == state.id }) else { return }

                let activate = shouldActivateCompletedDownload(for: state)
                if !activate, selectedBook == nil {
                    recordBackgroundDownload(for: state, book: book, contentId: initialContentId)
                }
                presentReader(
                    book,
                    options: OpenBookOptions(contentId: initialContentId),
                    activate: activate
                )
                removeSingleIntegrationState(state.id)
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    self?.failSingleIntegration(stateId: state.id)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, activeIntegrationStates.contains(where: { $0.id == state.id }) else { return }
                    failSingleIntegration(stateId: state.id)
                    alertMessage = AlertMessage(
                        title: String(localized: .Library.downloadFailed),
                        message: error.localizedDescription
                    )
                }
            }
        }
        singleIntegrationTasks[state.id] = task
    }

    private static func makeSingleBookCallbacks(
        for state: BundleArchiveDownloadProgressState,
        manager: iOSNavigationManager
    ) -> BundleIntegrationCallbacks {
        .init(
            onDownloadProgress: { [weak state] written, total in
                let metrics = DownloadProgressMetrics(written: written, total: total)
                Task { @MainActor [weak state] in
                    guard let state, state.mode == .downloading else { return }
                    state.detail = metrics.detail
                    withAnimation(.linear(duration: 0.15)) {
                        state.progress = metrics.progress
                    }
                }
            },
            onIntegrating: { [weak manager, weak state] in
                guard let manager, let state else { return }
                await manager.completeDownloadBeforeIntegrating(for: state)
            },
            onProgress: { [weak manager, weak state] phase in
                guard let manager, let state else { return }
                await manager.updateProgressPhase(for: state, phase: phase)
            }
        )
    }

    func cancelPendingBookIntegration(state: BundleArchiveDownloadProgressState) {
        if case .bulk = state.pendingData {
            libraryViewModel.exitSelectionMode()
        }
        activeIntegrationStates.removeAll { $0.id == state.id }
        pendingAutoOpenDownloadIds.remove(state.id)
        singleDownloadOrders.removeValue(forKey: state.id)
        activateLatestBackgroundDownloadIfNeeded()
    }

    private func openBookAsync(_ book: BooksData, options: OpenBookOptions) async {
        if AppConfig.isUsingBundleMode,
           !IntegrationCache.shared.isBookIntegrated(book)
        {
            showBookIntegrationConfirmation(for: book, initialContentId: options.contentId)
            return
        }

        presentReader(book, options: options)

        await Task.yield()

        if options.recordHistory {
            HistoryViewModel.shared.addBookToHistory(book.id)
        }
    }

    func showBookIntegrationConfirmation(
        for book: BooksData,
        initialContentId: Int?
    ) {
        // Prevent duplicate confirmation for the same book
        if activeIntegrationStates.contains(where: {
            if case let .single(b, _) = $0.pendingData { return b.id == book.id }
            return false
        }) {
            return
        }

        let state = BundleArchiveDownloadProgressState.makeConfirmation(for: book)
        state.pendingData = .single(book: book, contentId: initialContentId)
        nextSingleDownloadOrder += 1
        singleDownloadOrders[state.id] = nextSingleDownloadOrder
        activeIntegrationStates.append(state)
    }

    func showBulkDownloadConfirmation(books: [BooksData]) {
        // Prevent multiple bulk confirmations
        if activeIntegrationStates.contains(where: {
            if case .bulk = $0.pendingData { return true }
            return false
        }) {
            return
        }

        let totalSize = books.reduce(0 as Int64) { $0 + ($1.compressedDownloadSize ?? 0) }
        var sizeString = ""
        if totalSize > 0 {
            sizeString = totalSize.formattedByteCount
        }

        let message = String(localized: .Library.bulkBookDownloadAlert(books.count))

        let state = BundleArchiveDownloadProgressState(
            title: String(localized: .Library.downloadBook),
            message: message,
            mode: .confirmation,
            totalSizeString: sizeString
        )
        state.pendingData = .bulk(books: books)
        activeIntegrationStates.append(state)
    }

    private func showIntegratingState(for state: BundleArchiveDownloadProgressState) {
        state.transitionToIntegrating()
    }

    private func completeDownloadBeforeIntegrating(for state: BundleArchiveDownloadProgressState) async {
        withAnimation(.linear(duration: 0.15)) {
            state.progress = 1.0
        }
        try? await Task.sleep(for: .milliseconds(450))
        withAnimation(.easeInOut(duration: 0.25)) {
            showIntegratingState(for: state)
        }
    }

    private func updateProgressPhase(for state: BundleArchiveDownloadProgressState, phase: IntegratePhase) {
        withAnimation(.easeInOut(duration: 0.3)) {
            state.updateIntegrationPhase(phase)
        }
    }

    private func presentReader(_ book: BooksData, options: OpenBookOptions, activate: Bool = true) {
        if activate {
            switchToMode(.viewer)
            backgroundDownloadCandidates.removeAll()
            pendingAutoOpenDownloadIds.removeAll()

            if let activeId = activeTabId, let currentTab = openTabs.first(where: { $0.id == activeId }) {
                currentTab.viewModel.saveCurrentState()
            }
        }

        if let existingTabIndex = openTabs.firstIndex(where: { $0.book.id == book.id }) {
            guard activate else { return }
            let updatedTab = openTabs[existingTabIndex]
            activeTabId = updatedTab.id
            updatedTab.viewModel.needsScrollRestore = true
            // Update initialContentId if provided, so the reader can jump to it
            updatedTab.viewModel.recordHistory = updatedTab.viewModel.recordHistory || options.recordHistory
            let keepsExistingSearchHighlight = options.searchEvent == nil
                && (options.contentId == nil || options.contentId == updatedTab.viewModel.currentContentId)
            if let contentId = options.contentId {
                let isSameContent = updatedTab.viewModel.currentContentId == contentId
                if !keepsExistingSearchHighlight {
                    updatedTab.viewModel.searchEvent = options.searchEvent
                }
                updatedTab.viewModel.annotationEvent = options.annotationEvent

                if !isSameContent {
                    updatedTab.viewModel.fetchContentById(contentId)
                }

                openTabs[existingTabIndex] = updatedTab
            } else {
                if !keepsExistingSearchHighlight {
                    updatedTab.viewModel.searchEvent = options.searchEvent
                }
                updatedTab.viewModel.annotationEvent = options.annotationEvent
                openTabs[existingTabIndex] = updatedTab
            }
        } else {
            let viewModel = ReaderViewModel(book: book)
            viewModel.recordHistory = options.recordHistory
            viewModel.searchEvent = options.searchEvent
            viewModel.annotationEvent = options.annotationEvent
            viewModel.loadInitialContent(initialContentId: options.contentId)
            let newTab = ReaderTab(id: UUID(), book: book, initialContentId: options.contentId, viewModel: viewModel)
            openTabs.append(newTab)
            if activate {
                activeTabId = newTab.id
            }
        }

        if activate {
            selectedContentId = options.contentId
            selectedBook = book
        }
    }

    private func shouldActivateCompletedDownload(for state: BundleArchiveDownloadProgressState) -> Bool {
        let hasAutoOpenIntent = isSplitViewActive
            ? pendingAutoOpenDownloadIds.contains(state.id)
            : selectedBook == nil
        guard hasAutoOpenIntent,
              let index = activeIntegrationStates.firstIndex(where: { $0.id == state.id })
        else { return false }
        return !activeIntegrationStates[(index + 1)...].contains { candidate in
            guard case .single = candidate.pendingData else { return false }
            return candidate.mode != .confirmation
        }
    }

    private func recordBackgroundDownload(
        for state: BundleArchiveDownloadProgressState,
        book: BooksData,
        contentId: Int?
    ) {
        guard let order = singleDownloadOrders[state.id] else { return }
        backgroundDownloadCandidates.append(
            BackgroundDownloadCandidate(order: order, book: book, contentId: contentId)
        )
    }

    private func removeSingleIntegrationState(_ stateId: UUID) {
        activeIntegrationStates.removeAll { $0.id == stateId }
        pendingAutoOpenDownloadIds.remove(stateId)
        singleDownloadOrders.removeValue(forKey: stateId)
    }

    private func failSingleIntegration(stateId: UUID) {
        guard activeIntegrationStates.contains(where: { $0.id == stateId }) else { return }
        removeSingleIntegrationState(stateId)
        activateLatestBackgroundDownloadIfNeeded()
    }

    private func activateLatestBackgroundDownloadIfNeeded() {
        guard selectedBook == nil else {
            backgroundDownloadCandidates.removeAll()
            return
        }
        let hasPendingSingleDownload = activeIntegrationStates.contains { state in
            guard case .single = state.pendingData else { return false }
            return state.mode != .confirmation
        }
        guard !hasPendingSingleDownload,
              let candidate = backgroundDownloadCandidates.max(by: { $0.order < $1.order })
        else { return }
        presentReader(
            candidate.book,
            options: OpenBookOptions(contentId: candidate.contentId),
            activate: true
        )
    }

    private func cancelActiveDownloads() {
        for task in singleIntegrationTasks.values {
            task.cancel()
        }
        singleIntegrationTasks.removeAll()
        if libraryViewModel.isBulkDownloading || libraryViewModel.bulkDownloadTask != nil {
            libraryViewModel.cancelBulkDownload()
        } else {
            Task { await BookDownloadManager.shared.cancelAllDownloads() }
        }
    }
}
