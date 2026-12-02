//
//  TestMaktabahHarness.swift
//  MaktabahTests
//

import Foundation
@testable import Maktabah_Debug
import SQLite3
import Synchronization
import Testing

final class SpyCloudSyncRecorder: Sendable {
    struct State: Sendable {
        var uploadedAnnotationBookIds: [Int] = []
        var uploadedResultBookIds: [Int] = []
        var deletedHistoryCkIds: [String] = []
        var uploadedHistoryEntries: [ReadingEntry] = []
    }

    private let state = Mutex(State())

    var snapshot: State { state.withLock { $0 } }

    var totalCloudKitCalls: Int {
        state.withLock {
            ($0.uploadedAnnotationBookIds.isEmpty ? 0 : 1)
                + ($0.uploadedResultBookIds.isEmpty ? 0 : 1)
                + ($0.deletedHistoryCkIds.isEmpty ? 0 : 1)
                + ($0.uploadedHistoryEntries.isEmpty ? 0 : 1)
        }
    }

    func recordAnnotations(_ ids: [Int]) {
        state.withLock { $0.uploadedAnnotationBookIds.append(contentsOf: ids) }
    }

    func recordResults(_ ids: [Int]) {
        state.withLock { $0.uploadedResultBookIds.append(contentsOf: ids) }
    }

    func recordHistoryDelete(_ ckIds: [String]) {
        state.withLock { $0.deletedHistoryCkIds.append(contentsOf: ckIds) }
    }

    func recordHistoryUpload(_ entries: [ReadingEntry]) {
        state.withLock { $0.uploadedHistoryEntries.append(contentsOf: entries) }
    }
}

final class SpyCacheRecorder: Sendable {
    struct State: Sendable {
        var markedIntegrated: [(bookId: Int, archiveId: Int)] = []
        var unmarkedIntegrated: [(bookId: Int, archiveId: Int)] = []
        var invalidatedBooks: [Int] = []
        var invalidatedArchives: [Int] = []
        var resetAllCount: Int = 0
    }

    private let state = Mutex(State())
    var snapshot: State { state.withLock { $0 } }

    func makeCoordinator() -> BookCacheCoordinator {
        var handlers = BookCacheHandlers.noop
        handlers.removeBookPageCache = { [weak self] id in self?.state.withLock { $0.invalidatedBooks.append(id) } }
        handlers.removeAllPageCaches = { [weak self] in self?.state.withLock { $0.resetAllCount += 1 } }
        handlers.invalidateArchiveAvailability = { [weak self] id in self?.state.withLock { $0.invalidatedArchives.append(id) } }
        handlers.markIntegrated = { [weak self] b, a in self?.state.withLock { $0.markedIntegrated.append((b, a)) } }
        handlers.unmarkIntegrated = { [weak self] b, a in self?.state.withLock { $0.unmarkedIntegrated.append((b, a)) } }
        return BookCacheCoordinator(handlers: handlers)
    }
}

/// Isolated E2E temp-directory harness for parallel Swift Testing suites.
final class TestMaktabahHarness {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    let rootURL: URL
    let filesURL: URL
    let archiveURLRoot: URL
    let booksURL: URL
    let userDataURL: URL
    let configProvider: StaticConfigurationProvider
    let databaseManager: DatabaseManager
    let connectionPool: ArchiveConnectionPool
    let writeCoordinator: ArchiveWriteCoordinator
    let integrationCache: IntegrationCache
    let indexCache: BookDownloadIndexCache
    let catalogStore: LibraryCatalogStore
    let classifier: CoreBookOriginClassifier
    let cacheCoordinator: BookCacheCoordinator
    let lifecycleBus: BookLifecycleBus
    let archiveEngine: ArchiveSQLiteEngine
    let catalogWriter: CatalogSQLiteWriter
    let historyManager: HistoryDatabaseManager
    let annotationRepository: AnnotationRepository
    let annotationStore: AnnotationStore
    let resultsHandler: ResultsHandler
    let cloudSpy = SpyCloudSyncRecorder()
    let cacheSpy = SpyCacheRecorder()

    init(isUsingBundleMode: Bool = false) throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaktabahTest-\(UUID().uuidString)", isDirectory: true)
        archiveURLRoot = isUsingBundleMode
            ? rootURL.appendingPathComponent("Caches", isDirectory: true)
            : rootURL.appendingPathComponent("CustomRoot", isDirectory: true)
        filesURL = isUsingBundleMode
            ? archiveURLRoot
            : archiveURLRoot.appendingPathComponent("Files", isDirectory: true)
        booksURL = archiveURLRoot.appendingPathComponent("Books", isDirectory: true)
        userDataURL = rootURL.appendingPathComponent("UserData", isDirectory: true)

        for dir in [filesURL, archiveURLRoot, booksURL, userDataURL] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        configProvider = Self.makeConfigProvider(
            filesURL: filesURL,
            archiveURLRoot: archiveURLRoot,
            booksURL: booksURL,
            userDataURL: userDataURL,
            isUsingBundleMode: isUsingBundleMode
        )

        try Self.seedMainDatabase(at: filesURL.appendingPathComponent("main.sqlite"))
        try Self.seedSpecialDatabase(at: filesURL.appendingPathComponent("special.sqlite"))

        databaseManager = DatabaseManager(configProvider: configProvider, onSetupFailure: nil)
        connectionPool = ArchiveConnectionPool(dependencies: .init(configProvider: configProvider, databaseManager: databaseManager))
        writeCoordinator = ArchiveWriteCoordinator(connectionPool: connectionPool)
        integrationCache = IntegrationCache(configProvider: configProvider)
        indexCache = BookDownloadIndexCache()
        let coordinator = BookCacheCoordinator(connectionPool: connectionPool, databaseManager: databaseManager, integrationCache: integrationCache)
        cacheCoordinator = coordinator
        lifecycleBus = BookLifecycleBus(cacheCoordinator: coordinator)
        let dbMgr = databaseManager
        let localCatalogStore = LibraryCatalogStore(databaseManager: dbMgr, configProvider: configProvider, integrationCache: integrationCache, indexCache: indexCache)
        catalogStore = localCatalogStore
        classifier = Self.makeClassifier(configProvider: configProvider, indexCache: indexCache, databaseManager: dbMgr, catalogStore: localCatalogStore)
        archiveEngine = ArchiveSQLiteEngine(configProvider: configProvider, cacheCoordinator: coordinator, vacuumKey: "PendingVacuumTest-\(UUID().uuidString)", persistVacuumState: false)
        catalogWriter = CatalogSQLiteWriter(configProvider: configProvider, databaseManager: databaseManager)
        historyManager = HistoryDatabaseManager(configProvider: configProvider)
        annotationRepository = AnnotationRepository(onOpenError: nil)
        annotationStore = AnnotationStore(repository: annotationRepository)
        try annotationStore.setup(at: userDataURL, notifyCloudKitReset: false)
        resultsHandler = ResultsHandler()
        try resultsHandler.setupResultDatabase(at: userDataURL, notifyCloudKitReset: false)
    }

    private static func makeConfigProvider(
        filesURL: URL,
        archiveURLRoot: URL,
        booksURL: URL,
        userDataURL: URL,
        isUsingBundleMode: Bool
    ) -> StaticConfigurationProvider {
        StaticConfigurationProvider(
            current: StorageConfiguration(
                databaseFilesPath: filesURL.path,
                archiveFilesPath: archiveURLRoot.path,
                bookFilesPath: booksURL.path,
                userDataFolderURL: userDataURL,
                isUsingBundleMode: isUsingBundleMode,
                bookIndexURL: nil
            )
        )
    }

    private static func makeClassifier(
        configProvider: StaticConfigurationProvider,
        indexCache: BookDownloadIndexCache,
        databaseManager: DatabaseManager,
        catalogStore: LibraryCatalogStore
    ) -> CoreBookOriginClassifier {
        CoreBookOriginClassifier(
            configProvider: configProvider,
            indexCache: indexCache,
            databaseManager: databaseManager,
            catalogBookLookup: { id in
                catalogStore.booksById[id] ?? (try? databaseManager.fetchBook(byId: id))
            }
        )
    }

    deinit {
        annotationStore.disconnect()
        resultsHandler.disconnect()
        historyManager.disconnect()
        connectionPool.closeAll()
        databaseManager.setDatabasesForTesting(db: nil, specialDb: nil)
        try? FileManager.default.removeItem(at: rootURL)
    }

    // MARK: - Schema Seeders (100% matching production physical schema)

    private static func seedMainDatabase(at url: URL) throws {
        try withSQLite(at: url) { db in
            try exec(db, """
            CREATE TABLE "0cat" (id INTEGER PRIMARY KEY, name TEXT, Lvl INTEGER, catord INTEGER);
            CREATE TABLE "0bok" (
                bkid INTEGER PRIMARY KEY, cat INTEGER, bk TEXT, Archive INTEGER,
                betaka TEXT, authno INTEGER, inf TEXT, TafseerNam TEXT, bVer INTEGER, PdfCs INTEGER, oNum INTEGER
            );
            CREATE TABLE v (version TEXT);
            INSERT INTO v (version) VALUES ('1.0-test');
            INSERT INTO "0cat" (id, name, Lvl, catord) VALUES (1, 'الفقه', 0, 1);
            """)
        }
    }

    private static func seedSpecialDatabase(at url: URL) throws {
        try withSQLite(at: url) { db in
            try exec(db, """
            CREATE TABLE Auth (authid INTEGER PRIMARY KEY, auth TEXT, inf TEXT, Lng TEXT, HigriD TEXT, oVer INTEGER, oNum INTEGER);
            CREATE TABLE shorts (Bk TEXT, Ramz TEXT, Nass TEXT);
            INSERT INTO Auth (authid, auth, inf, Lng, HigriD, oVer, oNum) VALUES (100, 'الإمام النووي', '', '', '676', 1, 1);
            """)
        }
    }

    /// Seeds a book in `0bok`, `b{id}`/`t{id}` in `{archiveId}.sqlite`, and Unified FTS in `{archiveId}_fts.sqlite`.
    func seedBook(
        id: Int,
        title: String,
        archiveId: Int = 1,
        catId: Int = 1,
        authId: Int = 100,
        nassText: String = "بسم الله الرحمن الرحيم كتاب الفقه الميسر"
    ) throws {
        let mainURL = filesURL.appendingPathComponent("main.sqlite")
        try Self.withSQLite(at: mainURL) { db in
            let sql = """
            INSERT OR REPLACE INTO "0bok" (bkid, cat, bk, Archive, betaka, authno, inf, bVer)
            VALUES (?, ?, ?, ?, '', ?, '', 1);
            """
            try Self.execute(db, sql) { stmt in
                sqlite3_bind_int64(stmt, 1, Int64(id))
                sqlite3_bind_int64(stmt, 2, Int64(catId))
                sqlite3_bind_text(stmt, 3, title, -1, Self.sqliteTransient)
                sqlite3_bind_int64(stmt, 4, Int64(archiveId))
                sqlite3_bind_int64(stmt, 5, Int64(authId))
            }
        }

        let archiveURL = archiveURLRoot.appendingPathComponent("\(archiveId).sqlite")
        let ftsURL = archiveURLRoot.appendingPathComponent("\(archiveId)_fts.sqlite")

        try Self.withSQLite(at: archiveURL) { db in
            try Self.exec(db, """
            CREATE TABLE IF NOT EXISTS "b\(id)" (nass BLOB, part INTEGER, id INTEGER, page INTEGER);
            CREATE TABLE IF NOT EXISTS "t\(id)" (tit TEXT, lvl INTEGER, sub INTEGER, id INTEGER);
            DELETE FROM "b\(id)";
            DELETE FROM "t\(id)";
            INSERT INTO "t\(id)" (tit, lvl, sub, id) VALUES ('المقدمة', 1, 0, 1);
            """)

            try Self.execute(db, "INSERT INTO \"b\(id)\" (nass, part, id, page) VALUES (?, 1, 1, 1);") { stmt in
                sqlite3_bind_text(stmt, 1, nassText, -1, Self.sqliteTransient)
            }

            try db.safeAttachDatabase(path: ftsURL.path, schema: "fts_db")
            defer { _ = sqlite3_exec(db, "DETACH DATABASE fts_db;", nil, nil, nil) }

            try ArchiveDatabaseTools.appendBookToUnifiedFTS(
                db: db,
                ftsSchema: "fts_db",
                sourceSchema: "main",
                sourceTable: "b\(id)",
                bookId: id,
                isNassCompressed: false
            )
        }
        databaseManager.invalidateArchiveCache(archiveId: archiveId)
    }

    func fetchUnifiedFtsBookIds(archiveId: Int) throws -> Set<Int> {
        let ftsURL = archiveURLRoot.appendingPathComponent("\(archiveId)_fts.sqlite")
        return try Self.withSQLite(at: ftsURL) { db in
            var result = Set<Int>()
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT DISTINCT book_id FROM archive_index;", -1, &stmt, nil) == SQLITE_OK else {
                return result
            }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                result.insert(Int(sqlite3_column_int64(stmt, 0)))
            }
            return result
        }
    }

    func tableExists(inArchive archiveId: Int, tableName: String) throws -> Bool {
        let archiveURL = archiveURLRoot.appendingPathComponent("\(archiveId).sqlite")
        return try Self.withSQLite(at: archiveURL) { db in
            ArchiveDatabaseTools.tableExists(db: db, tableName: tableName)
        }
    }

    @discardableResult
    func seedAnnotation(
        bkId: Int,
        contentId: Int = 1,
        note: String = "catatan uji",
        ckRecordId: String = UUID().uuidString,
        lastModified: Int64 = 100
    ) throws -> Int64 {
        guard let db = annotationRepository._db else {
            throw NSError(domain: "TestMaktabahHarness", code: -10)
        }
        let ann = Annotation(
            id: nil,
            bkId: bkId,
            contentId: contentId,
            range: NSRange(location: 0, length: 4),
            rangeDiacritics: NSRange(location: 0, length: 4),
            colorHex: "#FFFF00",
            type: .highlight,
            note: note,
            createdAt: 100,
            context: "سياق",
            page: 1,
            part: 1,
            tags: [],
            ckRecordId: ckRecordId,
            lastModified: lastModified
        )
        let rowId = try annotationRepository.insertAnnotationRow(ann, into: db)
        annotationStore.clearAllCaches()
        return rowId
    }

    @discardableResult
    func seedResult(
        bkId: Int,
        name: String,
        contentId: String,
        archiveId: Int = 1,
        folderId: Int64? = nil,
        ckRecordId: String = UUID().uuidString,
        lastModified: Int64 = 100
    ) throws -> Int64 {
        guard let db = resultsHandler.db else {
            throw NSError(domain: "TestMaktabahHarness", code: -11)
        }
        try resultsHandler.exec(
            resultsHandler.insertResultSQL,
            parameters: [
                folderId ?? NSNull(),
                name,
                "الفقه",
                archiveId,
                bkId,
                contentId,
                ckRecordId,
                lastModified,
                NSNull(),
                0,
                10,
            ]
        )
        return db.lastInsertRowId()
    }

    func makeParticipants() -> [any UserDataMigratable] {
        [
            AnnotationMigrationParticipant(
                store: annotationStore,
                uploadToCloudKit: { [cloudSpy] annotations in
                    cloudSpy.recordAnnotations(annotations.map(\.bkId))
                }
            ),
            ResultsMigrationParticipant(
                handler: resultsHandler,
                deleteFromCloudKit: { [cloudSpy] ids in
                    cloudSpy.recordHistoryDelete(ids)
                },
                uploadToCloudKit: { [cloudSpy] results in
                    cloudSpy.recordResults(results.map(\.bkId))
                }
            ),
            HistoryMigrationParticipant(
                manager: historyManager,
                deleteFromCloudKit: { [cloudSpy] ids in
                    cloudSpy.recordHistoryDelete(ids)
                },
                uploadToCloudKit: { [cloudSpy] entries in
                    cloudSpy.recordHistoryUpload(entries)
                }
            ),
        ]
    }

    func makeSourceBookSQLite(
        bookId: Int,
        nassText: String = "بسم الله الرحمن الرحيم الفقه الميسر"
    ) throws -> URL {
        let sourceURL = booksURL.appendingPathComponent("\(bookId).sqlite")
        try Self.withSQLite(at: sourceURL) { db in
            try Self.exec(db, """
            CREATE TABLE IF NOT EXISTS "b\(bookId)" (nass TEXT, part INTEGER, id INTEGER, page INTEGER);
            CREATE TABLE IF NOT EXISTS "t\(bookId)" (tit TEXT, lvl INTEGER, sub INTEGER, id INTEGER);
            DELETE FROM "b\(bookId)";
            DELETE FROM "t\(bookId)";
            INSERT INTO "t\(bookId)" (tit, lvl, sub, id) VALUES ('المقدمة', 1, 0, 1);
            """)
            try Self.execute(db, "INSERT INTO \"b\(bookId)\" (nass, part, id, page) VALUES (?, 1, 1, 1);") { stmt in
                sqlite3_bind_text(stmt, 1, nassText, -1, Self.sqliteTransient)
            }
        }
        return sourceURL
    }

    func nassColumnType(at url: URL, bookId: Int) throws -> Int32 {
        try Self.withSQLite(at: url) { db in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT nass FROM \"b\(bookId)\" LIMIT 1;", -1, &stmt, nil) == SQLITE_OK,
                  let stmt
            else {
                throw NSError(domain: "TestMaktabahHarness", code: -20)
            }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else {
                throw NSError(domain: "TestMaktabahHarness", code: -21)
            }
            return sqlite3_column_type(stmt, 0)
        }
    }

    func makeMutationEngine(extraParticipants: [any UserDataMigratable] = []) -> BookMutationEngine {
        BookMutationEngine(
            configProvider: configProvider,
            archiveEngine: archiveEngine,
            catalogWriter: catalogWriter,
            catalogStore: catalogStore,
            databaseManager: databaseManager,
            classifier: classifier,
            writeCoordinator: writeCoordinator,
            cacheCoordinator: cacheCoordinator,
            lifecycleBus: lifecycleBus,
            userDataParticipants: makeParticipants() + extraParticipants,
            downloadBook: { [booksURL] bookId, _, _ in
                booksURL.appendingPathComponent("\(bookId).sqlite")
            },
            ensureAuthor: { _, _ in },
            reloadSpecialConnection: {}
        )
    }

    // MARK: - Low-level SQLite Test Helpers

    static func withSQLite<T>(at url: URL, _ work: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let valid = db else {
            if let db { sqlite3_close_v2(db) }
            throw NSError(domain: "TestMaktabahHarness", code: -1)
        }
        defer { sqlite3_close_v2(valid) }
        return try work(valid)
    }

    static func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NSError(domain: "TestMaktabahHarness", code: -2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    static func execute(_ db: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NSError(domain: "TestMaktabahHarness", code: -3, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NSError(domain: "TestMaktabahHarness", code: -4, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }
}
