import SwiftUI
import UIKit

// MARK: - SwiftUI View

struct iOSLibraryView: View {
    @Environment(iOSNavigationManager.self) private var navigationManager: iOSNavigationManager

    var body: some View {
        @Bindable var viewModel = navigationManager.libraryViewModel

        let importErrorBinding = Binding<Bool>(
            get: { viewModel.importErrorMessage != nil },
            set: { if !$0 { viewModel.importErrorMessage = nil } }
        )

        let singleDeleteBinding = Binding<Bool>(
            get: { viewModel.singleBookToDelete != nil },
            set: { if !$0 { viewModel.singleBookToDelete = nil } }
        )

        libraryVC(viewModel: viewModel)
            .onChange(of: viewModel.selectedBookIds) { _, _ in
                handleSelectionChange(viewModel: viewModel)
            }
            .toolbar {
                toolbarContent(viewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.showingImportSheet) {
                NavigationStack {
                    OfflineImportFormView { result in
                        switch result {
                        case .success:
                            viewModel.showImportSuccessAlert = true
                            viewModel.showingImportSheet = false
                        case let .failure(error):
                            viewModel.importErrorMessage = error.localizedDescription
                        }
                    }
                }
            }
            .sheet(isPresented: $viewModel.showingUpdateSheet) {
                UpdateView()
            }
            .task {
                viewModel.checkBookUpdatesPeriodically()
            }
            .alert(.Library.importSuccess, isPresented: $viewModel.showImportSuccessAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(.Library.importSuccessDesc)
            }
            .alert(.Library.importError, isPresented: importErrorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.importErrorMessage ?? "")
            }
            .alert(.Library.databaseWritePermissionTitle, isPresented: $viewModel.showWritePermissionAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(.Library.databaseWritePermissionMessage(
                    AppConfig.formattedNonWritableLocations(viewModel.nonWritableCoreDatabaseFiles)
                ))
            }
            .alert(.Library.deleteDownload, isPresented: $viewModel.showingDeleteConfirmation) {
                Button("Delete", role: .destructive) {
                    viewModel.startBulkDeletion {}
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(LibraryViewModel.deleteConfirmationMessage(for: viewModel.selectedDeleteBooks))
            }
            .alert(.Library.deleteDownload, isPresented: singleDeleteBinding) {
                Button("Delete", role: .destructive) {
                    if let book = viewModel.singleBookToDelete {
                        Task {
                            await viewModel.deleteSingleBook(book)
                            viewModel.singleBookToDelete = nil
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let book = viewModel.singleBookToDelete {
                    Text(LibraryViewModel.deleteConfirmationMessage(for: [book]))
                }
            }
    }

    private func libraryVC(viewModel: LibraryViewModel) -> some View {
        LibraryViewControllerWrapper(
            navigationManager: navigationManager,
            viewModel: viewModel,
            showOnlyDownloaded: Binding(
                get: { viewModel.showOnlyDownloaded },
                set: { viewModel.showOnlyDownloaded = $0 }
            ),
            onDeleteSingleBook: { book in
                viewModel.singleBookToDelete = book
            },
            onDownloadSingleBook: { book in
                navigationManager.showBookIntegrationConfirmation(
                    for: book,
                    initialContentId: nil
                )
            },
            onShowBookInfo: { book in
                navigationManager.selectedBookForInfo = book
            }
        )
        .themeTint()
        .ignoresSafeArea()
        .overlay {
            if viewModel.state == .loading {
                ProgressView {
                    Text(.Library.loadingLibrary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .themeBackground()
            }
        }
        .withActiveIntegrationStates()
    }

    private func handleSelectionChange(viewModel: LibraryViewModel) {
        guard !viewModel.isBulkDownloading else { return }

        let downloadBooks = viewModel.selectedDownloadBooks
        if !downloadBooks.isEmpty {
            let hasBulkConfirmation = navigationManager.activeIntegrationStates.contains { state in
                if case .bulk = state.pendingData, state.mode == .confirmation { return true }
                return false
            }

            if !hasBulkConfirmation {
                navigationManager.showBulkDownloadConfirmation(books: downloadBooks)
            } else {
                if let bulkState = navigationManager.activeIntegrationStates.first(where: {
                    if case .bulk = $0.pendingData, $0.mode == .confirmation { return true }
                    return false
                }) {
                    navigationManager.activeIntegrationStates.removeAll { $0.id == bulkState.id }
                    navigationManager.showBulkDownloadConfirmation(books: downloadBooks)
                }
            }
        } else {
            navigationManager.activeIntegrationStates.removeAll { state in
                if case .bulk = state.pendingData, state.mode == .confirmation { return true }
                return false
            }
        }
    }

    @ToolbarContentBuilder
    private func toolbarContent(viewModel: LibraryViewModel) -> some ToolbarContent {
        if viewModel.isSelectionMode {
            selectionToolbarItems(viewModel: viewModel)
        } else {
            standardToolbarItems(viewModel: viewModel)
        }
    }

    @ToolbarContentBuilder
    private func selectionToolbarItems(viewModel: LibraryViewModel) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Done") {
                viewModel.exitSelectionMode()
            }
            .disabled(viewModel.isBulkDownloading)
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                viewModel.showingDeleteConfirmation = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(viewModel.selectedDeleteCount == 0 || viewModel.isBulkDownloading)
            .tint(.red)
        }
    }

    @ToolbarContentBuilder
    private func standardToolbarItems(viewModel: LibraryViewModel) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            groupByMenu(viewModel: viewModel)
        }

        ToolbarItem(placement: .topBarTrailing) {
            if AppConfig.isUsingBundleMode {
                downloadedFilterToggle(viewModel: viewModel)
            }
        }

        CustomToolbarSpacer(placement: .topBarTrailing)

        ToolbarItem(placement: .topBarTrailing) {
            optionsMenu(viewModel: viewModel)
        }
    }

    private func groupByMenu(viewModel: LibraryViewModel) -> some View {
        Menu {
            Section("Group By") {
                Button { viewModel.viewMode = .category } label: {
                    Label("Category", systemImage: "folder")
                }
                Button { viewModel.viewMode = .author } label: {
                    Label("Author", systemImage: "person")
                }
            }
        } label: {
            Label(
                "Group By",
                systemImage: viewModel.viewMode == .category ? "folder" : "person"
            )
        }
    }

    private func downloadedFilterToggle(viewModel: LibraryViewModel) -> some View {
        Toggle(isOn: Binding(
            get: { viewModel.showOnlyDownloaded },
            set: { viewModel.showOnlyDownloaded = $0 }
        )) {
            Label(String(localized: .Library.downloaded), systemImage: "line.3.horizontal.decrease")
        }
        .labelStyle(.iconOnly)
        .toggleStyle(.button)
    }

    private func optionsMenu(viewModel: LibraryViewModel) -> some View {
        Menu {
            Button {
                viewModel.enterSelectionMode()
            } label: {
                Label(.Library.select, systemImage: "checkmark.circle")
            }

            Button {
                viewModel.openBookUpdates()
            } label: {
                let bookUpdates = String(localized: .Library.booksUpdates)
                Label(
                    viewModel.availableUpdateCount > 0
                        ? "\(bookUpdates) (\(viewModel.availableUpdateCount))"
                        : bookUpdates,
                    systemImage: "arrow.triangle.2.circlepath"
                )
            }

            Button {
                viewModel.openBookImport()
            } label: {
                Label(String(localized: .Library.importBook), systemImage: "plus.viewfinder")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(String(localized: .Library.libraryOptions))
        .help(String(localized: .Library.libraryOptions))
    }

    private func startSelectedDownloads(using viewModel: LibraryViewModel) {
        let state = BundleArchiveDownloadProgressState(
            title: String(localized: .Library.downloadBook),
            message: String(localized: .Library.beginDownloading),
            mode: .downloading
        )
        navigationManager.activeIntegrationStates.append(state)

        viewModel.startBulkDownload(progressState: state) { message in
            navigationManager.activeIntegrationStates.removeAll { $0.id == state.id }
            viewModel.exitSelectionMode()

            if let message {
                navigationManager.alertMessage = iOSNavigationManager.AlertMessage(
                    title: String(localized: .Library.downloadBook),
                    message: message
                )
            }
        }
    }
}
