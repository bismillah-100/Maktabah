//
//  BookCacheCoordinator.swift
//  Maktabah
//

import Foundation

/// Precision invalidation map per book (prevents cartesian cross-contamination during multi-archive batches).
struct BookCacheInvalidationPlan: Sendable, Equatable {
    struct ArchiveChange: Sendable, Equatable {
        let bookId: Int
        let oldArchiveId: Int?
        let newArchiveId: Int?
    }

    let archiveChanges: [ArchiveChange]
    let invalidatedBookIds: Set<Int>
    let invalidatedArchiveIds: Set<Int>
    let resetAll: Bool

    static let fullReset = BookCacheInvalidationPlan(
        archiveChanges: [],
        invalidatedBookIds: [],
        invalidatedArchiveIds: [],
        resetAll: true
    )

    static func integrated(bookId: Int, archiveId: Int) -> BookCacheInvalidationPlan {
        BookCacheInvalidationPlan(
            archiveChanges: [ArchiveChange(bookId: bookId, oldArchiveId: nil, newArchiveId: archiveId)],
            invalidatedBookIds: [bookId],
            invalidatedArchiveIds: archiveId > 0 ? [archiveId] : [],
            resetAll: false
        )
    }

    static func idChanged(oldId: Int, newId: Int, archiveId: Int?) -> BookCacheInvalidationPlan {
        BookCacheInvalidationPlan(
            archiveChanges: [
                ArchiveChange(bookId: oldId, oldArchiveId: archiveId, newArchiveId: nil),
                ArchiveChange(bookId: newId, oldArchiveId: nil, newArchiveId: archiveId),
            ],
            invalidatedBookIds: [oldId, newId],
            invalidatedArchiveIds: archiveId.map { [$0] } ?? [],
            resetAll: false
        )
    }
}

/// Lightweight DI hooks so cache invalidation can be spied/mocked in parallel unit tests.
struct BookCacheHandlers: Sendable {
    var closeArchiveConnection: @Sendable (Int) -> Void = { _ in }
    var closeAllArchiveConnections: @Sendable () -> Void = {}
    var removeBookPageCache: @Sendable (Int) -> Void = { _ in }
    var removeAllPageCaches: @Sendable () -> Void = {}
    var invalidateBookConnectionCaches: @Sendable (Int) -> Void = { _ in }
    var invalidateAllBookConnectionCaches: @Sendable () -> Void = {}
    var invalidateShortCache: @Sendable (Int) -> Void = { _ in }
    var invalidateArchiveAvailability: @Sendable (Int) -> Void = { _ in }
    var invalidateAllDatabaseRuntimeCaches: @Sendable () -> Void = {}
    var removeDownloadedBookCache: @Sendable (Int) -> Void = { _ in }
    var markIntegrated: @Sendable (Int, Int) -> Void = { _, _ in }
    var unmarkIntegrated: @Sendable (Int, Int) -> Void = { _, _ in }
    var applyArchiveChanges: (@Sendable ([BookCacheInvalidationPlan.ArchiveChange]) -> Void)? = nil
    var resetIntegrationCache: @Sendable () -> Void = {}
    var clearSearchHitResolver: @MainActor @Sendable () -> Void = {}

    static let noop = BookCacheHandlers()

    static let live = BookCacheHandlers(
        closeArchiveConnection: { ArchiveConnectionPool.shared.close(archiveId: $0) },
        closeAllArchiveConnections: { ArchiveConnectionPool.shared.closeAll() },
        removeBookPageCache: { BookPageCache.shared.remove(bookId: $0) },
        removeAllPageCaches: { BookPageCache.shared.removeAll() },
        invalidateBookConnectionCaches: { bookId in
            BookConnection.invalidateTOC(for: bookId)
            BookConnection.totalPartsCache.removeObject(forKey: NSString(string: String(bookId)))
        },
        invalidateAllBookConnectionCaches: { BookConnection.invalidateAllCaches() },
        invalidateShortCache: { DatabaseManager.shared.invalidateShortCache(bookId: $0) },
        invalidateArchiveAvailability: { DatabaseManager.shared.invalidateArchiveCache(archiveId: $0) },
        invalidateAllDatabaseRuntimeCaches: { DatabaseManager.shared.invalidateAllRuntimeCaches() },
        removeDownloadedBookCache: { BookDownloadManager.shared.removeCachedBook(bookId: $0) },
        markIntegrated: { IntegrationCache.shared.markIntegrated(bookId: $0, archiveId: $1) },
        unmarkIntegrated: { IntegrationCache.shared.unmarkIntegrated(bookId: $0, archiveId: $1) },
        applyArchiveChanges: { IntegrationCache.shared.applyArchiveChanges($0) },
        resetIntegrationCache: { IntegrationCache.shared.resetInMemoryCache() },
        clearSearchHitResolver: { SearchHitResolver.shared.clearCache() }
    )
}

/// Centralized coordinator for closing archive connections and invalidating runtime caches.
final class BookCacheCoordinator: Sendable {
    static let shared = BookCacheCoordinator(handlers: .live)

    private let handlers: BookCacheHandlers

    init(handlers: BookCacheHandlers = .noop) {
        self.handlers = handlers
    }

    convenience init(
        connectionPool: ArchiveConnectionPool,
        databaseManager: DatabaseManager,
        integrationCache: IntegrationCache,
        removeBookPageCache: @escaping @Sendable (Int) -> Void = { _ in },
        invalidateBookConnectionCaches: @escaping @Sendable (Int) -> Void = { _ in },
        removeDownloadedBookCache: @escaping @Sendable (Int) -> Void = { _ in },
        clearSearchHitResolver: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.init(handlers: BookCacheHandlers(
            closeArchiveConnection: { connectionPool.close(archiveId: $0) },
            closeAllArchiveConnections: { connectionPool.closeAll() },
            removeBookPageCache: removeBookPageCache,
            invalidateBookConnectionCaches: invalidateBookConnectionCaches,
            invalidateShortCache: { databaseManager.invalidateShortCache(bookId: $0) },
            invalidateArchiveAvailability: { databaseManager.invalidateArchiveCache(archiveId: $0) },
            invalidateAllDatabaseRuntimeCaches: { databaseManager.invalidateAllRuntimeCaches() },
            removeDownloadedBookCache: removeDownloadedBookCache,
            markIntegrated: { integrationCache.markIntegrated(bookId: $0, archiveId: $1) },
            unmarkIntegrated: { integrationCache.unmarkIntegrated(bookId: $0, archiveId: $1) },
            applyArchiveChanges: { integrationCache.applyArchiveChanges($0) },
            resetIntegrationCache: { integrationCache.resetInMemoryCache() },
            clearSearchHitResolver: clearSearchHitResolver
        ))
    }

    func closeArchiveConnections(archiveIds: Set<Int>) {
        for archiveId in archiveIds where archiveId > 0 {
            handlers.closeArchiveConnection(archiveId)
        }
    }

    func closeAllArchiveConnections() {
        handlers.closeAllArchiveConnections()
    }

    func invalidateBookRuntimeCaches(bookId: Int) {
        handlers.removeBookPageCache(bookId)
        handlers.invalidateBookConnectionCaches(bookId)
        handlers.invalidateShortCache(bookId)
        handlers.removeDownloadedBookCache(bookId)
    }

    func invalidateSynchronously(plan: BookCacheInvalidationPlan) {
        if plan.resetAll {
            handlers.removeAllPageCaches()
            handlers.invalidateAllBookConnectionCaches()
            handlers.invalidateAllDatabaseRuntimeCaches()
            handlers.resetIntegrationCache()
            return
        }

        for archiveId in plan.invalidatedArchiveIds where archiveId > 0 {
            handlers.invalidateArchiveAvailability(archiveId)
        }

        for bookId in plan.invalidatedBookIds {
            invalidateBookRuntimeCaches(bookId: bookId)
        }

        if let applyArchiveChanges = handlers.applyArchiveChanges {
            applyArchiveChanges(plan.archiveChanges)
        } else {
            for change in plan.archiveChanges {
                if let oldArchiveId = change.oldArchiveId, oldArchiveId > 0, oldArchiveId != change.newArchiveId {
                    handlers.unmarkIntegrated(change.bookId, oldArchiveId)
                }
                if let newArchiveId = change.newArchiveId, newArchiveId > 0 {
                    handlers.markIntegrated(change.bookId, newArchiveId)
                }
            }
        }
    }

    @MainActor
    func invalidateMainActorCaches(for _: BookLifecycleEvent) {
        handlers.clearSearchHitResolver()
    }
}
