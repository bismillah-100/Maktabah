//
//  ObserversLibrary.swift
//  Maktabah
//

import Foundation
import Synchronization

extension LibraryViewModel {
    // MARK: - Observers

    func setupObservers() {
        setupDebouncedStreams()
        observeBookLifecycle(phase: .domainState) { [weak self] event in
            self?.handleBookLifecycleEvent(event)
        }
    }

    private func handleBookLifecycleEvent(_ event: BookLifecycleEvent) {
        switch event {
        case let .integrated(_, _, insertedByCategory):
            #if os(iOS)
            refreshLibraryPresentationAfterMutation()
            if !insertedByCategory.isEmpty {
                checkBookUpdatesPeriodically(force: true)
            }
            #else
            _ = insertedByCategory
            #endif

        case .updated:
            #if os(iOS)
            refreshLibraryPresentationAfterMutation()
            checkBookUpdatesPeriodically(force: true)
            #endif

        case .deleted:
            #if os(iOS)
            refreshLibraryPresentationAfterMutation()
            #endif

        case let .idChanged(oldId, newId, _, _):
            migrateBookId(from: oldId, to: newId)

        case .libraryFolderChanged:
            selectedBookId = nil
            reloadTask.withLock { currentTask in
                if currentTask == nil {
                    currentTask = Task { [weak self] in
                        guard let self, !Task.isCancelled else { return }
                        await refreshLibrary()
                        reloadTask.withLock { $0 = nil }
                    }
                }
            }

        case .bundledDataCleaned:
            selectedBookId = nil
            #if os(iOS)
            refreshLibraryPresentationAfterMutation()
            #else
            applyFilter(filterMode)
            #endif
        }
    }

    private func setupDebouncedStreams() {
        refreshSubject
            .debounce(for: .seconds(0.3), scheduler: RunLoop.main)
            .sink { [weak self] in
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    rootCategories = Array(dataManager.allRootCategories)
                    if viewMode == .author {
                        _authorHierarchy = dataManager.buildAuthorHierarchy()
                        _hasBuiltAuthorHierarchy = true
                    }
                    applyFilter(filterMode)
                }
            }
            .store(in: &cancellables)
    }

    #if os(iOS)
    private func refreshLibraryPresentationAfterMutation() {
        rootCategories = dataManager.allRootCategories
        _hasBuiltAuthorHierarchy = false
        if viewMode == .author {
            _authorHierarchy = dataManager.buildAuthorHierarchy()
            _hasBuiltAuthorHierarchy = true
        }
        selectedBookIds = selectedBookIds.filter { dataManager.booksById[$0] != nil }
        if let selectedId = selectedBookId, dataManager.booksById[selectedId] == nil {
            selectedBookId = nil
        }
        applyFilter(showOnlyDownloaded ? .downloaded : filterMode)
    }
    #endif
}
