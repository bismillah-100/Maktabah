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

    private var lifecycleSubscription: LifecycleSubscription?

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
        let tabsToClose = openTabs.filter { tab in
            guard bookIds.contains(tab.book.id) else { return false }
            return removedFromCatalog.contains(tab.book.id)
                || (AppConfig.isUsingBundleMode && !IntegrationCache.shared.isBookIntegrated(tab.book))
                || ldm.booksById[tab.book.id] == nil
        }
        for tab in tabsToClose {
            closeTab(id: tab.id)
        }
        if let infoBook = selectedBookForInfo, bookIds.contains(infoBook.id) {
            let infoBookGone = removedFromCatalog.contains(infoBook.id)
                || (AppConfig.isUsingBundleMode && !IntegrationCache.shared.isBookIntegrated(infoBook))
                || ldm.booksById[infoBook.id] == nil
            if infoBookGone {
                selectedBookForInfo = nil
            }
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

        if selectedBook?.id == oldId {
            selectedBook = newBookData
        }
        if selectedBookForInfo?.id == oldId {
            selectedBookForInfo = newBookData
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
                    nextTab.viewModel.searchEvent = nil
                    nextTab.viewModel.needsScrollRestore = true
                    if selectedBook != nil {
                        selectedBook = nextTab.book
                    }
                    selectedContentId = nextTab.viewModel.currentContentId
                } else {
                    selectedBook = nil
                    selectedContentId = nil
                }
            } else if selectedBook?.id == tab.book.id {
                selectedBook = nil
            }

            if openTabs.isEmpty {
                showingTabsList = false
            }
        }
    }

    func clearAllTabs(persistActiveState: Bool = true) {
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
        activeIntegrationStates.removeAll()
        showingTabsList = false
    }

    func selectTab(id: UUID) {
        guard activeTabId != id else { return }
        if let activeId = activeTabId, let currentTab = openTabs.first(where: { $0.id == activeId }) {
            currentTab.viewModel.saveCurrentState()
        }
        activeTabId = id
        if let nextTab = openTabs.first(where: { $0.id == id }) {
            nextTab.viewModel.annotationEvent = nil
            nextTab.viewModel.searchEvent = nil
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

        Task { [weak self] in
            do {
                try await BookMutationEngine.shared.ensureBookIntegrated(
                    book,
                    callbacks: .init(
                        onDownloadProgress: { written, total in
                            let writtenStr = written.formattedByteCount
                            let totalStr = total > 0 ? total.formattedByteCount : ""
                            let progress = total > 0 ? min(1.0, Double(written) / Double(total)) : 0
                            Task { @MainActor in
                                guard state.mode == .downloading else { return }
                                state.detail = total > 0 ? "\(writtenStr) / \(totalStr)" : writtenStr
                                withAnimation(.linear(duration: 0.15)) {
                                    state.progress = progress
                                }
                            }
                        },
                        onIntegrating: { [weak self] in
                            await self?.completeDownloadBeforeIntegrating(for: state)
                        },
                        onProgress: { [weak self] phase in
                            await self?.updateProgressPhase(for: state, phase: phase)
                        }
                    )
                )

                withAnimation(.easeInOut(duration: 0.15)) {
                    state.progress = 1.0
                }
                await Task.yield()

                self?.presentReader(
                    book,
                    options: OpenBookOptions(contentId: initialContentId),
                    activate: self?.shouldActivateCompletedDownload(for: state) ?? false
                )
                self?.activeIntegrationStates.removeAll { $0.id == state.id }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    self?.activeIntegrationStates.removeAll { $0.id == state.id }
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.activeIntegrationStates.removeAll { $0.id == state.id }
                    self?.alertMessage = AlertMessage(
                        title: String(localized: .Library.downloadFailed),
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    func cancelPendingBookIntegration(state: BundleArchiveDownloadProgressState) {
        if case .bulk = state.pendingData {
            libraryViewModel.exitSelectionMode()
        }
        activeIntegrationStates.removeAll { $0.id == state.id }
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
            clearPendingBookIntegration()

            if let activeId = activeTabId, let currentTab = openTabs.first(where: { $0.id == activeId }) {
                currentTab.viewModel.saveCurrentState()
            }
        }

        if let existingTabIndex = openTabs.firstIndex(where: { $0.book.id == book.id }) {
            let updatedTab = openTabs[existingTabIndex]
            if activate {
                activeTabId = updatedTab.id
                updatedTab.viewModel.needsScrollRestore = true
            }
            // Update initialContentId if provided, so the reader can jump to it
            updatedTab.viewModel.recordHistory = updatedTab.viewModel.recordHistory || options.recordHistory
            if let contentId = options.contentId {
                let isSameContent = updatedTab.viewModel.currentContentId == contentId
                updatedTab.viewModel.searchEvent = options.searchEvent
                updatedTab.viewModel.annotationEvent = options.annotationEvent

                if !isSameContent {
                    updatedTab.viewModel.fetchContentById(contentId)
                }

                openTabs[existingTabIndex] = updatedTab
            } else {
                updatedTab.viewModel.searchEvent = options.searchEvent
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
        guard selectedBook == nil else { return false }
        guard let index = activeIntegrationStates.firstIndex(where: { $0.id == state.id }) else { return true }
        return activeIntegrationStates[(index + 1)...].allSatisfy { $0.mode == .confirmation }
    }

    private func clearPendingBookIntegration() {
        activeIntegrationStates.removeAll { $0.mode == .confirmation }
    }
}
