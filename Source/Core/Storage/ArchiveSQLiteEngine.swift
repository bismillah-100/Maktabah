//
//  ArchiveSQLiteEngine.swift
//  Maktabah
//

import Foundation
import OSLog
import SQLite3
import Synchronization

// MARK: - IntegratePhase & Errors

/// Fase-fase integrasi yang dilaporkan ke caller melalui callback `onProgress`.
enum IntegratePhase: Sendable {
    /// Sedang membangun indeks FTS dari teks kitab.
    case fts
    /// Sedang menyalin tabel data utama kitab ke archive.
    case data
}

enum BookArchiveIntegrateError: LocalizedError, Sendable {
    case invalidArchiveId(Int)
    case sourceTableMissing(String)
    case fileReplacementFailed(String)

    var errorDescription: String? {
        switch self {
        case let .invalidArchiveId(id):
            "Invalid archive ID: \(id)."
        case let .sourceTableMissing(table):
            "Source table missing: \(table)."
        case let .fileReplacementFailed(reason):
            "Failed to replace database files: \(reason)"
        }
    }
}

/// Consolidated SQLite writer for `{archiveId}.sqlite` and `{archiveId}_fts.sqlite`.
/// All mutating methods require an `ArchiveWriteLease` proving ownership of `ArchiveWriteCoordinator`.
final class ArchiveSQLiteEngine: Sendable {
    static let shared = ArchiveSQLiteEngine()

    private let configProvider: any ConfigurationProviding
    private let cacheCoordinator: BookCacheCoordinator
    private let vacuumKey: String
    private let persistVacuumState: Bool
    private let pendingVacuumArchiveIdsLock: Mutex<Set<Int>>
    private let sqliteTransient = unsafeBitCast(
        OpaquePointer(bitPattern: -1),
        to: sqlite3_destructor_type.self
    )

    init(
        configProvider: any ConfigurationProviding = LiveConfigurationProvider(),
        cacheCoordinator: BookCacheCoordinator = .shared,
        vacuumKey: String = "PendingVacuumArchiveIds",
        persistVacuumState: Bool = true
    ) {
        self.configProvider = configProvider
        self.cacheCoordinator = cacheCoordinator
        self.vacuumKey = vacuumKey
        self.persistVacuumState = persistVacuumState
        let saved = persistVacuumState
            ? (UserDefaults.standard.array(forKey: vacuumKey) as? [Int] ?? [])
            : []
        pendingVacuumArchiveIdsLock = Mutex(Set(saved))
    }

    private var fm: FileManager { .default }

    private func databasePaths(archiveId: Int) -> (archiveDbPath: String?, ftsDbPath: String?) {
        (configProvider.archiveDatabasePath(archiveId: archiveId), configProvider.archiveFtsDatabasePath(archiveId: archiveId))
    }

    private func requiredDatabasePaths(archiveId: Int) -> (archiveDbPath: String, ftsDbPath: String)? {
        let paths = databasePaths(archiveId: archiveId)
        guard let archiveDbPath = paths.archiveDbPath, let ftsDbPath = paths.ftsDbPath else {
            return nil
        }
        return (archiveDbPath, ftsDbPath)
    }

    // MARK: - Read-only Integration Inspection

    func isBookIntegratedOnDisk(archiveId: Int, bookId: Int) -> Bool {
        guard archiveId > 0,
              let (archiveDbPath, ftsDbPath) = requiredDatabasePaths(archiveId: archiveId),
              fm.isNonEmptyFile(atPath: archiveDbPath),
              fm.isNonEmptyFile(atPath: ftsDbPath)
        else {
            return false
        }

        let bookTable = "b\(bookId)"
        let ftsTable = "\(bookTable)_fts"
        guard let archiveDb = try? openReadOnlyDatabase(path: archiveDbPath),
              let ftsDb = try? openReadOnlyDatabase(path: ftsDbPath)
        else {
            return false
        }
        defer {
            sqlite3_close(archiveDb)
            sqlite3_close(ftsDb)
        }

        let hasBook = ArchiveDatabaseTools.tableExists(db: archiveDb, tableName: bookTable)
        let hasFts = isBookIndexedInUnifiedFts(db: ftsDb, bookId: bookId)
            || ArchiveDatabaseTools.tableExists(db: ftsDb, tableName: ftsTable)
        return hasBook && hasFts
    }

    func sourceHasBookTable(sourceURL: URL, bookId: Int) -> Bool {
        guard FileManager.default.isNonEmptyFile(atPath: sourceURL.path),
              let db = try? openReadOnlyDatabase(path: sourceURL.path)
        else {
            return false
        }
        defer { sqlite3_close(db) }
        return ArchiveDatabaseTools.tableExists(db: db, tableName: "b\(bookId)")
    }

    // MARK: - Pending Vacuum Tracking

    var hasPendingVacuum: Bool {
        pendingVacuumArchiveIdsLock.withLock { !$0.isEmpty }
    }

    func pendingVacuumArchiveIdsSnapshot() -> Set<Int> {
        pendingVacuumArchiveIdsLock.withLock { $0 }
    }

    func markPendingVacuum(archiveId: Int) {
        guard archiveId > 0 else { return }
        let updated = pendingVacuumArchiveIdsLock.withLock { ids -> Set<Int> in
            ids.insert(archiveId)
            return ids
        }
        persistPendingVacuumIds(updated)
    }

    func clearPendingVacuumIds() {
        let cleared = pendingVacuumArchiveIdsLock.withLock { ids -> Set<Int> in
            ids.removeAll()
            return ids
        }
        persistPendingVacuumIds(cleared)
    }

    private func persistPendingVacuumIds(_ ids: Set<Int>) {
        guard persistVacuumState else { return }
        UserDefaults.standard.set(Array(ids), forKey: vacuumKey)
    }

    // MARK: - 1. Bundle Book Integration (Never Modifies Plaintext Cache)

    func integrateDownloadedBook(
        bookId: Int,
        archiveId: Int,
        sourceURL: URL,
        precompressedStagingURL: URL? = nil,
        lease _: ArchiveWriteLease,
        onProgress: (@Sendable (IntegratePhase) async -> Void)? = nil
    ) async throws {
        guard FileManager.default.isNonEmptyFile(atPath: sourceURL.path) else {
            throw ArchiveError.fileNotReadable(path: sourceURL.path)
        }

        await onProgress?(.fts)
        let session = try openArchiveWriteSession(
            bookId: bookId,
            archiveId: archiveId,
            ftsSourceURL: sourceURL
        )
        var isSuccess = false
        let ownStagingURL = precompressedStagingURL == nil
        let compressedStagingURL = precompressedStagingURL ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("stage_zstd_\(bookId)_\(UUID().uuidString).sqlite")
        defer {
            if ownStagingURL {
                FileManager.default.removeDatabaseAndSidecars(at: compressedStagingURL)
            }
            session.cleanup(committed: isSuccess)
        }

        await onProgress?(.data)
        if ownStagingURL {
            try FileManager.default.copyItem(at: sourceURL, to: compressedStagingURL)
            try convertBookDatabase(at: compressedStagingURL, bookId: bookId)
        }

        try session.copyTablesAndCommit(compressedSourceURL: compressedStagingURL)
        isSuccess = true
    }

    // MARK: - 2. Offline / Online Upsert & Cross-Archive Move Cleanup

    struct StagedBookUpsertRequest: Sendable {
        let bookId: Int
        let archiveId: Int
        let oldArchiveId: Int?
        let downloadedBookURL: URL
        let ftsSourceURL: URL
        var isAlreadyCompressed = false
    }

    func upsertStagedBook(
        _ request: StagedBookUpsertRequest,
        lease: ArchiveWriteLease
    ) throws {
        let session = try openArchiveWriteSession(
            bookId: request.bookId,
            archiveId: request.archiveId,
            ftsSourceURL: request.ftsSourceURL
        )
        var isSuccess = false
        let compressedStagingURL = request.downloadedBookURL.deletingLastPathComponent()
            .appendingPathComponent("zstd_\(request.bookId)_\(UUID().uuidString).sqlite")
        defer {
            if !request.isAlreadyCompressed {
                fm.removeDatabaseAndSidecars(at: compressedStagingURL)
            }
            session.cleanup(committed: isSuccess)
        }

        let attachSourceURL: URL
        if request.isAlreadyCompressed {
            attachSourceURL = request.downloadedBookURL
        } else {
            try fm.copyItem(at: request.downloadedBookURL, to: compressedStagingURL)
            try convertBookDatabase(at: compressedStagingURL, bookId: request.bookId)
            attachSourceURL = compressedStagingURL
        }

        try session.copyTablesAndCommit(compressedSourceURL: attachSourceURL)
        isSuccess = true

        if let oldArchiveId = request.oldArchiveId, oldArchiveId > 0, oldArchiveId != request.archiveId {
            try removeBookTables(bookId: request.bookId, archiveId: oldArchiveId, markVacuum: true, lease: lease)
        }
    }

    // MARK: - 3. Delete Book Tables

    func removeBookTables(
        bookId: Int,
        archiveId: Int,
        markVacuum: Bool = true,
        lease _: ArchiveWriteLease
    ) throws {
        guard archiveId >= 0 else { return }
        let (archiveDbPath, ftsDbPath) = databasePaths(archiveId: archiveId)

        let hasArchiveFile = archiveDbPath.map { fm.fileExists(atPath: $0) } ?? false
        let hasFtsFile = ftsDbPath.map { fm.fileExists(atPath: $0) } ?? false
        guard hasArchiveFile || hasFtsFile else {
            return
        }

        cacheCoordinator.closeArchiveConnections(archiveIds: [archiveId])

        let archiveWritePath = try hasArchiveFile ? archiveDbPath.map { try prepareWritableDatabasePath($0) } : nil
        let ftsWritePath = try hasFtsFile ? ftsDbPath.map { try prepareWritableDatabasePath($0) } : nil

        var archiveDb: OpaquePointer?
        var ftsDb: OpaquePointer?
        var isSuccess = false
        defer {
            if let db = archiveDb { sqlite3_close_v2(db) }
            if let db = ftsDb { sqlite3_close_v2(db) }
            if !isSuccess {
                if let writePath = archiveWritePath, let origPath = archiveDbPath {
                    cleanupTempDatabaseFile(writePath: writePath, originalPath: origPath)
                }
                if let writePath = ftsWritePath, let origPath = ftsDbPath {
                    cleanupTempDatabaseFile(writePath: writePath, originalPath: origPath)
                }
            }
        }

        archiveDb = try archiveWritePath.map { try openDatabase(path: $0, enableWAL: false) }
        ftsDb = try ftsWritePath.map { try openDatabase(path: $0, enableWAL: false) }

        try dropTablesForBookRemoval(bookId: bookId, archiveDb: archiveDb, ftsDb: ftsDb)

        if let db = archiveDb, let writePath = archiveWritePath {
            sqlite3_close_v2(db); archiveDb = nil; fm.removeDatabaseSidecars(atPath: writePath)
        }
        if let db = ftsDb, let writePath = ftsWritePath {
            sqlite3_close_v2(db); ftsDb = nil; fm.removeDatabaseSidecars(atPath: writePath)
        }

        try replaceRemovalDatabases(
            archiveWritePath: archiveWritePath,
            archiveDbPath: archiveDbPath,
            ftsWritePath: ftsWritePath,
            ftsDbPath: ftsDbPath
        )

        isSuccess = true
        if markVacuum {
            markPendingVacuum(archiveId: archiveId)
        }
    }

    private func replaceRemovalDatabases(
        archiveWritePath: String?,
        archiveDbPath: String?,
        ftsWritePath: String?,
        ftsDbPath: String?
    ) throws {
        do {
            if let writePath = archiveWritePath, let origPath = archiveDbPath {
                try replaceDatabaseIfNeeded(tempPath: writePath, originalPath: origPath)
            }
            if let writePath = ftsWritePath, let origPath = ftsDbPath {
                try replaceDatabaseIfNeeded(tempPath: writePath, originalPath: origPath)
            }
        } catch {
            Logger.library.error("Error replacing databases during removal: \(error.localizedDescription, privacy: .public)")
            throw BookArchiveIntegrateError.fileReplacementFailed(error.localizedDescription)
        }
    }

    // MARK: - 4. Rename Book ID & Compensating Rollback

    func renameBookId(
        from oldId: Int,
        to newId: Int,
        archiveId: Int,
        lease _: ArchiveWriteLease
    ) throws {
        guard archiveId > 0 else { return }
        let config = configProvider.current
        cacheCoordinator.closeArchiveConnections(archiveIds: [archiveId])

        let archivePath = config.archiveDatabasePath(archiveId: archiveId)
        let ftsPath = config.archiveFtsDatabasePath(archiveId: archiveId)

        if let archivePath {
            try renameArchiveDataTables(archivePath: archivePath, oldId: oldId, newId: newId)
        }

        if let ftsPath {
            do {
                try renameFtsBookEntries(ftsPath: ftsPath, archivePath: archivePath, oldId: oldId, newId: newId)
            } catch {
                rollbackBookIdRenames(archivePath: archivePath, ftsPath: ftsPath, oldId: oldId, newId: newId)
                throw error
            }
        }
    }

    func rollbackRenameBookId(
        from oldId: Int,
        to newId: Int,
        archiveId: Int,
        lease _: ArchiveWriteLease
    ) {
        guard archiveId > 0 else { return }
        let config = configProvider.current
        cacheCoordinator.closeArchiveConnections(archiveIds: [archiveId])

        rollbackBookIdRenames(
            archivePath: config.archiveDatabasePath(archiveId: archiveId),
            ftsPath: config.archiveFtsDatabasePath(archiveId: archiveId),
            oldId: oldId,
            newId: newId
        )
    }

    func cleanupDisplacedBackupTables(
        newId: Int,
        archiveId: Int,
        lease _: ArchiveWriteLease
    ) {
        guard archiveId > 0 else { return }
        let config = configProvider.current
        cacheCoordinator.closeArchiveConnections(archiveIds: [archiveId])

        if let archivePath = config.archiveDatabasePath(archiveId: archiveId),
           FileManager.default.fileExists(atPath: archivePath)
        {
            try? withWritableDatabase(at: archivePath) { db in
                _ = sqlite3_exec(db, "DROP TABLE IF EXISTS \"__bak_b\(newId)\";", nil, nil, nil)
                _ = sqlite3_exec(db, "DROP TABLE IF EXISTS \"__bak_t\(newId)\";", nil, nil, nil)
            }
        }

        if let ftsPath = config.archiveFtsDatabasePath(archiveId: archiveId),
           FileManager.default.fileExists(atPath: ftsPath)
        {
            try? withWritableDatabase(at: ftsPath) { db in
                _ = sqlite3_exec(db, "DROP TABLE IF EXISTS \"__bak_b\(newId)_fts\";", nil, nil, nil)
            }
        }
    }

    // MARK: - 5. Vacuum

    func vacuumArchive(archiveId: Int, lease _: ArchiveWriteLease) {
        guard archiveId > 0 else { return }
        guard let (archiveDbPath, ftsDbPath) = requiredDatabasePaths(archiveId: archiveId)
        else {
            return
        }

        cacheCoordinator.closeArchiveConnections(archiveIds: [archiveId])
        Logger.library.debug("[Vacuum] Attempting archive: \(archiveId)")
        vacuum(path: archiveDbPath)
        vacuum(path: ftsDbPath)
    }

    // MARK: - Staging Table Helpers (Plaintext / Compress-on-Copy)

    func renameTablesIfNeeded(at url: URL, to targetId: Int) throws {
        let db = try openDatabase(path: url.path)
        defer { sqlite3_close_v2(db) }

        let targetBTable = "b\(targetId)"
        let targetTTable = "t\(targetId)"

        let sql = "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE '%_fts%' AND name NOT LIKE '%_zstd%';"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        var bCandidates: [String] = []
        var tCandidates: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let tableName = stmt.columnString(0) else { continue }
            if tableName.hasPrefix("b") {
                bCandidates.append(tableName)
            } else if tableName.hasPrefix("t") {
                tCandidates.append(tableName)
            }
        }

        let existingB = bCandidates.first(where: { $0.dropFirst().allSatisfy(\.isNumber) && !$0.dropFirst().isEmpty })
            ?? bCandidates.first(where: { $0 == "b" }) ?? bCandidates.first
        let existingT = tCandidates.first(where: { $0.dropFirst().allSatisfy(\.isNumber) && !$0.dropFirst().isEmpty })
            ?? tCandidates.first(where: { $0 == "t" }) ?? tCandidates.first

        if let existingB, existingB != targetBTable {
            try exec(db, "ALTER TABLE \"\(existingB)\" RENAME TO \"\(targetBTable)\";")
        }
        if let existingT, existingT != targetTTable {
            try exec(db, "ALTER TABLE \"\(existingT)\" RENAME TO \"\(targetTTable)\";")
        }
    }

    /// Compresses `b{bookId}.nass` in-place ONLY inside a temporary staging SQLite file.
    func convertBookDatabase(at stagingURL: URL, bookId: Int) throws {
        let db = try openDatabase(path: stagingURL.path)
        defer { sqlite3_close_v2(db) }

        let tableName = "b\(bookId)"
        let tempTable = "\(tableName)_zstd"
        let columns = try ArchiveDatabaseTools.loadTableColumns(tableName: tableName, db: db)

        if columns.isEmpty {
            throw sqliteError(db, message: "Tabel \(tableName) tidak ditemukan di file sumber.")
        }

        try ArchiveDatabaseTools.withTransaction(db: db) {
            let cctx = ZSTD_createCCtx()
            defer { ZSTD_freeCCtx(cctx) }
            try exec(db, "DROP TABLE IF EXISTS \(tempTable);")
            let createSQL = ArchiveDatabaseTools.makeCreateTableSQL(tableName: tempTable, columns: columns)
            try exec(db, createSQL)
            try copyRowsCompressingNass(db: db, sourceTable: tableName, targetTable: tempTable, columns: columns, cctx: cctx)
            try exec(db, "DROP TABLE \(tableName);")
            try exec(db, "ALTER TABLE \(tempTable) RENAME TO \(tableName);")
        }
    }

    // MARK: - Private SQLite Implementation

    private final class ArchiveWriteSession: @unchecked Sendable {
        private let engine: ArchiveSQLiteEngine
        private let bookId: Int
        private let archiveDbPath: String
        private let ftsDbPath: String
        private let archiveWritePath: String
        private let ftsWritePath: String
        private var archiveDbPtr: OpaquePointer?
        private var isUnified = false

        init(
            engine: ArchiveSQLiteEngine,
            bookId: Int,
            archiveDbPath: String,
            ftsDbPath: String,
            archiveWritePath: String,
            ftsWritePath: String,
            archiveDb: OpaquePointer,
            isUnified: Bool
        ) {
            self.engine = engine
            self.bookId = bookId
            self.archiveDbPath = archiveDbPath
            self.ftsDbPath = ftsDbPath
            self.archiveWritePath = archiveWritePath
            self.ftsWritePath = ftsWritePath
            archiveDbPtr = archiveDb
            self.isUnified = isUnified
        }

        func copyTablesAndCommit(compressedSourceURL: URL) throws {
            guard let archiveDb = archiveDbPtr else {
                throw ArchiveError.databasePathNotAvailable
            }

            let bookTable = "b\(bookId)"
            let tocTable = "t\(bookId)"

            do {
                try archiveDb.safeAttachDatabase(path: compressedSourceURL.path, schema: "source_db")
                try engine.copyBookAndTocTables(
                    archiveDb: archiveDb,
                    bookTable: bookTable,
                    tocTable: tocTable
                )
            } catch {
                engine.cleanupFtsCompensation(archiveDb: archiveDb, bookId: bookId, isUnified: isUnified)
                throw error
            }

            engine.checkpointAndDetachAll(db: archiveDb, archivePath: archiveWritePath, ftsPath: ftsWritePath)
            sqlite3_close_v2(archiveDb)
            archiveDbPtr = nil

            try engine.replaceDatabaseIfNeeded(tempPath: archiveWritePath, originalPath: archiveDbPath)
            try engine.replaceDatabaseIfNeeded(tempPath: ftsWritePath, originalPath: ftsDbPath)
        }

        func cleanup(committed: Bool) {
            if let db = archiveDbPtr {
                engine.checkpointAndDetachAll(db: db)
                sqlite3_close_v2(db)
                archiveDbPtr = nil
            }
            if !committed {
                engine.cleanupTempDatabaseFile(writePath: archiveWritePath, originalPath: archiveDbPath)
                engine.cleanupTempDatabaseFile(writePath: ftsWritePath, originalPath: ftsDbPath)
            }
        }
    }

    private func openArchiveWriteSession(
        bookId: Int,
        archiveId: Int,
        ftsSourceURL: URL
    ) throws -> ArchiveWriteSession {
        guard archiveId > 0 else { throw BookArchiveIntegrateError.invalidArchiveId(archiveId) }
        guard let (archiveDbPath, ftsDbPath) = requiredDatabasePaths(archiveId: archiveId)
        else {
            throw ArchiveError.databasePathNotAvailable
        }

        cacheCoordinator.closeArchiveConnections(archiveIds: [archiveId])

        let archiveWritePath = try prepareWritableDatabasePath(archiveDbPath)
        let ftsWritePath = try prepareWritableDatabasePath(ftsDbPath)

        var archiveDbPtr: OpaquePointer?
        var handoffSucceeded = false
        defer {
            if !handoffSucceeded {
                if let db = archiveDbPtr {
                    checkpointAndDetachAll(db: db)
                    sqlite3_close_v2(db)
                }
                cleanupTempDatabaseFile(writePath: archiveWritePath, originalPath: archiveDbPath)
                cleanupTempDatabaseFile(writePath: ftsWritePath, originalPath: ftsDbPath)
            }
        }

        let archiveDb = try openDatabase(path: archiveWritePath, enableWAL: false)
        archiveDbPtr = archiveDb

        let bookTable = "b\(bookId)"
        try archiveDb.safeAttachDatabase(path: ftsSourceURL.path, schema: "fts_source_db")
        try archiveDb.safeAttachDatabase(path: ftsWritePath, schema: "fts_db")

        guard ArchiveDatabaseTools.tableExists(db: archiveDb, schemaName: "fts_source_db", tableName: bookTable) else {
            throw BookArchiveIntegrateError.sourceTableMissing(bookTable)
        }

        let isUnified = try buildFtsIndex(
            archiveDb: archiveDb,
            sourceSchema: "fts_source_db",
            bookTable: bookTable,
            bookId: bookId
        )
        try? exec(archiveDb, "DETACH DATABASE fts_source_db;")

        handoffSucceeded = true
        return ArchiveWriteSession(
            engine: self,
            bookId: bookId,
            archiveDbPath: archiveDbPath,
            ftsDbPath: ftsDbPath,
            archiveWritePath: archiveWritePath,
            ftsWritePath: ftsWritePath,
            archiveDb: archiveDb,
            isUnified: isUnified
        )
    }

    private func buildFtsIndex(
        archiveDb: OpaquePointer,
        sourceSchema: String,
        bookTable: String,
        bookId: Int
    ) throws -> Bool {
        let hasUnified = ArchiveDatabaseTools.hasUnifiedFTS(db: archiveDb)
        let hasLegacyFts = ArchiveDatabaseTools.tableExists(db: archiveDb, schemaName: "fts_db", tableName: "\(bookTable)_fts")
        let isUnified = hasUnified || !hasLegacyFts

        if isUnified {
            try ArchiveDatabaseTools.appendBookToUnifiedFTS(
                db: archiveDb,
                ftsSchema: "fts_db",
                sourceSchema: sourceSchema,
                sourceTable: bookTable,
                bookId: bookId,
                isNassCompressed: false
            )
        } else {
            try ArchiveDatabaseTools.buildFTS(
                db: archiveDb,
                ftsSchema: "fts_db",
                ftsTable: "\(bookTable)_fts",
                sourceSchema: sourceSchema,
                sourceTable: bookTable
            )
        }
        return isUnified
    }

    private func cleanupFtsCompensation(archiveDb: OpaquePointer, bookId: Int, isUnified: Bool) {
        if isUnified {
            try? exec(archiveDb, "DELETE FROM fts_db.archive_fts WHERE rowid IN (SELECT rowid FROM fts_db.archive_index WHERE book_id = \(bookId));")
            try? exec(archiveDb, "DELETE FROM fts_db.archive_index WHERE book_id = \(bookId);")
        } else {
            try? exec(archiveDb, "DROP TABLE IF EXISTS fts_db.b\(bookId)_fts;")
        }
    }

    private func copyBookAndTocTables(
        archiveDb: OpaquePointer,
        bookTable: String,
        tocTable: String
    ) throws {
        try ArchiveDatabaseTools.withTransaction(db: archiveDb) {
            try ArchiveDatabaseTools.copyTable(
                db: archiveDb,
                sourceSchema: "source_db",
                tableName: bookTable
            )
            if ArchiveDatabaseTools.tableExists(db: archiveDb, schemaName: "source_db", tableName: tocTable) {
                try ArchiveDatabaseTools.copyTable(
                    db: archiveDb,
                    sourceSchema: "source_db",
                    tableName: tocTable
                )
            } else {
                try exec(archiveDb, "DROP TABLE IF EXISTS \"\(tocTable)\";")
            }
        }
    }

    @discardableResult
    private func withWritableDatabase<T>(
        at originalPath: String,
        _ work: (OpaquePointer) throws -> T
    ) throws -> T {
        let writePath = try prepareWritableDatabasePath(originalPath)
        var isSuccess = false
        var dbPtr: OpaquePointer? = try openDatabase(path: writePath, enableWAL: false)
        defer {
            if let db = dbPtr {
                sqlite3_close_v2(db)
            }
            FileManager.default.removeDatabaseSidecars(atPath: writePath)
            if !isSuccess {
                cleanupTempDatabaseFile(writePath: writePath, originalPath: originalPath)
            }
        }

        guard let db = dbPtr else {
            throw ArchiveError.databasePathNotAvailable
        }
        let result = try work(db)
        sqlite3_close_v2(db)
        dbPtr = nil
        FileManager.default.removeDatabaseSidecars(atPath: writePath)
        try replaceDatabaseIfNeeded(tempPath: writePath, originalPath: originalPath)
        isSuccess = true
        return result
    }

    private func backupExistingTableIfPresent(
        in db: OpaquePointer,
        tableName: String,
        backupName: String
    ) throws {
        try exec(db, "DROP TABLE IF EXISTS \"\(backupName)\";")
        if ArchiveDatabaseTools.tableExists(db: db, tableName: tableName) {
            try exec(db, "ALTER TABLE \"\(tableName)\" RENAME TO \"\(backupName)\";")
        }
    }

    private func restoreBackupTableIfPresent(
        in db: OpaquePointer,
        tableName: String,
        backupName: String
    ) -> Bool {
        guard ArchiveDatabaseTools.tableExists(db: db, tableName: backupName) else {
            return false
        }
        _ = sqlite3_exec(db, "DROP TABLE IF EXISTS \"\(tableName)\";", nil, nil, nil)
        return sqlite3_exec(db, "ALTER TABLE \"\(backupName)\" RENAME TO \"\(tableName)\";", nil, nil, nil) == SQLITE_OK
    }

    private func renameArchiveDataTables(archivePath: String, oldId: Int, newId: Int) throws {
        try withWritableDatabase(at: archivePath) { archiveDb in
            try backupExistingTableIfPresent(in: archiveDb, tableName: "b\(newId)", backupName: "__bak_b\(newId)")
            try backupExistingTableIfPresent(in: archiveDb, tableName: "t\(newId)", backupName: "__bak_t\(newId)")

            let sqlB = "ALTER TABLE \"b\(oldId)\" RENAME TO \"b\(newId)\";"
            guard sqlite3_exec(archiveDb, sqlB, nil, nil, nil) == SQLITE_OK else {
                _ = restoreBackupTableIfPresent(in: archiveDb, tableName: "t\(newId)", backupName: "__bak_t\(newId)")
                _ = restoreBackupTableIfPresent(in: archiveDb, tableName: "b\(newId)", backupName: "__bak_b\(newId)")
                throw NSError(
                    domain: "BookUpdate",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Gagal rename tabel b\(oldId) di archive."]
                )
            }

            if ArchiveDatabaseTools.tableExists(db: archiveDb, tableName: "t\(oldId)") {
                let sqlT = "ALTER TABLE \"t\(oldId)\" RENAME TO \"t\(newId)\";"
                if sqlite3_exec(archiveDb, sqlT, nil, nil, nil) != SQLITE_OK {
                    _ = sqlite3_exec(archiveDb, "ALTER TABLE \"b\(newId)\" RENAME TO \"b\(oldId)\";", nil, nil, nil)
                    _ = restoreBackupTableIfPresent(in: archiveDb, tableName: "t\(newId)", backupName: "__bak_t\(newId)")
                    _ = restoreBackupTableIfPresent(in: archiveDb, tableName: "b\(newId)", backupName: "__bak_b\(newId)")
                    throw NSError(
                        domain: "BookUpdate",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Gagal rename tabel t\(oldId) di archive."]
                    )
                }
            }
        }
    }

    private func renameFtsBookEntries(
        ftsPath: String,
        archivePath: String?,
        oldId: Int,
        newId: Int
    ) throws {
        try withWritableDatabase(at: ftsPath) { ftsDb in
            if ArchiveDatabaseTools.hasUnifiedFTS(db: ftsDb, schemaName: "main") {
                for id in [oldId, newId] {
                    try exec(ftsDb, "DELETE FROM archive_fts WHERE rowid IN (SELECT rowid FROM archive_index WHERE book_id = \(id));")
                    try exec(ftsDb, "DELETE FROM archive_index WHERE book_id = \(id);")
                }
                if let archivePath {
                    try ftsDb.safeAttachDatabase(path: archivePath, schema: "source_db")
                    defer { _ = sqlite3_exec(ftsDb, "DETACH DATABASE source_db;", nil, nil, nil) }
                    try ArchiveDatabaseTools.appendBookToUnifiedFTS(
                        db: ftsDb,
                        ftsSchema: "main",
                        sourceSchema: "source_db",
                        sourceTable: "b\(newId)",
                        bookId: newId,
                        isNassCompressed: true
                    )
                }
            } else {
                try backupExistingTableIfPresent(in: ftsDb, tableName: "b\(newId)_fts", backupName: "__bak_b\(newId)_fts")
                let sqlFTS = "ALTER TABLE \"b\(oldId)_fts\" RENAME TO \"b\(newId)_fts\";"
                guard sqlite3_exec(ftsDb, sqlFTS, nil, nil, nil) == SQLITE_OK else {
                    _ = restoreBackupTableIfPresent(in: ftsDb, tableName: "b\(newId)_fts", backupName: "__bak_b\(newId)_fts")
                    throw NSError(
                        domain: "BookUpdate",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Gagal rename tabel FTS b\(oldId)_fts."]
                    )
                }
            }
        }
    }

    private func rollbackBookIdRenames(
        archivePath: String?,
        ftsPath: String?,
        oldId: Int,
        newId: Int
    ) {
        var restoredDisplacedNewId = false
        if let archivePath {
            try? withWritableDatabase(at: archivePath) { archiveDb in
                if ArchiveDatabaseTools.tableExists(db: archiveDb, tableName: "b\(newId)") {
                    _ = sqlite3_exec(archiveDb, "ALTER TABLE \"b\(newId)\" RENAME TO \"b\(oldId)\";", nil, nil, nil)
                }
                if ArchiveDatabaseTools.tableExists(db: archiveDb, tableName: "t\(newId)") {
                    _ = sqlite3_exec(archiveDb, "ALTER TABLE \"t\(newId)\" RENAME TO \"t\(oldId)\";", nil, nil, nil)
                }
                restoredDisplacedNewId = restoreBackupTableIfPresent(
                    in: archiveDb,
                    tableName: "b\(newId)",
                    backupName: "__bak_b\(newId)"
                )
                _ = restoreBackupTableIfPresent(in: archiveDb, tableName: "t\(newId)", backupName: "__bak_t\(newId)")
            }
        }

        guard let ftsPath, FileManager.default.fileExists(atPath: ftsPath) else { return }

        rollbackFtsBookIdRenames(
            ftsPath: ftsPath,
            archivePath: archivePath,
            oldId: oldId,
            newId: newId,
            restoredDisplacedNewId: restoredDisplacedNewId
        )
    }

    private func rollbackFtsBookIdRenames(
        ftsPath: String,
        archivePath: String?,
        oldId: Int,
        newId: Int,
        restoredDisplacedNewId: Bool
    ) {
        try? withWritableDatabase(at: ftsPath) { ftsDb in
            if ArchiveDatabaseTools.hasUnifiedFTS(db: ftsDb, schemaName: "main") {
                for id in [oldId, newId] {
                    _ = sqlite3_exec(ftsDb, "DELETE FROM archive_fts WHERE rowid IN (SELECT rowid FROM archive_index WHERE book_id = \(id));", nil, nil, nil)
                    _ = sqlite3_exec(ftsDb, "DELETE FROM archive_index WHERE book_id = \(id);", nil, nil, nil)
                }
                if let archivePath {
                    try? ftsDb.safeAttachDatabase(path: archivePath, schema: "source_db")
                    defer { _ = sqlite3_exec(ftsDb, "DETACH DATABASE source_db;", nil, nil, nil) }
                    if ArchiveDatabaseTools.tableExists(db: ftsDb, schemaName: "source_db", tableName: "b\(oldId)") {
                        try? ArchiveDatabaseTools.appendBookToUnifiedFTS(
                            db: ftsDb,
                            ftsSchema: "main",
                            sourceSchema: "source_db",
                            sourceTable: "b\(oldId)",
                            bookId: oldId,
                            isNassCompressed: true
                        )
                    }
                    if restoredDisplacedNewId,
                       ArchiveDatabaseTools.tableExists(db: ftsDb, schemaName: "source_db", tableName: "b\(newId)")
                    {
                        try? ArchiveDatabaseTools.appendBookToUnifiedFTS(
                            db: ftsDb,
                            ftsSchema: "main",
                            sourceSchema: "source_db",
                            sourceTable: "b\(newId)",
                            bookId: newId,
                            isNassCompressed: true
                        )
                    }
                }
            } else {
                if ArchiveDatabaseTools.tableExists(db: ftsDb, tableName: "b\(newId)_fts") {
                    _ = sqlite3_exec(ftsDb, "ALTER TABLE \"b\(newId)_fts\" RENAME TO \"b\(oldId)_fts\";", nil, nil, nil)
                }
                _ = restoreBackupTableIfPresent(in: ftsDb, tableName: "b\(newId)_fts", backupName: "__bak_b\(newId)_fts")
            }
        }
    }

    private func dropTablesForBookRemoval(bookId: Int, archiveDb: OpaquePointer?, ftsDb: OpaquePointer?) throws {
        let bookTable = "b\(bookId)"
        let tocTable = "t\(bookId)"
        let ftsTable = "\(bookTable)_fts"

        if let archiveDb {
            try exec(archiveDb, "DROP TABLE IF EXISTS \(bookTable);")
            try exec(archiveDb, "DROP TABLE IF EXISTS \(tocTable);")
        }
        if let ftsDb {
            try exec(ftsDb, "DROP TABLE IF EXISTS \(ftsTable);")
            if ArchiveDatabaseTools.hasUnifiedFTS(db: ftsDb, schemaName: "main") {
                try exec(ftsDb, "DELETE FROM archive_fts WHERE rowid IN (SELECT rowid FROM archive_index WHERE book_id = \(bookId));")
                try exec(ftsDb, "DELETE FROM archive_index WHERE book_id = \(bookId);")
            }
        }
    }

    private func copyRowsCompressingNass(
        db: OpaquePointer,
        sourceTable: String,
        targetTable: String,
        columns: [ArchiveDatabaseTools.TableColumnInfo],
        cctx: OpaquePointer?
    ) throws {
        let columnNames = columns.map(\.name)
        let selectSQL = "SELECT \(columnNames.joined(separator: ", ")) FROM \(sourceTable);"
        let placeholders = String(repeating: "?, ", count: columnNames.count).dropLast(2)
        let insertSQL = "INSERT INTO \(targetTable) (\(columnNames.joined(separator: ", "))) VALUES (\(placeholders));"

        var selectStmt: OpaquePointer?
        var insertStmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else {
            throw sqliteError(db, message: "Gagal prepare SELECT konversi.")
        }
        defer { sqlite3_finalize(selectStmt) }

        guard sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil) == SQLITE_OK else {
            throw sqliteError(db, message: "Gagal prepare INSERT konversi.")
        }
        defer { sqlite3_finalize(insertStmt) }

        while sqlite3_step(selectStmt) == SQLITE_ROW {
            try autoreleasepool {
                sqlite3_reset(insertStmt)
                for (index, column) in columns.enumerated() {
                    let colIndex = Int32(index)
                    if column.name.lowercased() == "nass" {
                        bindCompressedNass(from: selectStmt, to: insertStmt, colIndex: colIndex, cctx: cctx)
                    } else if let selectStmt, let insertStmt {
                        bindColumnValue(from: selectStmt, to: insertStmt, columnIndex: colIndex)
                    }
                }

                if sqlite3_step(insertStmt) != SQLITE_DONE {
                    throw sqliteError(db, message: "Gagal insert konversi.")
                }
            }
        }
    }

    private func bindCompressedNass(
        from selectStmt: OpaquePointer?,
        to insertStmt: OpaquePointer?,
        colIndex: Int32,
        cctx: OpaquePointer?
    ) {
        if let text = selectStmt?.columnString(colIndex),
           let compressed = ZstdDecompressor.compressData(text, using: cctx)
        {
            _ = compressed.withUnsafeBytes { bytes in
                sqlite3_bind_blob(insertStmt, colIndex + 1, bytes.baseAddress, Int32(compressed.count), sqliteTransient)
            }
        } else {
            sqlite3_bind_null(insertStmt, colIndex + 1)
        }
    }

    private func bindColumnValue(from selectStmt: OpaquePointer, to insertStmt: OpaquePointer, columnIndex: Int32) {
        let type = sqlite3_column_type(selectStmt, columnIndex)
        let bindIndex = columnIndex + 1

        switch type {
        case SQLITE_INTEGER:
            sqlite3_bind_int64(insertStmt, bindIndex, sqlite3_column_int64(selectStmt, columnIndex))
        case SQLITE_FLOAT:
            sqlite3_bind_double(insertStmt, bindIndex, sqlite3_column_double(selectStmt, columnIndex))
        case SQLITE_TEXT:
            if let text = selectStmt.columnString(columnIndex) {
                _ = text.withCString { sqlite3_bind_text(insertStmt, bindIndex, $0, -1, sqliteTransient) }
            } else {
                sqlite3_bind_null(insertStmt, bindIndex)
            }
        case SQLITE_BLOB:
            if let blob = selectStmt.columnBlob(columnIndex) {
                _ = blob.withUnsafeBytes { ptr in
                    sqlite3_bind_blob(insertStmt, bindIndex, ptr.baseAddress, Int32(blob.count), sqliteTransient)
                }
            } else {
                sqlite3_bind_null(insertStmt, bindIndex)
            }
        default:
            sqlite3_bind_null(insertStmt, bindIndex)
        }
    }

    @discardableResult
    private func vacuum(path: String) -> Bool {
        var db: OpaquePointer?
        var success = false

        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK {
            sqlite3_busy_timeout(db, 1000)
            let result = sqlite3_exec(db, "VACUUM;", nil, nil, nil)
            if result == SQLITE_OK {
                Logger.library.debug("[Vacuum] Succeed: \(URL(fileURLWithPath: path).lastPathComponent, privacy: .public)")
                success = true
            } else if result == SQLITE_BUSY {
                Logger.library.debug("[Vacuum] Skipped (DB in use): \(URL(fileURLWithPath: path).lastPathComponent, privacy: .public)")
            } else {
                let err = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown"
                Logger.library.error("[Vacuum] Failed: \(err, privacy: .public)")
            }
        }
        sqlite3_close(db)
        return success
    }

    private func isBookIndexedInUnifiedFts(db: OpaquePointer, bookId: Int) -> Bool {
        guard ArchiveDatabaseTools.hasUnifiedFTS(db: db, schemaName: "main") else { return false }
        var stmt: OpaquePointer?
        let sql = "SELECT 1 FROM archive_index WHERE book_id = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(bookId))
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func prepareWritableDatabasePath(_ originalPath: String) throws -> String {
        let originalURL = URL(fileURLWithPath: originalPath)
        let directory = originalURL.deletingLastPathComponent()

        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        if !fm.fileExists(atPath: originalPath) {
            let db = try openDatabase(path: originalPath)
            sqlite3_close_v2(db)
            return originalPath
        }

        if fm.isWritableFile(atPath: originalPath) {
            return originalPath
        }

        let tempURL = directory.appendingPathComponent(
            originalURL.lastPathComponent + ".tmp." + UUID().uuidString
        )
        try fm.copyItem(at: originalURL, to: tempURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: tempURL.path)
        return tempURL.path
    }

    private func replaceDatabaseIfNeeded(tempPath: String, originalPath: String) throws {
        guard tempPath != originalPath else { return }
        _ = try FileManager.default.replaceItemAt(
            URL(fileURLWithPath: originalPath),
            withItemAt: URL(fileURLWithPath: tempPath)
        )
    }

    private func cleanupTempDatabaseFile(writePath: String, originalPath: String) {
        if writePath != originalPath, FileManager.default.fileExists(atPath: writePath) {
            try? FileManager.default.removeItem(atPath: writePath)
        }
    }

    private func checkpointAndDetachAll(
        db: OpaquePointer,
        archivePath: String? = nil,
        ftsPath: String? = nil
    ) {
        if let archivePath, fm.fileExists(atPath: archivePath + "-wal") {
            _ = sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
            _ = sqlite3_exec(db, "PRAGMA journal_mode = DELETE;", nil, nil, nil)
        }
        if let ftsPath, fm.fileExists(atPath: ftsPath + "-wal") {
            _ = sqlite3_exec(db, "PRAGMA fts_db.wal_checkpoint(TRUNCATE);", nil, nil, nil)
            _ = sqlite3_exec(db, "PRAGMA fts_db.journal_mode = DELETE;", nil, nil, nil)
        }

        try? exec(db, "DETACH DATABASE fts_db;")
        try? exec(db, "DETACH DATABASE fts_source_db;")
        try? exec(db, "DETACH DATABASE source_db;")

        if let archivePath {
            fm.removeDatabaseSidecars(atPath: archivePath)
        }
        if let ftsPath {
            fm.removeDatabaseSidecars(atPath: ftsPath)
        }
    }

    private func openReadOnlyDatabase(path: String) throws -> OpaquePointer {
        let db = try openDatabase(path: path, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, enableWAL: false)
        sqlite3_busy_timeout(db, 5000)
        return db
    }

    private func openDatabase(
        path: String,
        flags: Int32 = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
        enableWAL: Bool = false
    ) throws -> OpaquePointer {
        var dbPtr: OpaquePointer?
        guard sqlite3_open_v2(path, &dbPtr, flags, nil) == SQLITE_OK, let db = dbPtr else {
            let errCode = Int(sqlite3_errcode(dbPtr))
            let errMsg = dbPtr.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let raw = dbPtr { sqlite3_close_v2(raw) }
            throw NSError(
                domain: "ArchiveSQLiteEngine",
                code: errCode,
                userInfo: [NSLocalizedDescriptionKey: errMsg]
            )
        }
        sqlite3_busy_timeout(db, 30000)
        if enableWAL {
            _ = sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        }
        if (flags & SQLITE_OPEN_READONLY) == 0 {
            _ = sqlite3_exec(db, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
        }
        return db
    }

    private func exec(_ db: OpaquePointer?, _ sql: String) throws {
        guard let db else { throw ArchiveError.databasePathNotAvailable }
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw sqliteError(db, message: "SQL failed: \(sql)")
        }
    }

    private func sqliteError(_ db: OpaquePointer?, message: String) -> NSError {
        let detail = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
        return NSError(
            domain: "ArchiveSQLiteEngine",
            code: -5,
            userInfo: [NSLocalizedDescriptionKey: "\(message) (\(detail))"]
        )
    }
}
