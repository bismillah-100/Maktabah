//
//  SearchTests.swift
//  MaktabahTests
//

import Foundation
@testable import Maktabah_Debug
import Testing

struct SearchTests {
    // MARK: - 1. FtsQueryParser Tests

    @Test("FtsQueryParser: Format query sesuai SearchMode (phrase, contains, or, near)")
    func testFtsQueryParser_modes() {
        let query = "إنما الأعمال بالنيات"

        // Mode Phrase: menghasilkan string quoted
        let phraseResult = FtsQueryParser.buildFtsQuery(query: query, mode: .phrase)
        #expect(phraseResult.hasPrefix("\""))
        #expect(phraseResult.hasSuffix("\""))

        // Mode Contains: dipisahkan oleh operator 'AND'
        let containsResult = FtsQueryParser.buildFtsQuery(query: query, mode: .contains)
        #expect(containsResult.contains(" AND "))

        // Mode Or: dipisahkan oleh operator 'OR'
        let orResult = FtsQueryParser.buildFtsQuery(query: query, mode: .or)
        #expect(orResult.contains(" OR "))

        // Mode Near: menggunakan sintaks NEAR(...)
        let nearResult = FtsQueryParser.buildFtsQuery(query: "الصلاة الصيام", mode: .near, nearDistance: 5)
        #expect(nearResult.contains("NEAR("))
        #expect(nearResult.contains(", 5)"))
    }

    @Test("FtsQueryParser: Deteksi dan ekstraksi sintaks explicit NEAR manual oleh user")
    func testFtsQueryParser_explicitNear() {
        let query1 = "الصلاة NEAR/7 الزكاة"
        let distance1 = FtsQueryParser.extractNearDistance(query: query1)
        #expect(distance1 == 7)

        let parsedQuery1 = FtsQueryParser.buildFtsQuery(query: query1, mode: .contains)
        #expect(parsedQuery1.contains("NEAR("))
        #expect(parsedQuery1.contains(", 7)"))

        // Dengan angka arab timur: NEAR/١٥
        let queryArabicDigits = "الإيمان NEAR/١٥ الإحسان"
        let distanceArabic = FtsQueryParser.extractNearDistance(query: queryArabicDigits)
        #expect(distanceArabic == 15)
    }

    @Test("FtsQueryParser: Ekstraksi keyword bersih untuk snippet highlighting")
    func testFtsQueryParser_extractKeywords() {
        let query = "قَالَ رَسُولُ اللَّهِ"
        let keywords = FtsQueryParser.extractKeywords(query: query, mode: .contains)

        // Harakat harus di-strip dalam keyword list
        #expect(!keywords.isEmpty)
        for kw in keywords {
            #expect(!kw.contains("\u{064E}")) // Fathah
            #expect(!kw.contains("\u{064F}")) // Dammah
        }
    }

    @Test("FtsQueryParser: Stemming query selaras dengan index FTS untuk huruf hamza")
    func testFtsQueryParser_hamzaCarrierAlignment() {
        let query = FtsQueryParser.buildFtsQuery(query: "سن سنة سيئة", mode: .contains)
        #expect(query == "\"سن\" AND \"سنه\" AND \"سيئه\"")

        let keywords = FtsQueryParser.extractKeywords(query: "سيئة", mode: .contains)
        #expect(keywords == ["سيئة"])
    }

    @Test("Snippet: Mempertahankan teks asli سيئة dan tetap ter-highlight")
    func testSnippet_preservesHamzaCarrier() {
        let text = "من سن سنة سيئة".removingHarakat()
        let snippet = text.snippetAround(keywords: ["سيئة"], contextLength: 60)

        #expect(snippet.text.contains("سيئة"))
        #expect(!snippet.text.contains("سيية"))
        #expect(!text.findArabicMatchingRanges(keywords: ["سيئة"]).isEmpty)
    }

    @Test("FtsQueryParser: hamza waw, NFD, presentation forms, dan tatweel selaras dengan index")
    func testFtsQueryParser_hamzaWawAndNormalizationForms() {
        #expect(FtsQueryParser.buildFtsQuery(query: "سؤال", mode: .contains) == "\"سؤال\"")
        #expect(FtsQueryParser.buildFtsQuery(query: "مؤمن", mode: .contains) == "\"مؤمن\"")

        let nfd = "سي\u{064A}\u{0654}ة"
        let presentation = "\u{FEB3}\u{FEF4}\u{FE8C}\u{FE94}"
        #expect(FtsQueryParser.buildFtsQuery(query: nfd, mode: .contains) == "\"سيئه\"")
        #expect(FtsQueryParser.buildFtsQuery(query: presentation, mode: .contains) == "\"سيئه\"")
        #expect(FtsQueryParser.buildFtsQuery(query: "سَيِّئَـةٌ", mode: .contains) == "\"سيئه\"")

        #expect(FtsQueryParser.extractKeywords(query: presentation, mode: .contains) == ["سيئة"])
        #expect(FtsQueryParser.extractKeywords(query: nfd, mode: .contains) == ["سيئة"])
    }

    @Test("FtsQueryParser: mode phrase, or, dan near mempertahankan hamza carrier")
    func testFtsQueryParser_modesPreserveHamzaCarrier() {
        #expect(FtsQueryParser.buildFtsQuery(query: "سيئة مؤمن", mode: .phrase) == "\"سيئه مؤمن\"")
        #expect(FtsQueryParser.buildFtsQuery(query: "سيئة مؤمن", mode: .or) == "\"سيئه\" OR \"مؤمن\"")
        #expect(FtsQueryParser.buildFtsQuery(query: "سيئة مؤمن", mode: .near, nearDistance: 3) == "NEAR(\"سيئه\" \"مؤمن\", 3)")
        #expect(FtsQueryParser.buildFtsQuery(query: "سيئة NEAR/4 مؤمن", mode: .contains) == "NEAR(\"سيئه\" \"مؤمن\", 4)")
    }

    @Test("Snippet: jalur highlight produksi menandai substring سيئة dengan tepat")
    func testSnippet_highlightPathPreservesHamzaCarrier() {
        let text = "من سن سنة سيئة".removingHarakat()
        let keywords = FtsQueryParser.extractKeywords(query: "سيئة", mode: .contains)
        let snippet = text.snippetAround(keywords: keywords, contextLength: 60)
        let ranges = snippet.text.findArabicMatchingRanges(keywords: keywords)

        #expect(ranges.count == 1)
        if let range = ranges.first {
            #expect((snippet.text as NSString).substring(with: range) == "سيئة")
        }

        let attributed = snippet.text.highlightedAttributedText(keywords: keywords)
        #expect(attributed.string == snippet.text)
    }

    @Test("Snippet: teks NFD dan mode near mempertahankan hamza carrier")
    func testSnippet_nfdAndNearPreserveHamzaCarrier() {
        let nfd = "من سنة سي\u{064A}\u{0654}ة"
        let display = nfd.precomposedStringWithCanonicalMapping.removingHarakat()
        #expect(display.contains("سيئة"))
        #expect(!display.contains("سيية"))

        let keywords = FtsQueryParser.extractKeywords(query: "سيئة مؤمن", mode: .near)
        let text = "من سنة سيئة مؤمن".removingHarakat()
        let snippet = text.snippetNear(keywords: keywords, nearDistance: 5, contextLength: 60)
        #expect(!snippet.text.findArabicMatchingRanges(keywords: keywords).isEmpty)
    }

    // MARK: - 2. SearchResultsSorter Tests

    @Test("SearchResultsSorter: Sorting hasil pencarian berdasarkan judul, juz/part, dan halaman")
    func testSearchResultsSorter() {
        var items = [
            SearchResultItem(archive: "1", tableName: "b1", bookId: 1, bookTitle: "Buku B", page: 10, part: 2),
            SearchResultItem(archive: "1", tableName: "b1", bookId: 2, bookTitle: "Buku A", page: 50, part: 1),
            SearchResultItem(archive: "1", tableName: "b1", bookId: 3, bookTitle: "Buku A", page: 12, part: 1),
            SearchResultItem(archive: "1", tableName: "b1", bookId: 4, bookTitle: "Buku A", page: 5, part: 2)
        ]

        // 1. Sort by Book Title (Ascending)
        SearchResultsSorter.sort(&items, by: .bookTitle, ascending: true)
        #expect(items[0].bookTitle == "Buku A")
        #expect(items[1].bookTitle == "Buku A")
        #expect(items[2].bookTitle == "Buku A")
        #expect(items[3].bookTitle == "Buku B")

        // 2. Sort by Page (Ascending) di dalam buku/part yang sama
        SearchResultsSorter.sort(&items, by: .page, ascending: true)
        let bukuAPart1 = items.filter { $0.bookTitle == "Buku A" && $0.part == 1 }
        #expect(bukuAPart1.count == 2)
        #expect(bukuAPart1[0].page == 12)
        #expect(bukuAPart1[1].page == 50)

        // 3. Sort by Part (Ascending)
        SearchResultsSorter.sort(&items, by: .part, ascending: true)
        let firstPart = items.first(where: { $0.bookTitle == "Buku A" })
        #expect(firstPart?.part == 1)
    }

    // MARK: - 3. SearchResultBuffer Tests

    @Test("SearchResultBuffer: Batching & manual flush")
    func testSearchResultBuffer() {
        let flushedItems = LockIsolated<[SearchResultItem]>([])

        let buffer = SearchResultBuffer(batchSize: 5, flushInterval: .milliseconds(500)) { items in
            flushedItems.withValue { $0.append(contentsOf: items) }
        }

        // Tambahkan 3 item (belum mencapai batchSize 5)
        for i in 1 ... 3 {
            buffer.append(SearchResultItem(archive: "1", tableName: "b1", bookId: i, bookTitle: "Judul", page: i, part: 1))
        }

        #expect(flushedItems.value.isEmpty)

        // Panggil flush manual
        buffer.flush()

        #expect(flushedItems.value.count == 3)
    }

    // MARK: - 4. SearchViewModel Completion Cooldown Tests

    @Test("SearchViewModel: handleSearchCompletion memicu cooldown dan menghentikan status isSearching")
    @MainActor
    func testSearchViewModel_handleSearchCompletion() async throws {
        let viewModel = SearchViewModel()
        viewModel.isSearching = true

        viewModel.handleSearchCompletion()

        // Sesaat setelah memicu completion, status searching masih aktif selama cooldown
        #expect(viewModel.isSearching == true)

        // Tunggu cooldown selesai (1.0 detik di macOS)
        try await Task.sleep(for: .milliseconds(1000))
        await Task.yield()
        #expect(viewModel.isSearching == false)
    }

    @Test("SearchViewModel: stopSearch membatalkan dismissTask completion yang sedang berjalan")
    @MainActor
    func testSearchViewModel_stopSearchCancelsDismissTask() {
        let viewModel = SearchViewModel()
        viewModel.isSearching = true

        viewModel.handleSearchCompletion()
        viewModel.stopSearch()

        #expect(viewModel.isSearching == false)
    }

    @Test("SearchHitResolver: clearCache invalidates stale in-flight tasks")
    @MainActor
    func testSearchHitResolver_clearCacheInvalidatesInFlightTasks() async {
        let firstStarted = AsyncStream<Void>.makeStream()
        let secondStarted = AsyncStream<Void>.makeStream()
        var releaseFirst: CheckedContinuation<CachedSearchHit?, Never>?
        var releaseSecond: CheckedContinuation<CachedSearchHit?, Never>?
        var buildCount = 0

        let stalePayload = CachedSearchHit(
            snippet: NSAttributedString(string: "stale"),
            chapterTitle: "Stale"
        )
        let freshPayload = CachedSearchHit(
            snippet: NSAttributedString(string: "fresh"),
            chapterTitle: "Fresh"
        )

        let resolver = SearchHitResolver { _, _, _ in
            buildCount += 1

            switch buildCount {
            case 1:
                firstStarted.continuation.yield()
                return await withCheckedContinuation { releaseFirst = $0 }
            case 2:
                secondStarted.continuation.yield()
                return await withCheckedContinuation { releaseSecond = $0 }
            default:
                return CachedSearchHit(snippet: NSAttributedString(string: "unexpected"), chapterTitle: "Unexpected")
            }
        }
        let item = SearchResultItem(archive: "1", tableName: "b1", bookId: 1, bookTitle: "Book", page: 1, part: 1)

        let firstTask = Task { @MainActor in
            await resolver.resolveHit(for: item, keywords: ["query"], mode: .contains, nearDistance: 5)
        }
        for await _ in firstStarted.stream { break }

        resolver.clearCache()

        let secondTask = Task { @MainActor in
            await resolver.resolveHit(for: item, keywords: ["query"], mode: .contains, nearDistance: 5)
        }
        for await _ in secondStarted.stream { break }

        releaseFirst?.resume(returning: stalePayload)
        #expect(await firstTask.value == nil)
        #expect(resolver.cachedHit(for: item) == nil)

        let replacementTask = Task { @MainActor in
            await resolver.resolveHit(for: item, keywords: ["query"], mode: .contains, nearDistance: 5)
        }
        await Task.yield()
        #expect(buildCount == 2)

        releaseSecond?.resume(returning: freshPayload)
        #expect(await secondTask.value?.chapterTitle == "Fresh")
        #expect(await replacementTask.value?.chapterTitle == "Fresh")
        #expect(resolver.cachedHit(for: item)?.chapterTitle == "Fresh")
    }

    @Test("BookTableName mengekstrak dan memformat nama tabel secara konsisten")
    func testBookTableNameHelpers() {
        #expect(BookTableName.numericIdString(from: "5") == "5")
        #expect(BookTableName.numericIdString(from: "b123") == "123")
        #expect(BookTableName.bookId(from: "5") == 5)
        #expect(BookTableName.bookId(from: "b123") == 123)
        #expect(BookTableName.prefixedTableName(from: "5") == "b5")
        #expect(BookTableName.prefixedTableName(from: "b123") == "b123")
    }

    // MARK: - 5. Book ID Migration & Table Prefix Tests

    @Test("SearchViewModel.migrateBookId mencocokkan tableName, menjaga rowId bookId, dan migrasi targetBookId")
    @MainActor
    func testSearchViewModel_migrateBookId() {
        let viewModel = SearchViewModel()
        viewModel.selectedBookIds = [42, 99]
        viewModel.targetBookId = "b42"
        viewModel.results = [
            SearchResultItem(archive: "1", tableName: "b42", bookId: 7, bookTitle: "Lama", page: 7, part: 1),
            SearchResultItem(
                archive: "1",
                tableName: "b42",
                bookId: 8,
                bookTitle: "Lama",
                page: 8,
                part: 1,
                attributedText: NSAttributedString(string: "cuplikan lama")
            ),
            SearchResultItem(archive: "1", tableName: "b100", bookId: 42, bookTitle: "Kitab Lain", page: 42, part: 1)
        ]

        viewModel.migrateBookId(from: 42, to: 500)

        #expect(viewModel.selectedBookIds == [99, 500])
        #expect(viewModel.targetBookId == "b500")
        #expect(viewModel.results[0].tableName == "b500")
        #expect(viewModel.results[0].bookId == 7)
        #expect(viewModel.results[0].hasResolvedSnippet == false)
        #expect(viewModel.results[1].tableName == "b500")
        #expect(viewModel.results[1].hasResolvedSnippet == true)
        #expect(viewModel.results[1].attributedText.string == "cuplikan lama")
        #expect(viewModel.results[2].tableName == "b100")
        #expect(viewModel.results[2].bookId == 42)
    }
}

/// Helper isolation wrapper untuk testing callback asynchronous
private final class LockIsolated<T>: @unchecked Sendable {
    private var _value: T
    private let lock = NSLock()

    init(_ value: T) {
        _value = value
    }

    var value: T {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func withValue(_ mutate: (inout T) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        mutate(&_value)
    }
}
