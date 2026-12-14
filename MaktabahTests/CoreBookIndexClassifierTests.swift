//
//  CoreBookIndexClassifierTests.swift
//  MaktabahTests
//

import Foundation
@testable import Maktabah_Debug
import Testing

@Suite("Core Book Index Classifier Tests")
struct CoreBookIndexClassifierTests {
    @Test("BundleBookIndexEntry decodes authno when present, null, or omitted")
    func testDecodeBundleBookIndexEntryAuthno() throws {
        let json = """
        [
          {"bkid": 1, "filename": "1.sqlite.zst", "release": "v1.0", "size_zst": 53829, "authno": 513},
          {"bkid": 2, "filename": "2.sqlite.zst", "release": "v1.7", "size_zst": null, "authno": null},
          {"bkid": 3, "filename": "3.sqlite.zst", "release": "v1.0"}
        ]
        """
        let data = try #require(json.data(using: .utf8))
        let entries = try JSONDecoder().decode([BundleBookIndexEntry].self, from: data)

        #expect(entries.count == 3)
        #expect(entries[0].bkid == 1)
        #expect(entries[0].authno == 513)
        #expect(entries[1].authno == nil)
        #expect(entries[2].authno == nil)
    }

    @Test("Bundle Mode classifies books and authors using isolated index snapshot including gap IDs")
    func testBundleModeIndexSnapshotClassification() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let indexCache = BookDownloadIndexCache()
        indexCache.setCoreIndexIdsForTesting(
            (books: [1, 147_062, 151_203], authors: [513, 3169])
        )
        let classifier = CoreBookOriginClassifier(
            configProvider: harness.configProvider,
            indexCache: indexCache,
            databaseManager: harness.databaseManager
        )

        #expect(classifier.isCoreBook(id: 1))
        #expect(!classifier.shouldRemoveBook(id: 1))
        #expect(classifier.isCoreBook(id: 147_062))
        #expect(classifier.isCoreBook(id: 151_203))

        // Gap ID <= 151_203 (e.g. 32793 / 32794) and new ID > 151_203 are non-core
        #expect(!classifier.isCoreBook(id: 32793))
        #expect(classifier.shouldRemoveBook(id: 32793))
        #expect(classifier.shouldRemoveBook(id: 32794))
        #expect(classifier.shouldRemoveBook(id: 151_233))

        // Authors
        #expect(!classifier.shouldRemoveAuthor(muallifId: 513))
        #expect(!classifier.shouldRemoveAuthor(muallifId: 3169))
        #expect(classifier.shouldRemoveAuthor(muallifId: 3181))
        #expect(classifier.shouldRemoveAuthor(muallifId: 2514))
    }

    @Test("Full Mode classifies books offline via oNum without index.json")
    func testFullModeONumClassification() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        let store = LibraryCatalogStore(
            databaseManager: harness.databaseManager,
            configProvider: harness.configProvider,
            integrationCache: harness.integrationCache,
            indexCache: BookDownloadIndexCache()
        )

        let coreBook = BooksData(id: 147_062, book: "Core Book", archive: 19, muallif: 513)
        coreBook.oNum = 147_062
        coreBook.pdfCs = 3

        let gapImportedBook = BooksData(id: 32794, book: "Imported Gap Book", archive: 20, muallif: 3181)
        gapImportedBook.oNum = nil

        let newUpdateBook = BooksData(id: 151_233, book: "New Update Book", archive: 20, muallif: 3180)
        newUpdateBook.oNum = nil

        store.setBookForTesting(coreBook, forId: coreBook.id)
        store.setBookForTesting(gapImportedBook, forId: gapImportedBook.id)
        store.setBookForTesting(newUpdateBook, forId: newUpdateBook.id)

        let classifier = CoreBookOriginClassifier(
            configProvider: harness.configProvider,
            indexCache: BookDownloadIndexCache(),
            databaseManager: harness.databaseManager,
            catalogBookLookup: { store.booksById[$0] }
        )

        #expect(classifier.isCoreBook(id: 147_062))
        #expect(!classifier.shouldRemoveBook(id: 147_062))
        #expect(!classifier.isCoreBook(id: 32794))
        #expect(classifier.shouldRemoveBook(id: 32794))
        #expect(classifier.shouldRemoveBook(id: 151_233))
    }

    @Test("Delete confirmation message formats single, uniform bulk, and mixed selections (Option 1)")
    func testDeleteConfirmationMessages() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let indexCache = BookDownloadIndexCache()
        indexCache.setCoreIndexIdsForTesting(
            (books: [1, 2], authors: [513])
        )
        let classifier = CoreBookOriginClassifier(
            configProvider: harness.configProvider,
            indexCache: indexCache,
            databaseManager: harness.databaseManager
        )

        let core1 = BooksData(id: 1, book: "Kitab Inti 1", archive: 1, muallif: 513)
        let core2 = BooksData(id: 2, book: "Kitab Inti 2", archive: 1, muallif: 513)
        let custom1 = BooksData(id: 32793, book: "Kitab Import 1", archive: 20, muallif: 3181)
        let custom2 = BooksData(id: 151_233, book: "Kitab Update 2", archive: 20, muallif: 3180)

        let singleCore = LibraryViewModel.deleteConfirmationMessage(for: [core1], classifier: classifier)
        let singleCustom = LibraryViewModel.deleteConfirmationMessage(for: [custom1], classifier: classifier)
        let multiCore = LibraryViewModel.deleteConfirmationMessage(for: [core1, core2], classifier: classifier)
        let multiCustom = LibraryViewModel.deleteConfirmationMessage(for: [custom1, custom2], classifier: classifier)
        let mixed = LibraryViewModel.deleteConfirmationMessage(for: [core1, custom1], classifier: classifier)

        #expect(singleCore == String(localized: .Library.deleteDownloadedSingleConfirmation(core1.book)))
        #expect(singleCustom == String(localized: .Library.deleteCustomSingleConfirmation(custom1.book)))
        #expect(multiCore == String(localized: .Library.deleteDownloadedMultipleConfirmation(2)))
        #expect(multiCustom == String(localized: .Library.deleteCustomMultipleConfirmation(2)))
        #expect(mixed.contains("• " + String(localized: .Library.deleteCustomMultipleConfirmation(1))))
        #expect(mixed.contains("• " + String(localized: .Library.deleteDownloadedMultipleConfirmation(1))))
    }

    @Test("Custom author shared by multiple imported books is preserved until last book removal")
    func testSharedCustomAuthorPreservedUntilLastBookRemoved() throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: true)
        let mainPath = try #require(harness.configProvider.current.mainDatabasePath)
        let specialPath = try #require(harness.configProvider.current.specialDatabasePath)
        let mainDb = try SQLiteDatabase(path: mainPath)
        let specialDb = try SQLiteDatabase(path: specialPath)

        let indexCache = BookDownloadIndexCache()
        indexCache.setCoreIndexIdsForTesting((books: [1, 2], authors: [513]))

        let classifier = CoreBookOriginClassifier(
            configProvider: harness.configProvider,
            indexCache: indexCache,
            databaseManager: harness.databaseManager
        )
        let store = LibraryCatalogStore(
            databaseManager: harness.databaseManager,
            configProvider: harness.configProvider,
            integrationCache: harness.integrationCache,
            indexCache: indexCache,
            classifier: classifier
        )

        let customAuthorId = 4001
        let customAuthor = Muallif(nama: "Custom", info: "", namaLengkap: "")
        store.updateAuthorInCache(id: customAuthorId, muallif: customAuthor)
        try specialDb.execute(query: "INSERT INTO \"Auth\" (authid, auth, oNum) VALUES (?, 'Custom', NULL);", parameters: [customAuthorId])
        try mainDb.execute(query: "INSERT INTO \"0bok\" (bkid, bk, Archive, authno) VALUES (50001, 'Book 1', 20, ?);", parameters: [customAuthorId])
        try mainDb.execute(query: "INSERT INTO \"0bok\" (bkid, bk, Archive, authno) VALUES (50002, 'Book 2', 20, ?);", parameters: [customAuthorId])

        #expect(classifier.shouldRemoveAuthor(muallifId: customAuthorId))
        #expect(harness.databaseManager.isAuthorUsed(authorId: customAuthorId))

        // Delete first book: second book still retains author
        try mainDb.execute(query: "DELETE FROM \"0bok\" WHERE bkid = 50001;")
        #expect(harness.databaseManager.isAuthorUsed(authorId: customAuthorId))
        store.removeBookFromMemory(id: 50001, muallifId: customAuthorId)
        #expect(store.getAuthorFromCache(id: customAuthorId) != nil)

        // Delete second book: author is now unused and evicted
        try mainDb.execute(query: "DELETE FROM \"0bok\" WHERE bkid = 50002;")
        #expect(!harness.databaseManager.isAuthorUsed(authorId: customAuthorId))
        store.removeBookFromMemory(id: 50002, muallifId: customAuthorId)
        #expect(store.getAuthorFromCache(id: customAuthorId) == nil)
    }

    @Test("Isolated LibraryCatalogStore and LibrarySearchCoordinator resolve harness paths cleanly")
    func testIsolatedCatalogStoreAndSearchCoordinator() async throws {
        let harness = try TestMaktabahHarness(isUsingBundleMode: false)
        try harness.seedBook(id: 777, title: "كتاب التوحيد", archiveId: 3, catId: 1)

        let store = LibraryCatalogStore(
            databaseManager: harness.databaseManager,
            configProvider: harness.configProvider,
            integrationCache: harness.integrationCache,
            indexCache: BookDownloadIndexCache()
        )
        let searchCoordinator = LibrarySearchCoordinator(
            configProvider: harness.configProvider,
            catalogStore: store,
            connectionPool: harness.connectionPool,
            pageCacheLookup: { _, _ in nil }
        )

        await store.loadData()
        await store.buildArchive()

        #expect(store.isDataLoaded)
        #expect(store.booksById[777]?.book == "كتاب التوحيد")
        #expect(store.archives[3]?.tables == ["b777"])
        #expect(
            searchCoordinator.getDatabasePath(forArchive: 3)
                == harness.archiveURLRoot.appendingPathComponent("3.sqlite").path
        )
    }
}
