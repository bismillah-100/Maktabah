//
//  CatalogSQLiteWriter.swift
//  Maktabah
//

import Foundation
import OSLog
import SQLite3
import Synchronization

struct MainBookIdChangeToken: Sendable {
    struct DisplacedRow: Sendable {
        let bkid: Int
        let cat: Int
        let bk: String
        let archive: Int
        let betaka: String
        let authno: Int
        let inf: String
        let tafseerNam: String?
        let bVer: Int?
        let pdfCs: Int?
        let oNum: Int?
    }

    let oldId: Int
    let newId: Int
    let archiveId: Int
    let displacedTargetRow: DisplacedRow?
}

enum BookMetadataWriteMode: Sendable {
    case insert
    case updateAll
    case updateVersion
}

/// Consolidated reader/writer for `main.sqlite` (`0bok`) and `special.sqlite` (`Auth`).
final class CatalogSQLiteWriter: Sendable {
    static let shared = CatalogSQLiteWriter()

    private let configProvider: any ConfigurationProviding
    private let databaseManager: DatabaseManager
    private let versionColumnCandidates = ["bver", "bVer"]
    private let cachedVersionColumn = Mutex<String?>(nil)
    private let sqliteTransient = unsafeBitCast(
        OpaquePointer(bitPattern: -1),
        to: sqlite3_destructor_type.self
    )

    init(
        configProvider: any ConfigurationProviding = LiveConfigurationProvider(),
        databaseManager: DatabaseManager = .shared
    ) {
        self.configProvider = configProvider
        self.databaseManager = databaseManager
    }

    func resetSchemaCache() {
        cachedVersionColumn.withLock { $0 = nil }
    }

    // MARK: - Connection Helpers

    func withMainDatabase<T>(_ work: (OpaquePointer) throws -> T) throws -> T {
        guard let mainPath = configProvider.mainDatabasePath else {
            throw NSError(
                domain: "BookUpdate",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Base path main.sqlite tidak tersedia."]
            )
        }
        let db = try openDatabase(path: mainPath)
        defer { db.truncateAndClose() }
        return try work(db)
    }

    func withSpecialDatabase<T>(_ work: (OpaquePointer) throws -> T) throws -> T {
        guard let specialPath = configProvider.specialDatabasePath else {
            throw NSError(
                domain: "BookUpdate",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Base path special.sqlite tidak tersedia."]
            )
        }
        let db = try openDatabase(path: specialPath)
        defer { db.truncateAndClose() }
        return try work(db)
    }

    func withReadOnlyDatabase<T>(at path: String, _ work: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let validDb = db else {
            let error = sqliteError(db, message: "Gagal membuka database \(path)")
            if let db { sqlite3_close_v2(db) }
            throw error
        }
        sqlite3_busy_timeout(validDb, 5000)
        defer { sqlite3_close_v2(validDb) }
        return try work(validDb)
    }

    // MARK: - 0bok Queries & Writes

    func bookExists(id: Int) -> Bool {
        databaseManager.bookExists(id: id)
    }

    func resolveVersionColumn(in db: OpaquePointer) -> String? {
        if let cached = cachedVersionColumn.withLock({ $0 }) {
            Logger.library.debug("📦 [Version] Using cached version column: \(cached, privacy: .public)")
            return cached
        }

        let columns = fetchPragmaColumns(in: db, table: "0bok")
        Logger.library.debug("📋 [Version] Available columns: \(columns, privacy: .public)")

        let lowered = columns.map { $0.lowercased() }
        if let index = lowered.firstIndex(where: { versionColumnCandidates.contains($0) }) {
            let matched = columns[index]
            cachedVersionColumn.withLock { $0 = matched }
            Logger.library.debug("✅ [Version] Resolved version column: \(matched, privacy: .public)")
            return matched
        }

        let candidates = versionColumnCandidates
        Logger.library.debug("❌ [Version] No version column found among candidates: \(candidates, privacy: .public)")
        return nil
    }

    func fetchAllBookVersions() throws -> [Int: Int64?] {
        guard let mainPath = configProvider.mainDatabasePath else {
            return [:]
        }
        return try withReadOnlyDatabase(at: mainPath) { db in
            guard let versionColumn = resolveVersionColumn(in: db) else {
                return [:]
            }
            var map: [Int: Int64?] = [:]
            var stmt: OpaquePointer?
            let sql = "SELECT `bkid`, `\(versionColumn)` FROM `0bok`;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return [:]
            }
            defer { sqlite3_finalize(stmt) }

            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = Int(sqlite3_column_int64(stmt, 0))
                let ver: Int64? = sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 1)
                map[id] = ver
            }
            return map
        }
    }

    func bookNeedsUpdate(id: Int, newVersion: Int64) throws -> Bool {
        guard let mainPath = configProvider.mainDatabasePath else { return true }
        return try withReadOnlyDatabase(at: mainPath) { db in
            guard let versionColumn = resolveVersionColumn(in: db) else {
                return true
            }

            let sql = "SELECT `\(versionColumn)` FROM `0bok` WHERE `bkid` = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                return true
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, Int64(id))
            guard sqlite3_step(stmt) == SQLITE_ROW else { return true }
            if sqlite3_column_type(stmt, 0) == SQLITE_NULL { return true }
            return sqlite3_column_int64(stmt, 0) != newVersion
        }
    }

    func fetchArchiveId(for bookId: Int) throws -> Int {
        guard let mainPath = configProvider.mainDatabasePath else {
            throw NSError(
                domain: "BookUpdate",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Base path main.sqlite tidak tersedia."]
            )
        }
        return try withReadOnlyDatabase(at: mainPath) { db in
            try fetchArchiveId(for: bookId, in: db)
        }
    }

    func readBookMetadata(from url: URL, fallbackBookId: Int) throws -> BookMetadata? {
        let urlString = url.absoluteString
        Logger.library.debug("url: \(urlString, privacy: .public)")

        return try withReadOnlyDatabase(at: url.path) { db in
            var stmt: OpaquePointer?
            let sql = """
            SELECT bkid, bk, cat, betaka, inf, authno, archive, TafseerNam, bVer, link, PdfCs
            FROM main_update
            WHERE bkid = ? LIMIT 1;
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
                let fallbackSql = """
                SELECT bkid, bk, cat, betaka, inf, authno, archive, TafseerNam, bVer, link
                FROM main_update
                WHERE bkid = ? LIMIT 1;
                """
                guard sqlite3_prepare_v2(db, fallbackSql, -1, &stmt, nil) == SQLITE_OK else {
                    return nil
                }
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, Int64(fallbackBookId))
            guard sqlite3_step(stmt) == SQLITE_ROW, let stmt else { return nil }

            return parseBookMetadata(stmt: stmt)
        }
    }

    func upsertBookMetadata(_ metadata: BookMetadata, mode: BookMetadataWriteMode) throws {
        try withMainDatabase { db in
            switch mode {
            case .insert:
                let sql = """
                INSERT INTO `0bok` (`bkid`, `cat`, `bk`, `Archive`, `betaka`, `authno`, `inf`, `TafseerNam`, `bVer`, `PdfCs`)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
                try executeStatement(in: db, sql: sql) { stmt in
                    sqlite3_bind_int64(stmt, 1, Int64(metadata.bkid))
                    bindCommonMetadataFields(metadata, to: stmt, startingAt: 2)
                }

            case .updateAll:
                let sql = """
                UPDATE `0bok` SET
                    `cat` = ?,
                    `bk` = ?,
                    `Archive` = ?,
                    `betaka` = ?,
                    `authno` = ?,
                    `inf` = ?,
                    `TafseerNam` = ?,
                    `bVer` = ?,
                    `PdfCs` = ?
                WHERE `bkid` = ?;
                """
                try executeStatement(in: db, sql: sql) { stmt in
                    bindCommonMetadataFields(metadata, to: stmt, startingAt: 1)
                    sqlite3_bind_int64(stmt, 10, Int64(metadata.bkid))
                }
                let bookId = metadata.bkid
                Logger.library.debug("[Update Metadata] Metadata berhasil diperbarui untuk book \(bookId)")

            case .updateVersion:
                let sql = "UPDATE `0bok` SET `bVer` = ? WHERE `bkid` = ?;"
                try executeStatement(in: db, sql: sql) { stmt in
                    bindOptionalInt(stmt, index: 1, value: metadata.bVer)
                    sqlite3_bind_int64(stmt, 2, Int64(metadata.bkid))
                }
                let version = metadata.bVer ?? 0
                let bookId = metadata.bkid
                Logger.library.debug("[Update Version] bVer berhasil diperbarui ke \(version) untuk book \(bookId)")
            }
        }
    }

    func deleteBook(id: Int) throws {
        guard configProvider.mainDatabasePath != nil else { return }
        try withMainDatabase { db in
            try executeStatement(in: db, sql: "DELETE FROM \"0bok\" WHERE bkid = ?;") { stmt in
                sqlite3_bind_int64(stmt, 1, Int64(id))
            }
        }
    }

    func changeBookId(from oldId: Int, to newId: Int) throws -> MainBookIdChangeToken {
        try withMainDatabase { db in
            let archiveId = try fetchArchiveId(for: oldId, in: db)
            let displaced = fetchDisplacedRow(bkid: newId, in: db)

            try ArchiveDatabaseTools.withTransaction(db: db) {
                try executeStatement(in: db, sql: "DELETE FROM `0bok` WHERE `bkid` = ?;") { stmt in
                    sqlite3_bind_int64(stmt, 1, Int64(newId))
                }
                try executeStatement(in: db, sql: "UPDATE `0bok` SET `bkid` = ? WHERE `bkid` = ?;") { stmt in
                    sqlite3_bind_int64(stmt, 1, Int64(newId))
                    sqlite3_bind_int64(stmt, 2, Int64(oldId))
                }
            }

            return MainBookIdChangeToken(
                oldId: oldId,
                newId: newId,
                archiveId: archiveId,
                displacedTargetRow: displaced
            )
        }
    }

    func rollbackChangeBookId(_ token: MainBookIdChangeToken) {
        try? withMainDatabase { db in
            try ArchiveDatabaseTools.withTransaction(db: db) {
                try executeStatement(in: db, sql: "UPDATE `0bok` SET `bkid` = ? WHERE `bkid` = ?;") { stmt in
                    sqlite3_bind_int64(stmt, 1, Int64(token.oldId))
                    sqlite3_bind_int64(stmt, 2, Int64(token.newId))
                }

                if let displaced = token.displacedTargetRow {
                    let sql = """
                    INSERT OR REPLACE INTO `0bok` (
                        `bkid`, `cat`, `bk`, `Archive`, `betaka`, `authno`, `inf`, `TafseerNam`, `bVer`, `PdfCs`, `oNum`
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """
                    try executeStatement(in: db, sql: sql) { stmt in
                        sqlite3_bind_int64(stmt, 1, Int64(displaced.bkid))
                        sqlite3_bind_int64(stmt, 2, Int64(displaced.cat))
                        sqlite3_bind_text(stmt, 3, displaced.bk, -1, sqliteTransient)
                        sqlite3_bind_int64(stmt, 4, Int64(displaced.archive))
                        sqlite3_bind_text(stmt, 5, displaced.betaka, -1, sqliteTransient)
                        sqlite3_bind_int64(stmt, 6, Int64(displaced.authno))
                        sqlite3_bind_text(stmt, 7, displaced.inf, -1, sqliteTransient)
                        bindOptionalText(stmt, index: 8, value: displaced.tafseerNam)
                        bindOptionalInt(stmt, index: 9, value: displaced.bVer)
                        bindOptionalInt(stmt, index: 10, value: displaced.pdfCs)
                        bindOptionalInt(stmt, index: 11, value: displaced.oNum)
                    }
                }
            }
        }
    }

    // MARK: - Auth (special.sqlite)

    func authorNeedsUpdate(authId: Int, newVersion: Int64) throws -> Bool {
        guard let specialPath = configProvider.specialDatabasePath else { return true }
        return try withReadOnlyDatabase(at: specialPath) { db in
            let sql = "SELECT oVer FROM Auth WHERE authid = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return true }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, Int64(authId))
            guard sqlite3_step(stmt) == SQLITE_ROW else { return true }
            let currentVersion = Int(sqlite3_column_int64(stmt, 0))
            return newVersion > currentVersion
        }
    }

    func fetchAuthorRow(from url: URL, authId: Int) throws -> AuthorRowInput? {
        try withReadOnlyDatabase(at: url.path) { db in
            let sql = "SELECT authid, auth, inf, Lng, HigriD, oVer FROM Auth WHERE authid = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, Int64(authId))
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

            return AuthorRowInput(
                authId: Int(sqlite3_column_int64(stmt, 0)),
                auth: stmt?.columnString(1) ?? "",
                inf: stmt?.columnString(2) ?? "",
                lng: stmt?.columnString(3) ?? "",
                higriD: stmt?.columnString(4) ?? "",
                oVer: Int(sqlite3_column_int64(stmt, 5))
            )
        }
    }

    @discardableResult
    func upsertAuthor(_ author: AuthorRowInput) throws -> Muallif {
        try withSpecialDatabase { db in
            let sql = "INSERT OR REPLACE INTO Auth (authid, auth, inf, Lng, HigriD, oVer) VALUES (?, ?, ?, ?, ?, ?);"
            try executeStatement(in: db, sql: sql) { stmt in
                sqlite3_bind_int64(stmt, 1, Int64(author.authId))
                sqlite3_bind_text(stmt, 2, author.auth, -1, sqliteTransient)
                sqlite3_bind_text(stmt, 3, author.inf, -1, sqliteTransient)
                sqlite3_bind_text(stmt, 4, author.lng, -1, sqliteTransient)
                sqlite3_bind_text(stmt, 5, author.higriD, -1, sqliteTransient)
                sqlite3_bind_int64(stmt, 6, Int64(author.oVer))
            }
        }
        return Muallif(nama: author.auth, info: author.inf, namaLengkap: author.lng)
    }

    func deleteAuthorIfUnused(authorId: Int, isUsingBundleMode: Bool) throws {
        guard configProvider.specialDatabasePath != nil,
              !databaseManager.isAuthorUsed(authorId: authorId)
        else { return }

        try withSpecialDatabase { db in
            let sql = isUsingBundleMode
                ? "DELETE FROM Auth WHERE authid = ?;"
                : "DELETE FROM Auth WHERE authid = ? AND oNum IS NULL;"
            try executeStatement(in: db, sql: sql) { stmt in
                sqlite3_bind_int64(stmt, 1, Int64(authorId))
            }
        }
    }

    // MARK: - Private SQLite Utilities

    private func fetchArchiveId(for bookId: Int, in db: OpaquePointer) throws -> Int {
        let selectSql = "SELECT `Archive` FROM `0bok` WHERE `bkid` = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw sqliteError(db, message: "Gagal prepare query archive ID untuk kitab \(bookId).")
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(bookId))
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw NSError(
                domain: "BookUpdate",
                code: -11,
                userInfo: [NSLocalizedDescriptionKey: "Kitab ID \(bookId) tidak ditemukan di main.sqlite."]
            )
        }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func fetchDisplacedRow(bkid: Int, in db: OpaquePointer) -> MainBookIdChangeToken.DisplacedRow? {
        let sql = """
        SELECT `bkid`, `cat`, `bk`, `Archive`, `betaka`, `authno`, `inf`, `TafseerNam`, `bVer`, `PdfCs`, `oNum`
        FROM `0bok` WHERE `bkid` = ? LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(bkid))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        let bVer: Int? = sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 8))
        let pdfCs: Int? = sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 9))
        let oNum: Int? = sqlite3_column_type(stmt, 10) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 10))
        return MainBookIdChangeToken.DisplacedRow(
            bkid: Int(sqlite3_column_int64(stmt, 0)),
            cat: Int(sqlite3_column_int64(stmt, 1)),
            bk: stmt.columnString(2) ?? "",
            archive: Int(sqlite3_column_int64(stmt, 3)),
            betaka: stmt.columnString(4) ?? "",
            authno: Int(sqlite3_column_int64(stmt, 5)),
            inf: stmt.columnString(6) ?? "",
            tafseerNam: stmt.columnString(7),
            bVer: bVer,
            pdfCs: pdfCs,
            oNum: oNum
        )
    }

    private func parseBookMetadata(stmt: OpaquePointer) -> BookMetadata {
        let bkid = Int(sqlite3_column_int64(stmt, 0))
        let bk = stmt.columnString(1) ?? ""
        let cat = Int(sqlite3_column_int64(stmt, 2))
        let betaka = stmt.columnString(3) ?? ""
        let inf = stmt.columnString(4) ?? ""
        let authno = Int(sqlite3_column_int64(stmt, 5))
        let rawArchive = Int(sqlite3_column_int64(stmt, 6))
        let archive = (1 ... 20).contains(rawArchive) ? rawArchive : 20
        let tafseerNam = stmt.columnString(7) ?? ""
        let bVer = Int(sqlite3_column_int64(stmt, 8))
        let link = stmt.columnString(9) ?? ""
        let pdfCs = sqlite3_column_count(stmt) > 10 ? Int(sqlite3_column_int64(stmt, 10)) : nil

        return BookMetadata(
            bkid: bkid,
            cat: cat,
            bk: bk,
            archive: archive,
            betaka: betaka.isEmpty ? nil : betaka,
            authno: authno,
            inf: inf.isEmpty ? nil : inf,
            tafseerNam: tafseerNam.isEmpty ? nil : tafseerNam,
            bVer: bVer,
            link: link.isEmpty ? nil : link,
            pdfCs: pdfCs
        )
    }

    private func bindCommonMetadataFields(_ metadata: BookMetadata, to stmt: OpaquePointer, startingAt base: Int32) {
        sqlite3_bind_int64(stmt, base, Int64(metadata.cat ?? 0))
        sqlite3_bind_text(stmt, base + 1, metadata.bk, -1, sqliteTransient)
        sqlite3_bind_int64(stmt, base + 2, Int64(metadata.archive))
        sqlite3_bind_text(stmt, base + 3, metadata.betaka ?? "", -1, sqliteTransient)
        sqlite3_bind_int64(stmt, base + 4, Int64(metadata.authno ?? 0))
        sqlite3_bind_text(stmt, base + 5, metadata.inf ?? "", -1, sqliteTransient)
        bindOptionalText(stmt, index: base + 6, value: metadata.tafseerNam)
        bindOptionalInt(stmt, index: base + 7, value: metadata.bVer)
        bindOptionalInt(stmt, index: base + 8, value: metadata.pdfCs)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func fetchPragmaColumns(in db: OpaquePointer, table: String) -> [String] {
        let sql = "PRAGMA table_info('\(table)');"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            Logger.library.error("⚠️ [Version] Failed to prepare PRAGMA statement")
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var columns: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let col = stmt?.columnString(1) {
                columns.append(col)
            }
        }
        return columns
    }

    private func openDatabase(path: String) throws -> OpaquePointer {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let validDb = db else {
            let error = sqliteError(db, message: "Gagal membuka database \(path)")
            if let db { sqlite3_close_v2(db) }
            throw error
        }
        sqlite3_busy_timeout(validDb, 30000)
        _ = sqlite3_exec(validDb, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        _ = sqlite3_exec(validDb, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
        return validDb
    }

    private func executeStatement(
        in db: OpaquePointer,
        sql: String,
        bind: (OpaquePointer) throws -> Void
    ) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw sqliteError(db, message: "Gagal prepare SQL statement.")
        }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw sqliteError(db, message: "Gagal eksekusi SQL statement.")
        }
    }

    private func sqliteError(_ db: OpaquePointer?, message: String) -> NSError {
        let detail = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
        return NSError(
            domain: "BookUpdate",
            code: -5,
            userInfo: [NSLocalizedDescriptionKey: "\(message) (\(detail))"]
        )
    }
}
