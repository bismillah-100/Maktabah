//
//  iOSReaderBottomToolbarView.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 28/05/26.
//

import SwiftUI

struct iOSReaderBottomToolbarView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @Bindable var viewModel: ReaderViewModel
    var textViewState = TextViewState.shared
    @State private var showingNavigation = false
    @State private var showingTOC = false
    @State private var showingAnnotationsList = false

    var isDarkMode: Bool {
        textViewState.isDarkMode
    }

    var body: some View {
        navigationButton
            .popover(isPresented: $showingNavigation) {
                iOSReaderNavigationPopoverView(viewModel: viewModel)
                    .presentationCompactAdaptation(.popover)
            }
            .onChange(of: showingNavigation) { _, newValue in
                viewModel.isShowingNavigationPopover = newValue
            }
            .onChange(of: viewModel.id) { _, _ in
                showingNavigation = false
                showingTOC = false
                showingAnnotationsList = false
            }

        if !usesCompactNavigationIcon {
            Spacer()
        }

        prevButton
        nextButton

        Spacer()

        Button(action: {
            showingAnnotationsList = true
        }) {
            Label("Annotations", systemImage: "quote.closing")
        }
        .help(String(localized: "Annotations"))
        .sheet(isPresented: $showingAnnotationsList) {
            if let book = viewModel.currentBook {
                iOSBookAnnotationsView(
                    bookId: book.id,
                    viewModel: viewModel.bookAnnotationsViewModel,
                    onSelect: { ann in
                        viewModel.didSelectAnnotation(ann)
                        showingAnnotationsList = false
                    },
                    onUpdate: { updated in
                        try viewModel.updateAnnotation(updated)
                    },
                    onDelete: { ann in
                        if let id = ann.id {
                            try viewModel.deleteAnnotation(id: id)
                        }
                    }
                )
            }
        }

        Button(action: {
            showingTOC = true
        }) {
            Label("Table of Contents", systemImage: "list.bullet")
        }
        .help(String(localized: "Table of Contents"))
        .sheet(isPresented: $showingTOC) {
            iOSTOCView(
                tocViewModel: viewModel.tocViewModel,
                selectedId: viewModel.tocViewModel.findNode(
                    forContentId: viewModel.currentContentId
                )?.id,
                onSelect: { id, title in
                    viewModel.didSelectTOCNode(id: id, title: title)
                    showingTOC = false
                }
            )
        }
    }

    private var usesCompactNavigationIcon: Bool {
        if #available(iOS 26, *),
           horizontalSizeClass == .compact
        {
            return true
        }
        return false
    }

    @ViewBuilder
    private var navigationButton: some View {
        if usesCompactNavigationIcon {
            Button(action: {
                showingNavigation.toggle()
            }) {
                Label("Navigation", systemImage: "slider.horizontal.below.rectangle")
            }
            .help(String(localized: "Navigation"))
        } else {
            Button(
                viewModel.makeSubtitle(
                    book: viewModel.currentBook,
                    page: viewModel.currentPage,
                    part: viewModel.currentPart,
                    includeAuthor: horizontalSizeClass != .regular,
                    compact: true
                ),
                action: {
                    showingNavigation.toggle()
                }
            )
            .frame(maxWidth: 150)
        }
    }

    private var nextButton: some View {
        Button(action: { viewModel.goToNextPage() }) {
            Label("Next Page", systemImage: "chevron.down")
        }
        .help(String(localized: "Next Page"))
        .keyboardShortcut(.downArrow, modifiers: [])
    }

    private var prevButton: some View {
        Button(action: { viewModel.goToPrevPage() }) {
            Label("Previous Page", systemImage: "chevron.up")
        }
        .help(String(localized: "Previous Page"))
        .keyboardShortcut(.upArrow, modifiers: [])
    }
}

#Preview {
    let mockBook = BooksData(
        id: 1,
        book: "Sahih al-Bukhari",
        archive: 0,
        muallif: 1
    )
    let mockViewModel = ReaderViewModel(book: mockBook)
    return iOSReaderBottomToolbarView(viewModel: mockViewModel)
}
