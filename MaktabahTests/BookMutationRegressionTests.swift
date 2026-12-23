//
//  BookMutationRegressionTests.swift
//  MaktabahTests
//

import Foundation
@testable import Maktabah_Debug
import SQLite3
import Synchronization
import Testing

private final class SpyMutationEngine: BookMutationExecuting, @unchecked Sendable {
    var importedBookIds: [Int] = []

    func importOfflineBook(
        sourceURL: URL,
        metadata: BookMetadata?,
        authorRow: AuthorRowInput?
    ) async throws -> BookMutationReceipt {
        let id = metadata?.bkid ?? 0
        importedBookIds.append(id)
        return BookMutationReceipt(
            event: .integrated(bookIds: [id], archiveIds: [metadata?.archive ?? 20]),
            updateResult: BookUpdateResult(bookId: id, catId: metadata?.cat ?? 0, action: .inserted)
        )
    }

    func changeBookId(from oldId: Int, to newId: Int) async throws -> BookMutationReceipt {
        BookMutationReceipt(
            event: .idChanged(oldId: oldId, newId: newId, oldArchiveId: 1, newArchiveId: 1),
            updateResult: nil
        )
    }

    func applyStagedOnlineUpdate(_ stagedUpdate: BookUpdateManager.StagedBookUpdate) async throws -> StagedOnlineApplyReceipt {
        fatalError("Not used")
    }

    func finalizeBatchOnlineUpdates(_ receipts: [StagedOnlineApplyReceipt]) async throws {}

    func deleteBook(_ book: BooksData) async throws -> BookMutationReceipt {
        BookMutationReceipt(
            event: .deleted(bookIds: [book.id], archiveIds: [book.archive], removedFromCatalog: []),
            updateResult: nil
        )
    }
}

private final class StubMutationFileManager: FileManager, @unchecked Sendable {
    let existingPaths: Set<String>
    let writablePaths: Set<String>

    init(existingPaths: Set<String>, writablePaths: Set<String>) {
        self.existingPaths = existingPaths
        self.writablePaths = writablePaths
        super.init()
    }

    override func fileExists(atPath path: String) -> Bool {
        existingPaths.contains(path)
    }

    override func isWritableFile(atPath path: String) -> Bool {
        writablePaths.contains(path)
    }
}

@Suite("Book Mutation Anti-Regression Suite")
struct BookMutationRegressionTests {
    @Test("History migration handles DEL-06 PK collision, preserves zero sync_pending pre-commit, and rolls back losslessly")
    func historyMigrationAndRollbackWithCollision() throws {
        let harness = try TestMaktabahHarness()
        let oldEntry = ReadingEntry(
            bookId: 10,
            lastContentId: 42,
            lastOpenedAt: Date(timeIntervalSince1970: 1000),
            favoritedAt: Date(timeIntervalSince1970: 900),
            positionUpdatedAt: Date(timeIntervalSince1970: 1000),
            updatedAt: Date(timeIntervalSince1970: 1000),
            isFavorite: true,
            ckRecordId: "10"
        )
        let orphanNewEntry = ReadingEntry(
            bookId: 99,
            lastContentId: 7,
            lastOpenedAt: Date(timeIntervalSince1970: 500),
            favoritedAt: nil,
            positionUpdatedAt: Date(timeIntervalSince1970: 500),
            updatedAt: Date(timeIntervalSince1970: 500),
            isFavorite: false,
            ckRecordId: "99"
        )
        try harness.historyManager.upsertEntries([oldEntry, orphanNewEntry], trackPending: false)
        harness.historyManager.saveHistoryOrder([10, 55, 99])

        let rollbackToken = try harness.historyManager.migrateBookIdLocally(from: 10, to: 99)
        #expect(rollbackToken.didMutate == true)
        #expect(rollbackToken.migratedEntry?.bookId == 99)
        #expect(rollbackToken.migratedEntry?.ckRecordId == "99")
        #expect(rollbackToken.migratedEntry?.lastContentId == 42)
        #expect(rollbackToken.migratedEntry?.isFavorite == true)
        #expect(rollbackToken.ckRecordIdsToDelete == ["10"])

        // No sync_pending rows may be written before all 5 local DBs commit
        #expect(harness.historyManager.fetchPendingSync(operation: "upload").isEmpty)
        #expect(harness.historyManager.fetchPendingSync(operation: "delete").isEmpty)

        let afterMigrate = harness.historyManager.loadFromDatabase()
        #expect(afterMigrate.entries.map(\.bookId) == [99])
        #expect(afterMigrate.entries.first?.lastContentId == 42)
        #expect(afterMigrate.historyOrder == [99, 55])

        try harness.historyManager.rollbackBookIdMigration(rollbackToken)
        let afterRollback = harness.historyManager.loadFromDatabase()
        let byId = Dictionary(uniqueKeysWithValues: afterRollback.entries.map { ($0.bookId, $0) })
        #expect(byId[10]?.lastContentId == 42)
        #expect(byId[10]?.ckRecordId == "10")
        #expect(byId[99]?.lastContentId == 7)
        #expect(byId[99]?.ckRecordId == "99")
        #expect(afterRollback.historyOrder == [10, 55, 99])
    }

    @Test("BookCacheInvalidationPlan maps multi-archive batch without cartesian cross-contamination")
    func cacheInvalidationPlanAvoidsCartesianBug() {
        let spy = SpyCacheRecorder()
        let coordinator = spy.makeCoordinator()

        let plan = BookCacheInvalidationPlan(
            archiveChanges: [
                .init(bookId: 10, oldArchiveId: 1, newArchiveId: 2),
                .init(bookId: 20, oldArchiveId: nil, newArchiveId: 3),
            ],
            invalidatedBookIds: [10, 20],
            invalidatedArchiveIds: [1, 2, 3],
            resetAll: false
        )

        coordinator.invalidateSynchronously(plan: plan)
        let snap = spy.snapshot

        #expect(snap.unmarkedIntegrated.count == 1)
        #expect(snap.unmarkedIntegrated.first?.bookId == 10 && snap.unmarkedIntegrated.first?.archiveId == 1)
        #expect(snap.markedIntegrated.count == 2)
        #expect(snap.markedIntegrated.contains { $0.bookId == 10 && $0.archiveId == 2 })
        #expect(snap.markedIntegrated.contains { $0.bookId == 20 && $0.archiveId == 3 })
        #expect(!snap.markedIntegrated.contains { $0.bookId == 10 && $0.archiveId == 3 })
    }

    @Test("ArchiveWriteCoordinator serializes integrate followed by delete instead of deduplicating delete away")
    func writeCoordinatorDoesNotDeduplicateDeleteOntoIntegration() async throws {
        let pool = ArchiveConnectionPool()
        let coordinator = ArchiveWriteCoordinator(connectionPool: pool)
        let timeline = Mutex<[String]>([])

        let integrateTask = Task {
            try await coordinator.runDeduplicatedIntegration(archiveId: 1, bookId: 42) { _ in
                timeline.withLock { $0.append("integrate-start") }
                try await Task.sleep(for: .milliseconds(80))
                timeline.withLock { $0.append("integrate-end") }
            }
        }

        try await Task.sleep(for: .milliseconds(15))

        let deleteTask = Task {
            try await coordinator.withWriteLease(archiveIds: [1], bookIds: [42]) { _ in
                timeline.withLock { $0.append("delete-run") }
            }
        }

        try await integrateTask.value
        try await deleteTask.value

        #expect(timeline.withLock { $0 } == ["integrate-start", "integrate-end", "delete-run"])
    }

    @Test("ArchiveConnectionPool blocks new read connections during active ArchiveWriteLease and resumes after")
    func archiveConnectionPoolBlocksReadDuringWriteLease() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 10, title: "كتاب الفتح", archiveId: 1)

        #expect(harness.connectionPool.connection(for: 1) != nil)

        try await harness.writeCoordinator.withWriteLease(archiveIds: [1], bookIds: [10]) { _ in
            #expect(harness.connectionPool.connection(for: 1) == nil)
        }

        #expect(harness.connectionPool.connection(for: 1) != nil)
    }

    @Test("Parallel harnesses isolate Bundle vs Custom archive paths and IntegrationCache without collisions", arguments: [true, false, true, false])
    func parallelBundleAndCustomModeIsolation(bundleMode: Bool) throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: bundleMode)
        try harness.seedBook(id: 1, title: "كتاب متوازي", archiveId: 1)

        let config = harness.configProvider.current
        #expect(config.isUsingBundleMode == bundleMode)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b1") == true)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1) == [1])
        #expect(harness.databaseManager.checkArchiveAvailability(archiveId: 1) == true)

        if bundleMode {
            harness.integrationCache.markIntegrated(bookId: 1, archiveId: 1)
            #expect(harness.integrationCache.isIntegrated(bookId: 1, archiveId: 1) == true)
        } else {
            #expect(config.mainDatabasePath?.contains("/CustomRoot/Files/main.sqlite") == true)
            #expect(config.archiveDatabasePath(archiveId: 1)?.contains("/CustomRoot/1.sqlite") == true)
        }
    }

    @Test("Isolated DatabaseManager returns nil for missing book and pure tuples for info/author")
    func databaseManagerIsolatedFetchContracts() throws {
        let harness = try TestMaktabahHarness()
        try harness.seedBook(id: 25, title: "كتاب العلم", archiveId: 1, authId: 100)

        #expect(try harness.databaseManager.fetchBook(byId: 999_999) == nil)
        let fetched = try harness.databaseManager.fetchBook(byId: 25)
        #expect(fetched?.book == "كتاب العلم")

        let author = harness.databaseManager.fetchAuthor(byId: 100)
        #expect(author?.nama == "الإمام النووي")

        let info = harness.databaseManager.fetchBooksInfo(bookId: 25)
        #expect(info != nil)
    }

    private func makeReadingEntry(
        bookId: Int,
        contentId: Int,
        timestamp: TimeInterval,
        isFavorite: Bool = false
    ) -> ReadingEntry {
        let date = Date(timeIntervalSince1970: timestamp)
        return ReadingEntry(
            bookId: bookId,
            lastContentId: contentId,
            lastOpenedAt: date,
            favoritedAt: nil,
            positionUpdatedAt: date,
            updatedAt: date,
            isFavorite: isFavorite,
            ckRecordId: String(bookId)
        )
    }

    @Test("E2E 5-DB changeBookId succeeds across 0bok, Archive+FTS, Annotations, Results (with conflict merge), and History")
    func e2eChangeBookIdFiveDbSuccess() async throws {
        let harness = try TestMaktabahHarness()
        try harness.seedBook(id: 10, title: "كتاب الأصول", archiveId: 1)

        try harness.seedAnnotation(bkId: 10, note: "anotasi-10", ckRecordId: "ann-10", lastModified: 111)
        try harness.seedResult(bkId: 10, name: "shared-query", contentId: "1,2", ckRecordId: "res-10-shared", lastModified: 111)
        try harness.seedResult(bkId: 99, name: "shared-query", contentId: "2,3", ckRecordId: "res-99-shared", lastModified: 105)
        try harness.seedResult(bkId: 10, name: "unique-query", contentId: "5", ckRecordId: "res-10-unique", lastModified: 111)

        let history10 = makeReadingEntry(bookId: 10, contentId: 88, timestamp: 1000)
        let history99 = makeReadingEntry(bookId: 99, contentId: 12, timestamp: 500)
        try harness.historyManager.upsertEntries([history10, history99], trackPending: false)
        harness.historyManager.saveHistoryOrder([10, 55, 99])

        let engine = harness.makeMutationEngine()
        let receipt = try await engine.changeBookId(from: 10, to: 99)

        #expect(receipt.event == .idChanged(oldId: 10, newId: 99, oldArchiveId: 1, newArchiveId: 1))
        #expect(try harness.databaseManager.fetchBook(byId: 10) == nil)
        #expect(try harness.databaseManager.fetchBook(byId: 99)?.book == "كتاب الأصول")
        #expect(try harness.tableExists(inArchive: 1, tableName: "b99") == true)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b10") == false)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1) == [99])

        #expect(try harness.annotationRepository.loadAnnotations(bkId: 10).isEmpty)
        #expect(try harness.annotationRepository.loadAnnotations(bkId: 99).map(\.note) == ["anotasi-10"])
        #expect(harness.annotationRepository.fetchPendingSync(operation: "upload") == ["ann-10"])

        let results99 = try harness.resultsHandler.fetchSyncResults(whereClause: "WHERE bkId = 99")
        #expect(results99.count == 2)
        let merged = results99.first { $0.name == "shared-query" }
        #expect(merged?.contentId == "1,2,3")
        #expect(harness.resultsHandler.fetchPendingSync(operation: "delete") == ["res-10-shared"])
        #expect(Set(harness.resultsHandler.fetchPendingSync(operation: "upload")) == ["res-99-shared", "res-10-unique"])

        let loadedHistory = harness.historyManager.loadFromDatabase()
        #expect(loadedHistory.entries.map(\.bookId) == [99])
        #expect(loadedHistory.entries.first?.ckRecordId == "99")
        #expect(loadedHistory.historyOrder == [99, 55])
        #expect(harness.historyManager.fetchPendingSync(operation: "delete") == ["10"])
        #expect(harness.historyManager.fetchPendingSync(operation: "upload") == ["99"])

        let cloud = harness.cloudSpy.snapshot
        #expect(cloud.uploadedAnnotationBookIds == [99])
        #expect(Set(cloud.uploadedResultBookIds) == [99])
        #expect(cloud.deletedHistoryCkIds.contains("10"))
        #expect(cloud.deletedHistoryCkIds.contains("res-10-shared"))
        #expect(cloud.uploadedHistoryEntries.map(\.bookId) == [99])
    }

    @Test("E2E 5-DB changeBookId rolls back cleanly across all DBs with zero sync_pending and zero CloudKit calls on failure")
    func e2eChangeBookIdFailureRollsBackAllFiveDbsLosslessly() async throws {
        struct FailingParticipant: UserDataMigratable {
            let storeName = "failing-step"

            func migrateBookIdLocally(from oldId: Int, to newId: Int) async throws -> UserDataMigrationHandle {
                throw NSError(domain: "TestSagaFailure", code: -99, userInfo: [NSLocalizedDescriptionKey: "Simulated failure"])
            }
        }

        let harness = try TestMaktabahHarness()
        try harness.seedBook(id: 10, title: "كتاب الفروع", archiveId: 1)

        try harness.seedAnnotation(bkId: 10, note: "anotasi-asal", ckRecordId: "ann-10", lastModified: 111)
        try harness.seedResult(bkId: 10, name: "shared-query", contentId: "1,2", ckRecordId: "res-10", lastModified: 111)
        try harness.seedResult(bkId: 99, name: "shared-query", contentId: "8,9", ckRecordId: "res-99", lastModified: 105)

        let history10 = makeReadingEntry(bookId: 10, contentId: 42, timestamp: 1000, isFavorite: true)
        let history99 = makeReadingEntry(bookId: 99, contentId: 7, timestamp: 500)
        try harness.historyManager.upsertEntries([history10, history99], trackPending: false)
        harness.historyManager.saveHistoryOrder([10, 55, 99])

        let engine = harness.makeMutationEngine(extraParticipants: [FailingParticipant()])

        await #expect(throws: NSError.self) {
            _ = try await engine.changeBookId(from: 10, to: 99)
        }

        // Main + Archive + FTS restored
        #expect(try harness.databaseManager.fetchBook(byId: 10)?.book == "كتاب الفروع")
        #expect(try harness.databaseManager.fetchBook(byId: 99) == nil)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b10") == true)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b99") == false)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1) == [10])

        // Annotations restored with exact bkId and lastModified
        let restoredAnns = try harness.annotationRepository.loadAnnotations(bkId: 10)
        #expect(restoredAnns.count == 1)
        #expect(restoredAnns.first?.lastModified == 111)
        #expect(try harness.annotationRepository.loadAnnotations(bkId: 99).isEmpty)

        // Results conflict rows restored cleanly without leaving merged content
        let restoredRes10 = try harness.resultsHandler.fetchSyncResults(whereClause: "WHERE bkId = 10")
        let restoredRes99 = try harness.resultsHandler.fetchSyncResults(whereClause: "WHERE bkId = 99")
        #expect(restoredRes10.first?.contentId == "1,2")
        #expect(restoredRes99.first?.contentId == "8,9")

        // History restored cleanly
        let restoredHistory = harness.historyManager.loadFromDatabase()
        let historyById = Dictionary(uniqueKeysWithValues: restoredHistory.entries.map { ($0.bookId, $0) })
        #expect(historyById[10]?.lastContentId == 42)
        #expect(historyById[99]?.lastContentId == 7)
        #expect(restoredHistory.historyOrder == [10, 55, 99])

        // Zero sync_pending and zero CloudKit calls across all stores
        #expect(harness.annotationRepository.fetchPendingSync(operation: "upload").isEmpty)
        #expect(harness.annotationRepository.fetchPendingSync(operation: "delete").isEmpty)
        #expect(harness.resultsHandler.fetchPendingSync(operation: "upload").isEmpty)
        #expect(harness.resultsHandler.fetchPendingSync(operation: "delete").isEmpty)
        #expect(harness.historyManager.fetchPendingSync(operation: "upload").isEmpty)
        #expect(harness.historyManager.fetchPendingSync(operation: "delete").isEmpty)
        #expect(harness.cloudSpy.totalCloudKitCalls == 0)
    }

    @Test("BookImportViewModel delegates offline import through single BookMutationExecuting call and cleans temp file")
    @MainActor
    func bookImportViewModelDelegatesOfflineImport() async throws {
        let spyEngine = SpyMutationEngine()
        let deps = BookImportDependencies(
            mutationEngine: spyEngine,
            loadMaxIds: { (500, 200) },
            loadCatalogData: { BookImportCatalogSnapshot(categories: [], authors: [], books: []) },
            loadAnnotationCount: { _ in 0 },
            isCoreBook: { _ in false },
            isBookIdTaken: { _ in false }
        )
        let viewModel = BookImportViewModel(dependencies: deps)
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("test_import_\(UUID().uuidString).sqlite")
        try Data("sqlite".utf8).write(to: tempFile)

        viewModel.sqliteURL = tempFile
        viewModel.importMode = 0
        viewModel.customBookIdText = "777"
        viewModel.bookName = "كتاب جديد"
        viewModel.categoryId = 1
        viewModel.archiveId = 5
        viewModel.selectedAuthorId = 100

        let result = await viewModel.performImport()
        if case let .success(receipt) = result {
            #expect(receipt.updateResult?.bookId == 777)
        } else {
            Issue.record("Expected import success")
        }

        #expect(spyEngine.importedBookIds == [777])
        #expect(viewModel.sqliteURL == nil)
        #expect(FileManager.default.fileExists(atPath: tempFile.path) == false)
    }

    @Test("ArchiveSQLiteEngine preserves plaintext download cache on copy failure so retry produces valid FTS + Zstd data")
    func archiveSQLiteEnginePreservesPlaintextSourceOnCopyFailureAndRetriesCleanly() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let sourceURL = try harness.makeSourceBookSQLite(bookId: 42, nassText: "باب الطهارة والوضوء")
        let archiveURL = harness.archiveURLRoot.appendingPathComponent("1.sqlite")
        let ftsURL = harness.archiveURLRoot.appendingPathComponent("1_fts.sqlite")

        // Create empty FTS DB and an archive DB with a VIEW blocking table copy for b42
        try TestMaktabahHarness.withSQLite(at: archiveURL) { db in
            try TestMaktabahHarness.exec(db, "CREATE VIEW \"b42\" AS SELECT 1;")
        }
        try TestMaktabahHarness.withSQLite(at: ftsURL) { _ in }

        // First attempt fails during table copy AFTER FTS build (`DROP TABLE` fails on VIEW)
        await #expect(throws: Error.self) {
            try await harness.writeCoordinator.runDeduplicatedIntegration(archiveId: 1, bookId: 42) { lease in
                try await harness.archiveEngine.integrateDownloadedBook(
                    bookId: 42,
                    archiveId: 1,
                    sourceURL: sourceURL,
                    lease: lease
                )
            }
        }

        // Source download cache MUST stay plaintext SQLITE_TEXT (SQLITE_TEXT == 3)
        #expect(try harness.nassColumnType(at: sourceURL, bookId: 42) == 3)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b42") == false)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1).isEmpty)

        // Remove blocking view; retry succeeds cleanly: archive table compressed to BLOB (SQLITE_BLOB == 4) & FTS indexed
        try TestMaktabahHarness.withSQLite(at: archiveURL) { db in
            try TestMaktabahHarness.exec(db, "DROP VIEW \"b42\";")
        }
        try await harness.writeCoordinator.runDeduplicatedIntegration(archiveId: 1, bookId: 42) { lease in
            try await harness.archiveEngine.integrateDownloadedBook(
                bookId: 42,
                archiveId: 1,
                sourceURL: sourceURL,
                lease: lease
            )
        }

        #expect(try harness.nassColumnType(at: sourceURL, bookId: 42) == 3)
        #expect(try harness.nassColumnType(at: archiveURL, bookId: 42) == 4)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b42") == true)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1) == [42])
    }

    @Test("BookMutationEngine serializes concurrent integrate followed by delete without deduplicating delete")
    func bookMutationEngineSerializesIntegrateThenDelete() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        _ = try harness.makeSourceBookSQLite(bookId: 88, nassText: "نص الكتاب للتجربة")
        try harness.seedBook(id: 88, title: "كتاب التتابع", archiveId: 1)
        // Drop seeded b88/t88 & FTS first so 0bok has 88 while archive needs real integration
        try await harness.writeCoordinator.withWriteLease(archiveIds: [1], bookIds: [88]) { lease in
            try harness.archiveEngine.removeBookTables(bookId: 88, archiveId: 1, markVacuum: false, lease: lease)
        }

        let engine = harness.makeMutationEngine()
        let book = BooksData(id: 88, book: "كتاب التتابع", archive: 1, muallif: 100)

        let integrateTask = Task {
            try await engine.ensureBookIntegrated(book, callbacks: .init())
        }
        let deleteTask = Task {
            try await Task.sleep(for: .milliseconds(5))
            _ = try await engine.deleteBook(book)
        }

        try await integrateTask.value
        try await deleteTask.value

        #expect(try harness.tableExists(inArchive: 1, tableName: "b88") == false)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1).isEmpty)
        #expect(engine.hasPendingVacuum == true)
    }

    @Test("ArchiveSQLiteEngine cleans old archive tables and FTS rows when moving book across archives")
    func archiveSQLiteEngineCleansOldArchiveOnCrossArchiveMove() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 50, title: "كتاب النقل", archiveId: 1)
        let stagingSource = try harness.makeSourceBookSQLite(bookId: 50, nassText: "محتوى محدث في أرشيف جديد")

        try await harness.writeCoordinator.withWriteLease(archiveIds: [1, 2], bookIds: [50]) { lease in
            try harness.archiveEngine.upsertStagedBook(
                ArchiveSQLiteEngine.StagedBookUpsertRequest(
                    bookId: 50,
                    archiveId: 2,
                    oldArchiveId: 1,
                    downloadedBookURL: stagingSource,
                    ftsSourceURL: stagingSource
                ),
                lease: lease
            )
        }

        #expect(try harness.tableExists(inArchive: 1, tableName: "b50") == false)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1).isEmpty)
        #expect(try harness.tableExists(inArchive: 2, tableName: "b50") == true)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 2) == [50])
        #expect(harness.archiveEngine.pendingVacuumArchiveIdsSnapshot() == [1])
    }

    @Test("ArchiveSQLiteEngine rolls back b/t table renames when FTS update fails mid-rename")
    func archiveSQLiteEngineRollsBackDataTablesWhenFtsRenameFails() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 10, title: "كتاب التراجع", archiveId: 1)

        // Corrupt 1_fts.sqlite by replacing it with a non-SQLite directory so FTS step throws
        let ftsURL = harness.archiveURLRoot.appendingPathComponent("1_fts.sqlite")
        try FileManager.default.removeItem(at: ftsURL)
        try FileManager.default.createDirectory(at: ftsURL, withIntermediateDirectories: true)

        await #expect(throws: Error.self) {
            try await harness.writeCoordinator.withWriteLease(archiveIds: [1], bookIds: [10, 99]) { lease in
                try harness.archiveEngine.renameBookId(from: 10, to: 99, archiveId: 1, lease: lease)
            }
        }

        // Data tables MUST be rolled back to b10 / t10 synchronously
        #expect(try harness.tableExists(inArchive: 1, tableName: "b10") == true)
        #expect(try harness.tableExists(inArchive: 1, tableName: "t10") == true)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b99") == false)
        #expect(try harness.tableExists(inArchive: 1, tableName: "t99") == false)
    }

    @Test("BookLifecycleBus delivers MainActor cache invalidation -> domainState -> presentation in deterministic order")
    @MainActor
    func bookLifecycleBusEnforcesPhaseOrdering() {
        let clearedMainCache = Mutex(false)
        var handlers = BookCacheHandlers.noop
        handlers.clearSearchHitResolver = { clearedMainCache.withLock { $0 = true } }
        let bus = BookLifecycleBus(cacheCoordinator: BookCacheCoordinator(handlers: handlers))
        var log: [String] = []

        let subPres = bus.subscribe(phase: .presentation) { event in
            log.append("presentation:\(event)")
        }
        let subDomain = bus.subscribe(phase: .domainState) { event in
            #expect(clearedMainCache.withLock { $0 } == true)
            log.append("domain:\(event)")
        }
        defer {
            subDomain.cancel()
            subPres.cancel()
        }

        let event = BookLifecycleEvent.integrated(
            bookIds: [77],
            archiveIds: [3],
            insertedByCategory: [1: [77]]
        )

        bus.emit(event)

        // Synchronous ordering within the same runloop turn
        #expect(log == ["domain:\(event)", "presentation:\(event)"])
    }

    @Test("ArchiveSQLiteEngine renames book without TOC, drops stale TOC on replace, and avoids creating missing FTS file")
    func archiveSQLiteEngineHandlesMissingTocAndMissingFtsOnDelete() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 61, title: "كتاب بلا فهرس", archiveId: 1)

        // Replace book 61 with source that has NO t61 table
        let noTocSource = harness.booksURL.appendingPathComponent("61_notoc.sqlite")
        try TestMaktabahHarness.withSQLite(at: noTocSource) { db in
            try TestMaktabahHarness.exec(db, """
            CREATE TABLE "b61" (nass TEXT, part INTEGER, id INTEGER, page INTEGER);
            INSERT INTO "b61" (nass, part, id, page) VALUES ('محتوى بدون فهرس', 1, 1, 1);
            """)
        }

        try await harness.writeCoordinator.withWriteLease(archiveIds: [1], bookIds: [61, 62]) { lease in
            try harness.archiveEngine.upsertStagedBook(
                ArchiveSQLiteEngine.StagedBookUpsertRequest(
                    bookId: 61,
                    archiveId: 1,
                    oldArchiveId: 1,
                    downloadedBookURL: noTocSource,
                    ftsSourceURL: noTocSource
                ),
                lease: lease
            )
            // Stale t61 from initial seed must be dropped
            #expect(try harness.tableExists(inArchive: 1, tableName: "t61") == false)

            // Renaming book 61 without t61 must succeed cleanly
            try harness.archiveEngine.renameBookId(from: 61, to: 62, archiveId: 1, lease: lease)
        }

        #expect(try harness.tableExists(inArchive: 1, tableName: "b62") == true)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b61") == false)

        // Removing archive with missing FTS file must not create an empty 1_fts.sqlite
        let ftsURL = harness.archiveURLRoot.appendingPathComponent("1_fts.sqlite")
        try FileManager.default.removeItem(at: ftsURL)
        try await harness.writeCoordinator.withWriteLease(archiveIds: [1], bookIds: [62]) { lease in
            try harness.archiveEngine.removeBookTables(bookId: 62, archiveId: 1, markVacuum: false, lease: lease)
        }

        #expect(try harness.tableExists(inArchive: 1, tableName: "b62") == false)
        #expect(!FileManager.default.fileExists(atPath: ftsURL.path))
    }

    @Test("ArchiveSQLiteEngine rebuilds oldId in Unified FTS when renameFtsBookEntries fails mid-operation")
    func archiveSQLiteEngineRebuildsOldFtsOnMidRenameFailure() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 10, title: "كتاب فهرسة التراجع", archiveId: 1)

        // Trigger failure only when inserting newId=99 into archive_index (after oldId=10 was deleted)
        let ftsURL = harness.archiveURLRoot.appendingPathComponent("1_fts.sqlite")
        try TestMaktabahHarness.withSQLite(at: ftsURL) { db in
            try TestMaktabahHarness.exec(db, """
            CREATE TRIGGER block_target_99 BEFORE INSERT ON archive_index
            WHEN NEW.book_id = 99
            BEGIN
                SELECT RAISE(ABORT, 'simulated unified fts failure for target 99');
            END;
            """)
        }

        await #expect(throws: Error.self) {
            try await harness.writeCoordinator.withWriteLease(archiveIds: [1], bookIds: [10, 99]) { lease in
                try harness.archiveEngine.renameBookId(from: 10, to: 99, archiveId: 1, lease: lease)
            }
        }

        #expect(try harness.tableExists(inArchive: 1, tableName: "b10") == true)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1) == [10])
    }

    @Test("CatalogSQLiteWriter preserves displaced oNum on rollback and deleteBook skips emission when didMutateDisk is false")
    func catalogWriterPreservesONumAndDeleteGuardBailsOut() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 10, title: "كتاب قديم", archiveId: 1)
        try harness.seedBook(id: 20, title: "كتاب أصلي", archiveId: 1)

        let mainPath = try #require(harness.configProvider.current.mainDatabasePath)
        try TestMaktabahHarness.withSQLite(at: URL(fileURLWithPath: mainPath)) { db in
            try TestMaktabahHarness.exec(db, "UPDATE \"0bok\" SET oNum = 20 WHERE bkid = 20;")
        }

        let token = try harness.catalogWriter.changeBookId(from: 10, to: 20)
        harness.catalogWriter.rollbackChangeBookId(token)

        let restoredONum = try TestMaktabahHarness.withSQLite(at: URL(fileURLWithPath: mainPath)) { db -> Int? in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT oNum FROM \"0bok\" WHERE bkid = 20;", -1, &stmt, nil) == SQLITE_OK,
                  let stmt
            else {
                return nil
            }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL else {
                return nil
            }
            return Int(sqlite3_column_int64(stmt, 0))
        }
        #expect(restoredONum == 20)

        let emittedEvents = Mutex<[BookLifecycleEvent]>([])
        let sub = await MainActor.run {
            harness.lifecycleBus.subscribe(phase: .presentation) { event in
                emittedEvents.withLock { $0.append(event) }
            }
        }
        defer { sub.cancel() }

        let engine = harness.makeMutationEngine()

        // Book 20 has oNum == 20 in Custom mode -> core book guard bails out without mutating disk or emitting events
        let book = BooksData(id: 20, book: "كتاب أصلي", archive: 1, muallif: 100)
        book.oNum = 20
        let receipt = try await engine.deleteBook(book)
        #expect(receipt.event == .deleted(bookIds: [], archiveIds: [], removedFromCatalog: []))
        #expect(emittedEvents.withLock { $0.isEmpty })
        #expect(try harness.tableExists(inArchive: 1, tableName: "b20") == true)
    }

    @Test("ArchiveSQLiteEngine throws instead of swallowing SQLite errors in removeBookTables")
    func archiveSQLiteEnginePropagatesDropErrorsOnRemove() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 71, title: "كتاب محمي", archiveId: 1)

        // Replace t71 with a VIEW so DROP TABLE IF EXISTS t71 fails in SQLite
        let archiveURL = harness.archiveURLRoot.appendingPathComponent("1.sqlite")
        try TestMaktabahHarness.withSQLite(at: archiveURL) { db in
            try TestMaktabahHarness.exec(db, "DROP TABLE \"t71\"; CREATE VIEW \"t71\" AS SELECT 1;")
        }

        await #expect(throws: Error.self) {
            try await harness.writeCoordinator.withWriteLease(archiveIds: [1], bookIds: [71]) { lease in
                try harness.archiveEngine.removeBookTables(bookId: 71, archiveId: 1, markVacuum: false, lease: lease)
            }
        }
    }

    @Test("E2E 5-DB changeBookId rollback restores displaced non-core target book tables and FTS in same archive")
    func e2eChangeBookIdRollbackRestoresDisplacedArchiveAndFtsTables() async throws {
        struct FailingParticipant: UserDataMigratable {
            let storeName = "failing-step"

            func migrateBookIdLocally(from oldId: Int, to newId: Int) async throws -> UserDataMigrationHandle {
                throw NSError(domain: "TestSagaFailure", code: -99)
            }
        }

        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 10, title: "كتاب قديم", archiveId: 1, nassText: "نص الكتاب العاشر")
        try harness.seedBook(id: 20, title: "كتاب مستهدف", archiveId: 1, nassText: "نص الكتاب العشرين")

        let engine = harness.makeMutationEngine(extraParticipants: [FailingParticipant()])

        await #expect(throws: NSError.self) {
            _ = try await engine.changeBookId(from: 10, to: 20)
        }

        #expect(try harness.databaseManager.fetchBook(byId: 10)?.book == "كتاب قديم")
        #expect(try harness.databaseManager.fetchBook(byId: 20)?.book == "كتاب مستهدف")
        #expect(try harness.tableExists(inArchive: 1, tableName: "b10") == true)
        #expect(try harness.tableExists(inArchive: 1, tableName: "b20") == true)
        #expect(try harness.tableExists(inArchive: 1, tableName: "__bak_b20") == false)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 1) == [10, 20])
    }

    @Test("BookMutationEngine production importOfflineBook and deleteBooks handle custom book and unused author end-to-end")
    func bookMutationEngineOfflineImportAndDeleteEndToEnd() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        await harness.catalogStore.loadData()
        let engine = harness.makeMutationEngine()

        let sourceURL = try harness.makeSourceBookSQLite(bookId: 500, nassText: "كتاب مستورد جديد")
        let metadata = BookMetadata(
            bkid: 500,
            cat: 1,
            bk: "الكتاب المستورد",
            archive: 2,
            betaka: nil,
            authno: 901,
            inf: nil,
            tafseerNam: nil,
            bVer: 1,
            link: nil,
            pdfCs: 0
        )
        let authorRow = AuthorRowInput(
            authId: 901,
            auth: "مؤلف مضاف",
            inf: "",
            lng: "",
            higriD: "1440",
            oVer: 1
        )

        let importReceipt = try await engine.importOfflineBook(
            sourceURL: sourceURL,
            metadata: metadata,
            authorRow: authorRow
        )
        #expect(importReceipt.updateResult?.action == .inserted)
        #expect(try harness.databaseManager.fetchBook(byId: 500)?.book == "الكتاب المستورد")
        #expect(try harness.tableExists(inArchive: 2, tableName: "b500") == true)
        #expect(try harness.fetchUnifiedFtsBookIds(archiveId: 2) == [500])
        #expect(harness.catalogStore.getAuthorFromCache(id: 901)?.nama == "مؤلف مضاف")

        let importedBook = try #require(harness.catalogStore.booksById[500])
        let deleteReceipt = try await engine.deleteBook(importedBook)
        if case let .deleted(bookIds, archiveIds, removedFromCatalog) = deleteReceipt.event {
            #expect(bookIds == [500])
            #expect(archiveIds == [2])
            #expect(removedFromCatalog == [500])
        } else {
            Issue.record("Expected .deleted event")
        }

        #expect(try harness.databaseManager.fetchBook(byId: 500) == nil)
        #expect(try harness.tableExists(inArchive: 2, tableName: "b500") == false)
        #expect(harness.catalogStore.booksById[500] == nil)
        #expect(harness.catalogStore.getAuthorFromCache(id: 901) == nil)
    }

    @Test("nonWritableCoreDatabaseFiles detects non-writable files, sidecars, and parent directory in all modes")
    func nonWritableCoreDatabaseFilesChecksSidecarsAndParentDirectory() {
        let directory = "/tmp/maktabah_core_permission_test/Files"
        let mainPath = directory + "/main.sqlite"
        let specialPath = directory + "/special.sqlite"
        let walPath = mainPath + "-wal"

        func makeConfig(isUsingBundleMode: Bool) -> StorageConfiguration {
            StorageConfiguration(
                databaseFilesPath: directory,
                archiveFilesPath: directory,
                bookFilesPath: nil,
                userDataFolderURL: nil,
                isUsingBundleMode: isUsingBundleMode,
                bookIndexURL: nil
            )
        }

        let customConfig = makeConfig(isUsingBundleMode: false)
        let bundleConfig = makeConfig(isUsingBundleMode: true)

        let allWritable = StubMutationFileManager(
            existingPaths: [directory, mainPath, specialPath],
            writablePaths: [directory, mainPath, specialPath]
        )
        #expect(customConfig.nonWritableCoreDatabaseFiles(fileManager: allWritable).isEmpty)

        let mainReadOnly = StubMutationFileManager(
            existingPaths: [directory, mainPath, specialPath],
            writablePaths: [directory, specialPath]
        )
        #expect(customConfig.nonWritableCoreDatabaseFiles(fileManager: mainReadOnly) == ["main.sqlite"])
        #expect(bundleConfig.nonWritableCoreDatabaseFiles(fileManager: mainReadOnly).isEmpty)

        let walReadOnly = StubMutationFileManager(
            existingPaths: [directory, mainPath, specialPath, walPath],
            writablePaths: [directory, mainPath, specialPath]
        )
        #expect(customConfig.nonWritableCoreDatabaseFiles(fileManager: walReadOnly) == ["main.sqlite-wal"])

        let directoryReadOnly = StubMutationFileManager(
            existingPaths: [directory, mainPath, specialPath],
            writablePaths: [mainPath, specialPath]
        )
        #expect(customConfig.nonWritableCoreDatabaseFiles(fileManager: directoryReadOnly) == ["Files/"])
    }

    @Test("nonWritableCoreDatabaseFiles detects archive files and supporting folders")
    func nonWritableCoreDatabaseFilesChecksArchiveFilesAndSupportingFolders() {
        let coreDirectory = "/tmp/maktabah_storage_permission_test/Files"
        let archiveDirectory = "/tmp/maktabah_storage_permission_test"
        let mainPath = coreDirectory + "/main.sqlite"
        let specialPath = coreDirectory + "/special.sqlite"
        let archivePath = archiveDirectory + "/1.sqlite"
        let archiveFtsPath = archiveDirectory + "/20_fts.sqlite"
        let archiveWalPath = archivePath + "-wal"

        let config = StorageConfiguration(
            databaseFilesPath: coreDirectory,
            archiveFilesPath: archiveDirectory,
            bookFilesPath: archiveDirectory + "/Books",
            userDataFolderURL: nil,
            isUsingBundleMode: false,
            bookIndexURL: nil
        )

        let allWritable = StubMutationFileManager(
            existingPaths: [
                coreDirectory, archiveDirectory, mainPath, specialPath, archivePath, archiveFtsPath,
            ],
            writablePaths: [
                coreDirectory, archiveDirectory, mainPath, specialPath, archivePath, archiveFtsPath,
            ]
        )
        #expect(config.nonWritableCoreDatabaseFiles(fileManager: allWritable).isEmpty)

        let archiveFtsReadOnly = StubMutationFileManager(
            existingPaths: [coreDirectory, archiveDirectory, mainPath, specialPath, archivePath, archiveFtsPath],
            writablePaths: [coreDirectory, archiveDirectory, mainPath, specialPath, archivePath]
        )
        #expect(config.nonWritableCoreDatabaseFiles(fileManager: archiveFtsReadOnly) == ["20_fts.sqlite"])

        let archiveWalReadOnly = StubMutationFileManager(
            existingPaths: [coreDirectory, archiveDirectory, mainPath, specialPath, archivePath, archiveWalPath],
            writablePaths: [coreDirectory, archiveDirectory, mainPath, specialPath, archivePath]
        )
        #expect(config.nonWritableCoreDatabaseFiles(fileManager: archiveWalReadOnly) == ["1.sqlite-wal"])
    }

    @Test("nonWritableCoreDatabaseFiles detects Books, Updates, and cache folders")
    func nonWritableCoreDatabaseFilesChecksSupportingFolders() {
        let coreDirectory = "/tmp/maktabah_storage_permission_test/Files"
        let archiveDirectory = "/tmp/maktabah_storage_permission_test"
        let mainPath = coreDirectory + "/main.sqlite"
        let specialPath = coreDirectory + "/special.sqlite"
        let booksPath = archiveDirectory + "/Books"
        let updatesPath = coreDirectory + "/Updates"
        let cachePath = archiveDirectory + "/integration_cache_v2"

        let config = StorageConfiguration(
            databaseFilesPath: coreDirectory,
            archiveFilesPath: archiveDirectory,
            bookFilesPath: booksPath,
            userDataFolderURL: nil,
            isUsingBundleMode: false,
            bookIndexURL: nil
        )

        let booksReadOnly = StubMutationFileManager(
            existingPaths: [coreDirectory, archiveDirectory, booksPath, mainPath, specialPath],
            writablePaths: [coreDirectory, archiveDirectory, mainPath, specialPath]
        )
        #expect(config.nonWritableCoreDatabaseFiles(fileManager: booksReadOnly) == ["Books/"])

        let supportingFoldersReadOnly = StubMutationFileManager(
            existingPaths: [coreDirectory, archiveDirectory, updatesPath, cachePath, mainPath, specialPath],
            writablePaths: [coreDirectory, archiveDirectory, mainPath, specialPath]
        )
        #expect(config.nonWritableCoreDatabaseFiles(fileManager: supportingFoldersReadOnly) == [
            "Updates/",
            "integration_cache_v2/",
        ])
    }

    @Test("nonWritableCoreDatabaseFiles uses explicit bookFilesPath and checks missing folder parent")
    func nonWritableCoreDatabaseFilesUsesExplicitBookFilesPath() {
        let coreDirectory = "/tmp/maktabah_storage_permission_test/Files"
        let archiveDirectory = "/tmp/maktabah_storage_permission_test"
        let mainPath = coreDirectory + "/main.sqlite"
        let specialPath = coreDirectory + "/special.sqlite"
        let explicitBooksPath = "/tmp/maktabah_book_store/CustomBooks"
        let missingParent = "/tmp/maktabah_missing_parent"
        let missingBooksPath = missingParent + "/Books"

        let explicitConfig = StorageConfiguration(
            databaseFilesPath: coreDirectory,
            archiveFilesPath: archiveDirectory,
            bookFilesPath: explicitBooksPath,
            userDataFolderURL: nil,
            isUsingBundleMode: false,
            bookIndexURL: nil
        )

        let explicitBooksReadOnly = StubMutationFileManager(
            existingPaths: [coreDirectory, archiveDirectory, explicitBooksPath, mainPath, specialPath],
            writablePaths: [coreDirectory, archiveDirectory, mainPath, specialPath]
        )
        #expect(explicitConfig.nonWritableCoreDatabaseFiles(fileManager: explicitBooksReadOnly) == ["CustomBooks/"])

        let missingBooksConfig = StorageConfiguration(
            databaseFilesPath: coreDirectory,
            archiveFilesPath: archiveDirectory,
            bookFilesPath: missingBooksPath,
            userDataFolderURL: nil,
            isUsingBundleMode: false,
            bookIndexURL: nil
        )
        let missingBooksParentReadOnly = StubMutationFileManager(
            existingPaths: [coreDirectory, archiveDirectory, missingParent, mainPath, specialPath],
            writablePaths: [coreDirectory, archiveDirectory, mainPath, specialPath]
        )
        #expect(missingBooksConfig.nonWritableCoreDatabaseFiles(fileManager: missingBooksParentReadOnly) == [
            "maktabah_missing_parent/",
        ])

        let provider = StaticConfigurationProvider(current: explicitConfig)
        #expect(provider.bookFilesPath == explicitBooksPath)
        #expect(provider.nonWritableCoreDatabaseFiles(fileManager: explicitBooksReadOnly) == ["CustomBooks/"])
    }

    @Test("nonWritableCoreDatabaseFiles normalizes duplicate directories and handles root or empty paths")
    func nonWritableCoreDatabaseFilesHandlesPathEdgeCases() {
        let coreDirectory = "/tmp/maktabah_edge_path_test/Files"
        let mainPath = coreDirectory + "/main.sqlite"

        let trailingSlashConfig = StorageConfiguration(
            databaseFilesPath: coreDirectory + "/",
            archiveFilesPath: coreDirectory,
            bookFilesPath: nil,
            userDataFolderURL: nil,
            isUsingBundleMode: false,
            bookIndexURL: nil
        )
        let directoryReadOnly = StubMutationFileManager(
            existingPaths: [coreDirectory, mainPath],
            writablePaths: [mainPath]
        )
        #expect(trailingSlashConfig.nonWritableCoreDatabaseFiles(fileManager: directoryReadOnly) == ["Files/"])

        let rootConfig = StorageConfiguration(
            databaseFilesPath: "/",
            archiveFilesPath: nil,
            bookFilesPath: nil,
            userDataFolderURL: nil,
            isUsingBundleMode: false,
            bookIndexURL: nil
        )
        let rootReadOnly = StubMutationFileManager(
            existingPaths: ["/"],
            writablePaths: []
        )
        #expect(rootConfig.nonWritableCoreDatabaseFiles(fileManager: rootReadOnly) == ["/"])

        let emptyPathConfig = StorageConfiguration(
            databaseFilesPath: "",
            archiveFilesPath: "",
            bookFilesPath: "",
            userDataFolderURL: nil,
            isUsingBundleMode: false,
            bookIndexURL: nil
        )
        let emptyPathFileManager = StubMutationFileManager(
            existingPaths: [""],
            writablePaths: []
        )
        #expect(emptyPathConfig.nonWritableCoreDatabaseFiles(fileManager: emptyPathFileManager).isEmpty)
    }

    @Test("formattedNonWritableLocations truncates long permission lists")
    func formattedNonWritableLocationsTruncatesLongLists() {
        #expect(AppConfig.formattedNonWritableLocations(["main.sqlite", "Books/"]) == "main.sqlite, Books/")
        #expect(
            AppConfig.formattedNonWritableLocations(
                ["main.sqlite", "special.sqlite", "1.sqlite", "1_fts.sqlite"],
                limit: 2
            ) == "main.sqlite, special.sqlite … (+2)"
        )
        #expect(
            AppConfig.formattedNonWritableLocations(
                ["main.sqlite", "special.sqlite"],
                limit: 0
            ) == "main.sqlite … (+1)"
        )
    }

    @Test(
        "nonWritableCoreDatabaseFiles detects POSIX read-only main/special sqlite",
        .enabled(if: geteuid() != 0)
    )
    func nonWritableCoreDatabaseFilesRespectsPermissions() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("core_perm_test_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let mainURL = tempDir.appendingPathComponent("main.sqlite")
        let specialURL = tempDir.appendingPathComponent("special.sqlite")
        try Data("main".utf8).write(to: mainURL)
        try Data("special".utf8).write(to: specialURL)

        let customConfig = StorageConfiguration(
            databaseFilesPath: tempDir.path,
            archiveFilesPath: tempDir.path,
            bookFilesPath: nil,
            userDataFolderURL: nil,
            isUsingBundleMode: false,
            bookIndexURL: nil
        )
        let bundleConfig = StorageConfiguration(
            databaseFilesPath: tempDir.path,
            archiveFilesPath: tempDir.path,
            bookFilesPath: nil,
            userDataFolderURL: nil,
            isUsingBundleMode: true,
            bookIndexURL: nil
        )

        #expect(customConfig.nonWritableCoreDatabaseFiles(fileManager: fm).isEmpty)

        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: mainURL.path)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: specialURL.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: mainURL.path)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: specialURL.path)
        }

        #expect(customConfig.nonWritableCoreDatabaseFiles(fileManager: fm) == ["main.sqlite", "special.sqlite"])
        #expect(bundleConfig.nonWritableCoreDatabaseFiles(fileManager: fm).isEmpty)
    }

    @Test("LibraryViewModel blocks opening update/import sheets and shows alert when core databases are non-writable")
    @MainActor
    func libraryViewModelBlocksSheetsWhenCoreDatabasesAreNonWritable() {
        let blockedVM = LibraryViewModel(nonWritableCoreDatabaseFilesProvider: { ["main.sqlite", "special.sqlite"] })
        blockedVM.openBookUpdates()
        #expect(blockedVM.showingUpdateSheet == false)
        #expect(blockedVM.showWritePermissionAlert == true)
        #expect(blockedVM.nonWritableCoreDatabaseFiles == ["main.sqlite", "special.sqlite"])

        blockedVM.showWritePermissionAlert = false
        blockedVM.openBookImport()
        #expect(blockedVM.showingImportSheet == false)
        #expect(blockedVM.showWritePermissionAlert == true)

        let allowedVM = LibraryViewModel(nonWritableCoreDatabaseFilesProvider: { [] })
        allowedVM.openBookUpdates()
        #expect(allowedVM.showingUpdateSheet == true)
        #expect(allowedVM.showWritePermissionAlert == false)

        allowedVM.openBookImport()
        #expect(allowedVM.showingImportSheet == true)
        #expect(allowedVM.showWritePermissionAlert == false)
    }

    @Test("LibraryViewModel clears stale non-writable files after permissions are restored on same instance")
    @MainActor
    func libraryViewModelClearsStaleNonWritableFilesAfterRecovery() {
        let files = Mutex<[String]>(["main.sqlite"])
        let viewModel = LibraryViewModel(nonWritableCoreDatabaseFilesProvider: {
            files.withLock { $0 }
        })

        viewModel.openBookUpdates()
        #expect(viewModel.showingUpdateSheet == false)
        #expect(viewModel.showWritePermissionAlert == true)
        #expect(viewModel.nonWritableCoreDatabaseFiles == ["main.sqlite"])

        viewModel.showWritePermissionAlert = false
        files.withLock { $0 = [] }

        viewModel.openBookUpdates()
        #expect(viewModel.showingUpdateSheet == true)
        #expect(viewModel.showWritePermissionAlert == false)
        #expect(viewModel.nonWritableCoreDatabaseFiles.isEmpty)
    }
}
