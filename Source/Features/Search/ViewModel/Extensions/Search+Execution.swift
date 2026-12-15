//
//  Search+Execution.swift
//  Maktabah
//

import Foundation

extension SearchViewModel {
    // MARK: - Search Execution

    func setSelectedBooks(_ bookIds: Set<Int>) {
        selectedBookIds = bookIds
    }

    func resetAndUpdateQuery() {
        results = []
        SearchHitResolver.shared.clearCache()
        totalTables = 0
        completedTables = 0
        completedRowsInTable = 0
        totalRowsInTable = 0
        #if os(iOS)
        activeQuery = query
        activeSearchMode = searchMode
        activeNearDistance = nearDistance
        #endif
    }

    func startSearch() async {
        if query.isEmpty { return }

        let enginePaused = await searchEngine.currentlyPaused()
        if enginePaused || isPaused {
            await searchEngine.resume()
            isPaused = false
            return
        }

        let engineRunning = await searchEngine.isRunning()
        if engineRunning || isSearching {
            await searchEngine.pause()
            isPaused = true
            return
        }

        isSearching = true
        isPaused = false
        cancelCompletionDismiss()
        resetAndUpdateQuery()

        let tablesToScan = resolveTablesToScan()
        if tablesToScan.isEmpty {
            stopSearch()
            #if os(macOS)
            searchDidComplete.send()
            #endif
            return
        }

        let task = Task.detached(priority: .userInitiated) { [weak self, tablesToScan] in
            guard let self else { return }

            let searchParams = await LibrarySearchParams(
                tableToScan: tablesToScan,
                searchEngine: searchEngine,
                query: query.replacing("،", with: ","),
                mode: searchMode,
                nearDistance: nearDistance
            )
            let searchCallbacks = await makeLibrarySearchCallbacks()

            await LibrarySearchCoordinator.shared.performSearch(
                params: searchParams,
                callbacks: searchCallbacks
            )
        }

        searchWork.withLock { $0 = task }
    }

    func handleSearchCompletion() {
        emitComplete()
        var delay = 0.5
        #if os(macOS)
        delay = 1
        #endif

        let dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, isSearching else { return }
            stopSearch()
            #if os(macOS)
            searchDidComplete.send()
            #endif
        }
        completionDismissTask.withLock { $0 = dismissTask }
    }

    func stopSearch() {
        cancelCompletionDismiss()
        Task { [searchEngine] in
            await searchEngine.stop()
        }
        clearSearchWork()
        isSearching = false
        isPaused = false
    }

    func clearResults() {
        stopSearch()
        results.removeAll()
        SearchHitResolver.shared.clearCache()
        #if os(iOS)
        activeQuery = ""
        #endif
    }

    func removeResults(withIds ids: Set<String>) {
        guard !ids.isEmpty else { return }
        results.removeAll { ids.contains($0.id) }
    }

    func sortResults(by key: SearchSortKey, ascending: Bool) {
        SearchResultsSorter.sort(&results, by: key, ascending: ascending)
    }

    // MARK: - Helpers

    func resolveTablesToScan() -> Set<String> {
        if !selectedBookIds.isEmpty {
            return Set(selectedBookIds.map { "b\($0)" })
        }
        #if os(iOS)
        return LibrarySearchCoordinator.shared.getCheckedTables(displayedCategories)
        #else
        if !targetBookId.isEmpty {
            return [targetBookId]
        }
        return []
        #endif
    }

    func makeLibrarySearchCallbacks() -> LibrarySearchCallbacks {
        LibrarySearchCallbacks(
            onInitialize: { [weak self] total in self?.emitInitialize(total: total) },
            onTableProgress: { [weak self] completed in self?.emitTableProgress(completed: completed) },
            onRowProgress: { [weak self] _, tableName, current, total in
                self?.emitRowProgress(tableName: tableName, current: current, total: total)
            },
            completion: { [weak self] items in self?.emitResults(items: items) },
            onComplete: { [weak self] in self?.handleSearchCompletion() }
        )
    }

    // MARK: - Emits

    func emitInitialize(total: Int) {
        totalTables = total
        completedTables = 0
        #if os(macOS)
        searchDidInitialize.send(total)
        #endif
    }

    func emitTableProgress(completed: Int) {
        completedTables = completed
        #if os(macOS)
        searchProgressDidUpdate.send((completed: completed, totalTables))
        #endif
    }

    func emitRowProgress(tableName: String, current: Int, total: Int) {
        currentTable = tableName
        completedRowsInTable = current
        totalRowsInTable = total
        #if os(macOS)
        rowProgressDidUpdate.send((completed: current, total: total))
        #endif
    }

    func emitResults(items: [SearchResultItem]) {
        guard isSearching, !items.isEmpty else { return }
        results.append(contentsOf: items)
        #if os(macOS)
        searchDidReceiveResult.send()
        #endif
    }

    func emitComplete() {
        completedTables = totalTables
        if totalRowsInTable > 0 {
            completedRowsInTable = totalRowsInTable
        }
        #if os(macOS)
        searchProgressDidUpdate.send((completed: totalTables, total: totalTables))
        #endif
    }
}
