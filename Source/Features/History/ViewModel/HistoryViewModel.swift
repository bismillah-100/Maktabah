import Foundation
import Observation
import SwiftUI

@Observable
class HistoryViewModel: ViewModelBase {
    static let shared = HistoryViewModel()

    var entriesByBookId: [Int: ReadingEntry] = [:]
    var historyOrder: [Int] = []

    var historyBooks: [BooksData] = []
    var favoriteBooks: [BooksData] = []
    var searchText: String = ""

    func filterBooks(_ books: [BooksData]) -> [BooksData] {
        guard !searchText.isEmpty else { return books }
        let normalizedSearchText = searchText.normalizeArabic()
        return books.filter { book in
            book.normalizedBook.localizedCaseInsensitiveContains(normalizedSearchText)
        }
    }

    var filteredFavorites: [BooksData] {
        filterBooks(favoriteBooks)
    }

    var filteredHistory: [BooksData] {
        filterBooks(historyBooks)
    }

    let maxHistoryCount = 50

    /// Legacy UserDefaults keys
    let legacyHistoryKey = "iOSReadingEntries"

    /// Debounce for batched CloudKit deletions
    var pendingCloudKitDeletes: Set<String> = []
    var deleteDebounceTask: Task<Void, Never>?

    private var saveDebounceTask: Task<Void, Never>?
    private var reloadDebounceTask: Task<Void, Never>?

    var historyBookIds: [Int] {
        get { historyOrder }
        set {
            historyOrder = Array(newValue.prefix(maxHistoryCount))
            scheduleSave()
            loadBooksData()
            notifyHistoryChanged()
        }
    }

    private func scheduleSave() {
        saveDebounceTask?.cancel()
        let order = historyOrder
        saveDebounceTask = Task.detached {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            HistoryDatabaseManager.shared.saveHistoryOrder(order)
            await MainActor.run { [weak self] in
                self?.saveDebounceTask = nil
            }
        }
    }

    private func scheduleReloadBooksData() {
        reloadDebounceTask?.cancel()
        reloadDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.loadBooksData()
            self?.reloadDebounceTask = nil
        }
    }

    var favoriteBookIds: [Int] {
        entriesByBookId.values
            .filter(\.isFavorite)
            .sorted { lhs, rhs in
                // Gunakan favoritedAt atau favoriteUpdatedAt.
                // Jangan gunakan updatedAt/lastOpenedAt karena nilainya akan berubah
                // saat user membaca buku, membuat posisinya naik ke atas.
                let lDate = lhs.favoritedAt ?? Date.distantPast
                let rDate = rhs.favoritedAt ?? Date.distantPast
                if lDate != rDate {
                    return lDate > rDate
                }
                return lhs.bookId < rhs.bookId
            }
            .map(\.bookId)
    }

    override init() {
        super.init()
        HistoryDatabaseManager.shared.migrateFromUserDefaultsIfNeeded()
        migrateLegacyKVSDataIfNeeded()
        loadFromDatabase()
        backfillCloudKitFieldsIfNeeded()
        loadBooksData()

        observeBookLifecycle(phase: .domainState) { [weak self] event in
            self?.handleBookLifecycleEvent(event)
        }
    }

    private func handleBookLifecycleEvent(_ event: BookLifecycleEvent) {
        switch event {
        case .idChanged:
            saveDebounceTask?.cancel()
            saveDebounceTask = nil
            reloadFromDatabase()
            notifyHistoryChanged()
        case .integrated, .updated, .deleted, .libraryFolderChanged, .bundledDataCleaned:
            scheduleReloadBooksData()
        }
    }

    // MARK: - Notifications

    func notifyHistoryChanged() {
        NotificationCenter.default.post(name: .historyDidChange, object: self)
    }
}
