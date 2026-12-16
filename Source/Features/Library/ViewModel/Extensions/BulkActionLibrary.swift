//
//  BulkActionLibrary.swift
//  Maktabah
//

import Foundation

extension LibraryViewModel {
    // MARK: - Bulk Download Actions

    func cancelBulkDownload() {
        bulkDownloadTask?.cancel()
        bulkDownloadTask = nil
        isBulkDownloading = false
        Task { await BookDownloadManager.shared.cancelAllDownloads() }
    }

    func startBulkDownload(
        progressState: BundleArchiveDownloadProgressState,
        onFinished: @escaping (String?) -> Void
    ) {
        let books = orderedSelectedDownloadBooks()
        guard !books.isEmpty else { return }
        isBulkDownloading = true
        progressState.mode = .downloading
        progressState.title = String(localized: .Library.downloadBook)
        progressState.message = String(localized: .Library.beginDownloading)
        progressState.detail = "0 / \(books.count)"
        progressState.progress = 0

        bulkDownloadTask = Task { [weak self] in
            guard let self else { return }
            await runBulkDownload(books: books, progressState: progressState, onFinished: onFinished)
        }
    }

    private func runBulkDownload(
        books: [BooksData],
        progressState: BundleArchiveDownloadProgressState,
        onFinished: @escaping (String?) -> Void
    ) async {
        var (downloadResults, stoppedByNetwork) = await performBulkDownloadPhase(
            books: books,
            progressState: progressState
        )

        let successfulDownloads = books.filter {
            if case .success = downloadResults[$0.id] {
                return true
            }
            return false
        }

        let completedIntegrations = await performBulkIntegrationPhase(
            successfulDownloads: successfulDownloads,
            downloadResults: &downloadResults,
            progressState: progressState
        )

        let failedCount = books.count(where: {
            if case .failure = downloadResults[$0.id] {
                return true
            }
            return false
        })

        selectedBookIds.subtract(books.map(\.id))
        isBulkDownloading = false
        bulkDownloadTask = nil

        let message = buildBulkCompletionMessage(
            isCancelled: Task.isCancelled,
            stoppedByNetwork: stoppedByNetwork,
            completedIntegrations: completedIntegrations,
            failedCount: failedCount
        )
        onFinished(message)
    }

    private func performBulkDownloadPhase(
        books: [BooksData],
        progressState: BundleArchiveDownloadProgressState
    ) async -> ([Int: Result<URL, Error>], Bool) {
        let (downloadResults, stoppedByNetwork) = await BoundedBulkDownloader.run(
            books: books,
            onProgressUpdate: { report in
                Task { @MainActor in
                    Self.updateBulkProgressUI(report: report, progressState: progressState)
                }
            },
            onBookCompleted: { _, _, report in
                Task { @MainActor in
                    Self.updateBulkProgressUI(report: report, progressState: progressState)
                }
            }
        )
        return (downloadResults, stoppedByNetwork)
    }

    private static func updateBulkProgressUI(
        report: BoundedBulkDownloader.ProgressReport,
        progressState: BundleArchiveDownloadProgressState
    ) {
        progressState.message = String(localized: .Library.downloadingCountOfTotal(report.completed, report.total))
        if report.totalBytes > 0 {
            let writtenStr = report.downloadedBytes.formattedByteCount
            let totalStr = report.totalBytes.formattedByteCount
            progressState.detail = "\(report.completed)/\(report.total) (\(writtenStr) / \(totalStr))"
            progressState.progress = min(1.0, Double(report.downloadedBytes) / Double(report.totalBytes))
        } else {
            progressState.detail = "\(report.completed) / \(report.total)"
            progressState.progress = report.total > 0 ? Double(report.completed) / Double(report.total) : 0
        }
    }

    private func performBulkIntegrationPhase(
        successfulDownloads: [BooksData],
        downloadResults: inout [Int: Result<URL, Error>],
        progressState: BundleArchiveDownloadProgressState
    ) async -> Int {
        let integrateTotal = successfulDownloads.count
        var completedIntegrations = 0
        var integratedBooks: [BooksData] = []

        progressState.mode = .integrating
        progressState.message = String(localized: .Library.downloadCompleteBeginIntegrating)
        progressState.detail = "0 / \(integrateTotal)"
        progressState.progress = 0

        for book in successfulDownloads {
            guard !Task.isCancelled else { break }
            if !IntegrationCache.shared.isBookIntegrated(book) {
                do {
                    let didWrite = try await BookMutationEngine.shared.writeBundleBookToArchive(
                        book,
                        callbacks: .init(
                            onIntegrating: {},
                            onProgress: { phase in
                                await MainActor.run {
                                    progressState.message = "\(phase == .fts ? "FTS" : "Data"): \(book.book)"
                                }
                            }
                        )
                    )
                    if didWrite {
                        integratedBooks.append(book)
                        if integratedBooks.count >= 10 {
                            await BookMutationEngine.shared.finalizeBatchBundleIntegrations(integratedBooks)
                            integratedBooks.removeAll(keepingCapacity: true)
                        }
                    }
                } catch {
                    downloadResults[book.id] = .failure(error)
                }
            }
            completedIntegrations += 1
            progressState.detail = "\(completedIntegrations) / \(integrateTotal)"
            progressState.progress = integrateTotal > 0 ? Double(completedIntegrations) / Double(integrateTotal) : 0
        }

        await BookMutationEngine.shared.finalizeBatchBundleIntegrations(integratedBooks)
        return completedIntegrations
    }

    private func buildBulkCompletionMessage(
        isCancelled: Bool,
        stoppedByNetwork: Bool,
        completedIntegrations: Int,
        failedCount: Int
    ) -> String? {
        if isCancelled {
            String(localized: .Library.stoppedBooksCompleted(completedIntegrations))
        } else if stoppedByNetwork {
            String(localized: .Library.checkInternetConnection)
        } else if failedCount > 0 {
            String(localized: .Library.completedAndFailedCount(completedIntegrations, failedCount))
        } else {
            String(localized: .Library.allBooksProcessedSuccessfully(completedIntegrations))
        }
    }
}
