//
//  BookImportViewModel.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 04/09/26.
//

import Foundation
import OSLog
import SwiftUI
import Synchronization

/// Mutex wrapper so `@MainActor` `BookImportViewModel` can safely clean up temp files from Swift 6's `nonisolated deinit`.
final class TemporarySQLiteBox: Sendable {
    private let urlLock = Mutex<URL?>(nil)

    var url: URL? {
        urlLock.withLock { $0 }
    }

    func replace(with newURL: URL?) {
        let previous = urlLock.withLock { current in
            let old = current
            current = newURL
            return old
        }
        if let previous, previous != newURL {
            try? FileManager.default.removeItem(at: previous)
        }
    }

    deinit {
        if let url = urlLock.withLock({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

struct BookImportCatalogSnapshot: Sendable {
    let categories: [CategoryData]
    let authors: [(id: Int, muallif: Muallif)]
    let books: [BooksData]
}

struct BookImportDependencies: Sendable {
    let mutationEngine: any BookMutationExecuting
    let loadMaxIds: @Sendable () -> (maxBkid: Int, maxAuthid: Int)
    let loadCatalogData: @Sendable () -> BookImportCatalogSnapshot
    let loadAnnotationCount: @Sendable (Int) -> Int
    let isCoreBook: @Sendable (Int) -> Bool
    let isBookIdTaken: @Sendable (Int) -> Bool

    static let live = BookImportDependencies(
        mutationEngine: BookMutationEngine.shared,
        loadMaxIds: {
            (
                maxBkid: DatabaseManager.shared.getMaxBookId(),
                maxAuthid: DatabaseManager.shared.getMaxAuthId()
            )
        },
        loadCatalogData: {
            let categories = Array(LibraryCatalogStore.shared.categoryMap.values).sorted { $0.id < $1.id }
            let authors = LibraryCatalogStore.shared.getAllAuthors().sorted { $0.id < $1.id }
            let books = Array(LibraryCatalogStore.shared.booksById.values).sorted { $0.book < $1.book }
            return BookImportCatalogSnapshot(categories: categories, authors: authors, books: books)
        },
        loadAnnotationCount: { id in
            AnnotationStore.shared.loadAnnotations(bkId: id).count
        },
        isCoreBook: { id in
            CoreBookOriginClassifier.shared.isCoreBook(id: id)
        },
        isBookIdTaken: { id in
            LibraryCatalogStore.shared.booksById[id] != nil
        }
    )
}

@MainActor
@Observable
final class BookImportViewModel {
    private let dependencies: BookImportDependencies
    private let tempFileBox = TemporarySQLiteBox()

    // MARK: - State Properties

    var sqliteURL: URL? {
        didSet {
            tempFileBox.replace(with: sqliteURL)
        }
    }

    var isImporting: Bool = false
    var importMode: Int = 0 // 0 = New, 1 = Replace, 2 = Change ID
    var selectedBookId: Int?
    var bookName: String = ""
    var categoryId: Int = 0
    var archiveId: Int = 20
    var customBookIdText: String = ""
    var newIdAnnotationCount: Int = 0
    var betaka: String = ""
    var inf: String = ""
    var tafseerNam: String = ""
    var bVerText: String = "1"

    var isNewAuthor: Bool = false
    var selectedAuthorId: Int?
    var authorName: String = ""
    var authorInf: String = ""
    var authorLng: String = ""
    var authorHigriD: String = ""
    var oVerText: String = "1"
    var isMultiLanguage: Bool = true

    var maxBkid: Int = 0
    var maxAuthid: Int = 0

    var categories: [CategoryData] = []
    var authors: [(id: Int, muallif: Muallif)] = []
    var books: [BooksData] = []

    var showBookPicker: Bool = false
    var showAuthorPicker: Bool = false
    var showFilePicker: Bool = false
    var showHelpPopover: Bool = false
    var isLoadingData: Bool = true
    var hasLoadedData: Bool = false
    var showAnnotationsPopover: Bool = false

    let converterURL = URL(
        string: "https://maktabah-web-converter-dfbmqvd2wyzupyxlb38p5y.streamlit.app"
    )

    init(dependencies: BookImportDependencies = .live) {
        self.dependencies = dependencies
    }

    // MARK: - Computed Properties

    var isBookIdTaken: Bool {
        guard let id = Int(customBookIdText) else { return false }
        return dependencies.isBookIdTaken(id)
    }

    var targetBookIdForAnnotationCheck: Int? {
        switch importMode {
        case 0:
            Int(customBookIdText)
        case 1:
            selectedBookId
        case 2:
            Int(customBookIdText)
        default:
            nil
        }
    }

    var isValid: Bool {
        if importMode == 2 {
            guard let oldId = selectedBookId else { return false }
            if customBookIdText.isEmpty {
                return false
            }
            guard let newId = Int(customBookIdText), newId > 0 else { return false }
            if newId == oldId || isBookIdTaken {
                return false
            }
            return true
        }

        if sqliteURL == nil {
            return false
        }
        if importMode == 0 {
            if customBookIdText.isEmpty {
                return false
            }
            guard let id = Int(customBookIdText), id > 0 else { return false }
            if isBookIdTaken {
                if dependencies.isCoreBook(id) {
                    return false
                }
            }
        } else {
            if selectedBookId == nil {
                return false
            }
        }
        if bookName.isEmpty || categoryId == 0 {
            return false
        }
        if isNewAuthor {
            if authorName.isEmpty {
                return false
            }
        } else {
            if selectedAuthorId == nil {
                return false
            }
        }
        return true
    }

    // MARK: - Initial Setup

    func setupData(force: Bool = false) async {
        guard !hasLoadedData || force else { return }
        isLoadingData = true
        defer { isLoadingData = false }

        let loadMaxIds = dependencies.loadMaxIds
        let loadCatalogData = dependencies.loadCatalogData
        let results = await Task.detached(priority: .userInitiated) {
            let maxIds = loadMaxIds()
            let catalog = loadCatalogData()
            return (maxIds.maxBkid, maxIds.maxAuthid, catalog.categories, catalog.authors, catalog.books)
        }.value

        guard !Task.isCancelled else { return }

        maxBkid = results.0
        maxAuthid = results.1
        categories = results.2
        authors = results.3
        books = results.4
        customBookIdText = "\(results.0 + 1)"
        hasLoadedData = true
    }

    // MARK: - Selection Helpers

    func selectBook(id: Int) {
        selectedBookId = id
        if let book = books.first(where: { $0.id == id }) {
            bookName = book.book
            archiveId = book.archive
            categoryId = book.catId ?? 0
            selectedAuthorId = book.muallif
            isNewAuthor = false
            isMultiLanguage = book.isMultiLanguage
            tafseerNam = book.tafseerNam ?? ""
            betaka = book.bithoqoh
            inf = book.info
        }
        showBookPicker = false
    }

    func selectAuthor(id: Int) {
        selectedAuthorId = id
        showAuthorPicker = false
    }

    func handleImportModeChanged(newMode: Int) {
        if newMode == 2 {
            customBookIdText = selectedBookId.map(String.init) ?? ""
        } else if newMode == 0 {
            customBookIdText = maxBkid > 0 ? "\(maxBkid + 1)" : ""
        }
        updateAnnotationCount()
    }

    func handleSelectedBookIdChanged(newId: Int?) {
        if importMode == 2, let newId {
            customBookIdText = "\(newId)"
        }
        updateAnnotationCount()
    }

    func handleCustomBookIdTextChanged(newValue: String) {
        let filtered = newValue.filter(\.isNumber)
        if filtered != newValue {
            customBookIdText = filtered
        } else {
            updateAnnotationCount()
        }
    }

    func updateAnnotationCount() {
        guard let id = targetBookIdForAnnotationCheck, id > 0 else {
            newIdAnnotationCount = 0
            return
        }

        let loadAnnotationCount = dependencies.loadAnnotationCount
        Task { @MainActor [weak self] in
            guard let self else { return }
            let count = await Task.detached(priority: .utility) {
                loadAnnotationCount(id)
            }.value
            guard targetBookIdForAnnotationCheck == id else { return }
            newIdAnnotationCount = count
        }
    }

    func cleanupTemporaryFile() {
        sqliteURL = nil
    }

    // MARK: - File Import Handling

    func handlePickedFileResult(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard let selectedURL = urls.first else { return }

            let shouldStopAccessing = selectedURL.startAccessingSecurityScopedResource()
            defer {
                if shouldStopAccessing {
                    selectedURL.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(selectedURL.pathExtension)

                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try FileManager.default.removeItem(at: tempURL)
                }

                try FileManager.default.copyItem(at: selectedURL, to: tempURL)
                sqliteURL = tempURL
            } catch {
                Logger.library.error("Error copying file: \(error.localizedDescription, privacy: .public)")
            }

        case let .failure(error):
            Logger.library.error("Error picking file: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Import & Change ID Operations

    func performImport() async -> Result<BookMutationReceipt, Error> {
        guard let url = sqliteURL else {
            return .failure(
                NSError(
                    domain: "BookUpdate",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "File SQLite tidak ditemukan."]
                )
            )
        }

        isImporting = true
        defer {
            isImporting = false
            cleanupTemporaryFile()
        }

        let finalBookId = importMode == 0 ? (Int(customBookIdText) ?? (maxBkid + 1)) : (selectedBookId ?? 0)
        var finalAuthId: Int?
        var authorRow: AuthorRowInput?

        if isNewAuthor {
            let newAuthId = maxAuthid + 1
            finalAuthId = newAuthId
            authorRow = AuthorRowInput(
                authId: newAuthId,
                auth: authorName,
                inf: authorInf,
                lng: authorLng,
                higriD: authorHigriD,
                oVer: Int(oVerText) ?? 1
            )
        } else {
            finalAuthId = selectedAuthorId
        }

        let metadata = buildImportMetadata(finalBookId: finalBookId, finalAuthId: finalAuthId)

        do {
            let receipt = try await dependencies.mutationEngine.importOfflineBook(
                sourceURL: url,
                metadata: metadata,
                authorRow: authorRow
            )
            return .success(receipt)
        } catch {
            return .failure(error)
        }
    }

    private func buildImportMetadata(finalBookId: Int, finalAuthId: Int?) -> BookMetadata {
        BookMetadata(
            bkid: finalBookId,
            cat: categoryId == 0 ? nil : categoryId,
            bk: bookName,
            archive: archiveId,
            betaka: betaka.isEmpty ? nil : betaka,
            authno: finalAuthId,
            inf: inf.isEmpty ? nil : inf,
            tafseerNam: tafseerNam.isEmpty ? nil : tafseerNam,
            bVer: Int(bVerText) ?? 1,
            link: nil,
            pdfCs: isMultiLanguage ? 3 : 0
        )
    }

    @discardableResult
    func performChangeBookId() async -> Result<BookMutationReceipt, Error>? {
        guard let oldId = selectedBookId else { return nil }
        guard let newId = Int(customBookIdText), newId > 0 else { return nil }

        isImporting = true
        defer { isImporting = false }

        do {
            let receipt = try await dependencies.mutationEngine.changeBookId(from: oldId, to: newId)
            await setupData(force: true)
            selectedBookId = newId

            ReusableFunc.showAlert(
                title: "Success",
                message: "Book ID has been successfully changed from \(oldId) to \(newId), and annotations have been migrated."
            )
            return .success(receipt)
        } catch {
            ReusableFunc.showAlert(
                title: "Error changing ID",
                message: error.localizedDescription
            )
            return .failure(error)
        }
    }
}
