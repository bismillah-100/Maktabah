//
//  SearchHitResolver.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 27/09/26.
//

import Foundation

final class CachedSearchHit: Sendable {
    nonisolated(unsafe) let snippet: NSAttributedString
    let chapterTitle: String
    let remainingCount: Int

    init(snippet: NSAttributedString, chapterTitle: String, remainingCount: Int = 0) {
        self.snippet = snippet
        self.chapterTitle = chapterTitle
        self.remainingCount = remainingCount
    }
}

@MainActor
final class SearchHitResolver {
    static let shared = SearchHitResolver()

    private let cache = NSCache<NSString, CachedSearchHit>()
    private var inFlightTasks: [String: Task<CachedSearchHit?, Never>] = [:]

    typealias SearchConfig = (keywords: [String], nearDistance: Int)

    private init() {
        cache.countLimit = 1000
    }

    func clearCache() {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
        cache.removeAllObjects()
    }

    func cachedHit(for item: SearchResultItem) -> CachedSearchHit? {
        cache.object(forKey: item.id as NSString)
    }

    func cachedSnippet(for item: SearchResultItem) -> NSAttributedString? {
        cachedHit(for: item)?.snippet
    }

    func cachedChapterTitle(for item: SearchResultItem) -> String? {
        cachedHit(for: item)?.chapterTitle
    }

    func resolveHit(
        for item: SearchResultItem,
        keywords: [String],
        mode: SearchMode,
        nearDistance: Int
    ) async -> CachedSearchHit? {
        let itemId = item.id
        let key = itemId as NSString

        if let cached = cache.object(forKey: key) {
            return cached
        }

        if let existingTask = inFlightTasks[itemId] {
            return await existingTask.value
        }

        let task = Task<CachedSearchHit?, Never> { @MainActor [weak self] in
            defer {
                self?.inFlightTasks.removeValue(forKey: itemId)
            }

            guard let self, let payload = await resolveContent(item: item, mode: mode, config: (keywords, nearDistance)), !Task.isCancelled
            else {
                return nil
            }

            let attributed: NSAttributedString = if mode == .near {
                payload.snippet.text.highlightedAttributedText(keywords: payload.keywords, nearDistance: nearDistance)
            } else {
                payload.snippet.text.highlightedAttributedText(keywords: payload.keywords)
            }

            let resolved = CachedSearchHit(
                snippet: attributed,
                chapterTitle: payload.chapterTitle,
                remainingCount: payload.snippet.remainingCount
            )
            cache.setObject(resolved, forKey: key)
            return resolved
        }

        inFlightTasks[itemId] = task
        return await task.value
    }

    nonisolated private func resolveContent(
        item: SearchResultItem,
        mode: SearchMode,
        config: SearchConfig
    ) async -> SearchContentPayload? {
        let table = BookTableName.prefixedTableName(from: item.tableName)
        let searchContent = await LibrarySearchCoordinator.shared.fetchSingleContentAndChapter(
            archive: item.archive,
            table: table,
            rowId: item.bookId
        )
        guard !Task.isCancelled, let content = searchContent.content else { return nil }

        let bookId = BookTableName.bookId(from: item.tableName) ?? 0
        let book = LibraryCatalogStore.shared.getBook([bookId]).first
        let isMultilingual = book?.isMultiLanguage ?? false
        let isImported = book?.isImported ?? false

        let cleaned = content.nash.cleaningLineBreaks()
        let stripped = isImported ? cleaned.stripSpanTags() : cleaned
        let normalized = stripped.convertToArabicDigits(isMultilingual: isMultilingual)
        let keywordsConverted = config.keywords.map { $0.convertToArabicDigits(isMultilingual: isMultilingual) }

        let snippet: SnippetResult = if mode == .near {
            normalized
                .normalizeArabic()
                .snippetNear(
                    keywords: keywordsConverted,
                    nearDistance: config.nearDistance,
                    contextLength: 60
                )
        } else {
            normalized
                .normalizeArabic()
                .snippetAround(keywords: keywordsConverted, contextLength: 60)
        }

        return .init(
            snippet: snippet,
            keywords: keywordsConverted,
            chapterTitle: searchContent.chapterTitle
        )
    }

    func resolveSnippet(
        for item: SearchResultItem,
        config: SearchConfig,
        mode: SearchMode
    ) async -> NSAttributedString? {
        await resolveHit(
            for: item,
            keywords: config.keywords,
            mode: mode,
            nearDistance: config.nearDistance
        )?.snippet
    }
}
