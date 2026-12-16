//
//  BookMutationEngine.swift
//  Maktabah
//

import Foundation
import OSLog

struct AuthorRowInput: Sendable, Equatable {
    let authId: Int
    let auth: String
    let inf: String
    let lng: String
    let higriD: String
    let oVer: Int
}

struct BookMutationReceipt: Sendable {
    let event: BookLifecycleEvent
    let updateResult: BookUpdateResult?
}

struct StagedOnlineApplyReceipt: Sendable {
    let result: BookUpdateResult
    let oldArchiveId: Int?
    let newArchiveId: Int
}

struct BundleIntegrationCallbacks: Sendable {
    let onDownloadProgress: (@Sendable (Int64, Int64) -> Void)?
    let onIntegrating: (@Sendable () async -> Void)?
    let onProgress: (@Sendable (IntegratePhase) async -> Void)?

    init(
        onDownloadProgress: (@Sendable (Int64, Int64) -> Void)? = nil,
        onIntegrating: (@Sendable () async -> Void)? = nil,
        onProgress: (@Sendable (IntegratePhase) async -> Void)? = nil
    ) {
        self.onDownloadProgress = onDownloadProgress
        self.onIntegrating = onIntegrating
        self.onProgress = onProgress
    }
}

protocol BookMutationExecuting: Sendable {
    @discardableResult
    func importOfflineBook(
        sourceURL: URL,
        metadata: BookMetadata?,
        authorRow: AuthorRowInput?
    ) async throws -> BookMutationReceipt

    @discardableResult
    func changeBookId(from oldId: Int, to newId: Int) async throws -> BookMutationReceipt

    func applyStagedOnlineUpdate(
        _ stagedUpdate: BookUpdateManager.StagedBookUpdate
    ) async throws -> StagedOnlineApplyReceipt

    func finalizeBatchOnlineUpdates(_ receipts: [StagedOnlineApplyReceipt]) async throws

    @discardableResult
    func deleteBook(_ book: BooksData) async throws -> BookMutationReceipt

    @discardableResult
    func deleteBooks(_ books: [BooksData]) async throws -> BookMutationReceipt
}

extension BookMutationExecuting {
    @discardableResult
    func deleteBooks(_ books: [BooksData]) async throws -> BookMutationReceipt {
        var deletedIds: Set<Int> = []
        var archiveIds: Set<Int> = []
        var removedFromCatalog: Set<Int> = []
        for book in books {
            let receipt = try await deleteBook(book)
            if case let .deleted(bIds, aIds, rIds) = receipt.event {
                deletedIds.formUnion(bIds)
                archiveIds.formUnion(aIds)
                removedFromCatalog.formUnion(rIds)
            }
        }
        return BookMutationReceipt(
            event: .deleted(bookIds: deletedIds, archiveIds: archiveIds, removedFromCatalog: removedFromCatalog),
            updateResult: nil
        )
    }
}

/// Unified mutation entry point for macOS and iOS library/update/import/delete/ID-change flows.
final class BookMutationEngine: BookMutationExecuting, Sendable {
    static let shared = BookMutationEngine()

    private let configProvider: any ConfigurationProviding
    private let archiveEngine: ArchiveSQLiteEngine
    private let catalogWriter: CatalogSQLiteWriter
    private let catalogStore: LibraryCatalogStore
    private let databaseManager: DatabaseManager
    private let classifier: CoreBookOriginClassifier
    private let writeCoordinator: ArchiveWriteCoordinator
    private let cacheCoordinator: BookCacheCoordinator
    private let lifecycleBus: BookLifecycleBus?
    private let userDataParticipants: [any UserDataMigratable]
    private let downloadBook: @Sendable (Int, Int64?, (@Sendable (Int64, Int64) -> Void)?) async throws -> URL
    private let ensureAuthor: @Sendable (BookUpdateManager.AuthorContext, URL) async throws -> Void
    private let reloadSpecialConnection: @MainActor @Sendable () -> Void

    init(
        configProvider: any ConfigurationProviding = LiveConfigurationProvider(),
        archiveEngine: ArchiveSQLiteEngine = .shared,
        catalogWriter: CatalogSQLiteWriter = .shared,
        catalogStore: LibraryCatalogStore = .shared,
        databaseManager: DatabaseManager = .shared,
        classifier: CoreBookOriginClassifier = .shared,
        writeCoordinator: ArchiveWriteCoordinator = .shared,
        cacheCoordinator: BookCacheCoordinator = .shared,
        lifecycleBus: BookLifecycleBus? = nil,
        userDataParticipants: [any UserDataMigratable] = [
            AnnotationMigrationParticipant.live,
            ResultsMigrationParticipant.live,
            HistoryMigrationParticipant.live,
        ],
        downloadBook: @escaping @Sendable (Int, Int64?, (@Sendable (Int64, Int64) -> Void)?) async throws -> URL = { bookId, expectedSize, onProgress in
            try await BookDownloadManager.shared.ensureBookDownloaded(
                bookId: bookId,
                expectedSize: expectedSize,
                onProgress: onProgress
            )
        },
        ensureAuthor: @escaping @Sendable (BookUpdateManager.AuthorContext, URL) async throws -> Void = { context, workingDirectory in
            try await BookUpdateManager.shared.ensureAuthor(
                authId: context.authId,
                downloadURL: context.downloadURL,
                workingDirectory: workingDirectory,
                newVersion: context.versionName
            )
        },
        reloadSpecialConnection: @escaping @MainActor @Sendable () -> Void = {
            TarjamahGlobalManager.shared.setupConnection()
        }
    ) {
        self.configProvider = configProvider
        self.archiveEngine = archiveEngine
        self.catalogWriter = catalogWriter
        self.catalogStore = catalogStore
        self.databaseManager = databaseManager
        self.classifier = classifier
        self.writeCoordinator = writeCoordinator
        self.cacheCoordinator = cacheCoordinator
        self.lifecycleBus = lifecycleBus
        self.userDataParticipants = userDataParticipants
        self.downloadBook = downloadBook
        self.ensureAuthor = ensureAuthor
        self.reloadSpecialConnection = reloadSpecialConnection
    }

    // MARK: - 1. Offline Import / Replace

    @discardableResult
    func importOfflineBook(
        sourceURL: URL,
        metadata: BookMetadata?,
        authorRow: AuthorRowInput?
    ) async throws -> BookMutationReceipt {
        let resolvedMetadata = try resolveOfflineImportMetadata(sourceURL: sourceURL, providedMetadata: metadata)
        let targetBookId = resolvedMetadata.bkid
        let newArchiveId = resolvedMetadata.archive

        let (existingArchiveId, result) = try await withConsistentArchiveLease(
            initialState: resolveExistingArchiveId(for: targetBookId),
            bookIds: targetBookId > 0 ? [targetBookId] : [],
            archivesForState: { self.affectedArchiveIds(newArchiveId: newArchiveId, existingArchiveId: $0) },
            resolveState: { self.resolveExistingArchiveId(for: targetBookId) }
        ) { actualExistingArchiveId, lease in
            try self.performOfflineDiskWrite(
                sourceURL: sourceURL,
                metadata: resolvedMetadata,
                authorRow: authorRow,
                oldArchiveId: actualExistingArchiveId,
                lease: lease
            )
        }

        guard result.action != .skipped else {
            return BookMutationReceipt(
                event: .integrated(bookIds: [], archiveIds: []),
                updateResult: result
            )
        }

        let plan = BookCacheInvalidationPlan(
            archiveChanges: [.init(bookId: result.bookId, oldArchiveId: existingArchiveId, newArchiveId: newArchiveId)],
            invalidatedBookIds: [result.bookId],
            invalidatedArchiveIds: Set([existingArchiveId, newArchiveId].compactMap(\.self)),
            resetAll: false
        )
        return try await publishOfflineImport(result: result, plan: plan, existingArchiveId: existingArchiveId, newArchiveId: newArchiveId)
    }

    private func publishOfflineImport(
        result: BookUpdateResult,
        plan: BookCacheInvalidationPlan,
        existingArchiveId: Int?,
        newArchiveId: Int
    ) async throws -> BookMutationReceipt {
        cacheCoordinator.invalidateSynchronously(plan: plan)

        let delta = try await catalogStore.applyBookUpdatesToMemory([result])
        let insertedByCategory = Dictionary(grouping: delta.insertedBooks, by: \.categoryId)
            .mapValues { $0.map(\.book.id) }

        let finalEvent: BookLifecycleEvent = switch result.action {
        case .updated:
            .updated(
                bookIds: [result.bookId],
                oldArchiveIds: existingArchiveId.map { [$0] } ?? [],
                newArchiveIds: [newArchiveId]
            )
        case .inserted:
            .integrated(
                bookIds: [result.bookId],
                archiveIds: [newArchiveId],
                insertedByCategory: insertedByCategory
            )
        case .skipped:
            .integrated(bookIds: [], archiveIds: [])
        }

        await emitLifecycleEvent(finalEvent)

        return BookMutationReceipt(event: finalEvent, updateResult: result)
    }

    // MARK: - 2. Batch Online Updates

    func applyStagedOnlineUpdate(
        _ stagedUpdate: BookUpdateManager.StagedBookUpdate
    ) async throws -> StagedOnlineApplyReceipt {
        let bookId = stagedUpdate.metadata.bkid
        let newArchiveId = stagedUpdate.metadata.archive

        var separateCompressedURL: URL?

        defer {
            cleanupStagedFiles(separateCompressedURL: separateCompressedURL, stagedUpdate: stagedUpdate)
        }

        if catalogWriter.bookExists(id: bookId),
           try !(catalogWriter.bookNeedsUpdate(id: bookId, newVersion: stagedUpdate.entry.versionName))
        {
            return skippedOnlineUpdateReceipt(
                for: stagedUpdate,
                bookId: bookId,
                newArchiveId: newArchiveId
            )
        }

        if let authorContext = stagedUpdate.authorContext {
            try await ensureAuthor(authorContext, stagedUpdate.workingDirectory)
        }

        separateCompressedURL = try prepareSeparateCompressedURL(for: stagedUpdate, bookId: bookId)
        let bookURLToUpsert = separateCompressedURL ?? stagedUpdate.downloadedBookURL
        try archiveEngine.convertBookDatabase(at: bookURLToUpsert, bookId: bookId)

        let (oldArchiveId, result) = try await withConsistentArchiveLease(
            initialState: resolveExistingArchiveId(for: bookId),
            bookIds: [bookId],
            archivesForState: { self.affectedArchiveIds(newArchiveId: newArchiveId, existingArchiveId: $0) },
            resolveState: { self.resolveExistingArchiveId(for: bookId) }
        ) { actualOldArchiveId, lease in
            try self.performStagedOnlineWrite(
                StagedOnlineWriteRequest(
                    stagedUpdate: stagedUpdate,
                    bookId: bookId,
                    newArchiveId: newArchiveId,
                    oldArchiveId: actualOldArchiveId,
                    downloadedBookURL: bookURLToUpsert,
                    lease: lease
                )
            )
        }

        return StagedOnlineApplyReceipt(
            result: result,
            oldArchiveId: oldArchiveId,
            newArchiveId: newArchiveId
        )
    }

    private struct StagedOnlineWriteRequest {
        let stagedUpdate: BookUpdateManager.StagedBookUpdate
        let bookId: Int
        let newArchiveId: Int
        let oldArchiveId: Int?
        let downloadedBookURL: URL
        let lease: ArchiveWriteLease
    }

    private func prepareSeparateCompressedURL(
        for stagedUpdate: BookUpdateManager.StagedBookUpdate,
        bookId: Int
    ) throws -> URL? {
        guard stagedUpdate.ftsSourceURL.standardizedFileURL == stagedUpdate.downloadedBookURL.standardizedFileURL else {
            return nil
        }
        let copyURL = stagedUpdate.downloadedBookURL.deletingLastPathComponent()
            .appendingPathComponent("zstd_stage_\(bookId)_\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: stagedUpdate.downloadedBookURL, to: copyURL)
        return copyURL
    }

    private func skippedOnlineUpdateReceipt(
        for stagedUpdate: BookUpdateManager.StagedBookUpdate,
        bookId: Int,
        newArchiveId: Int
    ) -> StagedOnlineApplyReceipt {
        StagedOnlineApplyReceipt(
            result: BookUpdateResult(
                bookId: bookId,
                catId: stagedUpdate.entry.category,
                action: .skipped
            ),
            oldArchiveId: resolveExistingArchiveId(for: bookId),
            newArchiveId: newArchiveId
        )
    }

    private func performStagedOnlineWrite(
        _ request: StagedOnlineWriteRequest
    ) throws -> BookUpdateResult {
        let exists = catalogWriter.bookExists(id: request.bookId)
        try archiveEngine.upsertStagedBook(
            ArchiveSQLiteEngine.StagedBookUpsertRequest(
                bookId: request.bookId,
                archiveId: request.newArchiveId,
                oldArchiveId: request.oldArchiveId,
                downloadedBookURL: request.downloadedBookURL,
                ftsSourceURL: request.stagedUpdate.ftsSourceURL,
                isAlreadyCompressed: true
            ),
            lease: request.lease
        )
        try catalogWriter.upsertBookMetadata(
            request.stagedUpdate.metadata,
            mode: exists ? .updateVersion : .insert
        )

        return BookUpdateResult(
            bookId: request.bookId,
            catId: request.stagedUpdate.entry.category,
            action: exists ? .updated : .inserted
        )
    }

    func finalizeBatchOnlineUpdates(_ receipts: [StagedOnlineApplyReceipt]) async throws {
        let applied = receipts.filter { $0.result.action != .skipped }
        guard !applied.isEmpty else { return }

        let archiveChanges = applied.map {
            BookCacheInvalidationPlan.ArchiveChange(
                bookId: $0.result.bookId,
                oldArchiveId: $0.oldArchiveId,
                newArchiveId: $0.newArchiveId
            )
        }
        let invalidatedBookIds = Set(applied.map(\.result.bookId))
        let invalidatedArchiveIds = Set(applied.flatMap { [$0.oldArchiveId, $0.newArchiveId].compactMap(\.self) })

        cacheCoordinator.invalidateSynchronously(
            plan: BookCacheInvalidationPlan(
                archiveChanges: archiveChanges,
                invalidatedBookIds: invalidatedBookIds,
                invalidatedArchiveIds: invalidatedArchiveIds,
                resetAll: false
            )
        )

        let delta = try await catalogStore.applyBookUpdatesToMemory(applied.map(\.result))

        let updatedEntries = applied.filter { $0.result.action == .updated }
        let insertedEntries = applied.filter { $0.result.action == .inserted }

        if !updatedEntries.isEmpty {
            let updatedIds = Set(updatedEntries.map(\.result.bookId))
            let oldArchives = Set(updatedEntries.compactMap(\.oldArchiveId))
            let newArchives = Set(updatedEntries.map(\.newArchiveId))
            await emitLifecycleEvent(
                .updated(bookIds: updatedIds, oldArchiveIds: oldArchives, newArchiveIds: newArchives)
            )
        }

        if !insertedEntries.isEmpty {
            let insertedIds = Set(insertedEntries.map(\.result.bookId))
            let archives = Set(insertedEntries.map(\.newArchiveId))
            let insertedByCategory = Dictionary(grouping: delta.insertedBooks, by: \.categoryId)
                .mapValues { $0.map(\.book.id) }
            await emitLifecycleEvent(
                .integrated(bookIds: insertedIds, archiveIds: archives, insertedByCategory: insertedByCategory)
            )
        }
    }

    // MARK: - 3. Atomic Cross-DB Change Book ID

    @discardableResult
    func changeBookId(from oldId: Int, to newId: Int) async throws -> BookMutationReceipt {
        guard oldId != newId else {
            throw NSError(
                domain: "BookMutationEngine",
                code: -10,
                userInfo: [NSLocalizedDescriptionKey: "ID baru sama dengan ID lama."]
            )
        }

        let initialArchiveId = try catalogWriter.fetchArchiveId(for: oldId)
        let (migratedArchiveId, completedHandles) = try await withConsistentArchiveLease(
            initialState: initialArchiveId,
            bookIds: [oldId, newId],
            archivesForState: { $0 > 0 ? [$0] : [] },
            resolveState: { try self.catalogWriter.fetchArchiveId(for: oldId) }
        ) { actualArchiveId, lease -> [UserDataMigrationHandle] in
            try await self.performBookIdChangeTransaction(
                from: oldId,
                to: newId,
                archiveId: actualArchiveId,
                lease: lease
            )
        }

        let event = BookLifecycleEvent.idChanged(
            oldId: oldId,
            newId: newId,
            oldArchiveId: migratedArchiveId,
            newArchiveId: migratedArchiveId
        )
        cacheCoordinator.invalidateSynchronously(
            plan: .idChanged(oldId: oldId, newId: newId, archiveId: migratedArchiveId)
        )
        await catalogStore.reloadAllData()
        await catalogStore.buildArchive()
        await emitLifecycleEvent(event)

        for handle in completedHandles {
            await handle.enqueuePostCommitCloudSync()
        }

        return BookMutationReceipt(event: event, updateResult: nil)
    }

    private func performBookIdChangeTransaction(
        from oldId: Int,
        to newId: Int,
        archiveId: Int,
        lease: ArchiveWriteLease
    ) async throws -> [UserDataMigrationHandle] {
        try archiveEngine.renameBookId(from: oldId, to: newId, archiveId: archiveId, lease: lease)

        let mainToken: MainBookIdChangeToken
        do {
            mainToken = try catalogWriter.changeBookId(from: oldId, to: newId)
        } catch {
            archiveEngine.rollbackRenameBookId(from: oldId, to: newId, archiveId: archiveId, lease: lease)
            throw error
        }

        var completed: [UserDataMigrationHandle] = []
        do {
            for participant in userDataParticipants {
                let handle = try await participant.migrateBookIdLocally(from: oldId, to: newId)
                completed.append(handle)
            }
            archiveEngine.cleanupDisplacedBackupTables(newId: newId, archiveId: archiveId, lease: lease)
            return completed
        } catch {
            for handle in completed.reversed() {
                do {
                    try await handle.rollback()
                } catch {
                    let name = handle.storeName
                    Logger.library.error("Rollback \(name, privacy: .public) gagal: \(error.localizedDescription, privacy: .public)")
                }
            }
            archiveEngine.rollbackRenameBookId(from: oldId, to: newId, archiveId: archiveId, lease: lease)
            catalogWriter.rollbackChangeBookId(mainToken)
            throw error
        }
    }

    // MARK: - 4. Delete Book

    @discardableResult
    func deleteBook(_ book: BooksData) async throws -> BookMutationReceipt {
        try await deleteBooks([book])
    }

    private struct DeletedBookEntry {
        let book: BooksData
        let removeFromCatalog: Bool
        let removeAuthorFromCache: Bool
    }

    private struct DeleteDiskWriteResult {
        let didMutateDisk: Bool
        let removeFromCatalog: Bool
        let removeAuthorFromCache: Bool
    }

    @discardableResult
    func deleteBooks(_ books: [BooksData]) async throws -> BookMutationReceipt {
        guard !books.isEmpty else {
            return BookMutationReceipt(
                event: .deleted(bookIds: [], archiveIds: [], removedFromCatalog: []),
                updateResult: nil
            )
        }

        let lockedArchives = Set(books.map(\.archive).filter { $0 > 0 })
        let lockedBookIds = Set(books.map(\.id))

        let (mutatedEntries, firstError) = try await writeCoordinator.withWriteLease(
            archiveIds: lockedArchives,
            bookIds: lockedBookIds
        ) { lease -> ([DeletedBookEntry], (any Error)?) in
            var entries: [DeletedBookEntry] = []
            var capturedError: (any Error)?
            for book in books {
                do {
                    let writeResult = try self.performDeleteDiskWrite(book: book, lease: lease)
                    if writeResult.didMutateDisk {
                        entries.append(DeletedBookEntry(
                            book: book,
                            removeFromCatalog: writeResult.removeFromCatalog,
                            removeAuthorFromCache: writeResult.removeAuthorFromCache
                        ))
                    }
                } catch {
                    if capturedError == nil { capturedError = error }
                    Logger.library.error("Gagal menghapus kitab \(book.id): \(error.localizedDescription, privacy: .public)")
                }
            }
            return (entries, capturedError)
        }

        if !mutatedEntries.isEmpty {
            let event = await publishDeletedBooks(mutatedEntries)
            if let firstError { throw firstError }
            return BookMutationReceipt(event: event, updateResult: nil)
        }

        if let firstError { throw firstError }

        return BookMutationReceipt(
            event: .deleted(bookIds: [], archiveIds: [], removedFromCatalog: []),
            updateResult: nil
        )
    }

    private func publishDeletedBooks(_ mutatedEntries: [DeletedBookEntry]) async -> BookLifecycleEvent {
        let deletedIds = Set(mutatedEntries.map(\.book.id))
        let mutatedArchives = Set(mutatedEntries.map(\.book.archive).filter { $0 > 0 })
        let removedFromCatalog = Set(mutatedEntries.filter(\.removeFromCatalog).map(\.book.id))

        let plan = BookCacheInvalidationPlan(
            archiveChanges: mutatedEntries.map {
                .init(bookId: $0.book.id, oldArchiveId: $0.book.archive, newArchiveId: nil)
            },
            invalidatedBookIds: deletedIds,
            invalidatedArchiveIds: mutatedArchives,
            resetAll: false
        )
        cacheCoordinator.invalidateSynchronously(plan: plan)

        for entry in mutatedEntries {
            catalogStore.removeBookFromMemory(
                id: entry.book.id,
                muallifId: entry.book.muallif,
                archiveId: entry.book.archive,
                removeBookFromCatalog: entry.removeFromCatalog,
                removeAuthorFromCache: entry.removeAuthorFromCache
            )
        }

        let event = BookLifecycleEvent.deleted(
            bookIds: deletedIds,
            archiveIds: mutatedArchives,
            removedFromCatalog: removedFromCatalog
        )
        await emitLifecycleEvent(event)
        return event
    }

    // MARK: - 5. Bundle Book Integration

    func ensureBookIntegrated(
        _ book: BooksData,
        callbacks: BundleIntegrationCallbacks
    ) async throws {
        let integrated = try await writeBundleBookToArchive(
            book,
            callbacks: callbacks
        )
        if integrated {
            await finalizeBatchBundleIntegrations([book])
        }
    }

    @discardableResult
    func writeBundleBookToArchive(
        _ book: BooksData,
        callbacks: BundleIntegrationCallbacks
    ) async throws -> Bool {
        guard configProvider.isUsingBundleMode else { return false }
        guard book.archive > 0 else { throw BookArchiveIntegrateError.invalidArchiveId(book.archive) }

        if archiveEngine.isBookIntegratedOnDisk(archiveId: book.archive, bookId: book.id) {
            return true
        }

        let sourceURL = try await resolveValidSourceURL(
            book: book,
            onProgress: callbacks.onDownloadProgress
        )

        try await writeCoordinator.runDeduplicatedIntegration(
            archiveId: book.archive,
            bookId: book.id,
            prepareBeforeLease: { () -> URL? in
                if self.archiveEngine.isBookIntegratedOnDisk(archiveId: book.archive, bookId: book.id) {
                    return nil
                }
                await callbacks.onIntegrating?()
                let compressedStagingURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("stage_zstd_\(book.id)_\(UUID().uuidString).sqlite")
                do {
                    try FileManager.default.copyItem(at: sourceURL, to: compressedStagingURL)
                    try self.archiveEngine.convertBookDatabase(at: compressedStagingURL, bookId: book.id)
                    return compressedStagingURL
                } catch {
                    FileManager.default.removeDatabaseAndSidecars(at: compressedStagingURL)
                    throw error
                }
            },
            operation: { compressedStagingURL, lease in
                defer {
                    if let compressedStagingURL {
                        FileManager.default.removeDatabaseAndSidecars(at: compressedStagingURL)
                    }
                }
                guard let compressedStagingURL,
                      !self.archiveEngine.isBookIntegratedOnDisk(archiveId: book.archive, bookId: book.id)
                else {
                    return
                }
                try await self.archiveEngine.integrateDownloadedBook(
                    bookId: book.id,
                    archiveId: book.archive,
                    sourceURL: sourceURL,
                    precompressedStagingURL: compressedStagingURL,
                    lease: lease,
                    onProgress: callbacks.onProgress
                )
            }
        )

        return true
    }

    func finalizeBatchBundleIntegrations(_ books: [BooksData]) async {
        guard !books.isEmpty else { return }

        let archiveChanges = books.map {
            BookCacheInvalidationPlan.ArchiveChange(bookId: $0.id, oldArchiveId: nil, newArchiveId: $0.archive)
        }
        let bookIds = Set(books.map(\.id))
        let archiveIds = Set(books.map(\.archive).filter { $0 > 0 })

        cacheCoordinator.invalidateSynchronously(
            plan: BookCacheInvalidationPlan(
                archiveChanges: archiveChanges,
                invalidatedBookIds: bookIds,
                invalidatedArchiveIds: archiveIds,
                resetAll: false
            )
        )
        await emitLifecycleEvent(
            .integrated(bookIds: bookIds, archiveIds: archiveIds)
        )
    }

    private func resolveValidSourceURL(
        book: BooksData,
        onProgress: (@Sendable (_ bytesWritten: Int64, _ totalBytes: Int64) -> Void)?
    ) async throws -> URL {
        var lastError: Error?
        let expectedSize = book.compressedDownloadSize

        for _ in 0 ..< 2 {
            let sourceURL = try await downloadBook(book.id, expectedSize, onProgress)
            if archiveEngine.sourceHasBookTable(sourceURL: sourceURL, bookId: book.id) {
                return sourceURL
            }
            cacheCoordinator.invalidateBookRuntimeCaches(bookId: book.id)
            lastError = BookArchiveIntegrateError.sourceTableMissing("b\(book.id)")
        }

        throw lastError ?? BookArchiveIntegrateError.sourceTableMissing("b\(book.id)")
    }

    // MARK: - 6. Switch Library Folder

    @MainActor
    func switchLibraryFolder() {
        cacheCoordinator.closeAllArchiveConnections()
        catalogWriter.resetSchemaCache()
        catalogStore.resetState()
        databaseManager.setupFolders()
        reloadSpecialConnection()
        cacheCoordinator.invalidateSynchronously(plan: .fullReset)
        AppConfig.releaseRetiredScopedResources()
        (lifecycleBus ?? .shared).emit(.libraryFolderChanged)
    }

    private func emitLifecycleEvent(_ event: BookLifecycleEvent) async {
        await MainActor.run {
            (lifecycleBus ?? .shared).emit(event)
        }
    }

    // MARK: - 7. Vacuum

    var hasPendingVacuum: Bool {
        archiveEngine.hasPendingVacuum
    }

    func vacuumPendingArchives() async {
        let archiveIds = archiveEngine.pendingVacuumArchiveIdsSnapshot().sorted()
        guard !archiveIds.isEmpty else { return }

        for archiveId in archiveIds {
            try? await writeCoordinator.withWriteLease(archiveIds: [archiveId], bookIds: []) { lease in
                self.archiveEngine.vacuumArchive(archiveId: archiveId, lease: lease)
            }
        }
        archiveEngine.clearPendingVacuumIds()
    }

    // MARK: - Private Helpers

    private enum ConsistentLeaseOutcome<State: Sendable, Output: Sendable>: Sendable {
        case retry(State)
        case done(State, Output)
    }

    private func withConsistentArchiveLease<State: Equatable & Sendable, Output: Sendable>(
        initialState: State,
        bookIds: Set<Int>,
        archivesForState: (State) -> Set<Int>,
        resolveState: @escaping @Sendable () throws -> State,
        operation: @escaping @Sendable (State, ArchiveWriteLease) async throws -> Output
    ) async throws -> (state: State, output: Output) {
        var currentState = initialState
        while true {
            let expectedState = currentState
            let outcome = try await writeCoordinator.withWriteLease(
                archiveIds: archivesForState(expectedState),
                bookIds: bookIds
            ) { lease -> ConsistentLeaseOutcome<State, Output> in
                let actualState = try resolveState()
                guard actualState == expectedState else {
                    return .retry(actualState)
                }
                let output = try await operation(actualState, lease)
                return .done(actualState, output)
            }
            switch outcome {
            case let .retry(actualState):
                currentState = actualState
            case let .done(finalState, output):
                return (finalState, output)
            }
        }
    }

    private func resolveOfflineImportMetadata(sourceURL: URL, providedMetadata: BookMetadata?) throws -> BookMetadata {
        if let providedMetadata {
            return providedMetadata
        }
        guard let parsed = try catalogWriter.readBookMetadata(from: sourceURL, fallbackBookId: 0) else {
            throw NSError(
                domain: "BookUpdate",
                code: -6,
                userInfo: [
                    NSLocalizedDescriptionKey: "Metadata kitab (tabel main_update) tidak ditemukan di file sqlite tersebut.",
                ]
            )
        }
        return parsed
    }

    private func resolveExistingArchiveId(for bookId: Int) -> Int? {
        catalogStore.booksById[bookId]?.archive ?? (try? databaseManager.fetchBook(byId: bookId)?.archive)
    }

    /// Archives touched by a mutation: the target archive plus the book's current archive.
    private func affectedArchiveIds(newArchiveId: Int, existingArchiveId: Int?) -> Set<Int> {
        var ids: Set<Int> = newArchiveId > 0 ? [newArchiveId] : []
        if let existingArchiveId, existingArchiveId > 0 { ids.insert(existingArchiveId) }
        return ids
    }

    private func performOfflineDiskWrite(
        sourceURL: URL,
        metadata: BookMetadata,
        authorRow: AuthorRowInput?,
        oldArchiveId: Int?,
        lease: ArchiveWriteLease
    ) throws -> BookUpdateResult {
        let updatesRoot = configProvider.current.updatesWorkingDirectory
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("Updates", isDirectory: true)
        let workingDirectory = updatesRoot.appendingPathComponent("offline_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workingDirectory) }

        let stagedBookURL = workingDirectory.appendingPathComponent(
            "book_\(metadata.bkid)_\(UUID().uuidString).sqlite"
        )
        let ftsSourceURL = workingDirectory.appendingPathComponent(
            "b\(metadata.bkid)_fts_source_\(UUID().uuidString).sqlite"
        )
        try FileManager.default.copyItem(at: sourceURL, to: stagedBookURL)
        try FileManager.default.copyItem(at: stagedBookURL, to: ftsSourceURL)
        try archiveEngine.renameTablesIfNeeded(at: stagedBookURL, to: metadata.bkid)
        try archiveEngine.renameTablesIfNeeded(at: ftsSourceURL, to: metadata.bkid)

        if let authorRow {
            let muallif = try catalogWriter.upsertAuthor(authorRow)
            catalogStore.updateAuthorInCache(id: authorRow.authId, muallif: muallif)
        }

        let exists = catalogWriter.bookExists(id: metadata.bkid)
        try archiveEngine.upsertStagedBook(
            ArchiveSQLiteEngine.StagedBookUpsertRequest(
                bookId: metadata.bkid,
                archiveId: metadata.archive,
                oldArchiveId: oldArchiveId,
                downloadedBookURL: stagedBookURL,
                ftsSourceURL: ftsSourceURL
            ),
            lease: lease
        )
        try catalogWriter.upsertBookMetadata(
            metadata,
            mode: exists ? .updateAll : .insert
        )

        return BookUpdateResult(
            bookId: metadata.bkid,
            catId: metadata.cat ?? 0,
            action: exists ? .updated : .inserted
        )
    }

    private func performDeleteDiskWrite(
        book: BooksData,
        lease: ArchiveWriteLease
    ) throws -> DeleteDiskWriteResult {
        let isBundle = configProvider.isUsingBundleMode
        guard isBundle || classifier.shouldRemoveBook(id: book.id),
              book.archive >= 0
        else {
            return DeleteDiskWriteResult(didMutateDisk: false, removeFromCatalog: false, removeAuthorFromCache: false)
        }

        let shouldRemoveBook = classifier.shouldRemoveBook(id: book.id)
        let shouldRemoveAuthor = classifier.shouldRemoveAuthor(muallifId: book.muallif)

        try archiveEngine.removeBookTables(
            bookId: book.id,
            archiveId: book.archive,
            markVacuum: true,
            lease: lease
        )
        if shouldRemoveBook {
            try catalogWriter.deleteBook(id: book.id)
        }
        if shouldRemoveAuthor {
            try? catalogWriter.deleteAuthorIfUnused(
                authorId: book.muallif,
                isUsingBundleMode: isBundle
            )
        }

        return DeleteDiskWriteResult(
            didMutateDisk: true,
            removeFromCatalog: shouldRemoveBook,
            removeAuthorFromCache: shouldRemoveAuthor
        )
    }

    private func cleanupStagedFiles(
        separateCompressedURL: URL?,
        stagedUpdate: BookUpdateManager.StagedBookUpdate
    ) {
        if let separateCompressedURL {
            FileManager.default.removeDatabaseAndSidecars(at: separateCompressedURL)
        }
        FileManager.default.removeDatabaseAndSidecars(at: stagedUpdate.ftsSourceURL)
        FileManager.default.removeDatabaseAndSidecars(at: stagedUpdate.downloadedBookURL)
    }
}
