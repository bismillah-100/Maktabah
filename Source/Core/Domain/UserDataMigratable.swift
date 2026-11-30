//
//  UserDataMigratable.swift
//  Maktabah
//

import Foundation

/// Type-safe handle returned by each user data store so cross-DB migrations
/// remain completely reversible before any CloudKit side effects run.
struct UserDataMigrationHandle: Sendable {
    let storeName: String
    let rollback: @Sendable () async throws -> Void
    let enqueuePostCommitCloudSync: @Sendable () async -> Void
}

protocol UserDataMigratable: Sendable {
    var storeName: String { get }

    /// Migrates local SQLite bookId references without writing `sync_pending` or CloudKit calls.
    func migrateBookIdLocally(from oldId: Int, to newId: Int) async throws -> UserDataMigrationHandle
}

// MARK: - 1. AnnotationStore Participant

struct AnnotationMigrationParticipant: UserDataMigratable {
    let storeName = "annotations"
    let store: AnnotationStore
    let uploadToCloudKit: @Sendable ([Annotation]) -> Void

    static let live = AnnotationMigrationParticipant(
        store: .shared,
        uploadToCloudKit: { annotations in
            guard !annotations.isEmpty else { return }
            CloudKitSyncManager.shared.upload(annotations: annotations, trackPending: false)
        }
    )

    func migrateBookIdLocally(from oldId: Int, to newId: Int) async throws -> UserDataMigrationHandle {
        let token = try store.migrateBookIdLocally(from: oldId, to: newId)
        return UserDataMigrationHandle(
            storeName: storeName,
            rollback: { [store] in
                try store.rollbackBookIdMigration(token)
            },
            enqueuePostCommitCloudSync: { [store, uploadToCloudKit] in
                guard token.didMutate else { return }
                store.recordPostCommitPendingSync(for: token)
                uploadToCloudKit(token.migratedAnnotations)
            }
        )
    }
}

// MARK: - 2. ResultsHandler Participant

struct ResultsMigrationParticipant: UserDataMigratable {
    let storeName = "results"
    let handler: ResultsHandler
    let deleteFromCloudKit: @Sendable ([String]) -> Void
    let uploadToCloudKit: @Sendable ([SyncResult]) -> Void

    static let live = ResultsMigrationParticipant(
        handler: .shared,
        deleteFromCloudKit: { ckRecordIds in
            guard !ckRecordIds.isEmpty else { return }
            CloudKitSyncManager.shared.delete(ckRecordIds: ckRecordIds, target: .result, trackPending: false)
        },
        uploadToCloudKit: { results in
            guard !results.isEmpty else { return }
            CloudKitSyncManager.shared.uploadResultsData(folders: [], results: results, trackPending: false)
        }
    )

    func migrateBookIdLocally(from oldId: Int, to newId: Int) async throws -> UserDataMigrationHandle {
        let token = try handler.migrateBookIdLocally(from: oldId, to: newId)
        return UserDataMigrationHandle(
            storeName: storeName,
            rollback: { [handler] in
                try handler.rollbackBookIdMigration(token)
            },
            enqueuePostCommitCloudSync: { [handler, deleteFromCloudKit, uploadToCloudKit] in
                guard token.didMutate else { return }
                handler.recordPostCommitPendingSync(for: token)
                if !token.deletedCkIds.isEmpty {
                    deleteFromCloudKit(token.deletedCkIds)
                }
                if !token.migratedResults.isEmpty {
                    uploadToCloudKit(token.migratedResults)
                }
            }
        )
    }
}

// MARK: - 3. HistoryDatabaseManager Participant

struct HistoryMigrationParticipant: UserDataMigratable {
    let storeName = "history"
    let manager: HistoryDatabaseManager
    let deleteFromCloudKit: @Sendable ([String]) -> Void
    let uploadToCloudKit: @Sendable ([ReadingEntry]) -> Void

    static let live = HistoryMigrationParticipant(
        manager: .shared,
        deleteFromCloudKit: { ckRecordIds in
            guard !ckRecordIds.isEmpty else { return }
            CloudKitSyncManager.shared.delete(ckRecordIds: ckRecordIds, target: .history, trackPending: false)
        },
        uploadToCloudKit: { entries in
            guard !entries.isEmpty else { return }
            CloudKitSyncManager.shared.uploadHistory(entries: entries, trackPending: false)
        }
    )

    func migrateBookIdLocally(from oldId: Int, to newId: Int) async throws -> UserDataMigrationHandle {
        let token = try manager.migrateBookIdLocally(from: oldId, to: newId)
        return UserDataMigrationHandle(
            storeName: storeName,
            rollback: { [manager] in
                try manager.rollbackBookIdMigration(token)
            },
            enqueuePostCommitCloudSync: { [manager, deleteFromCloudKit, uploadToCloudKit] in
                guard token.didMutate else { return }
                manager.recordPostCommitPendingSync(for: token)
                if !token.ckRecordIdsToDelete.isEmpty {
                    deleteFromCloudKit(token.ckRecordIdsToDelete)
                }
                if let migrated = token.migratedEntry {
                    uploadToCloudKit([migrated])
                }
            }
        )
    }
}
