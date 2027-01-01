import SwiftUI

struct iOSReaderView: View {
    let book: BooksData
    let initialContentId: Int?
    let isReaderTabView: Bool
    var viewModel: ReaderViewModel
    var textViewState = TextViewState.shared
    @Environment(iOSNavigationManager.self) var bManager
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var showingBookInfo = false
    @State private var showingOptions = false
    @State private var showingAnnotationActionSheet = false
    @State private var showingSearch = false
    @State private var tappedAnnotationId: Int64?

    /// Workaround: UINavigationBar can keep a stale `.principal` width after
    /// `.compact -> .regular` transitions or sidebar dismissal until identity resets.
    @State private var detailWidth: Int = 0
    @State private var principalRevision = 0
    @State private var lastResetDetailWidth = 0

    init(book: BooksData,
         viewModel: ReaderViewModel? = nil,
         initialContentId: Int? = nil,
         isReaderTabView: Bool = false)
    {
        self.book = book
        self.initialContentId = initialContentId
        self.isReaderTabView = isReaderTabView
        self.viewModel = viewModel ?? ReaderViewModel(book: book)
    }

    var backgroundColor: Color {
        textViewState.backgroundColor.color
    }

    var isDarkMode: Bool {
        textViewState.isDarkMode
    }

    var body: some View {
        _ReaderTextContentView(
            book: book,
            viewModel: viewModel,
            textViewState: textViewState,
            tappedAnnotationId: $tappedAnnotationId,
            showingAnnotationActionSheet: $showingAnnotationActionSheet
        )
        .equatable()
        .onGeometryChange(for: Int.self, of: { proxy in
            Int(proxy.size.width.rounded())
        }, action: { newWidth in
            guard !MaktabahApp.isIpad,
                  isReaderTabView
            else { return }
            detailWidth = newWidth
        })
        .task(id: detailWidth) {
            guard !MaktabahApp.isIpad,
                  isReaderTabView,
                  bManager.openTabs.count > 1,
                  detailWidth > 0,
                  lastResetDetailWidth != detailWidth
            else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            lastResetDetailWidth = detailWidth
            principalRevision &+= 1
        }
        .preferredColorScheme(isDarkMode ? .dark : .light)
        .navigationTitle(isReaderTabView ? "" : book.book)
        .navigationSubtitleIfAvailable(
            horizontalSizeClass == .compact ? viewModel.statusSubtitle : ""
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if isReaderTabView {
                ToolbarItem(placement: .principal) {
                    if bManager.openTabs.count > 1 {
                        ReaderTabsView()
                            .id(principalRevision)
                    } else {
                        Text(book.book)
                            .font(ReaderViewModel.kfgqpc)
                            .foregroundStyle(isDarkMode ? .white : .black)
                            .lineLimit(1)
                    }
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button(action: {
                    showingSearch = true
                }) {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel(String(localized: "Search"))
                .help(String(localized: "Search"))
            }

            if !isReaderTabView {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        bManager.showingTabsList.toggle()
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(lineWidth: 1.5)
                                .frame(width: 20, height: 20)
                            Text("\(max(1, bManager.openTabs.count))")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(String(localized: "Opened Books"))
                    .help(String(localized: "Opened Books"))
                }
            }

            #if compiler(>=6.4)
            if #available(iOS 27, *) {
                ToolbarOverflowMenu { overflowMenuContent }
            } else {
                overflowToolbarItem
            }
            #else
            overflowToolbarItem
            #endif

            ToolbarItemGroup(placement: .bottomBar) {
                iOSReaderBottomToolbarView(viewModel: viewModel)
            }
        }
        .onChange(of: showingOptions) { _, newValue in
            viewModel.isShowingOptionsPopover = newValue
        }
        .onChange(of: initialContentId) { _, newValue in
            if viewModel.contentText.isEmpty {
                viewModel.loadInitialContent()
            }
        }
        .onChange(of: viewModel.id) { oldId, _ in
            if let oldViewModel = bManager.openTabs.first(where: { $0.viewModel.id == oldId })?.viewModel {
                oldViewModel.isShowingOptionsPopover = false
                oldViewModel.isShowingNavigationPopover = false
            }
            showingBookInfo = false
            showingOptions = false
            showingSearch = false
            showingAnnotationActionSheet = false
            tappedAnnotationId = nil
        }
        .onAppear {
            viewModel.needsScrollRestore = true
        }
        .onDisappear {
            viewModel.saveCurrentState()
        }
        .sheet(isPresented: $showingOptions) {
            ViewOptionsView()
                .presentationDetents([.height(500)])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingSearch) {
            if let book = viewModel.currentBook {
                iOSBookSearchView(
                    book: book,
                    onSelect: { contentId, query in
                        viewModel.didSelectSearch(query: query, contentId: contentId)
                        showingSearch = false
                    },
                    viewModel: viewModel.searchViewModel
                )
            }
        }
        .sheet(isPresented: $showingBookInfo) {
            iOSBookInfoView(book: book)
        }
        .sheet(isPresented: Binding(
            get: { showingAnnotationActionSheet && tappedAnnotationId != nil },
            set: { if !$0 { showingAnnotationActionSheet = false; tappedAnnotationId = nil } }
        )) {
            if let id = tappedAnnotationId, let ann = viewModel.currentAnnotations.first(where: { $0.id == id }) {
                iOSAnnotationEditorSheet(
                    annotation: ann,
                    onSave: { updatedAnn in
                        do {
                            try viewModel.updateAnnotation(updatedAnn)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } catch {
                            UINotificationFeedbackGenerator().notificationOccurred(.error)
                        }
                    },
                    onDelete: { idToDelete in
                        do {
                            try viewModel.deleteAnnotation(id: idToDelete)
                            UINotificationFeedbackGenerator().notificationOccurred(.warning)
                        } catch {
                            UINotificationFeedbackGenerator().notificationOccurred(.error)
                        }
                    }
                )
                .presentationDetents([.medium, .large])
            }
        }
    }

    @ViewBuilder
    private var overflowMenuContent: some View {
        Button(action: {
            DispatchQueue.main.async {
                showingOptions = true
            }
        }) {
            Label("View Options", systemImage: "textformat")
        }
        .accessibilityLabel(String(localized: "Text Options"))
        .help(String(localized: "Text Options"))

        Button(action: {
            showingBookInfo = true
        }) {
            Label(.Library.bookInfo, systemImage: "info.circle")
        }
        .accessibilityLabel(String(localized: .Library.bookInfo))
        .help(String(localized: .Library.bookInfo))
    }

    @ToolbarContentBuilder
    private var overflowToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                overflowMenuContent
            } label: {
                Image(systemName: "ellipsis")
            }
        }
    }
}

// MARK: - Isolated Text Content View

/// Extracted to its own struct so that `@State` sheet toggles in `iOSReaderView`
/// don't invalidate the `UIViewRepresentable` body and trigger `updateUIView`.
private struct _ReaderTextContentView: View {
    let book: BooksData
    var viewModel: ReaderViewModel
    var textViewState: TextViewState
    @Binding var tappedAnnotationId: Int64?
    @Binding var showingAnnotationActionSheet: Bool

    var body: some View {
        @Bindable var viewModel = viewModel
        iOSIbarotTextView(
            text: $viewModel.contentText,
            annotations: viewModel.currentAnnotations,
            searchEvent: viewModel.searchEvent,
            annotationEvent: viewModel.annotationEvent,
            isMultiLanguage: book.isMultiLanguage,
            isImported: book.isImported,
            enhancedUnderline: textViewState.enhancedUnderline,
            viewModel: viewModel,
            onAddAnnotation: { range, mode, sourceText, color in
                do {
                    try viewModel.addAnnotation(in: range, mode: mode, sourceText: sourceText, color: color)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } catch {
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            },
            onTapAnnotation: { annId in
                tappedAnnotationId = annId
                showingAnnotationActionSheet = true
            },
            onNavigateNext: { viewModel.goToNextPage() },
            onNavigatePrev: { viewModel.goToPrevPage() }
        )
        .ignoresSafeArea(edges: .vertical)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension _ReaderTextContentView: @MainActor Equatable {
    static func == (lhs: _ReaderTextContentView, rhs: _ReaderTextContentView) -> Bool {
        lhs.book.id == rhs.book.id &&
            lhs.viewModel === rhs.viewModel &&
            !rhs.viewModel.needsScrollRestore &&
            lhs.viewModel.currentContentId == rhs.viewModel.currentContentId &&
            lhs.viewModel.annotationEvent == rhs.viewModel.annotationEvent &&
            lhs.viewModel.searchEvent == rhs.viewModel.searchEvent &&
            lhs.textViewState.showHarakat == rhs.textViewState.showHarakat &&
            lhs.textViewState.enhancedUnderline == rhs.textViewState.enhancedUnderline &&
            lhs.textViewState.fontSize == rhs.textViewState.fontSize &&
            lhs.textViewState.lineHeight == rhs.textViewState.lineHeight &&
            lhs.textViewState.backgroundColorIndex == rhs.textViewState.backgroundColorIndex &&
            lhs.textViewState.fontName == rhs.textViewState.fontName &&
            lhs.viewModel.currentAnnotations == rhs.viewModel.currentAnnotations &&
            lhs.viewModel.contentText == rhs.viewModel.contentText
    }
}

private extension View {
    @ViewBuilder
    func navigationSubtitleIfAvailable(_ subtitle: String) -> some View {
        if #available(iOS 26, *) {
            navigationSubtitle(subtitle)
        } else {
            self
        }
    }
}
