//
//  LibrarySearchCoordinator.swift
//  Maktabah
//

import Foundation
import OSLog
import Synchronization

struct LibrarySearchParams {
    var tableToScan: Set<String> = []
    var searchEngine: SearchEngine
    var query: String
    var mode: SearchMode
    var nearDistance: Int = 10
}

struct LibrarySearchCallbacks {
    var onInitialize: @MainActor (Int) -> Void
    var onTableProgress: @MainActor (Int) -> Void
    var onRowProgress: @MainActor (String, String, Int, Int) -> Void
    var completion: @MainActor ([SearchResultItem]) -> Void
    var onComplete: @MainActor () -> Void
}

/// Mengorkestrasi pencarian lintas arsip FTS dan resolusi konten/koneksi pembaca.
final class LibrarySearchCoordinator: Sendable {
    static let shared = LibrarySearchCoordinator()

    private let configProvider: any ConfigurationProviding
    private let catalogStore: LibraryCatalogStore
    private let connectionPool: ArchiveConnectionPool
    private let pageCacheLookup: @Sendable (Int, Int) -> BookContent?

    init(
        configProvider: any ConfigurationProviding = LiveConfigurationProvider(),
        catalogStore: LibraryCatalogStore = .shared,
        connectionPool: ArchiveConnectionPool = .shared,
        pageCacheLookup: (@Sendable (Int, Int) -> BookContent?)? = nil
    ) {
        self.configProvider = configProvider
        self.catalogStore = catalogStore
        self.connectionPool = connectionPool
        self.pageCacheLookup = pageCacheLookup ?? { BookPageCache.shared.get(bookId: $0, contentId: $1) }
    }

    private func createConnections(dbPath: String, count: Int = 4) -> [DBConnectionType] {
        var connections: [DBConnectionType] = []

        guard FileManager.default.fileExists(atPath: dbPath) else {
            Logger.library.error("⚠️ File tidak ditemukan: \(dbPath, privacy: .public)")
            return []
        }

        for i in 0 ..< count {
            do {
                let conn = try SQLiteConnection(dbPath: dbPath)
                connections.append(conn)
            } catch {
                Logger.library.error("⚠️ Connection \(i + 1) gagal untuk \(dbPath, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        return connections
    }

    func getDatabasePath(forArchive archiveId: Int) -> String? {
        configProvider.current.archiveDatabasePath(archiveId: archiveId)
    }

    func fetchSingleContent(archive: String, table: String, rowId: Int) async -> BookContent? {
        guard let archiveId = Int(archive) else { return nil }

        let bookId = table.hasPrefix("b") ? String(table.dropFirst()) : table
        if let bookIdInt = Int(bookId), let cached = pageCacheLookup(bookIdInt, rowId) {
            return cached
        }

        guard let conn = connectionPool.connection(for: archiveId) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            conn.getContent(bkid: bookId, contentId: rowId)
        }.value
    }

    nonisolated func fetchSingleContentAndChapter(
        archive: String,
        table: String,
        rowId: Int
    ) async -> SearchContent {
        guard let archiveId = Int(archive) else { return .init() }

        let bookId = table.hasPrefix("b") ? String(table.dropFirst()) : table
        let cachedContent: BookContent? = if let bookIdInt = Int(bookId) {
            pageCacheLookup(bookIdInt, rowId)
        } else { nil }

        guard let conn = connectionPool.connection(for: archiveId) else {
            return .init(content: cachedContent)
        }

        return .init(content: cachedContent ?? conn.getContent(bkid: bookId, contentId: rowId),
                     chapterTitle: conn.getChapterTitle(bkid: bookId, contentId: rowId))
    }

    func getCheckedTables(_ items: [Any]) -> Set<String> {
        var checkedTables = Set<String>()

        func traverse(_ items: [Any]) {
            for item in items {
                if let category = item as? CategoryData {
                    // Jika kategori dicentang, kita tetap harus cek anaknya
                    // (siapa tahu ada user uncheck sebagian anak)
                    traverse(category.children)
                } else if let book = item as? BooksData {
                    if book.isChecked {
                        // Format nama tabel: "b" + id
                        checkedTables.insert("b\(book.id)")
                    }
                }
            }
        }

        traverse(items)
        return checkedTables
    }

    func performSearch(
        params: LibrarySearchParams,
        callbacks: LibrarySearchCallbacks
    ) async {
        await callbacks.onInitialize(1)
        if await FtsMigrationManager.shared.isMigrating {
            await callbacks.onComplete()
            ReusableFunc.showAlert(title: String(localized: .ftsIsMigratingAlert), message: "")
            return
        }

        let searchKeywords = FtsQueryParser.extractKeywords(query: params.query, mode: params.mode)
        guard !searchKeywords.isEmpty else {
            await callbacks.onComplete()
            return
        }

        let allowed = params.tableToScan
        let allowedByArchive = catalogStore.archiveTablesByArchiveId(for: allowed)
        let totalTables = await registerArchivesForSearch(
            allowedByArchive: allowedByArchive,
            searchEngine: params.searchEngine
        )

        if totalTables == 0 || Task.isCancelled {
            await callbacks.onComplete()
            return
        }

        let resumed = await params.searchEngine.checkAndResumeIfNeeded()
        guard !resumed, !Task.isCancelled else { return }

        let options = SearchQueryOptions(
            query: params.query,
            keywords: searchKeywords,
            allowedTables: allowed.isEmpty ? nil : allowed,
            mode: params.mode,
            nearDistance: params.nearDistance
        )

        let engineCallbacks = makeSearchEngineCallbacks(
            callbacks: callbacks,
            totalTables: totalTables,
            allowedTables: allowed
        )

        await params.searchEngine.startSearch(
            options: options,
            callbacks: engineCallbacks
        )
    }

    private func makeSearchEngineCallbacks(
        callbacks: LibrarySearchCallbacks,
        totalTables: Int,
        allowedTables: Set<String>
    ) -> SearchEngineCallbacks {
        let tableProgressState = Mutex<(count: Int, lastEmit: ContinuousClock.Instant?)>((0, nil))
        let resultBuffer = SearchResultBuffer { batch in
            Task { @MainActor in
                callbacks.completion(batch)
            }
        }
        let titlesByBookId = catalogStore.bookTitlesSnapshot(for: allowedTables)

        return SearchEngineCallbacks(
            onInitialize: { _ in
                Task { @MainActor [totalTables] in
                    callbacks.onInitialize(totalTables)
                }
            },
            onTableComplete: { _, _ in
                Self.emitThrottledTableProgress(state: tableProgressState, onTableProgress: callbacks.onTableProgress)
            },
            onRowProgress: { archiveId, tableName, current, total in
                Task { @MainActor in
                    callbacks.onRowProgress(archiveId, tableName, current, total)
                }
            },
            onResult: { tableName, archive, hit in
                let bookId = Int(tableName.dropFirst()) ?? 0
                let bookTitle = titlesByBookId[bookId] ?? ""
                let item = SearchResultItem(
                    archive: archive,
                    tableName: tableName,
                    bookId: hit.rowId,
                    bookTitle: bookTitle,
                    page: hit.page,
                    part: hit.part,
                    attributedText: nil
                )
                resultBuffer.append(item)
            },
            onComplete: {
                resultBuffer.flush()
                let finalCompleted = tableProgressState.withLock { $0.count }
                Task { @MainActor in
                    if finalCompleted > 0 {
                        callbacks.onTableProgress(finalCompleted)
                    }
                    callbacks.onComplete()
                }
            }
        )
    }

    private static func emitThrottledTableProgress(
        state: borrowing Mutex<(count: Int, lastEmit: ContinuousClock.Instant?)>,
        onTableProgress: @escaping @Sendable @MainActor (Int) -> Void
    ) {
        let (shouldEmit, completed) = state.withLock { progress -> (Bool, Int) in
            progress.count += 1
            let now = ContinuousClock.now
            if let last = progress.lastEmit, now - last < .milliseconds(50) {
                return (false, progress.count)
            }
            progress.lastEmit = now
            return (true, progress.count)
        }
        if shouldEmit {
            Task { @MainActor in
                onTableProgress(completed)
            }
        }
    }

    private func registerArchivesForSearch(
        allowedByArchive: [Int: Set<String>],
        searchEngine: SearchEngine
    ) async -> Int {
        var totalTables = 0

        for archiveId in allowedByArchive.keys.sorted() {
            if Task.isCancelled {
                return totalTables
            }

            guard let archiveInfo = catalogStore.archiveInfo(for: archiveId),
                  let dbPath = getDatabasePath(forArchive: archiveId)
            else {
                continue
            }
            let connections = createConnections(dbPath: dbPath, count: 4)

            if connections.isEmpty {
                Logger.library.error("⚠️ Skip archive \(archiveId): Tidak ada koneksi")
                continue
            }

            let allowedForThisArchive = allowedByArchive[archiveId] ?? []
            let relevantTablesForArchive = archiveInfo.tables.filter {
                allowedForThisArchive.contains($0)
            }
            guard !relevantTablesForArchive.isEmpty else { continue }

            totalTables += relevantTablesForArchive.count

            await searchEngine.registerDB(
                archiveId: String(archiveId),
                tables: archiveInfo.tables,
                connections: connections,
                batchSize: 200
            )

            Logger.library.debug("Worker archive \(archiveId): \(relevantTablesForArchive.count) tables")
        }

        return totalTables
    }
}
