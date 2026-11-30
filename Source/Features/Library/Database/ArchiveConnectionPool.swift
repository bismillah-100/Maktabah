//
//  ArchiveConnectionPool.swift
//  Maktabah
//

import Foundation
import OSLog
import Synchronization

/// Thread-safe archive connection pool with write-lease suspension so readers
/// cannot reopen archive files while SQLite write/replace operations run.
final class ArchiveConnectionPool: Sendable {
    static let shared = ArchiveConnectionPool()

    private struct PoolState: Sendable {
        var connections: [Int: BookConnection] = [:]
        var suspendedArchives: [Int: Int] = [:]
    }

    private let state = Mutex(PoolState())
    private let configProvider: any ConfigurationProviding
    private let availabilityCheck: (@Sendable (Int) -> Bool)?
    private let databaseManager: DatabaseManager

    init(
        configProvider: any ConfigurationProviding = LiveConfigurationProvider(),
        availabilityCheck: (@Sendable (Int) -> Bool)? = nil,
        databaseManager: DatabaseManager = .shared
    ) {
        self.configProvider = configProvider
        self.availabilityCheck = availabilityCheck
        self.databaseManager = databaseManager
    }

    func connection(for archiveId: Int) -> BookConnection? {
        state.withLock { poolState in
            if (poolState.suspendedArchives[archiveId] ?? 0) > 0 {
                return nil
            }
            if let existing = poolState.connections[archiveId] {
                return existing
            }
            let conn = BookConnection(
                configProvider: configProvider,
                availabilityCheck: availabilityCheck,
                databaseManager: databaseManager
            )
            do {
                try conn.connect(archive: archiveId)
                poolState.connections[archiveId] = conn
                return conn
            } catch {
                Logger.library.error("⚠️ Gagal membuka koneksi arsip \(archiveId): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
    }

    func close(archiveId: Int) {
        state.withLock { poolState in
            _ = poolState.connections.removeValue(forKey: archiveId)
        }
    }

    func closeAll() {
        state.withLock { poolState in
            poolState.connections.removeAll()
        }
    }

    /// Invoked exclusively by `ArchiveWriteCoordinator` before issuing an `ArchiveWriteLease`.
    func suspend(archiveIds: Set<Int>) {
        state.withLock { poolState in
            for id in archiveIds {
                poolState.connections.removeValue(forKey: id)
                poolState.suspendedArchives[id, default: 0] += 1
            }
        }
    }

    /// Restores read-pool access after the matching `ArchiveWriteLease` finishes.
    func resume(archiveIds: Set<Int>) {
        state.withLock { poolState in
            for id in archiveIds {
                let remaining = (poolState.suspendedArchives[id] ?? 1) - 1
                if remaining <= 0 {
                    poolState.suspendedArchives.removeValue(forKey: id)
                } else {
                    poolState.suspendedArchives[id] = remaining
                }
            }
        }
    }
}
