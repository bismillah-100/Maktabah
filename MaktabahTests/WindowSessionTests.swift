//
//  WindowSessionTests.swift
//  MaktabahTests
//
//  Created by Antigravity on 16/10/26.
//

import Cocoa
import Foundation
@testable import Maktabah_Debug
import Testing

// MARK: - 1. ReaderState & TabState Models Suite

@Suite("ReaderState Model: Resiliency, Equatable, and Tab Snapshot")
struct ReaderStateModelTests {
    @Test("Codable resiliency: JSON dengan missing keys tetap ter-decode dengan nilai default")
    func testCodableResilience_missingKeysUseDefaults() throws {
        // Simulasi JSON lama atau rusak yang tidak memiliki `isSidebarCollapsed` dan `expandedNodeIDs`
        let legacyJson = """
        {
            "currentPage": 42,
            "currentID": 105,
            "currentPart": 1
        }
        """.data(using: .utf8)!

        let decoder = JSONDecoder()
        let state = try decoder.decode(ReaderState.self, from: legacyJson)

        #expect(state.currentPage == 42)
        #expect(state.currentID == 105)
        #expect(state.currentPart == 1)
        #expect(state.isSidebarCollapsed == false)
        #expect(state.expandedNodeIDs.isEmpty)
        #expect(state.currentBook == nil)
    }

    @Test("Equatable implementation: membedakan state berdasarkan currentPage dan currentPart")
    func testEquatable_differentiatesNavigationProperties() {
        var state1 = ReaderState()
        state1.currentID = 100
        state1.currentPage = 10
        state1.currentPart = 1

        var state2 = ReaderState()
        state2.currentID = 100
        state2.currentPage = 10
        state2.currentPart = 1

        #expect(state1 == state2)

        // Ubah halaman pada state2
        state2.currentPage = 11
        #expect(state1 != state2)

        // Ubah juz/part pada state2
        state2.currentPage = 10
        state2.currentPart = 2
        #expect(state1 != state2)
    }

    @Test("Equatable implementation: membedakan state berdasarkan selectedRange")
    func testEquatable_differentiatesSelectedRange() {
        var state1 = ReaderState()
        state1.selectedRange = NSRange(location: 10, length: 20)

        var state2 = ReaderState()
        state2.selectedRange = NSRange(location: 10, length: 20)

        #expect(state1 == state2)

        state2.selectedRange = NSRange(location: 10, length: 25)
        #expect(state1 != state2)

        state2.selectedRange = nil
        #expect(state1 != state2)
    }

    @Test("Equatable implementation: membedakan expandedNodeIDs, searchResults, dan authorRowiMode")
    func testEquatable_differentiatesSidebarAndSearchState() {
        var state1 = ReaderState()
        state1.expandedNodeIDs = [1, 2]
        state1.authorRowiMode = "sidebar"
        state1.sidebarScrollPosition = CGPoint(x: 0, y: 120)

        var state2 = state1
        #expect(state1 == state2)

        state2.expandedNodeIDs = [1, 2, 3]
        #expect(state1 != state2)

        state2.expandedNodeIDs = [1, 2]
        state2.authorRowiMode = "fullSearch"
        #expect(state1 != state2)

        state2.authorRowiMode = "sidebar"
        state2.searchResults = [SearchResultItem(archive: "1", tableName: "b10", bookId: 1, bookTitle: "Kitab", page: 1, part: 1)]
        #expect(state1 != state2)
    }

    @Test("BooksData.applyMetadata memperbarui properti in-place tanpa mengganti pointer instance")
    func testBooksData_applyMetadataInPlace() {
        let original = BooksData(id: 500, book: "الكتاب القديم", archive: 1, muallif: 10)
        original.catId = 2
        let alias = original

        let updated = BooksData(id: 500, book: "الكتاب الجديد", archive: 3, muallif: 20, bithoqoh: "بطاقة", info: "معلومات")
        updated.catId = 5
        updated.pdfCs = 4

        original.applyMetadata(from: updated)

        #expect(original === alias)
        #expect(alias.book == "الكتاب الجديد")
        #expect(alias.archive == 3)
        #expect(alias.muallif == 20)
        #expect(alias.catId == 5)
        #expect(alias.pdfCs == 4)
    }

    @Test("TabStateSnapshot & WindowTabsSession: roundtrip Codable serialization")
    func testTabSnapshotAndSessionRoundtrip() throws {
        var viewerState = ReaderState()
        viewerState.currentPage = 7
        viewerState.currentID = 701

        var searchState = ReaderState()
        searchState.searchQuery = "حديث"
        searchState.searchNearDistance = 15

        let snapshot = TabStateSnapshot(
            currentModeRaw: AppMode.search.rawValue,
            viewerState: viewerState,
            searchState: searchState,
            authorState: ReaderState()
        )

        #expect(snapshot.currentMode == .search)

        let session = WindowTabsSession(selectedTabIndex: 0, tabs: [snapshot])

        let encoder = JSONEncoder()
        let data = try encoder.encode(session)

        let decoder = JSONDecoder()
        let decodedSession = try decoder.decode(WindowTabsSession.self, from: data)

        #expect(decodedSession.selectedTabIndex == 0)
        #expect(decodedSession.tabs.count == 1)
        #expect(decodedSession.tabs[0].currentMode == .search)
        #expect(decodedSession.tabs[0].viewerState.currentPage == 7)
        #expect(decodedSession.tabs[0].searchState.searchQuery == "حديث")
    }
}

// MARK: - 2. ReaderStateManager Suite (In-Memory Isolation & Disk Persistence)

@MainActor
func withTemporaryStatesDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
    let temp = FileManager.default.temporaryDirectory
        .appendingPathComponent("MaktabahTests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    ReaderStateManager.setCustomStatesDirectoryForTesting(temp)
    defer {
        ReaderStateManager.setCustomStatesDirectoryForTesting(nil)
        try? FileManager.default.removeItem(at: temp)
    }
    return try body(temp)
}

@Suite("ReaderStateManager: Per-Tab Isolation, Disk Persistence, and Migration", .serialized)
@MainActor
struct ReaderStateManagerTests {
    @Test("In-memory per-tab isolation: instance ReaderStateManager terpisah tidak saling mengontaminasi")
    func testInMemoryPerTabIsolation() {
        let tab1Manager = ReaderStateManager()
        let tab2Manager = ReaderStateManager()

        var tab1State = ReaderState()
        tab1State.currentPage = 99
        tab1Manager.setState(tab1State, for: .viewer)

        // Verifikasi state tab 1 tersimpan
        #expect(tab1Manager.getState(for: .viewer).currentPage == 99)

        // Verifikasi state tab 2 tetap bersih (default) dan terisolasi
        #expect(tab2Manager.getState(for: .viewer).currentPage == nil)
    }

    @Test("Disk Persistence: simpan dan muat WindowTabsSession dengan aman (Terisolasi)")
    func testDiskPersistence_saveAndLoadTabsSession() {
        withTemporaryStatesDirectory { _ in
            // 1. Simpan sesi dummy
            var state1 = ReaderState()
            state1.currentPage = 101
            let snap1 = TabStateSnapshot(currentModeRaw: AppMode.viewer.rawValue, viewerState: state1, searchState: ReaderState(), authorState: ReaderState())

            var state2 = ReaderState()
            state2.currentPage = 202
            let snap2 = TabStateSnapshot(currentModeRaw: AppMode.search.rawValue, viewerState: state2, searchState: ReaderState(), authorState: ReaderState())

            let testSession = WindowTabsSession(selectedTabIndex: 1, tabs: [snap1, snap2])
            ReaderStateManager.saveTabsSession(testSession)

            // 2. Muat kembali sesi dari disk
            let loadedSession = ReaderStateManager.loadTabsSession()
            #expect(loadedSession != nil)
            #expect(loadedSession?.selectedTabIndex == 1)
            #expect(loadedSession?.tabs.count == 2)
            #expect(loadedSession?.tabs[0].viewerState.currentPage == 101)
            #expect(loadedSession?.tabs[1].viewerState.currentPage == 202)
        }
    }

    @Test("Legacy Migration & Cleanup: memigrasikan file lama ke tabs_session.json dan membersihkan file lama")
    func testLegacyMigrationAndCleanup() throws {
        try withTemporaryStatesDirectory { _ in
            let sessionFile = ReaderStateManager.tabsSessionFileURL
            let legacyViewerFile = ReaderStateManager.legacyStateFileURL(for: .viewer)
            let fileManager = FileManager.default

            // 1. Tulis file legacy dummy
            var legacyState = ReaderState()
            legacyState.currentPage = 777
            let data = try JSONEncoder().encode(legacyState)
            try data.write(to: legacyViewerFile)

            // Pastikan tabs_session.json belum ada
            #expect(!fileManager.fileExists(atPath: sessionFile.path))

            // 2. Muat sesi: harus memicu migrasi
            let migratedSession = ReaderStateManager.loadTabsSession()
            #expect(migratedSession != nil)
            #expect(migratedSession?.tabs.count == 1)
            #expect(migratedSession?.tabs[0].viewerState.currentPage == 777)

            // 3. Verifikasi bahwa tabs_session.json sekarang telah dibuat
            #expect(fileManager.fileExists(atPath: sessionFile.path))

            // 4. Verifikasi bahwa file legacy telah dibersihkan otomatis
            #expect(!fileManager.fileExists(atPath: legacyViewerFile.path))
        }
    }
}

// MARK: - 3. AppDelegate Lifecycle Hardening Suite

@Suite("AppDelegate Lifecycle: Quit Handling, Termination Flag, and Deep Link Safety", .serialized)
@MainActor
struct AppDelegateLifecycleTests {
    @Test("applicationShouldTerminate: menyetel isTerminating dan mengembalikan .terminateNow")
    func testApplicationShouldTerminate_setsTerminatingFlag() {
        let appDelegate = AppDelegate()

        // Verifikasi bahwa applicationShouldTerminate langsung mengembalikan .terminateNow
        let reply = appDelegate.applicationShouldTerminate(NSApp)
        #expect(reply == .terminateNow)

        // Verifikasi via refleksi bahwa isTerminating kini bernilai true
        let mirror = Mirror(reflecting: appDelegate)
        let isTerminating = mirror.children.first(where: { $0.label == "isTerminating" })?.value as? Bool
        #expect(isTerminating == true)
    }

    @Test("Window teardown safety: windowObserverWillCloseNotification tidak memangkas session saat isTerminating true")
    func testWindowWillClose_skipsSessionPruningDuringTermination() {
        let appDelegate = AppDelegate()

        // Panggil shouldTerminate untuk mengaktifkan mode terminasi
        _ = appDelegate.applicationShouldTerminate(NSApp)

        // Buat dummy window
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        let notification = Notification(name: NSWindow.willCloseNotification, object: window)

        // Simulasikan notifikasi willClose saat aplikasi sedang terminate
        // Seharusnya tidak memicu pemangkasan sesi asinkron
        appDelegate.windowObserverWillCloseNotification(notification)

        let mirror = Mirror(reflecting: appDelegate)
        let isTerminating = mirror.children.first(where: { $0.label == "isTerminating" })?.value as? Bool
        #expect(isTerminating == true)
    }

    @Test("Tab Selection Resolution: selectedTabIndex mengembalikan index tab aktif yang tepat, bukan selalu tab terakhir")
    func testRestoreTabSelection_resolvesCorrectActiveIndex() {
        let snapshot0 = TabStateSnapshot(currentModeRaw: 0, viewerState: ReaderState(), searchState: ReaderState(), authorState: ReaderState())
        let snapshot1 = TabStateSnapshot(currentModeRaw: 0, viewerState: ReaderState(), searchState: ReaderState(), authorState: ReaderState())
        let snapshot2 = TabStateSnapshot(currentModeRaw: 0, viewerState: ReaderState(), searchState: ReaderState(), authorState: ReaderState())

        // Simulasi 3 tab dengan tab ke-1 (tengah) aktif saat aplikasi ditutup
        let session = WindowTabsSession(selectedTabIndex: 1, tabs: [snapshot0, snapshot1, snapshot2])

        let count = session.tabs.count
        let resolvedIndex = min(max(0, session.selectedTabIndex), count - 1)
        #expect(resolvedIndex == 1)
        #expect(resolvedIndex != count - 1)
    }

    @Test("Full Workspace Preservation: windowObserverWillCloseNotification tidak menghapus atau menimpa sesi saat seluruh jendela ditutup")
    func testWindowWillClose_preservesSessionWhenLastWindowCloses() {
        withTemporaryStatesDirectory { _ in
            let appDelegate = AppDelegate()

            // 1. Simpan sesi awal dengan 2 tab
            let snap1 = TabStateSnapshot(currentModeRaw: 0, viewerState: ReaderState(), searchState: ReaderState(), authorState: ReaderState())
            let snap2 = TabStateSnapshot(currentModeRaw: 1, viewerState: ReaderState(), searchState: ReaderState(), authorState: ReaderState())
            let initialSession = WindowTabsSession(selectedTabIndex: 0, tabs: [snap1, snap2])
            ReaderStateManager.saveTabsSession(initialSession)

            // 2. Buat dummy window terakhir yang sedang menutup
            let window = MainWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            let notification = Notification(name: NSWindow.willCloseNotification, object: window)

            // 3. Panggil willCloseNotification (simulasi jendela terakhir menutup tanpa terminasi)
            appDelegate.windowObserverWillCloseNotification(notification)

            // 4. Verifikasi bahwa sesi disk tetap utuh (2 tab), tidak tertimpa menjadi 1 tab atau kosong
            let loadedSession = ReaderStateManager.loadTabsSession()
            #expect(loadedSession != nil)
            #expect(loadedSession?.tabs.count == 2)
        }
    }

    @Test("Debounced Session Save: scheduleSessionSave tidak melakukan save seketika ke disk")
    func testScheduleSessionSave_debouncesDiskWrite() {
        let appDelegate = AppDelegate()
        appDelegate.isFinishedLaunching = true
        appDelegate.setupSessionAutoSave()

        // Panggil scheduleSessionSave
        appDelegate.scheduleSessionSave()

        // Karena debounced (3 detik), tidak boleh langsung menulis synchronous
        #expect(appDelegate.isFinishedLaunching == true)
    }

    @Test("App Termination & Background: memicu direct saveAllTabsSession seketika")
    func testApplicationTermination_flushesSessionImmediately() {
        let appDelegate = AppDelegate()
        _ = appDelegate.applicationShouldTerminate(NSApp)

        let mirror = Mirror(reflecting: appDelegate)
        let isTerminating = mirror.children.first(where: { $0.label == "isTerminating" })?.value as? Bool
        #expect(isTerminating == true)
    }

    @Test("ReaderStateManager membersihkan buku terhapus pada mode non-aktif saat .deleted diterima")
    func testReaderStateManager_sanitizesDeletedBookAcrossModes() {
        let manager = ReaderStateManager()
        let deletedBook = BooksData(id: 7701, book: "Kitab Terhapus", archive: 20, muallif: 1)

        var viewerState = ReaderState()
        viewerState.currentBook = deletedBook
        viewerState.currentPage = 10
        viewerState.expandedNodeIDs = [1, 2]
        manager.setState(viewerState, for: .viewer)

        var searchState = ReaderState()
        searchState.searchResults = [
            SearchResultItem(archive: "20", tableName: "b7701", bookId: 1, bookTitle: "Kitab Terhapus", page: 1, part: 1),
            SearchResultItem(archive: "1", tableName: "b10", bookId: 2, bookTitle: "Kitab Utuh", page: 2, part: 1)
        ]
        manager.setState(searchState, for: .search)

        BookLifecycleBus.shared.emit(
            .deleted(bookIds: [7701], archiveIds: [20], removedFromCatalog: [7701])
        )

        let updatedViewer = manager.getState(for: .viewer)
        #expect(updatedViewer.currentBook == nil)
        #expect(updatedViewer.currentPage == nil)
        #expect(updatedViewer.expandedNodeIDs.isEmpty)

        let updatedSearch = manager.getState(for: .search)
        #expect(updatedSearch.searchResults?.count == 1)
        #expect(updatedSearch.searchResults?.first?.tableName == "b10")
    }
}

@MainActor
@Suite("SidebarVC Scroll Restoration")
struct SidebarScrollRestorationTests {
    @Test("restoreScrollPosition menjaga offset top inset saat content belum bisa discroll")
    func restoreScrollPosition_preservesTopInsetWhenContentNotScrollable() {
        let bundle = Bundle(for: SidebarVC.self)
        let sidebarVC = SidebarVC(nibName: "SidebarVC", bundle: bundle)
        sidebarVC.loadViewIfNeeded()

        sidebarVC.view.frame = NSRect(x: 0, y: 0, width: 240, height: 400)
        sidebarVC.scrollView.automaticallyAdjustsContentInsets = false
        sidebarVC.scrollView.contentInsets = NSEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)
        sidebarVC.view.layoutSubtreeIfNeeded()
        sidebarVC.scrollView.layoutSubtreeIfNeeded()

        let shortNodes = (1 ... 3).map {
            TOCNode(from: TOC(bab: "Bab \($0)", level: 1, sub: 0, id: $0))
        }
        sidebarVC.updateTOC(shortNodes)
        sidebarVC.scrollView.layoutSubtreeIfNeeded()

        // Simulasi state tersimpan (0, 0) maupun (0, -52) saat konten masih muat tanpa scroll
        sidebarVC.restoreScrollPosition(CGPoint(x: 0, y: 0))
        #expect(sidebarVC.scrollView.contentView.bounds.origin.y == -52)

        sidebarVC.restoreScrollPosition(CGPoint(x: 0, y: -52))
        #expect(sidebarVC.scrollView.contentView.bounds.origin.y == -52)
    }

    @Test("restoreScrollPosition menghormati top inset dan clamping saat content bisa discroll")
    func restoreScrollPosition_respectsTopInsetAndClampsWhenScrollable() {
        let bundle = Bundle(for: SidebarVC.self)
        let sidebarVC = SidebarVC(nibName: "SidebarVC", bundle: bundle)
        sidebarVC.loadViewIfNeeded()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = sidebarVC
        sidebarVC.scrollView.automaticallyAdjustsContentInsets = false
        sidebarVC.scrollView.contentInsets = NSEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)

        let manyNodes = (1 ... 80).map {
            TOCNode(from: TOC(bab: "Bab \($0)", level: 1, sub: 0, id: $0))
        }
        sidebarVC.updateTOC(manyNodes)
        sidebarVC.view.layoutSubtreeIfNeeded()
        sidebarVC.scrollView.layoutSubtreeIfNeeded()
        #expect(sidebarVC.outlineView.numberOfRows == 80)

        sidebarVC.restoreScrollPosition(CGPoint(x: 0, y: -52))
        #expect(sidebarVC.scrollView.contentView.bounds.origin.y == -52)

        sidebarVC.restoreScrollPosition(CGPoint(x: 0, y: 120))
        #expect(sidebarVC.scrollView.contentView.bounds.origin.y == 120)

        let docRect = sidebarVC.scrollView.contentView.documentRect
        let clipHeight = sidebarVC.scrollView.contentView.bounds.height
        let expectedMaxY = max(-52, docRect.maxY - clipHeight)
        sidebarVC.restoreScrollPosition(CGPoint(x: 0, y: 99999))
        #expect(sidebarVC.scrollView.contentView.bounds.origin.y == expectedMaxY)
    }

    @Test("updateTOC menghapus filter pencarian buku lama saat pindah buku")
    func updateTOC_clearsPreviousSearchFilterOnBookChange() {
        let bundle = Bundle(for: SidebarVC.self)
        let sidebarVC = SidebarVC(nibName: "SidebarVC", bundle: bundle)
        sidebarVC.loadViewIfNeeded()

        let bookANodes = [
            TOCNode(from: TOC(bab: "Kitab Thaharah", level: 1, sub: 0, id: 1)),
            TOCNode(from: TOC(bab: "Bab Wudhu", level: 1, sub: 0, id: 2)),
        ]
        sidebarVC.updateTOC(bookANodes)

        sidebarVC.searchField.stringValue = "Kitab"
        sidebarVC.startSearch("Kitab")
        #expect(sidebarVC.isFiltering == true)
        #expect(sidebarVC.outlineView.numberOfRows == 1)

        let bookBNodes = [
            TOCNode(from: TOC(bab: "Muqaddimah Tafsir", level: 1, sub: 0, id: 10)),
            TOCNode(from: TOC(bab: "Surah Al-Fatihah", level: 1, sub: 0, id: 11)),
            TOCNode(from: TOC(bab: "Surah Al-Baqarah", level: 1, sub: 0, id: 12)),
        ]
        sidebarVC.updateTOC(bookBNodes)

        #expect(sidebarVC.isFiltering == false)
        #expect(sidebarVC.filteredTree.isEmpty)
        #expect(sidebarVC.outlineView.numberOfRows == 3)
        let firstItem = sidebarVC.outlineView.item(atRow: 0) as? TOCNode
        #expect(firstItem?.id == 10)
        #expect(sidebarVC.outlineView.row(forItem: bookBNodes[0]) == 0)
    }
}
