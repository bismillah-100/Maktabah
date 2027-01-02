//
//  iOSReaderBottomToolbarView.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 28/05/26.
//

import SwiftUI

struct iOSReaderBottomToolbarModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @Bindable var viewModel: ReaderViewModel
    @State private var showingNavigation = false
    @State private var showingTOC = false
    @State private var showingAnnotationsList = false

    func body(content: Content) -> some View {
        content
            .toolbar { readerToolbar }
            .onChange(of: showingNavigation) { _, newValue in
                viewModel.isShowingNavigationPopover = newValue
            }
            .onChange(of: viewModel.id) { _, _ in
                showingNavigation = false
                showingTOC = false
                showingAnnotationsList = false
            }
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

    @ToolbarContentBuilder
    private var readerToolbar: some ToolbarContent {
        if #available(iOS 26, *) {
            ToolbarItem(placement: .bottomBar) {
                navigationButton
            }

            if horizontalSizeClass == .regular {
                ToolbarSpacer(.flexible, placement: .bottomBar)
            }

            ToolbarItemGroup(placement: .bottomBar) {
                prevButton
                nextButton
            }

            ToolbarSpacer(.flexible, placement: .bottomBar)

            ToolbarItemGroup(placement: .bottomBar) {
                annotationsButton
                tocButton
            }
        } else {
            ToolbarItemGroup(placement: .bottomBar) {
                navigationButton
                if horizontalSizeClass == .regular {
                    Spacer()
                }
                prevButton
                nextButton
                Spacer()
                annotationsButton
                tocButton
            }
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

    private var navigationButton: some View {
        Button(action: {
            showingNavigation.toggle()
        }) {
            if usesCompactNavigationIcon {
                Label("Navigation", systemImage: "slider.horizontal.below.rectangle")
            } else {
                Text(
                    viewModel.makeSubtitle(
                        book: viewModel.currentBook,
                        page: viewModel.currentPage,
                        part: viewModel.currentPart,
                        includeAuthor: false,
                        compact: true
                    )
                )
                .lineLimit(1)
                .truncationMode(.tail)
            }
        }
        .frame(maxWidth: usesCompactNavigationIcon ? nil : 150)
        .help(String(localized: "Navigation"))
        .popover(isPresented: $showingNavigation) {
            iOSReaderNavigationPopoverView(viewModel: viewModel)
                .presentationCompactAdaptation(.popover)
        }
    }

    private var annotationsButton: some View {
        Button(action: {
            showingAnnotationsList = true
        }) {
            Label("Annotations", systemImage: "quote.closing")
        }
        .help(String(localized: "Annotations"))
    }

    private var tocButton: some View {
        Button(action: {
            showingTOC = true
        }) {
            Label("Table of Contents", systemImage: "list.bullet")
        }
        .help(String(localized: "Table of Contents"))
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

extension View {
    func readerBottomToolbar(viewModel: ReaderViewModel) -> some View {
        modifier(iOSReaderBottomToolbarModifier(viewModel: viewModel))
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
    return NavigationStack {
        Color.clear
            .readerBottomToolbar(viewModel: mockViewModel)
    }
}
