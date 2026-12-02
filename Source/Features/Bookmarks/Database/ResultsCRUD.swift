//
//  ResultsCRUD.swift
//  Maktabah
//
//  Created by MacBook on 05/12/25.
//

import Foundation
import OSLog
import SQLite3

extension ResultsHandler {
    func insertResult(
        archive: Int,
        bkId: Int,
        contentId: String,
        options: ResultSaveOptions
    ) throws {
        guard let db else { return }
        let cId = UUID().uuidString
        let now = Int64(Date().timeIntervalSince1970)

        let fCkId = try options.folderId.flatMap { try findFolderCkId(id: $0) }
        let params: [Any] = [
            options.folderId ?? NSNull(),
            options.name,
            options.query,
            archive,
            bkId,
            contentId,
            cId,
            now,
            fCkId ?? NSNull(),
            options.searchMode,
            options.nearDistance,
        ]

        var rowId: Int64 = -1
        try transaction {
            try exec(insertResultSQL, parameters: params)
            rowId = db.lastInsertRowId()
            try self.addPendingSync(ckRecordId: cId, operation: "upload")
        }

        if rowId != -1, let reloaded = try reloadSyncResult(id: rowId) {
            CloudKitSyncManager.shared.uploadResultsData(folders: [], results: [reloaded], trackPending: false)
        }
    }

    func insertResults(
        _ groupedResults: [String: GroupedResult],
        options: ResultSaveOptions
    ) throws {
        guard let db else { return }
        let now = Int64(Date().timeIntervalSince1970)
        let fCkId = try options.folderId.flatMap { try findFolderCkId(id: $0) }
        var reloadedResults: [SyncResult] = []

        try db.transaction {
            for (_, group) in groupedResults {
                if let reloaded = try insertSingleGroupedResult(group: group, options: options, now: now, fCkId: fCkId, db: db) {
                    reloadedResults.append(reloaded)
                }
            }
        }

        if !reloadedResults.isEmpty {
            CloudKitSyncManager.shared.uploadResultsData(folders: [], results: reloadedResults, trackPending: false)
        }
    }

    private func insertSingleGroupedResult(
        group: GroupedResult,
        options: ResultSaveOptions,
        now: Int64,
        fCkId: String?,
        db: SQLiteDatabase
    ) throws -> SyncResult? {
        let cId = UUID().uuidString
        let commaSeparatedContentIds = group.contentIds.joined(separator: ",")

        let params: [Any] = [
            options.folderId ?? NSNull(),
            options.name,
            options.query,
            group.archive,
            group.bkId,
            commaSeparatedContentIds,
            cId,
            now,
            fCkId ?? NSNull(),
            options.searchMode,
            options.nearDistance,
        ]

        try exec(insertResultSQL, parameters: params)
        let rowId = db.lastInsertRowId()
        try addPendingSync(ckRecordId: cId, operation: "upload")

        return rowId != -1 ? try reloadSyncResult(id: rowId) : nil
    }

    private struct SavedResultsGroup {
        let id: Int64
        let parentId: Int64?
        let lastModified: Int64?
        var items: [SavedResultsItem]
    }

    private struct RawResultRow {
        let id: Int64
        let parentId: Int64?
        let name: String
        let query: String
        let archive: Int
        let bkId: Int
        let contentId: String
        let lastModified: Int64?
        let searchMode: Int
        let nearDistance: Int
    }

    func fetchResults(forFolder folderId: Int64?) -> [ResultNode] {
        guard let db else { return [] }

        let (sql, params) = buildFetchResultsQuery(forFolder: folderId)
        var groupedResults: [String: SavedResultsGroup] = [:]

        do {
            let results = try fetchRawResultRows(db: db, sql: sql, params: params)
            groupedResults = groupRawResultRows(results)
        } catch {
            Logger.bookmarks.error("Failed to fetch results: \(error.localizedDescription, privacy: .public)")
        }

        return buildResultNodes(from: groupedResults)
    }

    func fetchAllResultsGroupedByFolder() -> [Int64?: [ResultNode]] {
        guard let db else { return [:] }
        let cols = "\(colId), \(colFolderId), \(colName), \(colQuery), \(colArchive), \(colBkId), \(colContentId), \(colResCkRecordId), \(colResLastModified), \(colSearchMode), \(colNearDistance)"
        let sql = "SELECT \(cols) FROM \(resultsTable)"

        var rowsByFolder: [Int64?: [RawResultRow]] = [:]
        do {
            let allRows = try fetchRawResultRows(db: db, sql: sql, params: [])
            for row in allRows {
                rowsByFolder[row.parentId, default: []].append(row)
            }
        } catch {
            Logger.bookmarks.error("Failed to fetch all results: \(error.localizedDescription, privacy: .public)")
            return [:]
        }

        var resultMap: [Int64?: [ResultNode]] = [:]
        for (folderId, rows) in rowsByFolder {
            let grouped = groupRawResultRows(rows)
            let nodes = buildResultNodes(from: grouped)
            if !nodes.isEmpty {
                resultMap[folderId] = nodes
            }
        }
        return resultMap
    }

    private func buildFetchResultsQuery(forFolder folderId: Int64?) -> (sql: String, params: [Any]) {
        let cols = "\(colId), \(colFolderId), \(colName), \(colQuery), \(colArchive), \(colBkId), \(colContentId), \(colResCkRecordId), \(colResLastModified), \(colSearchMode), \(colNearDistance)"
        if let fid = folderId {
            return ("SELECT \(cols) FROM \(resultsTable) WHERE \(colFolderId) = ?", [fid])
        } else {
            return ("SELECT \(cols) FROM \(resultsTable) WHERE \(colFolderId) IS NULL AND \(colFolderCkRecordId) IS NULL", [])
        }
    }

    private func fetchRawResultRows(db: SQLiteDatabase, sql: String, params: [Any]) throws -> [RawResultRow] {
        try db.fetch(query: sql, parameters: params) { row -> RawResultRow in
            RawResultRow(
                id: row.int64(at: 0),
                parentId: !row.isNull(at: 1) ? row.int64(at: 1) : nil,
                name: row.string(at: 2) ?? "",
                query: row.string(at: 3) ?? "",
                archive: row.int(at: 4),
                bkId: row.int(at: 5),
                contentId: row.string(at: 6) ?? "",
                lastModified: !row.isNull(at: 8) ? row.int64(at: 8) : nil,
                searchMode: row.int(at: 9),
                nearDistance: row.int(at: 10)
            )
        }
    }

    private func groupRawResultRows(_ results: [RawResultRow]) -> [String: SavedResultsGroup] {
        let uniqueBkIds = Array(Set(results.map(\.bkId)))
        let books = LibraryCatalogStore.shared.getBook(uniqueBkIds)
        var booksById: [Int: String] = [:]
        for b in books {
            booksById[b.id] = b.book
        }

        var groupedResults: [String: SavedResultsGroup] = [:]
        for res in results {
            let bookTitle = booksById[res.bkId] ?? ""
            let contentsId = res.contentId.components(separatedBy: ",")
            for cid in contentsId {
                guard let idInt = Int(cid) else { continue }

                let item = SavedResultsItem(
                    archive: String(res.archive),
                    tableName: String(res.bkId),
                    query: res.query,
                    bookId: idInt,
                    bookTitle: bookTitle,
                    searchMode: res.searchMode,
                    nearDistance: res.nearDistance
                )

                if groupedResults[res.name] == nil {
                    groupedResults[res.name] = SavedResultsGroup(id: res.id, parentId: res.parentId, lastModified: res.lastModified, items: [])
                }
                groupedResults[res.name]?.items.append(item)
            }
        }
        return groupedResults
    }

    private func buildResultNodes(from groupedResults: [String: SavedResultsGroup]) -> [ResultNode] {
        groupedResults.map {
            let mode = $0.value.items.first?.searchMode ?? 0
            let distance = $0.value.items.first?.nearDistance ?? 10
            return ResultNode(
                id: $0.value.id,
                parentId: $0.value.parentId,
                name: $0.key,
                lastModified: $0.value.lastModified,
                searchMode: mode,
                nearDistance: distance,
                items: $0.value.items
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func deleteResult(_ folderId: Int64?, name: String) {
        guard let db else { return }
        var ckIds: [String] = []
        let sql: String
        var params: [Any] = []

        if let fid = folderId {
            sql = "SELECT \(colResCkRecordId) FROM \(resultsTable) WHERE \(colFolderId) = ? AND \(colName) = ?"
            params = [fid, name]
        } else {
            sql = "SELECT \(colResCkRecordId) FROM \(resultsTable) WHERE \(colFolderId) IS NULL AND \(colName) = ?"
            params = [name]
        }

        do {
            ckIds = try db.fetch(query: sql, parameters: params, mapping: { $0.string(at: 0) ?? "" })

            if let fid = folderId {
                try exec("DELETE FROM \(resultsTable) WHERE \(colFolderId) = ? AND \(colName) = ?;", parameters: [fid, name])
            } else {
                try exec("DELETE FROM \(resultsTable) WHERE \(colFolderId) IS NULL AND \(colName) = ?;", parameters: [name])
            }
            for id in ckIds {
                try addPendingSync(ckRecordId: id, operation: "delete")
            }

            if !ckIds.isEmpty {
                CloudKitSyncManager.shared.delete(ckRecordIds: ckIds, target: .result, trackPending: false)
            }
        } catch {
            Logger.bookmarks.error("Failed to delete results: \(error.localizedDescription, privacy: .public)")
        }
    }

    func updateResultParent(newParentId: Int64?, oldParent: Int64?, name: String) throws {
        guard let db else { return }
        let now = Int64(Date().timeIntervalSince1970)
        let fCkId = try newParentId.flatMap { try findFolderCkId(id: $0) }

        let updateSql: String
        var params: [Any] = [newParentId ?? NSNull(), now, fCkId ?? NSNull()]

        if let old = oldParent {
            updateSql = "UPDATE \(resultsTable) SET \(colFolderId) = ?, \(colResLastModified) = ?, \(colFolderCkRecordId) = ? WHERE \(colFolderId) = ? AND \(colName) = ?;"
            params.append(contentsOf: [old, name])
        } else {
            updateSql = "UPDATE \(resultsTable) SET \(colFolderId) = ?, \(colResLastModified) = ?, \(colFolderCkRecordId) = ? WHERE \(colFolderId) IS NULL AND \(colName) = ?;"
            params.append(name)
        }

        var ckIds: [String] = []
        try transaction {
            let findCkIdSql: String
            let findCkIdParams: [Any]
            if let old = oldParent {
                findCkIdSql = "SELECT \(colResCkRecordId) FROM \(resultsTable) WHERE \(colFolderId) = ? AND \(colName) = ?"
                findCkIdParams = [old, name]
            } else {
                findCkIdSql = "SELECT \(colResCkRecordId) FROM \(resultsTable) WHERE \(colFolderId) IS NULL AND \(colName) = ?"
                findCkIdParams = [name]
            }
            ckIds = try db.fetch(query: findCkIdSql, parameters: findCkIdParams) { $0.string(at: 0) }.compactMap { $0 }

            try exec(updateSql, parameters: params)
            for ckId in ckIds {
                try self.addPendingSync(ckRecordId: ckId, operation: "upload")
            }
        }

        let whereClause = newParentId != nil ? "WHERE \(colFolderId) = ? AND \(colName) = ?" : "WHERE \(colFolderId) IS NULL AND \(colName) = ?"
        let reloadParams: [Any] = newParentId != nil ? [newParentId!, name] : [name]
        let updated = try fetchSyncResults(whereClause: whereClause, parameters: reloadParams)

        if !updated.isEmpty {
            CloudKitSyncManager.shared.uploadResultsData(folders: [], results: updated, trackPending: false)
        }
    }

    func updateResultQueryName(folderId: Int64?, oldName: String, newName: String) throws {
        guard let db else { return }
        let now = Int64(Date().timeIntervalSince1970)
        let sql: String
        var params: [Any] = []

        if let fid = folderId {
            sql = "UPDATE \(resultsTable) SET \(colName) = ?, \(colResLastModified) = ? WHERE \(colFolderId) = ? AND \(colName) = ?;"
            params = [newName, now, fid, oldName]
        } else {
            sql = "UPDATE \(resultsTable) SET \(colName) = ?, \(colResLastModified) = ? WHERE \(colFolderId) IS NULL AND \(colName) = ?;"
            params = [newName, now, oldName]
        }

        var ckIds: [String] = []
        try transaction {
            let findCkIdSql: String
            let findCkIdParams: [Any]
            if let fid = folderId {
                findCkIdSql = "SELECT \(colResCkRecordId) FROM \(resultsTable) WHERE \(colFolderId) = ? AND \(colName) = ?"
                findCkIdParams = [fid, oldName]
            } else {
                findCkIdSql = "SELECT \(colResCkRecordId) FROM \(resultsTable) WHERE \(colFolderId) IS NULL AND \(colName) = ?"
                findCkIdParams = [oldName]
            }
            ckIds = try db.fetch(query: findCkIdSql, parameters: findCkIdParams) { $0.string(at: 0) }.compactMap { $0 }

            try exec(sql, parameters: params)

            for ckId in ckIds {
                try self.addPendingSync(ckRecordId: ckId, operation: "upload")
            }
        }

        let whereClause = folderId != nil ? "WHERE \(colFolderId) = ? AND \(colName) = ?" : "WHERE \(colFolderId) IS NULL AND \(colName) = ?"
        let reloadParams: [Any] = folderId != nil ? [folderId!, newName] : [newName]
        let updatedResults = try fetchSyncResults(whereClause: whereClause, parameters: reloadParams)

        if !updatedResults.isEmpty {
            CloudKitSyncManager.shared.uploadResultsData(folders: [], results: updatedResults, trackPending: false)
        }
    }

    func updateResultsFolder(oldFolderId: Int64, newFolderId: Int64) {
        let now = Int64(Date().timeIntervalSince1970)

        do {
            var updatedResults: [SyncResult] = []
            try transaction {
                let fCkId = try findFolderCkId(id: newFolderId)
                let updateSql = "UPDATE \(resultsTable) SET \(colFolderId) = ?, \(colResLastModified) = ?, \(colFolderCkRecordId) = ? WHERE \(colFolderId) = ?;"
                let params: [Any] = [newFolderId, now, fCkId ?? NSNull(), oldFolderId]
                try exec(updateSql, parameters: params)

                updatedResults = try fetchSyncResults(whereClause: "WHERE \(colFolderId) = ?", parameters: [newFolderId])

                for res in updatedResults {
                    if let ckId = res.ckRecordId {
                        try self.addPendingSync(ckRecordId: ckId, operation: "upload")
                    }
                }
            }

            if !updatedResults.isEmpty {
                CloudKitSyncManager.shared.uploadResultsData(folders: [], results: updatedResults, trackPending: false)
            }
        } catch {
            Logger.bookmarks.error("Failed to update results folder: \(error.localizedDescription, privacy: .public)")
        }
    }

    func migrateBookId(from oldId: Int, to newId: Int) throws -> [SyncResult] {
        let token = try migrateBookIdLocally(from: oldId, to: newId)
        recordPostCommitPendingSync(for: token)
        return token.migratedResults
    }

    func migrateBookIdLocally(from oldId: Int, to newId: Int) throws -> ResultsMigrationRollback {
        guard let db, oldId != newId else {
            return ResultsMigrationRollback(
                oldId: oldId,
                newId: newId,
                previousOldRows: [],
                previousConflictingTargetRows: [],
                deletedCkIds: [],
                migratedResults: []
            )
        }
        var state = ResultMigrationState(now: Int64(Date().timeIntervalSince1970))

        try transaction {
            let oldRows = try fetchSyncResults(whereClause: "WHERE \(colBkId) = ?", parameters: [oldId])
            guard !oldRows.isEmpty else { return }
            state.previousOldRows = oldRows

            for oldRow in oldRows {
                guard let oldRowId = oldRow.id else { continue }
                if let reloaded = try migrateSingleResultRow(
                    db: db,
                    oldRow: oldRow,
                    oldRowId: oldRowId,
                    newId: newId,
                    state: &state
                ) {
                    state.updatedResults.append(reloaded)
                }
            }
        }

        return ResultsMigrationRollback(
            oldId: oldId,
            newId: newId,
            previousOldRows: state.previousOldRows,
            previousConflictingTargetRows: Array(state.previousConflictsById.values),
            deletedCkIds: state.deletedCkIds,
            migratedResults: state.updatedResults
        )
    }

    private struct ResultMigrationState {
        let now: Int64
        var previousOldRows: [SyncResult] = []
        var previousConflictsById: [Int64: SyncResult] = [:]
        var deletedCkIds: [String] = []
        var updatedResults: [SyncResult] = []
    }

    private func migrateSingleResultRow(
        db: SQLiteDatabase,
        oldRow: SyncResult,
        oldRowId: Int64,
        newId: Int,
        state: inout ResultMigrationState
    ) throws -> SyncResult? {
        if let existing = try findConflict(db: db, oldRow: oldRow, newId: newId) {
            if state.previousConflictsById[existing.id] == nil,
               let snapshot = try reloadSyncResult(id: existing.id)
            {
                state.previousConflictsById[existing.id] = snapshot
            }
            if let oldCkId = oldRow.ckRecordId {
                state.deletedCkIds.append(oldCkId)
            }
            return try mergeConflictingResult(
                oldRow: oldRow,
                oldRowId: oldRowId,
                existing: existing,
                now: state.now,
                trackPending: false
            )
        }
        return try updateMigratedResult(
            oldRowId: oldRowId,
            newId: newId,
            now: state.now,
            trackPending: false
        )
    }

    func rollbackBookIdMigration(_ token: ResultsMigrationRollback) throws {
        guard token.didMutate, db != nil else { return }

        try transaction {
            let oldRowIds = token.previousOldRows.compactMap(\.id)
            if !oldRowIds.isEmpty {
                let placeholders = String(repeating: "?,", count: oldRowIds.count).dropLast()
                try exec("DELETE FROM \(resultsTable) WHERE \(colId) IN (\(placeholders));", parameters: oldRowIds)
            }

            let restoreSQL = """
            INSERT OR REPLACE INTO \(resultsTable) (
                \(allResultsColumns)
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """

            for targetRow in token.previousConflictingTargetRows {
                guard let rowId = targetRow.id else { continue }
                try exec(restoreSQL, parameters: [
                    rowId,
                    targetRow.folderId ?? NSNull(),
                    targetRow.name,
                    targetRow.query,
                    targetRow.archive,
                    targetRow.bkId,
                    targetRow.contentId,
                    targetRow.ckRecordId ?? NSNull(),
                    targetRow.lastModified ?? NSNull(),
                    targetRow.folderCkRecordId ?? NSNull(),
                    targetRow.searchMode,
                    targetRow.nearDistance,
                ])
            }

            for oldRow in token.previousOldRows {
                guard let rowId = oldRow.id else { continue }
                try exec(restoreSQL, parameters: [
                    rowId,
                    oldRow.folderId ?? NSNull(),
                    oldRow.name,
                    oldRow.query,
                    oldRow.archive,
                    oldRow.bkId,
                    oldRow.contentId,
                    oldRow.ckRecordId ?? NSNull(),
                    oldRow.lastModified ?? NSNull(),
                    oldRow.folderCkRecordId ?? NSNull(),
                    oldRow.searchMode,
                    oldRow.nearDistance,
                ])
            }
        }
    }

    func recordPostCommitPendingSync(for token: ResultsMigrationRollback) {
        guard token.didMutate else { return }
        for ckId in token.deletedCkIds {
            try? addPendingSync(ckRecordId: ckId, operation: "delete")
        }
        for res in token.migratedResults {
            if let ckId = res.ckRecordId {
                try? addPendingSync(ckRecordId: ckId, operation: "upload")
            }
        }
    }

    private struct ConflictRow {
        let id: Int64
        let contentId: String
    }

    private func findConflict(db: SQLiteDatabase, oldRow: SyncResult, newId: Int) throws -> ConflictRow? {
        let conflictSql: String
        let conflictParams: [Any]
        if let fid = oldRow.folderId {
            conflictSql = "SELECT \(colId), \(colContentId) FROM \(resultsTable) WHERE \(colFolderId) = ? AND \(colName) = ? AND \(colBkId) = ? LIMIT 1"
            conflictParams = [fid, oldRow.name, newId]
        } else {
            conflictSql = "SELECT \(colId), \(colContentId) FROM \(resultsTable) WHERE \(colFolderId) IS NULL AND \(colName) = ? AND \(colBkId) = ? LIMIT 1"
            conflictParams = [oldRow.name, newId]
        }

        let conflicts = try db.fetch(query: conflictSql, parameters: conflictParams) { row in
            ConflictRow(id: row.int64(at: 0), contentId: row.string(at: 1) ?? "")
        }
        return conflicts.first
    }

    private func mergeConflictingResult(
        oldRow: SyncResult,
        oldRowId: Int64,
        existing: ConflictRow,
        now: Int64,
        trackPending: Bool = true
    ) throws -> SyncResult? {
        let oldCids = Set(oldRow.contentId.components(separatedBy: ",").filter { !$0.isEmpty })
        let existingCids = Set(existing.contentId.components(separatedBy: ",").filter { !$0.isEmpty })
        let mergedCids = oldCids.union(existingCids).sorted().joined(separator: ",")

        let updateExistingSql = "UPDATE \(resultsTable) SET \(colContentId) = ?, \(colResLastModified) = ? WHERE \(colId) = ?"
        try exec(updateExistingSql, parameters: [mergedCids, now, existing.id])
        try exec("DELETE FROM \(resultsTable) WHERE \(colId) = ?", parameters: [oldRowId])

        if trackPending, let oldCkId = oldRow.ckRecordId {
            try addPendingSync(ckRecordId: oldCkId, operation: "delete")
        }
        guard let reloaded = try reloadSyncResult(id: existing.id) else { return nil }
        if trackPending, let ckId = reloaded.ckRecordId {
            try addPendingSync(ckRecordId: ckId, operation: "upload")
        }
        return reloaded
    }

    private func updateMigratedResult(
        oldRowId: Int64,
        newId: Int,
        now: Int64,
        trackPending: Bool = true
    ) throws -> SyncResult? {
        let updateSql = "UPDATE \(resultsTable) SET \(colBkId) = ?, \(colResLastModified) = ? WHERE \(colId) = ?"
        try exec(updateSql, parameters: [newId, now, oldRowId])

        guard let reloaded = try reloadSyncResult(id: oldRowId) else { return nil }
        if trackPending, let ckId = reloaded.ckRecordId {
            try addPendingSync(ckRecordId: ckId, operation: "upload")
        }
        return reloaded
    }

    func fetchResults(byCkRecordIds ckRecordIds: [String]) -> [SyncResult] {
        var results: [SyncResult] = []
        for chunk in ckRecordIds.chunked(into: 500) {
            let placeholders = String(repeating: "?,", count: chunk.count).dropLast()
            if let fetched = try? fetchSyncResults(whereClause: "WHERE \(colResCkRecordId) IN (\(placeholders))", parameters: chunk) {
                results.append(contentsOf: fetched)
            }
        }
        return results
    }

    func fetchAllSyncResults() -> [SyncResult] {
        do {
            return try fetchSyncResults()
        } catch {
            Logger.bookmarks.error("Failed to fetch all sync results: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}
