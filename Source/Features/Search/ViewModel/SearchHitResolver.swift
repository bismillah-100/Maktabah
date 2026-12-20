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
    private var cacheGeneration = 0

    typealias SearchConfig = (keywords: [String], nearDistance: Int)
    typealias HitBuilder = @MainActor (SearchResultItem, SearchMode, SearchConfig) async -> CachedSearchHit?

    private let hitBuilder: HitBuilder?

    init(hitBuilder: HitBuilder? = nil) {
        self.hitBuilder = hitBuilder
        cache.countLimit = 1000
    }

    func clearCache() {
        cacheGeneration &+= 1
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

    @discardableResult func resolveHit(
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

        let generation = cacheGeneration
        let task = Task<CachedSearchHit?, Never> { @MainActor [weak self] in
            defer {
                if let self, self.cacheGeneration == generation {
                    self.inFlightTasks.removeValue(forKey: itemId)
                }
            }

            guard let self, !Task.isCancelled else {
                return nil
            }

            let resolvedPayload = if let hitBuilder = self.hitBuilder {
                await hitBuilder(item, mode, (keywords, nearDistance))
            } else {
                await self.buildCachedHit(item: item, mode: mode, config: (keywords, nearDistance))
            }

            guard !Task.isCancelled, cacheGeneration == generation, let resolvedPayload else {
                return nil
            }

            cache.setObject(resolvedPayload, forKey: key)
            return resolvedPayload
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

        let displayText = normalized.precomposedStringWithCanonicalMapping.removingHarakat()
        let snippet: SnippetResult = if mode == .near {
            displayText
                .snippetNear(
                    keywords: keywordsConverted,
                    nearDistance: config.nearDistance,
                    contextLength: 60
                )
        } else {
            displayText
                .snippetAround(keywords: keywordsConverted, contextLength: 60)
        }

        return .init(
            snippet: snippet,
            keywords: keywordsConverted,
            chapterTitle: searchContent.chapterTitle
        )
    }

    nonisolated private func buildCachedHit(
        item: SearchResultItem,
        mode: SearchMode,
        config: SearchConfig
    ) async -> CachedSearchHit? {
        guard let payload = await resolveContent(item: item, mode: mode, config: config),
              !Task.isCancelled
        else { return nil }

        let attributed: NSAttributedString = if mode == .near {
            payload.snippet.text.highlightedAttributedText(keywords: payload.keywords, nearDistance: config.nearDistance)
        } else {
            payload.snippet.text.highlightedAttributedText(keywords: payload.keywords)
        }

        return CachedSearchHit(
            snippet: attributed,
            chapterTitle: payload.chapterTitle,
            remainingCount: payload.snippet.remainingCount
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
