//
//  IntegrationCacheTests.swift
//  MaktabahTests
//

import Foundation
@testable import Maktabah_Debug
import Testing

@Suite("IntegrationCache Tests")
struct IntegrationCacheTests {
    @Test("Tandai dan batalkan status integrasi buku di IntegrationCache (isolated)")
    func testMarkAndUnmarkIntegrated() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let isolatedCache = harness.integrationCache
        let testArchiveId = 987
        let testBookId = 12345

        #expect(isolatedCache.isIntegrated(bookId: testBookId, archiveId: testArchiveId) == false)

        isolatedCache.markIntegrated(bookId: testBookId, archiveId: testArchiveId)
        #expect(isolatedCache.isIntegrated(bookId: testBookId, archiveId: testArchiveId) == true)

        isolatedCache.unmarkIntegrated(bookId: testBookId, archiveId: testArchiveId)
        #expect(isolatedCache.isIntegrated(bookId: testBookId, archiveId: testArchiveId) == false)
    }

    @Test("IntegrationCache.isBookIntegrated memetakan lookup O(1) per mode Bundle vs Custom")
    func testIntegrationCache_isBookIntegrated() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let isolatedCache = harness.integrationCache
        let testBook = BooksData(id: 54321, book: "كتاب تجريبي", archive: 988, muallif: 1)

        isolatedCache.unmarkIntegrated(bookId: testBook.id, archiveId: testBook.archive)
        #expect(isolatedCache.isBookIntegrated(testBook) == false)

        isolatedCache.markIntegrated(bookId: testBook.id, archiveId: testBook.archive)
        #expect(isolatedCache.isBookIntegrated(testBook) == true)

        isolatedCache.unmarkIntegrated(bookId: testBook.id, archiveId: testBook.archive)
    }

    @Test("BookCacheCoordinator menandai kitab terintegrasi ke IntegrationCache saat .integrated diproses")
    @MainActor
    func testBookCacheCoordinator_marksIntegrationCache() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let isolatedCache = harness.integrationCache
        let coordinator = BookCacheCoordinator(
            connectionPool: harness.connectionPool,
            databaseManager: harness.databaseManager,
            integrationCache: isolatedCache
        )

        isolatedCache.unmarkIntegrated(bookId: 77701, archiveId: 989)
        #expect(isolatedCache.isIntegrated(bookId: 77701, archiveId: 989) == false)

        coordinator.invalidateSynchronously(plan: .integrated(bookId: 77701, archiveId: 989))

        #expect(isolatedCache.isIntegrated(bookId: 77701, archiveId: 989) == true)
        isolatedCache.unmarkIntegrated(bookId: 77701, archiveId: 989)
    }

    @Test("Race Condition & Concurrency: Multi-book concurrent mark/unmark pada archive yang sama")
    func testConcurrentIntegration_sameArchive() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let isolatedCache = harness.integrationCache
        let archiveId = 991
        let bookCount = 50
        let bookIds = (1 ... bookCount).map { 10000 + $0 }

        // Jalankan operasi mark concurrently dengan TaskGroup
        await withTaskGroup(of: Void.self) { group in
            for id in bookIds {
                group.addTask {
                    isolatedCache.markIntegrated(bookId: id, archiveId: archiveId)
                }
            }
        }

        // Verifikasi bahwa seluruh 50 buku terdaftar tanpa ada yang tertimpa/hilang karena race condition
        for id in bookIds {
            #expect(isolatedCache.isIntegrated(bookId: id, archiveId: archiveId) == true)
        }

        // Jalankan unmark concurrently untuk separuh buku
        let unmarkGroup = Array(bookIds.prefix(25))
        let retainGroup = Array(bookIds.suffix(25))

        await withTaskGroup(of: Void.self) { group in
            for id in unmarkGroup {
                group.addTask {
                    isolatedCache.unmarkIntegrated(bookId: id, archiveId: archiveId)
                }
            }
        }

        // Verifikasi state akhir setelah operasi concurrent
        for id in unmarkGroup {
            #expect(isolatedCache.isIntegrated(bookId: id, archiveId: archiveId) == false)
        }
        for id in retainGroup {
            #expect(isolatedCache.isIntegrated(bookId: id, archiveId: archiveId) == true)
        }
    }

    @Test("Race Condition: Integrasi paralel multi-buku lintas archive berbeda secara bersamaan")
    func testConcurrentIntegration_multipleArchives() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let isolatedCache = harness.integrationCache
        let archives = [992, 993, 994, 995]
        let booksPerArchive = 20

        // Buat pasangan (archiveId, bookId)
        var tasks: [(archiveId: Int, bookId: Int)] = []
        for arch in archives {
            for b in 1 ... booksPerArchive {
                tasks.append((archiveId: arch, bookId: arch * 1000 + b))
            }
        }

        // Eksekusi concurrent mark
        await withTaskGroup(of: Void.self) { group in
            for task in tasks {
                group.addTask {
                    isolatedCache.markIntegrated(bookId: task.bookId, archiveId: task.archiveId)
                }
            }
        }

        // Verifikasi semua tercatat di archive masing-masing
        for task in tasks {
            let isDone = isolatedCache.isIntegrated(bookId: task.bookId, archiveId: task.archiveId)
            #expect(isDone == true)
        }
    }

    // MARK: - Integration Progress State Tests

    @Test("BundleArchiveDownloadProgressState: Pembaruan fase integrasi (.fts -> 0.5, .data -> 0.9)")
    @MainActor
    func testBundleArchiveDownloadProgressState_integrationPhases() {
        let state = BundleArchiveDownloadProgressState(
            title: "كتاب تجريبي",
            message: "Sedang mengunduh",
            mode: .downloading,
            totalSizeString: "10 MB"
        )

        // Transisi ke integrating
        state.transitionToIntegrating()
        #expect(state.mode == .integrating)
        #expect(state.progress == 0)

        // Fase FTS (50%)
        state.updateIntegrationPhase(.fts)
        #expect(state.progress == 0.5)

        // Fase Data (90%)
        state.updateIntegrationPhase(.data)
        #expect(state.progress == 0.9)
    }

    @Test("resetInMemoryCache mengosongkan RAM lalu memuat ulang dari JSON tanpa kehilangan data")
    func testResetInMemoryCache() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let isolatedCache = harness.integrationCache
        let archiveId = 996
        let bookId = 88001

        isolatedCache.invalidate(archiveId: archiveId)
        isolatedCache.markIntegrated(bookId: bookId, archiveId: archiveId)
        #expect(isolatedCache.isIntegrated(bookId: bookId, archiveId: archiveId) == true)

        isolatedCache.resetInMemoryCache()
        #expect(isolatedCache.isIntegrated(bookId: bookId, archiveId: archiveId) == true)

        isolatedCache.invalidate(archiveId: archiveId)
    }

    @Test("File JSON cache yang corrupt dihapus dan direbuild sekali tanpa infinite retry")
    func testCorruptCacheFileTriggersCleanRebuild() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        try harness.seedBook(id: 101, title: "كتاب صحيح", archiveId: 1)

        guard let cacheDir = harness.configProvider.current.integrationCacheDirectory else {
            Issue.record("Missing integrationCacheDirectory")
            return
        }
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let corruptFile = cacheDir.appendingPathComponent("1.json")
        try Data("{corrupt-json".utf8).write(to: corruptFile)

        let cache = harness.integrationCache
        #expect(cache.isIntegrated(bookId: 101, archiveId: 1) == true)

        // File JSON sekarang harus valid dan terbaca setelah reset RAM
        let repairedData = try Data(contentsOf: corruptFile)
        #expect(String(data: repairedData, encoding: .utf8)?.contains("101") == true)

        cache.resetInMemoryCache()
        #expect(cache.isIntegrated(bookId: 101, archiveId: 1) == true)
    }

    @Test("archiveId <= 0 langsung return false tanpa menulis 0.json")
    func testNonPositiveArchiveIdSkipsDiskCache() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let cache = harness.integrationCache
        let book = BooksData(id: 999, book: "كتاب", archive: 0, muallif: 1)

        #expect(cache.isBookIntegrated(book) == false)
        #expect(cache.isIntegrated(bookId: 999, archiveId: 0) == false)

        if let cacheDir = harness.configProvider.current.integrationCacheDirectory {
            let zeroFile = cacheDir.appendingPathComponent("0.json")
            #expect(FileManager.default.fileExists(atPath: zeroFile.path) == false)
        }
    }

    @Test("LibraryCatalogStore.filterIntegrated & filterNotIntegrated menghormati mode Custom vs Bundle")
    func testCatalogStoreFilterIntegratedModes() async throws {
        let customHarness = try TestMaktabahHarness(isUsingBundleMode: false)
        try customHarness.seedBook(id: 1, title: "Custom Book", archiveId: 1)
        let customStore = LibraryCatalogStore(
            databaseManager: customHarness.databaseManager,
            configProvider: customHarness.configProvider,
            integrationCache: customHarness.integrationCache
        )
        await customStore.loadData()

        let customFiltered = customStore.filterIntegrated()
        #expect(customFiltered.flatMap(\.allBooks).map(\.id) == [1])
        #expect(customStore.filterNotIntegrated().isEmpty)

        let bundleHarness = try TestMaktabahHarness(isUsingBundleMode: true)
        try bundleHarness.seedBook(id: 1, title: "Integrated", archiveId: 1)
        try bundleHarness.seedBook(id: 2, title: "Not Integrated", archiveId: 2)
        bundleHarness.integrationCache.markIntegrated(bookId: 1, archiveId: 1)
        bundleHarness.integrationCache.unmarkIntegrated(bookId: 2, archiveId: 2)

        let bundleStore = LibraryCatalogStore(
            databaseManager: bundleHarness.databaseManager,
            configProvider: bundleHarness.configProvider,
            integrationCache: bundleHarness.integrationCache
        )
        await bundleStore.loadData()

        let bundleIntegrated = bundleStore.filterIntegrated().flatMap(\.allBooks).map(\.id)
        let bundleNotIntegrated = bundleStore.filterNotIntegrated().flatMap(\.allBooks).map(\.id)
        #expect(bundleIntegrated == [1])
        #expect(bundleNotIntegrated == [2])
    }

    @Test("LiveConfigurationProvider.isUsingBundleMode membaca langsung tanpa resolving bookmark")
    func testLiveConfigurationProviderBundleFlag() {
        let provider = LiveConfigurationProvider()
        #expect(provider.isUsingBundleMode == AppConfig.isUsingBundleMode)
    }

    @Test("makeIntegratedBookPredicate memfilter 8000+ kitab dengan snapshot tunggal")
    func testMakeIntegratedBookPredicateScale() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let cache = harness.integrationCache
        cache.markIntegrated(bookId: 1, archiveId: 1)
        cache.markIntegrated(bookId: 5000, archiveId: 20)

        let predicate = cache.makeIntegratedBookPredicate(forArchiveIds: Set(1 ... 20))
        let books = (1 ... 8500).map { id in
            BooksData(id: id, book: "Book \(id)", archive: ((id - 1) % 20) + 1, muallif: 1)
        }
        let integratedIds = books.filter(predicate).map(\.id)
        #expect(integratedIds == [1, 5000])
    }

    @Test("applyArchiveChanges memutar mark dan unmark secara berurutan pada arsip yang sama")
    func testApplyArchiveChangesPreservesOrder() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let cache = harness.integrationCache

        cache.applyArchiveChanges([
            .init(bookId: 10, oldArchiveId: nil, newArchiveId: 1),
            .init(bookId: 10, oldArchiveId: 1, newArchiveId: 2),
            .init(bookId: 20, oldArchiveId: 1, newArchiveId: nil),
            .init(bookId: 20, oldArchiveId: nil, newArchiveId: 1),
        ])

        #expect(!cache.isIntegrated(bookId: 10, archiveId: 1))
        #expect(cache.isIntegrated(bookId: 10, archiveId: 2))
        #expect(cache.isIntegrated(bookId: 20, archiveId: 1))
    }
}
