//
//  HistoryDatabaseManager+BookIdMigration.swift
//  Maktabah
//

import Foundation

struct HistoryMigrationRollback: Sendable {
    let oldId: Int
    let newId: Int
    let previousOldEntry: ReadingEntry?
    let previousNewEntry: ReadingEntry?
    let previousHistoryOrder: [Int]
    let didMutate: Bool
    /// Entry hasil migrasi (bookId == newId, ckRecordId == String(newId)).
    let migratedEntry: ReadingEntry?
    /// ckRecordId yang perlu dihapus dari CloudKit setelah seluruh 5 DB lokal commit.
    let ckRecordIdsToDelete: [String]
}

extension HistoryDatabaseManager {
    /// Eksekusi migrasi bookId di History.sqlite secara atomik TANPA menyentuh CloudKit/sync_pending.
    /// Aman terhadap kolisi PRIMARY KEY ketika `newId` masih tersisa (kebijakan DEL-06 soft-retain).
    func migrateBookIdLocally(from oldId: Int, to newId: Int) throws -> HistoryMigrationRollback {
        guard oldId != newId else {
            return HistoryMigrationRollback(
                oldId: oldId,
                newId: newId,
                previousOldEntry: nil,
                previousNewEntry: nil,
                previousHistoryOrder: [],
                didMutate: false,
                migratedEntry: nil,
                ckRecordIdsToDelete: []
            )
        }

        return try withDatabaseLock {
            guard let db = database else {
                throw NSError(
                    domain: "HistoryDatabaseManager",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "History database tidak terhubung."]
                )
            }
            return try performLocalBookIdMigration(db: db, from: oldId, to: newId)
        }
    }

    private func performLocalBookIdMigration(
        db: SQLiteDatabase,
        from oldId: Int,
        to newId: Int
    ) throws -> HistoryMigrationRollback {
        let fetchSQL = """
        SELECT book_id, last_content_id, last_opened_at, favorited_at, position_updated_at, updated_at, is_favorite, ck_record_id
        FROM reading_entries WHERE book_id = ? LIMIT 1;
        """
        let previousOldEntry = try db.fetch(query: fetchSQL, parameters: [oldId], mapping: ReadingEntry.init(row:)).first
        let previousNewEntry = try db.fetch(query: fetchSQL, parameters: [newId], mapping: ReadingEntry.init(row:)).first
        let previousOrder = try db.fetch(query: "SELECT book_id FROM history_order ORDER BY position;") { $0.int(at: 0) }

        let orderHasOldId = previousOrder.contains(oldId)
        guard previousOldEntry != nil || orderHasOldId else {
            return HistoryMigrationRollback(
                oldId: oldId,
                newId: newId,
                previousOldEntry: nil,
                previousNewEntry: previousNewEntry,
                previousHistoryOrder: previousOrder,
                didMutate: false,
                migratedEntry: nil,
                ckRecordIdsToDelete: []
            )
        }

        let newCkRecordId = String(newId)
        let migratedEntry = previousOldEntry.map {
            makeMigratedReadingEntry(from: $0, newId: newId, ckRecordId: newCkRecordId)
        }

        let ckIdsToDelete = collectDeletedCkRecordIds(
            previousOldEntry: previousOldEntry,
            previousNewEntry: previousNewEntry,
            newCkRecordId: newCkRecordId
        )
        let updatedOrder = buildMigratedOrder(previousOrder: previousOrder, oldId: oldId, newId: newId)

        bumpOrderMigrationEpochLocked()
        try applyLocalBookIdMigration(
            db: db,
            oldId: oldId,
            newId: newId,
            migratedEntry: migratedEntry,
            updatedOrder: orderHasOldId ? updatedOrder : nil
        )

        return HistoryMigrationRollback(
            oldId: oldId,
            newId: newId,
            previousOldEntry: previousOldEntry,
            previousNewEntry: previousNewEntry,
            previousHistoryOrder: previousOrder,
            didMutate: true,
            migratedEntry: migratedEntry,
            ckRecordIdsToDelete: ckIdsToDelete
        )
    }

    private func makeMigratedReadingEntry(
        from old: ReadingEntry,
        newId: Int,
        ckRecordId: String
    ) -> ReadingEntry {
        ReadingEntry(
            bookId: newId,
            lastContentId: old.lastContentId,
            lastOpenedAt: old.lastOpenedAt,
            favoritedAt: old.favoritedAt,
            positionUpdatedAt: old.positionUpdatedAt,
            updatedAt: Date(),
            isFavorite: old.isFavorite,
            ckRecordId: ckRecordId
        )
    }

    private func collectDeletedCkRecordIds(
        previousOldEntry: ReadingEntry?,
        previousNewEntry: ReadingEntry?,
        newCkRecordId: String
    ) -> [String] {
        var ckIdsToDelete: [String] = []
        if let oldCkId = previousOldEntry?.ckRecordId, oldCkId != newCkRecordId {
            ckIdsToDelete.append(oldCkId)
        }
        if let prevNewCkId = previousNewEntry?.ckRecordId,
           prevNewCkId != newCkRecordId,
           !ckIdsToDelete.contains(prevNewCkId)
        {
            ckIdsToDelete.append(prevNewCkId)
        }
        return ckIdsToDelete
    }

    private func buildMigratedOrder(previousOrder: [Int], oldId: Int, newId: Int) -> [Int] {
        var seen = Set<Int>()
        var updatedOrder: [Int] = []
        for id in previousOrder {
            let mapped = (id == oldId) ? newId : id
            if seen.insert(mapped).inserted {
                updatedOrder.append(mapped)
            }
        }
        return updatedOrder
    }

    private func applyLocalBookIdMigration(
        db: SQLiteDatabase,
        oldId: Int,
        newId: Int,
        migratedEntry: ReadingEntry?,
        updatedOrder: [Int]?
    ) throws {
        try db.transaction {
            if let entry = migratedEntry {
                try db.execute(query: "DELETE FROM reading_entries WHERE book_id IN (?, ?);", parameters: [oldId, newId])
                let insertSQL = """
                INSERT INTO reading_entries
                (book_id, last_content_id, last_opened_at, favorited_at, position_updated_at, updated_at, is_favorite, ck_record_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """
                try db.execute(query: insertSQL, parameters: entryParams(entry))
            }
            if let updatedOrder {
                try replaceHistoryOrder(updatedOrder)
            }
        }
    }

    func rollbackBookIdMigration(_ token: HistoryMigrationRollback) throws {
        guard token.didMutate else { return }
        try withDatabaseLock {
            guard let db = database else { return }
            try db.transaction {
                try db.execute(
                    query: "DELETE FROM reading_entries WHERE book_id IN (?, ?);",
                    parameters: [token.oldId, token.newId]
                )
                let insertSQL = """
                INSERT INTO reading_entries
                (book_id, last_content_id, last_opened_at, favorited_at, position_updated_at, updated_at, is_favorite, ck_record_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """
                if let old = token.previousOldEntry {
                    try db.execute(query: insertSQL, parameters: entryParams(old))
                }
                if let prevNew = token.previousNewEntry {
                    try db.execute(query: insertSQL, parameters: entryParams(prevNew))
                }
                bumpOrderMigrationEpochLocked()
                try replaceHistoryOrder(token.previousHistoryOrder)
            }
        }
    }

    /// Catat pending sync di History.sqlite HANYA pasca-commit seluruh 5 DB lokal.
    func recordPostCommitPendingSync(for token: HistoryMigrationRollback) {
        guard token.didMutate else { return }
        withDatabaseLock {
            for oldCkId in token.ckRecordIdsToDelete {
                try? addPendingSync(ckRecordId: oldCkId, operation: "delete")
            }
            if let newCkId = token.migratedEntry?.ckRecordId {
                try? addPendingSync(ckRecordId: newCkId, operation: "upload")
            }
        }
    }
}
