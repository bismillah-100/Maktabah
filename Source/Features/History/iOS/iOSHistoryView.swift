//
//  iOSHistoryView.swift
//  Maktabah-iOS
//

import SwiftUI

struct iOSHistoryView: View {
    var viewModel = HistoryViewModel.shared
    @Environment(iOSNavigationManager.self) private var navigationManager: iOSNavigationManager
    var donationManager = DonationManager.shared

    private var showsDonationPrompt: Bool {
        donationManager.shouldShowDonation
    }

    private var showsExtraDonationCard: Bool {
        guard !showsDonationPrompt else { return false }
        #if DEBUG
        return true
        #else
        return viewModel.historyBooks.count > 10 && viewModel.favoriteBooks.count > 5
        #endif
    }

    var body: some View {
        let filteredFavorites = viewModel.filteredFavorites
        let filteredHistory = viewModel.filteredHistory

        ThemeList {
            if !filteredHistory.isEmpty {
                HistorySection(books: filteredHistory, viewModel: viewModel)
            }

            if showsDonationPrompt {
                DonationCardSection(topPad: 26, btmPad: 4)
            }

            if !filteredFavorites.isEmpty {
                FavoritesSection(
                    books: filteredFavorites,
                    viewModel: viewModel,
                    onOpen: { book in
                        let lastId = viewModel.entriesByBookId[book.id]?.lastContentId
                        navigationManager.openBook(book, options: OpenBookOptions(contentId: lastId))
                    }
                )
            }

            if filteredHistory.isEmpty, filteredFavorites.isEmpty {
                HistoryEmptyState(searchText: viewModel.searchText)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if showsExtraDonationCard {
                DonationCardSection(topPad: 12, btmPad: 24)
            }
        }
        .refreshable {
            await CloudKitSyncManager.shared.fetchChangesAsync()
        }
        .withActiveIntegrationStates()
        .navigationTitle(Text(.Library.historyAndFavorites))
    }
}
