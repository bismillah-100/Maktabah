//
//  HistoryFavoriteSections.swift
//  Maktabah-iOS
//
//  Reusable section components untuk Favorites dan History,
//  dipakai bersama oleh iPadLayout (sidebar) dan iOSHistoryView.
//

import SwiftUI

// MARK: - HistorySection

/// Section "History" dengan horizontal grid.
/// Tambahkan ke dalam `List` / `ThemeList` yang sudah ada.
struct HistorySection: View {
    let books: [BooksData]
    var viewModel: HistoryViewModel
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(iOSNavigationManager.self) private var navigationManager: iOSNavigationManager

    private var rowCount: Int {
        switch books.count {
        case 0 ... 4: 1
        case 5 ... 8: 2
        default: 3
        }
    }

    private var totalHeight: CGFloat {
        CGFloat(rowCount) * 50 + CGFloat(max(0, rowCount - 1)) * 10 + 8
    }

    private var titleFont: UIFont {
        UIFont(name: ArabicFont.kfgqpcUthmanTahaNaskh.rawValue, size: 20)
            ?? .preferredFont(forTextStyle: .body)
    }

    var body: some View {
        Section(header: Text(.Library.history)) {
            HistoryCollectionView(
                books: books,
                favoriteIds: Set(viewModel.favoriteBookIds),
                titleFont: titleFont,
                isRTL: layoutDirection == .rightToLeft,
                onOpen: { book in
                    let lastId = viewModel.entriesByBookId[book.id]?.lastContentId
                    navigationManager.openBook(book, options: OpenBookOptions(contentId: lastId))
                },
                onToggleFavorite: { bookId in
                    viewModel.toggleFavorite(bookId)
                },
                onShowInfo: { book in
                    navigationManager.selectedBookForInfo = book
                },
                onRemoveHistory: { bookId in
                    viewModel.removeHistory(for: bookId)
                }
            )
            .frame(height: totalHeight)
            .padding(.top, 8)
            .animation(.snappy(duration: 0.3), value: rowCount)
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }
}

// MARK: - FavoritesSection

/// Section "Favorite" dengan tap-to-open.
/// Tambahkan ke dalam `List` / `ThemeList` yang sudah ada.
struct FavoritesSection: View {
    let books: [BooksData]
    var viewModel: HistoryViewModel
    let onOpen: (BooksData) -> Void

    var body: some View {
        Section(header: Text(.Library.favorites)) {
            ForEach(books, id: \.id) { book in
                BookCard(
                    book: book,
                    cardHeight: 50,
                    isFavorite: viewModel.isFavorite(book.id),
                    viewModel: viewModel, historySection: false
                ) {
                    onOpen(book)
                }
                .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
    }
}

// MARK: - HistoryEmptyState

/// Placeholder saat tidak ada history maupun favorit.
struct HistoryEmptyState: View {
    let searchText: String

    var body: some View {
        if !searchText.isEmpty {
            Text("No results found for \"\(searchText)\"")
                .foregroundColor(.secondary)
        } else {
            Text("No recent history")
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - DonationCardSection

struct DonationCardSection: View {
    var topPad: CGFloat
    var btmPad: CGFloat

    var body: some View {
        Section {
            DonationHistoryButton()
        }
        .listRowInsets(.init(
            top: topPad, leading: 16, bottom: btmPad, trailing: 16
        ))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

// MARK: - DonationHistoryButton

struct DonationHistoryButton: View {
    let cardHeight: CGFloat
    let action: () -> Void
    var donationManager = DonationManager.shared

    init(
        cardHeight: CGFloat = 50,
        action: (() -> Void)? = nil
    ) {
        self.cardHeight = cardHeight
        self.action = action ?? {
            DonationManager.shared.showDonationSheet = true
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "heart.fill")
                    Text(donationManager.hasDonated
                        ? .Donation.wishYouAllTheBest
                        : .Donation.supportDevelopment)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                }
                .foregroundStyle(.tint)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(height: cardHeight)
                .background(
                    RoundedRectangle(cornerRadius: 30)
                        .fill(Color.appCellBackground)
                        .shadow(color: Color.black.opacity(0.03), radius: 4, x: 0, y: 2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 30)
                        .stroke(Color(.secondarySystemFill), lineWidth: 0.3)
                )
            }
            .padding(.horizontal, MaktabahApp.isIpad ? 0 : 2)
            .buttonStyle(.plain)

            #if DEBUG
            if donationManager.hasDonated {
                Button {
                    donationManager.resetHasDonated()
                } label: {
                    Text(verbatim: "Reset Has Donated (Debug)")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }
            #endif
        }
    }
}
