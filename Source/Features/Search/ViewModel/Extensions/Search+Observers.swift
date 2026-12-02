//
//  Search+Observers.swift
//  Maktabah
//

import Foundation

extension SearchViewModel {
    // MARK: - Observers

    func setupObservers() {
        #if os(iOS)
        if tracksCatalogHierarchy {
            setupDebouncedFilters()
        }
        #endif
        observeBookLifecycle(phase: .domainState) { [weak self] event in
            self?.handleBookLifecycleEvent(event)
        }
    }

    func notifySearchReload() {
        #if os(iOS)
        guard tracksCatalogHierarchy else { return }
        #endif
        Task { [weak self] in
            #if os(macOS)
            self?.searchNeedsReload.send(())
            #else
            self?.refreshSubject.send(())
            #endif
        }
    }

    private func handleBookLifecycleEvent(_ event: BookLifecycleEvent) {
        switch event {
        case let .deleted(bookIds, _, removedFromCatalog):
            let goneTables = Set(bookIds.compactMap { id -> String? in
                if removedFromCatalog.contains(id) {
                    return BookTableName.prefixedTableName(from: String(id))
                }
                if let book = ldm.booksById[id], !AppConfig.isUsingBundleMode || IntegrationCache.shared.isBookIntegrated(book) {
                    return nil
                }
                return BookTableName.prefixedTableName(from: String(id))
            })
            if !goneTables.isEmpty {
                results.removeAll { goneTables.contains($0.tableName) }
                let goneIds = Set(goneTables.compactMap(BookTableName.bookId(from:)))
                selectedBookIds.subtract(goneIds)
            }
            notifySearchReload()

        case .updated, .integrated:
            notifySearchReload()

        case let .idChanged(oldId, newId, _, _):
            migrateBookId(from: oldId, to: newId)

        case .bundledDataCleaned:
            resetForWorkspaceOrDataReset()

        case .libraryFolderChanged:
            handleLibraryFolderChanged()
        }
    }

    private func resetForWorkspaceOrDataReset() {
        stopSearch()
        results.removeAll()
        selectedBookIds.removeAll()
        query = ""
        targetBookId = ""
        SearchHitResolver.shared.clearCache()
        #if os(iOS)
        updateDisplayedCategories()
        #endif
        notifySearchReload()
    }

    private func handleLibraryFolderChanged() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            stopSearch()
            results.removeAll()
            selectedBookIds.removeAll()
            query = ""
            targetBookId = ""
            SearchHitResolver.shared.clearCache()
            state = .loading
            await ldm.loadData()
            await ldm.buildArchive()
            #if os(iOS)
            updateDisplayedCategories()
            #endif
            state = .loaded
        }
    }
}
