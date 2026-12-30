//
//  iOSAddFavoriteSheet.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import SwiftUI

struct iOSAddFavoriteSheet: View {
    @Environment(\.dismiss) private var dismiss
    var viewModel: HistoryViewModel
    @State private var searchViewModel: SearchViewModel

    init(viewModel: HistoryViewModel) {
        self.viewModel = viewModel
        let searchViewModel = SearchViewModel()
        searchViewModel.setSelectedBooks(Set(viewModel.favoriteBookIds))
        _searchViewModel = State(initialValue: searchViewModel)
    }

    var body: some View {
        @Bindable var searchViewModel = searchViewModel

        NavigationStack {
            SearchFilterUIKitView(
                viewModel: searchViewModel,
                displayedCategories: searchViewModel.displayedCategories,
                updateTrigger: searchViewModel.updateTrigger
            )
            .ignoresSafeArea(edges: [.vertical])
            .navigationTitle("Select Favorites")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchViewModel.filterText, prompt: "Search Books")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        let newFavs = searchViewModel.selectedBookIds
                        let currentFavs = Set(viewModel.favoriteBookIds)
                        for id in newFavs.subtracting(currentFavs) {
                            viewModel.toggleFavorite(id)
                        }
                        for id in currentFavs.subtracting(newFavs) {
                            viewModel.toggleFavorite(id)
                        }
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
        .themeTint()
    }
}
