//
//  IntegrationCache.swift
//  Maktabah
//
//  Cache untuk status integrasi kitab.
//
//  Strategi:
//  • Satu file JSON per archive: `<archiveBasePath>/integration_cache/<archiveId>.json`
//    Format: { "bookIds": [1, 2, 3, …] }
//  • Di-load ke Set<Int> saat pertama kali dipakai (lazy per-archive).
//  • Setelah integrasi berhasil, update Set + tulis ulang JSON yang bersangkutan.
//  • isBookIntegrated() jadi O(1) lookup — tidak ada SQLite open/close sama sekali.
//
//  Jika cache file untuk suatu archive belum ada (fresh install / pertama kali),
//  IntegrationCache.build(for:) akan melakukan satu kali SQLite scan ke archive
//  tersebut, lalu menyimpan hasilnya — setelah itu semua operasi berikutnya O(1).
//

import Foundation
import OSLog
import SQLite3
import Synchronization

// MARK: - IntegrationCache

final class IntegrationCache: Sendable {
    static let shared = IntegrationCache()

    private struct IntegrationState: Sendable {
        var integrated: [Int: Set<Int>] = [:] // [archiveId: Set<bookId>]
        var loadedArchives: Set<Int> = [] // archive yang sudah di-load ke RAM
        var generations: [Int: UInt64] = [:]
    }

    private let state = Mutex(IntegrationState())
    private let archiveLocks = Mutex<[Int: NSLock]>([:])
    private let ioLock = Mutex(())
    private let configProvider: any ConfigurationProviding
    private var fm: FileManager { .default }

    private func lockForArchive(_ archiveId: Int) -> NSLock {
        archiveLocks.withLock { locks in
            if let existing = locks[archiveId] {
                return existing
            }
            let created = NSLock()
            locks[archiveId] = created
            return created
        }
    }

    init(configProvider: any ConfigurationProviding = LiveConfigurationProvider()) {
        self.configProvider = configProvider
        cleanLegacyCacheIfNeeded()
    }

    private func cleanLegacyCacheIfNeeded() {
        guard let legacy = legacyCacheDir, fm.fileExists(atPath: legacy.path) else { return }
        try? fm.removeItem(at: legacy)
    }

    // MARK: - Cache directory

    private var cacheDir: URL? {
        configProvider.integrationCacheDirectory
    }

    private var legacyCacheDir: URL? {
        configProvider.legacyIntegrationCacheDirectory
    }

    private func cacheFile(for archiveId: Int) -> URL? {
        cacheDir?.appendingPathComponent("\(archiveId).json")
    }

    // MARK: - Public API

    /// `true` jika kitab sudah terintegrasi — O(1) setelah cache di-load.
    func isIntegrated(bookId: Int, archiveId: Int) -> Bool {
        guard archiveId > 0 else { return false }
        if let hit: Bool = state.withLock({ state in
            guard state.loadedArchives.contains(archiveId) else { return nil }
            return state.integrated[archiveId]?.contains(bookId) ?? false
        }) {
            return hit
        }
        guard configProvider.isUsingBundleMode else { return false }
        ensureLoaded(archiveId: archiveId)
        return state.withLock {
            $0.integrated[archiveId]?.contains(bookId) ?? false
        }
    }

    func isBookIntegrated(_ book: BooksData) -> Bool {
        guard configProvider.isUsingBundleMode else { return true }
        return isIntegrated(bookId: book.id, archiveId: book.archive)
    }

    /// Snapshot sekali untuk filter ribuan kitab (0 Mutex & 0 AppConfig di dalam loop).
    func makeIntegratedBookPredicate(forArchiveIds archiveIds: Set<Int>) -> @Sendable (BooksData) -> Bool {
        guard configProvider.isUsingBundleMode else {
            return { _ in true }
        }
        for archiveId in archiveIds where archiveId > 0 {
            ensureLoaded(archiveId: archiveId)
        }
        let snapshot = state.withLock { $0.integrated }
        return { book in
            guard book.archive > 0 else { return false }
            return snapshot[book.archive]?.contains(book.id) ?? false
        }
    }

    /// Tandai kitab sebagai terintegrasi dan persist ke JSON.
    func markIntegrated(bookId: Int, archiveId: Int) {
        guard archiveId > 0, configProvider.isUsingBundleMode else { return }

        lockForArchive(archiveId).withLock {
            ensureLoadedLocked(archiveId: archiveId)
            state.withLock { state in
                if state.integrated[archiveId] == nil {
                    state.integrated[archiveId] = []
                }
                state.integrated[archiveId]?.insert(bookId)
                state.loadedArchives.insert(archiveId)
                state.generations[archiveId, default: 0] &+= 1
            }
            persistCache(for: archiveId)
        }
    }

    /// Hapus tanda kitab sebagai terintegrasi dan persist ke JSON.
    func unmarkIntegrated(bookId: Int, archiveId: Int) {
        guard archiveId > 0, configProvider.isUsingBundleMode else { return }

        lockForArchive(archiveId).withLock {
            ensureLoadedLocked(archiveId: archiveId)
            state.withLock { state in
                if var books = state.integrated[archiveId] {
                    books.remove(bookId)
                    state.integrated[archiveId] = books
                }
                state.loadedArchives.insert(archiveId)
                state.generations[archiveId, default: 0] &+= 1
            }
            persistCache(for: archiveId)
        }
    }

    /// Terapkan batch perubahan integrasi secara berurutan dengan 1× tulis JSON per arsip terdampak.
    func applyArchiveChanges(_ changes: [BookCacheInvalidationPlan.ArchiveChange]) {
        guard !changes.isEmpty, configProvider.isUsingBundleMode else { return }

        var operationsByArchive: [Int: [(bookId: Int, isMark: Bool)]] = [:]
        for change in changes {
            if let oldArchiveId = change.oldArchiveId, oldArchiveId > 0, oldArchiveId != change.newArchiveId {
                operationsByArchive[oldArchiveId, default: []].append((change.bookId, false))
            }
            if let newArchiveId = change.newArchiveId, newArchiveId > 0 {
                operationsByArchive[newArchiveId, default: []].append((change.bookId, true))
            }
        }

        for archiveId in operationsByArchive.keys.sorted() {
            guard let operations = operationsByArchive[archiveId] else { continue }

            lockForArchive(archiveId).withLock {
                ensureLoadedLocked(archiveId: archiveId)
                state.withLock { state in
                    var books = state.integrated[archiveId] ?? []
                    for op in operations {
                        if op.isMark {
                            books.insert(op.bookId)
                        } else {
                            books.remove(op.bookId)
                        }
                    }
                    state.integrated[archiveId] = books
                    state.loadedArchives.insert(archiveId)
                    state.generations[archiveId, default: 0] &+= 1
                }
                persistCache(for: archiveId)
            }
        }
    }

    /// Bangun cache untuk archive tertentu dengan scan SQLite sekali.
    /// Hanya perlu dipanggil bila cache file belum ada.
    func build(for archiveId: Int) {
        guard archiveId > 0, configProvider.isUsingBundleMode else { return }
        lockForArchive(archiveId).withLock {
            buildLocked(for: archiveId)
        }
    }

    private func buildLocked(for archiveId: Int) {
        guard archiveId > 0, configProvider.isUsingBundleMode else { return }
        guard let file = cacheFile(for: archiveId) else { return }
        guard !fm.fileExists(atPath: file.path) else { return }

        let startGeneration = state.withLock { $0.generations[archiveId, default: 0] }

        guard let archivePath = configProvider.archiveDatabasePath(archiveId: archiveId),
              let ftsPath = configProvider.archiveFtsDatabasePath(archiveId: archiveId)
        else { return }

        guard fm.fileExists(atPath: archivePath),
              fm.fileExists(atPath: ftsPath)
        else {
            // Archive belum ada → cache kosong, simpan supaya kita tahu sudah di-scan
            let shouldSave = state.withLock { state -> Bool in
                guard state.generations[archiveId, default: 0] == startGeneration,
                      !state.loadedArchives.contains(archiveId) else { return false }
                state.integrated[archiveId] = []
                state.loadedArchives.insert(archiveId)
                return true
            }
            if shouldSave {
                saveJSON(for: archiveId)
            }
            return
        }

        let bookIds = scanIntegratedBookIds(archivePath: archivePath, ftsPath: ftsPath)

        let shouldSave = state.withLock { state -> Bool in
            guard state.generations[archiveId, default: 0] == startGeneration else {
                return false
            }
            if state.loadedArchives.contains(archiveId) {
                return false
            }
            state.integrated[archiveId] = Set(bookIds)
            state.loadedArchives.insert(archiveId)
            return true
        }
        if shouldSave {
            saveJSON(for: archiveId)
        }
    }

    /// Build cache untuk semua archive yang ada di disk (panggil saat app launch di background).
    func buildAllIfNeeded() {
        guard configProvider.isUsingBundleMode,
              let basePath = configProvider.archiveFilesPath
        else { return }
        let baseURL = URL(fileURLWithPath: basePath)

        // Temukan semua file `N.sqlite` (archive, bukan _fts)
        let candidates = (try? fm.contentsOfDirectory(at: baseURL,
                                                      includingPropertiesForKeys: nil)) ?? []
        let archiveIds = candidates.compactMap { url -> Int? in
            let name = url.lastPathComponent
            guard name.hasSuffix(".sqlite"),
                  !name.contains("_fts"),
                  !name.contains(".tmp."),
                  let id = Int(name.dropLast(".sqlite".count))
            else { return nil }
            return id
        }

        for id in archiveIds {
            build(for: id)
        }
    }

    // periphery:ignore
    /// Invalidasi cache untuk archive tertentu (misal setelah rollback / manual fix).
    func invalidate(archiveId: Int) {
        lockForArchive(archiveId).withLock {
            state.withLock { state in
                state.integrated.removeValue(forKey: archiveId)
                state.loadedArchives.remove(archiveId)
                state.generations[archiveId, default: 0] &+= 1
            }
            if let file = cacheFile(for: archiveId) {
                try? fm.removeItem(at: file)
            }
        }
    }

    /// Kosongkan seluruh cache in-memory tanpa menyentuh file JSON (mis. saat ganti folder atau cleanup).
    func resetInMemoryCache() {
        state.withLock { state in
            for archiveId in Set(state.integrated.keys).union(state.loadedArchives) {
                state.generations[archiveId, default: 0] &+= 1
            }
            state.integrated.removeAll()
            state.loadedArchives.removeAll()
        }
    }

    // MARK: - Internal: load from JSON

    private func ensureLoaded(archiveId: Int) {
        guard archiveId > 0, configProvider.isUsingBundleMode else { return }
        if state.withLock({ $0.loadedArchives.contains(archiveId) }) { return }

        lockForArchive(archiveId).withLock {
            ensureLoadedLocked(archiveId: archiveId)
        }
    }

    private func ensureLoadedLocked(archiveId: Int) {
        guard archiveId > 0, configProvider.isUsingBundleMode else { return }
        if state.withLock({ $0.loadedArchives.contains(archiveId) }) { return }

        guard let file = cacheFile(for: archiveId),
              fm.fileExists(atPath: file.path)
        else {
            // Belum ada cache → build sekarang (sekali saja)
            buildLocked(for: archiveId)
            return
        }

        guard let data = try? Data(contentsOf: file),
              let json = try? JSONDecoder().decode(CacheFile.self, from: data)
        else {
            // File corrupt → hapus agar buildLocked menulis ulang cache yang valid
            try? fm.removeItem(at: file)
            buildLocked(for: archiveId)
            return
        }

        state.withLock { state in
            if state.loadedArchives.contains(archiveId) {
                return
            }
            state.integrated[archiveId] = Set(json.bookIds)
            state.loadedArchives.insert(archiveId)
        }
    }

    // MARK: - Internal: persist

    private func persistCache(for archiveId: Int) {
        saveJSON(for: archiveId)
    }

    private func saveJSON(for archiveId: Int) {
        guard configProvider.isUsingBundleMode else { return }
        guard let dir = cacheDir else { return }

        ioLock.withLock { _ in
            let bookIds = state.withLock { Array($0.integrated[archiveId] ?? []) }

            // Pastikan direktori ada
            if !fm.fileExists(atPath: dir.path) {
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                } catch {
                    Logger.library.error("[IntegrationCache] Failed to create directory: \(error.localizedDescription, privacy: .public)")
                    return
                }
            }

            guard let file = cacheFile(for: archiveId) else { return }
            let payload = CacheFile(bookIds: bookIds)
            do {
                let data = try JSONEncoder().encode(payload)
                try data.write(to: file, options: [.atomic])
            } catch {
                Logger.library.error("[IntegrationCache] Failed to write cache for archive \(archiveId): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - SQLite scan (sekali saja per archive)

    /// Kembalikan semua bookId yang sudah ada di archive **dan** di FTS.
    private func scanIntegratedBookIds(archivePath: String, ftsPath: String) -> [Int] {
        guard let archiveDb = openReadOnly(path: archivePath) else { return [] }
        defer { sqlite3_close(archiveDb) }

        guard let ftsDb = openReadOnly(path: ftsPath) else { return [] }
        defer { sqlite3_close(ftsDb) }

        let archiveTables = Set(listTables(db: archiveDb))
        let unifiedIndexedIds = fetchUnifiedIndexedBookIds(db: ftsDb)
        let ftsTables = Set(listTables(db: ftsDb))

        var result: [Int] = []
        for table in archiveTables {
            guard table.hasPrefix("b"),
                  let id = Int(table.dropFirst())
            else { continue }

            let inUnified = unifiedIndexedIds?.contains(id) ?? false
            let inLegacy = ftsTables.contains("\(table)_fts")
            if inUnified || inLegacy {
                result.append(id)
            }
        }
        return result
    }

    private func fetchUnifiedIndexedBookIds(db: OpaquePointer) -> Set<Int>? {
        guard ArchiveDatabaseTools.hasUnifiedFTS(db: db, schemaName: "main") else {
            return nil
        }
        var stmt: OpaquePointer?
        let sql = "SELECT DISTINCT book_id FROM archive_index WHERE book_id IS NOT NULL;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        var ids = Set<Int>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let bookId = Int(sqlite3_column_int64(stmt, 0))
            ids.insert(bookId)
        }
        return ids
    }

    private func openReadOnly(path: String) -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        return db
    }

    private func listTables(db: OpaquePointer) -> [String] {
        db.listTableNames()
    }

    // MARK: - Codable DTO

    private struct CacheFile: Codable {
        let bookIds: [Int]
    }
}
