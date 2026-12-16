//
//  Reader+Observers.swift
//  Maktabah
//

import Foundation
import OSLog

extension ReaderViewModel {
    // MARK: - Notification Observers

    func setupNotificationObservers() {
        observeBookLifecycle(phase: .domainState) { [weak self] event in
            self?.handleBookLifecycleEvent(event)
        }

        #if os(iOS)
        annotationCancellable = annotationStore.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.loadAnnotations()
                }
            }
        #endif
    }

    private func handleBookLifecycleEvent(_ event: BookLifecycleEvent) {
        switch event {
        case let .deleted(bookIds, _, removedFromCatalog):
            guard let book = currentBook, bookIds.contains(book.id) else { return }
            let isGone = removedFromCatalog.contains(book.id)
                || (AppConfig.isUsingBundleMode && !IntegrationCache.shared.isBookIntegrated(book))
            if isGone {
                #if os(macOS)
                cleanUpState()
                onPresentationReset?(.clearUI)
                #else
                resetReaderForDeletedOrCleanedBook()
                #endif
            }

        case let .updated(bookIds, _, _), let .integrated(bookIds, _, _):
            guard let id = currentBook?.id, bookIds.contains(id),
                  let freshBook = LibraryCatalogStore.shared.booksById[id]
            else { return }
            if AppConfig.isUsingBundleMode, !IntegrationCache.shared.isBookIntegrated(freshBook) {
                #if os(macOS)
                cleanUpState()
                onPresentationReset?(.clearUI)
                #else
                resetReaderForDeletedOrCleanedBook()
                #endif
                return
            }
            reloadCurrentBookAfterUpdate(freshBook)

        case let .idChanged(oldId, newId, _, _):
            migrateBookId(from: oldId, to: newId)

        case .libraryFolderChanged, .bundledDataCleaned:
            #if os(macOS)
            handleLibraryFolderChanged()
            onPresentationReset?(.fullReset)
            #else
            resetReaderForDeletedOrCleanedBook()
            #endif
        }
    }

    private func reloadCurrentBookAfterUpdate(_ book: BooksData) {
        resetNavigationLimits()
        currentBook = book
        do {
            try bookConnection.connect(archive: book.archive, force: true)
        } catch {
            Logger.reader.error("Failed to reconnect after update: \(error.localizedDescription, privacy: .public)")
        }

        loadTOC(book: book)
        if currentContentId > 0, let content = bookConnection.getContent(bkid: "\(book.id)", contentId: currentContentId) {
            updateContentState(with: content)
        } else {
            loadFromHistory(for: book)
        }
    }

    #if os(iOS)
    private func resetReaderForDeletedOrCleanedBook() {
        resetNavigationLimits()
        currentBook = nil
        contentText = ""
        currentPage = nil
        currentPart = nil
        currentID = nil
        currentContentId = 0
        currentAnnotations = []
        bookConnectionMutex.withLock { $0 = .init() }
    }
    #endif
}
