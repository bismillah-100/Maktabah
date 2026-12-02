//
//  ArchiveWriteCoordinator.swift
//  Maktabah
//

import Foundation

/// Compile-time capability token proving exclusive archive/book lock serialization
/// and suspended read-pool connections during SQLite writes.
struct ArchiveWriteLease: Sendable {
    let archiveIds: Set<Int>
    let bookIds: Set<Int>

    fileprivate init(archiveIds: Set<Int>, bookIds: Set<Int>) {
        self.archiveIds = archiveIds
        self.bookIds = bookIds
    }
}

/// Deterministic FIFO write coordinator across archive files and book IDs.
/// Coalesces only idempotent bundle-mode integrations when no subsequent mutation is queued.
actor ArchiveWriteCoordinator {
    static let shared = ArchiveWriteCoordinator()

    private struct QueueSlot {
        let id: UInt64
        let completion: Task<Void, Never>
    }

    private let connectionPool: ArchiveConnectionPool
    private var nextTokenId: UInt64 = 0
    private var archiveTails: [Int: QueueSlot] = [:]
    private var bookTails: [Int: QueueSlot] = [:]
    private var inFlightIntegrations: [Int: (tokenId: UInt64, task: Task<Void, Error>)] = [:]

    init(connectionPool: ArchiveConnectionPool = .shared) {
        self.connectionPool = connectionPool
    }

    /// Runs an idempotent download integration, coalescing duplicates only when no
    /// non-idempotent mutation (delete/update/id-change) is queued behind it for `bookId`.
    func runDeduplicatedIntegration(
        archiveId: Int,
        bookId: Int,
        operation: @escaping @Sendable (ArchiveWriteLease) async throws -> Void
    ) async throws {
        try await runDeduplicatedIntegration(
            archiveId: archiveId,
            bookId: bookId,
            prepareBeforeLease: {},
            operation: { _, lease in
                try await operation(lease)
            }
        )
    }

    func runDeduplicatedIntegration<Prepared: Sendable>(
        archiveId: Int,
        bookId: Int,
        prepareBeforeLease: @escaping @Sendable () async throws -> Prepared,
        operation: @escaping @Sendable (Prepared, ArchiveWriteLease) async throws -> Void
    ) async throws {
        if let existing = inFlightIntegrations[bookId],
           bookTails[bookId]?.id == existing.tokenId
        {
            try await existing.task.value
            return
        }

        let (tokenId, workTask) = enqueue(
            archiveIds: [archiveId],
            bookIds: [bookId],
            prepareBeforeLease: prepareBeforeLease,
            operation: operation
        )
        inFlightIntegrations[bookId] = (tokenId, workTask)
        try await workTask.value
    }

    /// Runs a serialized mutation holding locks on all sorted `archiveIds` and `bookIds`.
    func withWriteLease<T: Sendable>(
        archiveIds: Set<Int>,
        bookIds: Set<Int>,
        operation: @escaping @Sendable (ArchiveWriteLease) async throws -> T
    ) async throws -> T {
        let (_, workTask) = enqueue(
            archiveIds: archiveIds,
            bookIds: bookIds,
            prepareBeforeLease: {},
            operation: { _, lease in
                try await operation(lease)
            }
        )
        return try await workTask.value
    }

    private func enqueue<Prepared: Sendable, T: Sendable>(
        archiveIds: Set<Int>,
        bookIds: Set<Int>,
        prepareBeforeLease: @escaping @Sendable () async throws -> Prepared,
        operation: @escaping @Sendable (Prepared, ArchiveWriteLease) async throws -> T
    ) -> (UInt64, Task<T, Error>) {
        let tokenId = nextTokenId
        nextTokenId += 1

        var seenIds = Set<UInt64>()
        var predecessors: [Task<Void, Never>] = []
        for id in archiveIds.sorted() {
            if let slot = archiveTails[id], seenIds.insert(slot.id).inserted {
                predecessors.append(slot.completion)
            }
        }
        for id in bookIds.sorted() {
            if let slot = bookTails[id], seenIds.insert(slot.id).inserted {
                predecessors.append(slot.completion)
            }
        }

        let pool = connectionPool
        let workTask = Task<T, Error> { [weak self] in
            for pred in predecessors {
                await pred.value
            }

            let prepared: Prepared
            do {
                prepared = try await prepareBeforeLease()
            } catch {
                await self?.release(tokenId: tokenId, archiveIds: archiveIds, bookIds: bookIds)
                throw error
            }

            pool.suspend(archiveIds: archiveIds)
            do {
                let lease = ArchiveWriteLease(archiveIds: archiveIds, bookIds: bookIds)
                let result = try await operation(prepared, lease)
                pool.resume(archiveIds: archiveIds)
                await self?.release(tokenId: tokenId, archiveIds: archiveIds, bookIds: bookIds)
                return result
            } catch {
                pool.resume(archiveIds: archiveIds)
                await self?.release(tokenId: tokenId, archiveIds: archiveIds, bookIds: bookIds)
                throw error
            }
        }

        let completion = Task<Void, Never> { _ = try? await workTask.value }
        let slot = QueueSlot(id: tokenId, completion: completion)
        for id in archiveIds {
            archiveTails[id] = slot
        }
        for id in bookIds {
            bookTails[id] = slot
        }

        return (tokenId, workTask)
    }

    private func release(tokenId: UInt64, archiveIds: Set<Int>, bookIds: Set<Int>) {
        for id in archiveIds where archiveTails[id]?.id == tokenId {
            archiveTails.removeValue(forKey: id)
        }
        for id in bookIds {
            if bookTails[id]?.id == tokenId {
                bookTails.removeValue(forKey: id)
            }
            if inFlightIntegrations[id]?.tokenId == tokenId {
                inFlightIntegrations.removeValue(forKey: id)
            }
        }
    }
}
