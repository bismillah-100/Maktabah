//
//  BookConnection.swift
//  maktab
//
//  Created by MacBook on 02/12/25.
//

import Foundation
import OSLog
import SQLite3
import Synchronization

final class BookConnection: Sendable {
    /// Injected collaborators. Single place for the live defaults.
    struct Dependencies: Sendable {
        var configProvider: any ConfigurationProviding = LiveConfigurationProvider()
        var availabilityCheck: (@Sendable (Int) -> Bool)?
        var databaseManager: DatabaseManager = .shared
    }

    private struct ConnectionState {
        var archiveId: Int?
        var db: SQLiteDatabase?
    }

    private let _state = Mutex<ConnectionState>(ConnectionState())
    private let _connectLock = Mutex<Void>(())
    private let configProvider: any ConfigurationProviding
    private let availabilityCheck: (@Sendable (Int) -> Bool)?
    private let databaseManager: DatabaseManager

    var db: SQLiteDatabase? {
        _state.withLock { $0.db }
    }

    var currentArchiveId: Int? {
        _state.withLock { $0.archiveId }
    }

    private final class CachedChapterEntries: @unchecked Sendable {
        let entries: [(id: Int, title: String?)]
        let estimatedByteCost: Int

        init(entries: [(id: Int, title: String?)]) {
            self.entries = entries
            estimatedByteCost = entries.reduce(64) { total, entry in
                total + 32 + (entry.title?.utf8.count ?? 0)
            }
        }

        func chapterTitle(for contentId: Int) -> String? {
            guard !entries.isEmpty else { return nil }
            var low = 0
            var high = entries.count - 1
            var matchIndex: Int?

            while low <= high {
                let mid = low + (high - low) / 2
                if entries[mid].id <= contentId {
                    matchIndex = mid
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }

            guard let matchIndex else { return nil }
            return entries[matchIndex].title
        }
    }

    nonisolated(unsafe) static let tocTreeCache: NSCache<NSNumber, NSArray> = {
        let cache = NSCache<NSNumber, NSArray>()
        cache.countLimit = 50
        cache.name = "BookTOCTreeCache"
        return cache
    }()

    private nonisolated(unsafe) static let chapterIndexCache: NSCache<NSNumber, CachedChapterEntries> = {
        let cache = NSCache<NSNumber, CachedChapterEntries>()
        cache.totalCostLimit = 10 * 1024 * 1024 // 10 MB
        cache.name = "BookChapterIndexCache"
        return cache
    }()

    nonisolated(unsafe) static let totalPartsCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 100 // max 100 books di cache
        cache.name = "BookTotalPartsCache"
        return cache
    }()

    init(
        dependencies: Dependencies = .init()
    ) {
        self.configProvider = dependencies.configProvider
        self.availabilityCheck = dependencies.availabilityCheck
        self.databaseManager = dependencies.databaseManager
    }

    deinit {
        setDatabase(nil)
    }

    func setDatabase(_ newDB: SQLiteDatabase?, archiveId: Int? = nil) {
        _state.withLock {
            $0.db = newDB
            $0.archiveId = newDB != nil ? archiveId : nil
        }
    }

    /// Connect ke archive database dengan availability check
    /// - Parameters:
    ///   - archive: Archive ID (1-20, sesuai kolom Archive di tabel 0bok)
    ///   - force: Jika false dan archive sudah terhubung, langsung keluar tanpa membuka ulang koneksi
    /// - Throws: ArchiveError jika archive tidak tersedia
    func connect(archive: Int, force: Bool = false) throws {
        try _connectLock.withLock { _ in
            if !force {
                let isConnected = _state.withLock { state in
                    state.archiveId == archive && state.db != nil
                }
                if isConnected { return }
            }

            guard let archivePath = configProvider.archiveDatabasePath(archiveId: archive) else {
                throw ArchiveError.databasePathNotAvailable
            }

            // Check apakah archive tersedia
            let isAvailable = availabilityCheck?(archive) ?? databaseManager.checkArchiveAvailability(archiveId: archive)
            guard isAvailable else {
                throw ArchiveError.archiveNotAvailable(archiveId: archive)
            }

            // Tutup koneksi lama jika ada
            setDatabase(nil)

            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX

            do {
                let newDb = try SQLiteDatabase(path: archivePath, flags: flags)
                setDatabase(newDb, archiveId: archive)
            } catch let SQLiteError.connectionFailed(msg) {
                throw NSError(domain: "BookConnection", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
            } catch {
                throw NSError(domain: "BookConnection", code: 1, userInfo: [NSLocalizedDescriptionKey: error.localizedDescription])
            }
        }
    }

    func fetchTafseer(
        archive: Int,
        bkId: Int,
        for aya: Int,
        in surah: Int
    ) -> BookContent? {
        // pastikan koneksi
        if db == nil {
            try? connect(archive: archive)
        }

        guard let db else { return nil }

        let tableName = "b\(bkId)"

        let sql = """
        SELECT id, nass, page, part, sora, aya
        FROM \(tableName)
        WHERE sora = ? AND aya = ?
        LIMIT 1
        """

        do {
            return try db.fetch(query: sql, parameters: [surah, aya]) { row -> BookContent? in
                let id = row.int64(at: 0)
                let page = row.int64(at: 2)
                let part = row.int64(at: 3)

                if let nassBlob = row.rawBlob(at: 1) {
                    let nass = ZstdDecompressor.decompressData(from: nassBlob)

                    return BookContent(
                        id: Int(id),
                        nash: nass,
                        page: Int(page),
                        part: Int(part)
                    )
                }
                return nil
            }.compactMap(\.self).first
        } catch {
            Logger.db.error("fetchTafseer error: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func applyShortsMapping(to text: String, with mapping: ShortsMapping)
        -> String
    {
        guard !mapping.isEmpty else { return text }

        var output = text

        // Menggunakan sortedKeys yang sudah di-cache dari ShortsMapping.
        // Key sudah diurutkan dari yang TERPANJANG ke TERPENDEK supaya "An" tidak kalah dengan "A".
        // Ini menghemat O(N log N) sorting pada setiap operasi mapping.
        for key in mapping.sortedKeys {
            if let replacement = mapping.map[key] {
                output = output.replacing(
                    key,
                    with: "\(replacement)\n"
                )
            }
        }

        return output
    }

    func getCached(bkId: String, idContent: Int) -> BookContent? {
        if let bkIdInt = Int(bkId),
           let cached = BookPageCache.shared.get(
               bookId: bkIdInt,
               contentId: idContent
           )
        {
            return cached
        }

        return nil
    }

    private func setCache(bkId: String, content: BookContent) {
        if let bookId = Int(bkId) {
            BookPageCache.shared.set(bookId: bookId, content: content)
        }
    }
}

extension BookConnection {
    private func parsePartValue(row: SQLiteRow, column: Int32) -> Int {
        let type = row.type(at: column)
        if type == SQLITE_INTEGER {
            return Int(row.int64(at: column))
        } else if type == SQLITE_TEXT {
            if let strValue = row.string(at: column) {
                if let dashIndex = strValue.firstIndex(of: "-") {
                    return Int(strValue[..<dashIndex]) ?? 1
                }
                return Int(strValue) ?? 1
            }
        }
        return 1
    }

    private func parseBookContent(row: SQLiteRow, bkid: String, quran: Bool = false) -> BookContent? {
        guard let nassBlob = row.rawBlob(at: 0) else { return nil }
        let decompressedNass = ZstdDecompressor.decompressData(from: nassBlob)

        let page = row.int64(at: 1)
        let id = row.int64(at: 2)
        let part = parsePartValue(row: row, column: 3)

        let shortsMap = databaseManager.loadShortsForBook(bkid)
        let finalNass = shortsMap.isEmpty ? decompressedNass : applyShortsMapping(to: decompressedNass, with: shortsMap)

        var newContent = BookContent(
            id: Int(id),
            nash: finalNass,
            page: Int(page),
            part: part
        )

        if quran {
            newContent.surah = Int(row.int64(at: 4))
            newContent.aya = Int(row.int64(at: 5))
        }
        return newContent
    }

    private func fetchContent(
        query: String,
        parameters: [String] = [],
        bkid: String,
        quran: Bool = false,
        errorContext: String
    ) -> BookContent? {
        guard let db else { return nil }

        do {
            let contents = try db.fetch(query: query, parameters: parameters) { [weak self] row -> BookContent? in
                self?.parseBookContent(row: row, bkid: bkid, quran: quran)
            }.compactMap(\.self)

            if let content = contents.first {
                setCache(bkId: bkid, content: content)
                return content
            }
        } catch {
            Logger.db.error("\(errorContext, privacy: .public) error: \(error.localizedDescription, privacy: .public)")
        }

        return nil
    }

    /// Mengambil judul bab terdekat sebelum atau tepat pada `contentId`.
    /// Mengembalikan `nil` jika kitab tidak memiliki tabel TOC atau belum masuk bab pertama.
    /// Hasil TOC per kitab di-cache di `chapterIndexCache` (maks 50 kitab, 10 MB).
    func getChapterTitle(bkid: String, contentId: Int) -> String? {
        guard let numericIdInt = Int(BookTableName.numericIdString(from: bkid)) else { return nil }
        let key = NSNumber(value: numericIdInt)

        if let cached = Self.chapterIndexCache.object(forKey: key) {
            return cached.chapterTitle(for: contentId)
        }

        guard let db else { return nil }

        let querySQL = """
        SELECT id, tit
        FROM t\(numericIdInt)
        ORDER BY id ASC
        """

        let entries: [(id: Int, title: String?)] = (try? db.fetch(query: querySQL) { row in
            let id = Int(row.int64(at: 0))
            let trimmed = row.string(at: 1)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (trimmed?.isEmpty == false) ? trimmed : nil
            return (id: id, title: title)
        }) ?? []

        let cached = CachedChapterEntries(entries: entries)
        Self.chapterIndexCache.setObject(cached, forKey: key, cost: cached.estimatedByteCost)
        return cached.chapterTitle(for: contentId)
    }

    /// UPDATED: getContent dengan decompress otomatis
    func getContent(bkid: String, contentId: Int, quran: Bool = false)
        -> BookContent?
    {
        if let cached = getCached(bkId: bkid, idContent: contentId) {
            Logger.db.debug("return cached")
            return cached
        }

        let querySQL = quran ? quranContentQuery(forBook: bkid) : contentQuery(forBook: bkid)
        return fetchContent(
            query: querySQL,
            parameters: [String(contentId)],
            bkid: bkid,
            quran: quran,
            errorContext: "getContent"
        )
    }

    func getFirstContent(bkid: String) -> BookContent? {
        let querySQL = """
        SELECT nass, page, id, part
        FROM b\(bkid)
        ORDER BY id ASC
        LIMIT 1
        """

        return fetchContent(
            query: querySQL,
            bkid: bkid,
            errorContext: "getFirstContent"
        )
    }

    /// UPDATED: getContent by part and page
    func getContent(bkid: String, part: Int, page: Int) -> BookContent? {
        let querySQL = """
        SELECT nass, page, id, part
        FROM b\(bkid)
        WHERE part = ? AND page = ?
        LIMIT 1
        """

        return fetchContent(
            query: querySQL,
            parameters: [String(part), String(page)],
            bkid: bkid,
            errorContext: "getContent part page"
        )
    }

    func getNextPage(
        from currentBook: BooksData,
        contentId: Int,
        quran: Bool = false
    ) -> BookContent? {
        let bkid = "\(currentBook.id)"
        if let cached = getCached(bkId: bkid, idContent: contentId + 1) {
            return cached
        }

        let querySQL = quran
            ? "SELECT nass, page, id, part, sora, aya FROM b\(bkid) WHERE id > ? ORDER BY id ASC LIMIT 1"
            : "SELECT nass, page, id, part FROM b\(bkid) WHERE id > ? ORDER BY id ASC LIMIT 1"

        return fetchContent(
            query: querySQL,
            parameters: [String(contentId)],
            bkid: bkid,
            quran: quran,
            errorContext: "getNextPage"
        )
    }

    func getPrevPage(
        from currentBook: BooksData,
        contentId: Int,
        quran: Bool = false
    ) -> BookContent? {
        let bkid = "\(currentBook.id)"
        if let cached = getCached(bkId: bkid, idContent: contentId - 1) {
            return cached
        }

        let querySQL = quran
            ? "SELECT nass, page, id, part, sora, aya FROM b\(bkid) WHERE id < ? ORDER BY id DESC LIMIT 1"
            : "SELECT nass, page, id, part FROM b\(bkid) WHERE id < ? ORDER BY id DESC LIMIT 1"

        return fetchContent(
            query: querySQL,
            parameters: [String(contentId)],
            bkid: bkid,
            quran: quran,
            errorContext: "getPrevPage"
        )
    }

    func contentQuery(forBook bkid: String) -> String {
        """
        SELECT nass, page, id, part
        FROM b\(bkid)
        WHERE id = ?
        """
    }

    func quranContentQuery(forBook bkid: String) -> String {
        """
        SELECT nass, page, id, part, sora, aya
        FROM b\(bkid)
        WHERE id = ?
        """
    }

    /// Mendapatkan total jumlah juz/part dalam buku
    func getTotalParts(bkid: String) -> Int {
        let key = bkid as NSString

        // Cek cache dulu
        if let cached = Self.totalPartsCache.object(forKey: key) {
            return cached.intValue
        }

        let total = calculateTotalParts(bkid: bkid)

        // Simpan ke cache
        Self.totalPartsCache.setObject(NSNumber(value: total), forKey: key)

        return total
    }

    private func calculateTotalParts(bkid: String) -> Int {
        guard let db else { return 0 }

        let querySQL = """
        SELECT MAX(
            CAST(
                CASE
                    WHEN instr(part, '-') > 0
                    THEN substr(part, 1, instr(part, '-') - 1)
                    ELSE part
                END AS INTEGER
            )
        )
        FROM b\(bkid)
        """

        return (try? db.fetch(query: querySQL) { row in
            Int(row.int64(at: 0))
        }.first) ?? 0
    }

    /// Mendapatkan jumlah halaman dalam juz/part tertentu
    func getPagesInPart(bkid: String, part: Int) -> Int {
        getPageAggregate(function: "MAX", bkid: bkid, part: part)
    }

    func getMinPagesInPart(bkid: String, part: Int) -> Int {
        getPageAggregate(function: "MIN", bkid: bkid, part: part)
    }

    func getPageRangeInPart(bkid: String, part: Int) -> (min: Int, max: Int) {
        guard let db else { return (0, 0) }

        let querySQL = """
        SELECT COALESCE(MIN(page), 0), COALESCE(MAX(page), 0)
        FROM b\(bkid)
        WHERE part = ?
        """

        return (try? db.fetch(query: querySQL, parameters: [String(part)]) { row in
            (Int(row.int64(at: 0)), Int(row.int64(at: 1)))
        }.first) ?? (0, 0)
    }

    private func getPageAggregate(function: String, bkid: String, part: Int) -> Int {
        guard let db else { return 0 }

        let querySQL = """
        SELECT \(function)(page)
        FROM b\(bkid)
        WHERE part = ?
        """

        return (try? db.fetch(query: querySQL, parameters: [String(part)]) { row in
            Int(row.int64(at: 0))
        }.first) ?? 0
    }

    /// Mengambil semua entri TOC dari database.
    func getTOCEntries(_ book: BooksData) async -> [TOC] {
        try? connect(archive: book.archive)
        guard let db else { return [] }

        let query = """
        SELECT id, tit, COALESCE(lvl, 0) as lvl, COALESCE(sub, 0) as sub
        FROM t\(book.id)
        ORDER BY id
        """

        do {
            return try db.fetch(query: query) { row -> TOC? in
                if Task.isCancelled { return nil }
                let id = row.int64(at: 0)
                let tit = row.string(at: 1) ?? ""
                let lvl = row.int64(at: 2)
                let sub = row.int64(at: 3)

                return TOC(
                    bab: tit,
                    level: Int(lvl),
                    sub: Int(sub),
                    id: Int(id)
                )
            }.compactMap(\.self)
        } catch {
            Logger.db.error("getTOCEntries error: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Membangun pohon hierarki TOC dari daftar flat entri TOC database (`t{bookId}`).
    /// Menggunakan multi-pass traversal untuk menangani struktur database Maktabah yang memiliki
    /// level tidak berurutan secara linier (misalnya lonjakan level atau sub-bab non-monotonik).
    /// Hasil disimpan di `tocTreeCache` agar kalkulasi hanya berjalan sekali per buku.
    func buildTOCTree(from flatTOCs: [TOC], bookId: Int) async -> [TOCNode] {
        guard !flatTOCs.isEmpty else { return [] }

        let key = NSNumber(value: bookId)
        if let cached = Self.tocTreeCache.object(forKey: key) as? [TOCNode] {
            return cached
        }

        // Pass 1: Buat semua node dulu, simpan dalam dictionary
        var levelStacks: [Int: [TOCNode]] = [:]

        for toc in flatTOCs {
            if Task.isCancelled { return [] }
            let node = TOCNode(from: toc)
            levelStacks[node.level, default: []].append(node)
        }

        // Pass 2: Identifikasi root nodes (level 1, sub 0)
        var rootNodes: [TOCNode] = []
        if let level1Nodes = levelStacks[1] {
            rootNodes = level1Nodes.filter { $0.sub == 0 }
        }

        // Pass 3: Hubungkan children ke parent
        let success = attachTOCNodesToParents(levelStacks: levelStacks, rootNodes: &rootNodes)
        guard success else { return [] }

        Self.tocTreeCache.setObject(rootNodes as NSArray, forKey: key)
        return rootNodes
    }

    private func attachTOCNodesToParents(levelStacks: [Int: [TOCNode]], rootNodes: inout [TOCNode]) -> Bool {
        let sortedLevels = levelStacks.keys.sorted()

        for currentLevel in sortedLevels where currentLevel > 1 {
            if Task.isCancelled { return false }
            guard let nodesAtCurrentLevel = levelStacks[currentLevel] else { continue }

            for node in nodesAtCurrentLevel {
                if Task.isCancelled { return false }
                var foundParent = false

                for parentLevel in stride(from: currentLevel - 1, through: 1, by: -1) {
                    if Task.isCancelled { return false }
                    guard let candidateParents = levelStacks[parentLevel] else { continue }

                    if let parent = candidateParents.last(where: { $0.id <= node.id }) {
                        parent.children.append(node)
                        foundParent = true
                        break
                    }
                }

                if !foundParent {
                    rootNodes.append(node)
                }
            }
        }
        return true
    }

    static func invalidateTOC(for bookId: Int) {
        let key = NSNumber(value: bookId)
        tocTreeCache.removeObject(forKey: key)
        chapterIndexCache.removeObject(forKey: key)
    }

    static func invalidateAllCaches() {
        tocTreeCache.removeAllObjects()
        chapterIndexCache.removeAllObjects()
        totalPartsCache.removeAllObjects()
    }
}
