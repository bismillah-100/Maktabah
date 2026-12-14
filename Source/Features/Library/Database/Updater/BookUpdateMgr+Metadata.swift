//
//  BookUpdateMgr+Metadata.swift
//  Maktabah
//
//  Created by MacBook on 06/02/26.
//

import Foundation
import OSLog

extension BookUpdateManager {
    func ensureAuthor(
        authId: Int,
        downloadURL: URL,
        workingDirectory: URL,
        newVersion: Int64
    ) async throws {
        let needsUpdate = try CatalogSQLiteWriter.shared.authorNeedsUpdate(
            authId: authId,
            newVersion: newVersion
        )
        guard needsUpdate else { return }

        let downloadedAuthURL = try await downloadFile(from: downloadURL, to: workingDirectory, SQLite: true)
        defer { FileManager.default.removeDatabaseAndSidecars(at: downloadedAuthURL) }

        guard let row = try CatalogSQLiteWriter.shared.fetchAuthorRow(from: downloadedAuthURL, authId: authId) else {
            throw NSError(domain: DatabaseError.authorNotFound(authId).localizedDescription, code: 1)
        }

        let muallif = try CatalogSQLiteWriter.shared.upsertAuthor(row)
        LibraryCatalogStore.shared.updateAuthorInCache(id: authId, muallif: muallif)
    }
}
