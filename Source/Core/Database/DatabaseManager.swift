//
//  DatabaseManager.swift
//  maktab
//
//  Created by MacBook on 29/11/25.
//

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import Foundation
import OSLog
import SQLite3
import Synchronization

struct ShortsMapping: Sendable {
    let map: [String: String]
    let sortedKeys: [String]
    var isEmpty: Bool {
        map.isEmpty
    }
}

/// DatabaseManager.swift
final class DatabaseManager: Sendable {
    static let shared: DatabaseManager = .init(
        configProvider: LiveConfigurationProvider(),
        onSetupFailure: defaultSetupFailureHandler
    )

    private struct DatabaseState: Sendable {
        var db: SQLiteDatabase?
        var dbSpecial: SQLiteDatabase?
        var shortsCache: [String: ShortsMapping] = [:]
        var archiveAvailabilityCache: [Int: Bool] = [:]
    }

    private let state: Mutex<DatabaseState> = .init(DatabaseState())
    private let configProvider: any ConfigurationProviding
    private let onSetupFailure: (@Sendable () -> Void)?

    var db: SQLiteDatabase? {
        state.withLock { $0.db }
    }

    var dbSpecial: SQLiteDatabase? {
        state.withLock { $0.dbSpecial }
    }

    // Table names
    private let booksTableName = "\"0bok\""
    private let categoryTableName = "\"0cat\""
    private let authTableName = "Auth"

    // Column names untuk 0bok
    private let colBokId = "bkid"
    private let colBokCat = "cat"
    private let colBokName = "bk"
    private let colBokArchive = "Archive"
    private let colBokBithoqoh = "betaka"
    private let colBokMuallif = "authno"
    private let colBokInf = "inf"
    private let colBokPdfCs = "PdfCs"
    private let colTafseerNam = "TafseerNam"
    private let colONum = "oNum"

    // Column names untuk 0cat
    private let colCatId = "id"
    private let colCatName = "name"
    private let colCatLevel = "Lvl"
    private let colCatOrder = "catord"

    // Column names untuk Auth
    private let colAuthId = "authid"
    private let colAuthName = "auth"
    private let colAuthInf = "inf"
    private let colAuthLng = "Lng"

    init(
        configProvider: any ConfigurationProviding,
        onSetupFailure: (@Sendable () -> Void)? = nil
    ) {
        self.configProvider = configProvider
        self.onSetupFailure = onSetupFailure
        setupFolders()
    }

    func setupFolders() {
        state.withLock { s in
            s.db = nil
            s.dbSpecial = nil
        }

        let config = configProvider.current

        // Database files path (main.sqlite, special.sqlite)
        guard let mainPath = config.mainDatabasePath,
              let specialPath = config.specialDatabasePath
        else {
            Logger.db.error("databaseFilesPath is nil - database will not be initialized")
            return
        }

        do {
            let tempWriteDb = try SQLiteDatabase(path: specialPath)

            let sqlIndex = """
            CREATE INDEX IF NOT EXISTS idx_auth_covering
            ON "Auth" ("auth" ASC, "authid", "inf", "Lng");
            """
            try tempWriteDb.execute(query: sqlIndex)
        } catch {
            Logger.db.error("\(error.localizedDescription, privacy: .public). Continue to ReadOnly Mode...")
        }

        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX

        let newDb: SQLiteDatabase
        do {
            newDb = try SQLiteDatabase(path: mainPath, flags: flags, queryOnly: true)
        } catch {
            handleSetupError()
            return
        }

        let newDbSpecial: SQLiteDatabase
        do {
            newDbSpecial = try SQLiteDatabase(path: specialPath, flags: flags, queryOnly: true)
        } catch {
            handleSetupError()
            return
        }

        state.withLock { s in
            s.db = newDb
            s.dbSpecial = newDbSpecial
        }
    }

    /// Read version from table 'v' in main.sqlite
    /// Returns nil if table doesn't exist or query fails
    func getLocalVersionDisplay() -> String? {
        // Check if table 'v' exists
        let checkQuery = "SELECT name FROM sqlite_master WHERE type='table' AND name='v'"

        var tableExists = false
        do {
            try db?.fetch(query: checkQuery) { _ in
                tableExists = true
            }
        } catch {
            return nil
        }

        guard tableExists else {
            return nil // Table 'v' doesn't exist
        }

        // Get version from table 'v'
        let query = "SELECT version FROM v LIMIT 1"

        var version: String?
        do {
            try db?.fetch(query: query) { row in
                version = row.string(at: 0)
            }
        } catch {
            return nil
        }

        return version
    }

    private func handleSetupError() {
        guard let onSetupFailure else {
            let dbPath = configProvider.current.databaseFilesPath ?? "N/A"
            Logger.db.error("Database setup failed for \(dbPath, privacy: .public)")
            return
        }
        onSetupFailure()
    }

    private static func defaultSetupFailureHandler() {
        AppConfig.resetCustomModeKey()
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            return
        }
        #if os(macOS)
        ReusableFunc.showAlert(
            title: String(localized: "Folder Not Found"),
            message: String(
                localized: "Application Will Terminate because Folder Location Not Found on \(AppConfig.databaseFilesPath ?? "N/A")"
            )
        )
        Task { @MainActor in
            NSApp.terminate(nil)
        }
        #else
        return
        #endif
    }

    func fetchAllCategories() throws -> [CategoryData] {
        guard let db else { return [] }

        let sql = "SELECT \(colCatId), \(colCatName), \(colCatLevel), \(colCatOrder) FROM \(categoryTableName) ORDER BY \(colCatOrder), \(colCatId)"

        return try db.fetch(query: sql) { row in
            let id = row.int(at: 0)
            let name = row.string(at: 1) ?? ""
            let level = row.int(at: 2)
            let order = row.int(at: 3)
            return CategoryData(id: id, name: name, level: level, order: order)
        }
    }

    private var bookSelectColumns: String {
        "\(colBokId), \(colBokName), \(colBokArchive), \(colBokMuallif), \(colBokCat), \(colTafseerNam), \(colBokPdfCs), \(colONum)"
    }

    private func parseBookData(from row: SQLiteRow) -> BooksData {
        let id = row.int(at: 0)
        let name = row.string(at: 1) ?? ""
        let archive = row.int(at: 2)
        let muallif = row.int(at: 3)
        let catId = !row.isNull(at: 4) ? row.int(at: 4) : nil
        let tafseer = row.string(at: 5)
        let pdfCs = !row.isNull(at: 6) ? row.int(at: 6) : nil
        let oNum = !row.isNull(at: 7) ? row.int(at: 7) : nil

        let book = BooksData(id: id, book: name, archive: archive, muallif: muallif)
        book.catId = catId
        book.tafseerNam = (tafseer?.isEmpty == true) ? nil : tafseer
        book.pdfCs = pdfCs
        book.oNum = oNum
        return book
    }

    func fetchAllBooksGroupedByCategory() throws -> [Int: [BooksData]] {
        guard let db else { return [:] }

        var groupedBooks: [Int: [BooksData]] = [:]
        let sql = "SELECT \(bookSelectColumns) FROM \(booksTableName) ORDER BY \(colBokName) ASC"
        let books = try db.fetch(query: sql, mapping: parseBookData(from:))

        for book in books {
            if let catId = book.catId {
                groupedBooks[catId, default: []].append(book)
            }
        }

        return groupedBooks
    }

    func getMaxBookId() -> Int {
        guard let db else { return 0 }
        let sql = "SELECT MAX(\(colBokId)) FROM \(booksTableName)"

        return (try? db.fetch(query: sql) { row in
            row.int(at: 0)
        }.first) ?? 0
    }

    func getMaxAuthId() -> Int {
        guard let dbSpecial else { return 0 }
        let sql = "SELECT MAX(\(colAuthId)) FROM \(authTableName)"

        return (try? dbSpecial.fetch(query: sql) { row in
            row.int(at: 0)
        }.first) ?? 0
    }

    func fetchAllAuthors() -> [(id: Int, muallif: Muallif)] {
        guard let dbSpecial else { return [] }
        let sql = "SELECT \(colAuthId), \(colAuthName), \(colAuthInf), \(colAuthLng) FROM \(authTableName) ORDER BY \(colAuthName)"

        return (try? dbSpecial.fetch(query: sql) { row in
            let id = row.int(at: 0)
            let auth = row.string(at: 1) ?? ""
            let inf = row.string(at: 2) ?? ""
            let lng = row.string(at: 3) ?? ""
            return (id: id, muallif: Muallif(nama: auth, info: inf, namaLengkap: lng))
        }) ?? []
    }

    func fetchAuthorNames() -> [(id: Int, name: String)] {
        guard let dbSpecial else { return [] }
        let sql = "SELECT \(colAuthId), \(colAuthName) FROM \(authTableName) ORDER BY \(colAuthName)"

        return (try? dbSpecial.fetch(query: sql) { row in
            (id: row.int(at: 0), name: row.string(at: 1) ?? "")
        }) ?? []
    }

    func fetchBook(byId bookId: Int) throws -> BooksData? {
        guard let db else {
            throw NSError(domain: "No database connection", code: 1)
        }

        let sql = "SELECT \(bookSelectColumns) FROM \(booksTableName) WHERE \(colBokId) = ? LIMIT 1"
        return try db.fetch(query: sql, parameters: [bookId], mapping: parseBookData(from:)).first
    }

    func fetchBooks(byIds bookIds: [Int]) throws -> [BooksData] {
        guard let db else {
            throw NSError(domain: "No database connection", code: 1)
        }

        guard !bookIds.isEmpty else { return [] }

        var allBooks: [BooksData] = []
        let chunkSize = 900

        for i in stride(from: 0, to: bookIds.count, by: chunkSize) {
            let chunk = Array(bookIds[i ..< min(i + chunkSize, bookIds.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let sql = "SELECT \(bookSelectColumns) FROM \(booksTableName) WHERE \(colBokId) IN (\(placeholders))"

            let chunkBooks = try db.fetch(query: sql, parameters: chunk, mapping: parseBookData(from:))
            allBooks.append(contentsOf: chunkBooks)
        }

        return allBooks
    }

    func bookExists(id: Int) -> Bool {
        guard let db else { return false }

        let sql = "SELECT 1 FROM `0bok` WHERE `bkid` = ? LIMIT 1;"
        return (try? db.fetch(query: sql, parameters: [id]) { _ in true }.first) ?? false
    }

    func isAuthorUsed(authorId: Int) -> Bool {
        guard let db else { return false }

        let sql = "SELECT 1 FROM \(booksTableName) WHERE \(colBokMuallif) = ? LIMIT 1;"
        return (try? db.fetch(query: sql, parameters: [authorId]) { _ in true }.first) ?? false
    }

    func isAddedAuthor(authorId: Int) -> Bool {
        guard let dbSpecial else { return false }
        let sql = "SELECT \(colONum) FROM \(authTableName) WHERE \(colAuthId) = ? LIMIT 1;"
        return (try? dbSpecial.fetch(query: sql, parameters: [authorId]) { $0.isNull(at: 0) }.first) ?? false
    }

    func fetchBooksInfo(bookId: Int) -> (bithoqoh: String, info: String)? {
        guard let db else { return nil }

        let sql = "SELECT \(colBokBithoqoh), \(colBokInf) FROM \(booksTableName) WHERE \(colBokId) = ?"

        return try? db.fetch(query: sql, parameters: [bookId], mapping: { row -> (String, String) in
            (row.string(at: 0) ?? "", row.string(at: 1) ?? "")
        }).first
    }

    func loadShortsForBook(_ bkid: String) -> ShortsMapping {
        if let cached = state.withLock({ $0.shortsCache[bkid] }) {
            return cached
        }

        guard let dbSpecial else {
            return ShortsMapping(map: [:], sortedKeys: [])
        }

        var dict: [String: String] = [:]
        let sql = "SELECT Ramz, Nass FROM shorts WHERE Bk = ?"

        if let results = try? dbSpecial.fetch(query: sql, parameters: [bkid], mapping: { row -> (String, String) in
            (row.string(at: 0) ?? "", row.string(at: 1) ?? "")
        }) {
            for res in results {
                dict[res.0] = res.1
            }
        }

        let sortedKeys = dict.keys.sorted { $0.count > $1.count }
        let mapping = ShortsMapping(map: dict, sortedKeys: sortedKeys)
        state.withLock { $0.shortsCache[bkid] = mapping }
        return mapping
    }

    func fetchAuthor(byId id: Int) -> Muallif? {
        guard let dbSpecial else {
            return nil
        }

        let sql = "SELECT \(colAuthName), \(colAuthInf), \(colAuthLng) FROM \(authTableName) WHERE \(colAuthId) = ? LIMIT 1"

        return try? dbSpecial.fetch(query: sql, parameters: [id], mapping: { row -> Muallif in
            let auth = row.string(at: 0) ?? ""
            let inf = row.string(at: 1) ?? ""
            let lng = row.string(at: 2) ?? ""
            return Muallif(nama: auth, info: inf, namaLengkap: lng)
        }).first
    }

    // MARK: - Archive File Management

    func checkArchiveAvailability(archiveId: Int) -> Bool {
        if let cached = state.withLock({ $0.archiveAvailabilityCache[archiveId] }) {
            return cached
        }

        let fm = FileManager.default
        guard let archiveFile = configProvider.archiveDatabasePath(archiveId: archiveId),
              let ftsFtsFile = configProvider.archiveFtsDatabasePath(archiveId: archiveId)
        else {
            return false
        }

        let isAvailable = fm.isNonEmptyFile(atPath: archiveFile) && fm.isNonEmptyFile(atPath: ftsFtsFile)

        state.withLock {
            $0.archiveAvailabilityCache[archiveId] = isAvailable
        }
        return isAvailable
    }

    func invalidateArchiveCache(archiveId: Int) {
        state.withLock {
            _ = $0.archiveAvailabilityCache.removeValue(forKey: archiveId)
        }
    }

    func invalidateShortCache(bookId: Int) {
        state.withLock {
            _ = $0.shortsCache.removeValue(forKey: String(bookId))
        }
    }

    func invalidateAllRuntimeCaches() {
        state.withLock {
            $0.shortsCache.removeAll()
            $0.archiveAvailabilityCache.removeAll()
        }
    }

    static func validateDatabaseFolder(_ url: URL) -> Error? {
        let fm = FileManager.default
        let mainFolder = url.appendingPathComponent("Files", isDirectory: true)

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: mainFolder.path, isDirectory: &isDir), isDir.boolValue else {
            return NSError(domain: "Maktabah", code: 1, userInfo: [NSLocalizedDescriptionKey: "Folder 'Files' is missing."])
        }

        let mainSqlite = mainFolder.appendingPathComponent("main.sqlite")
        let specialSqlite = mainFolder.appendingPathComponent("special.sqlite")

        guard fm.isNonEmptyFile(at: mainSqlite), fm.isNonEmptyFile(at: specialSqlite) else {
            return NSError(domain: "Maktabah", code: 2, userInfo: [NSLocalizedDescriptionKey: "main.sqlite or special.sqlite is missing or empty in the 'Files' folder."])
        }

        do {
            let dbMain = try SQLiteDatabase(path: mainSqlite.path, flags: SQLITE_OPEN_READONLY)
            let dbSpecial = try SQLiteDatabase(path: specialSqlite.path, flags: SQLITE_OPEN_READONLY)

            let checkTable = { (db: SQLiteDatabase, table: String) throws in
                var exists = false
                let query = "SELECT name FROM sqlite_master WHERE type='table' AND name='\(table)'"
                try db.fetch(query: query) { _ in exists = true }
                if !exists {
                    throw NSError(domain: "Maktabah", code: 4, userInfo: [NSLocalizedDescriptionKey: "Table '\(table)' is missing in database."])
                }
            }

            try checkTable(dbMain, "0bok")
            try checkTable(dbMain, "0cat")
            try checkTable(dbMain, "v")

            try checkTable(dbSpecial, "Auth")
            try checkTable(dbSpecial, "shorts")
        } catch {
            return error
        }

        return nil
    }

    #if DEBUG
    func setDatabasesForTesting(db: SQLiteDatabase?, specialDb: SQLiteDatabase?) {
        state.withLock { s in
            s.db = db
            s.dbSpecial = specialDb
        }
    }
    #endif
}
