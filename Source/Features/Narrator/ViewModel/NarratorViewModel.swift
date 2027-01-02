//
//  NarratorViewModel.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 18/06/26.
//

import Foundation
import Observation
import Synchronization

#if os(iOS)
import UIKit
#endif

// MARK: - Display Mode

enum RowiDisplayMode: Int, CaseIterable, Identifiable {
    case tilmidz = 0
    case syaikh = 1
    case takdil = 2
    case mulakhosh = 3

    var id: Int {
        rawValue
    }

    var title: String {
        switch self {
        case .tilmidz: "التلاميذ"
        case .syaikh: "الشيوخ"
        case .takdil: "الجرح والتعديل"
        case .mulakhosh: "ملخص"
        }
    }
}

// MARK: - ViewModel

@Observable
final class NarratorViewModel: ViewModelBase {
    // MARK: - State
    var tabaqaGroups: [TabaqaGroup] = []
    var currentRowi: Rowi?
    var displayMode: RowiDisplayMode = .mulakhosh {
        didSet {
            #if os(iOS)
            updateRowiContent()
            #endif
        }
    }
    var rowiContentText: AttributedString = .init("")
    var state: ViewModelState = .loading
    var isSearching: Bool = false
    var isPaused: Bool = false
    var sidebarTarjamahList: [TarjamahResult] = []
    var searchTarjamahList: [TarjamahResult] = []

    private var searchDebounceTask: Task<Void, Never>?

    /// Teks search dengan debounce — dipakai iOS via .searchable binding.
    var searchText: String = "" {
        didSet {
            guard oldValue != searchText else { return }
            searchDebounceTask?.cancel()
            searchDebounceTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.3))
                guard !Task.isCancelled else { return }
                guard let self else { return }
                self.lastSearchQuery = self.searchText
                self.searchRowis(query: self.searchText)
            }
        }
    }

    private(set) var lastSearchQuery: String = ""

    // MARK: - macOS Callbacks (AppKit binding)

    #if os(macOS)
    /// Dipanggil saat content teks rowi berubah.
    var onRowiContentUpdated: ((AttributedString) -> Void)?
    /// Dipanggil saat setiap batch hasil search selesai diappend.
    /// Parameter: (startIndex, count) untuk insertRows animasi.
    var onSearchBatchAppended: ((_ startIndex: Int, _ count: Int) -> Void)?
    /// Dipanggil saat search selesai / dihentikan.
    var onSearchComplete: (@MainActor () -> Void)?
    /// Dipanggil saat sidebar tarjamah selesai di-load (setelah pilih rowi).
    var onSidebarTarjamahLoaded: (([TarjamahResult]) -> Void)?
    /// Dipanggil saat currentRowi berubah.
    var onCurrentRowiChanged: ((Rowi?) -> Void)?
    #endif

    // MARK: - Computed

    var nullText: String {
        "・・・"
    }

    var windowTitle: String {
        "رواة التهذيبين"
    }

    // MARK: - Private

    private let renderer = ArabicTextRenderer()
    private let dataManager: RowiDataManager = .shared
    private let tarjamahManager: TarjamahGlobalManager = .shared
    private let pauseController: PauseController = .init()
    private var searchTask: Task<Void, Never>?
    private let isStopped = Mutex<Bool>(false)

    // MARK: - Init

    override init() {
        super.init()
        #if os(iOS)
        setupNotifications()
        #endif
    }

    #if os(iOS)
    private func setupNotifications() {
        addObserver(forName: .didChangeHarakat) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateRowiContent()
            }
        }
    }
    #endif

    // MARK: - Data

    func loadData() async {
        defer { state = .loaded }
        guard tabaqaGroups.isEmpty else { return }
        async let booksData: () = LibraryCatalogStore.shared.loadData()
        async let rowiData: () = dataManager.loadData()
        _ = await (rowiData, booksData)
        tabaqaGroups = dataManager.tabaqaGroups
    }

    func searchRowis(query: String) {
        dataManager.searchRowis(query: query)
        tabaqaGroups = dataManager.tabaqaGroups
    }

    func loadMore(group: TabaqaGroup, completion: @escaping @Sendable (Int?) -> Void) {
        dataManager.loadMore(group, completion: completion)
    }

    // MARK: - Rowi Selection

    /// Pilih rowi baru — triggers content update + sidebar tarjamah load.
    func selectRowi(_ rowi: Rowi) {
        guard currentRowi?.id != rowi.id else { return }
        currentRowi = rowi
        dataManager.loadRowiData(rowi)
        updateRowiContent()
        #if os(macOS)
        onCurrentRowiChanged?(rowi)
        #endif
        loadSidebarTarjamah(for: rowi)
    }

    /// Set display mode dan update content.
    func setDisplayMode(_ mode: RowiDisplayMode) {
        displayMode = mode
        updateRowiContent()
    }

    func setDisplayModeFromSegment(_ segmentIndex: Int) {
        guard let mode = RowiDisplayMode(rawValue: segmentIndex) else { return }
        setDisplayMode(mode)
    }

    // MARK: - Reset

    func reset() {
        currentRowi = nil
        sidebarTarjamahList.removeAll()
        searchTarjamahList.removeAll()
        stopSearch()
        #if os(macOS)
        rowiContentText = .init("")
        onCurrentRowiChanged?(nil)
        #elseif os(iOS)
        rowiContentText = ""
        #endif
    }

    // Restore state tanpa trigger side-effects (tarjamah load, callback).

    func restoreTarjamahLists(sidebar: [TarjamahResult], search: [TarjamahResult]) {
        sidebarTarjamahList = sidebar
        searchTarjamahList = search
    }

    // MARK: - Sidebar Tarjamah

    private func loadSidebarTarjamah(for rowi: Rowi) {
        Task { [weak self] in
            guard let self else { return }
            let list = await TarjamahGlobalManager.shared.loadAllTarjamahContent(forRowa: rowi.id)
            self.sidebarTarjamahList = list
            #if os(macOS)
            self.onSidebarTarjamahLoaded?(list)
            #endif
        }
    }

    // MARK: - Full-Text Search

    func startSearch(query: String) {
        guard !query.isEmpty else { return }
        isSearching = true
        isPaused = false
        isStopped.withLock { $0 = false }
        searchTarjamahList.removeAll()

        searchTask?.cancel()
        searchTask = Task { [weak self] in
            guard let self else { return }
            await tarjamahManager.searchTarjamah(
                query: query,
                limit: 100,
                pauseController: pauseController,
                stopFlag: { [weak self] in self?.isStopped.withLock { $0 } ?? true },
                onBatchResult: { [weak self] newBatch in
                    guard let self else { return }

                    let resultsBatch = await tarjamahManager.loadMultipleTarjamahContent(
                        newBatch,
                        query: query,
                        pauseController: pauseController
                    ) { [weak self] in
                        self?.isStopped.withLock { $0 } ?? true
                    } onProgress: { _, _ in }

                    await MainActor.run { [weak self, resultsBatch] in
                        guard let self else { return }
                        guard !Task.isCancelled, !resultsBatch.isEmpty else { return }
                        let startIndex = searchTarjamahList.count
                        searchTarjamahList.append(contentsOf: resultsBatch)
                        #if os(macOS)
                        onSearchBatchAppended?(startIndex, resultsBatch.count)
                        #endif
                    }
                },
                onComplete: { [weak self] in
                    guard !Task.isCancelled else { return }
                    Task { [weak self] in
                        await self?.stopSearch()
                        #if os(macOS)
                        await self?.onSearchComplete?()
                        #endif
                    }
                }
            )
        }
    }

    func pauseSearch() {
        Task { await pauseController.pause() }
        isPaused = true
    }

    func resumeSearch() {
        Task { await pauseController.resume() }
        isPaused = false
    }

    func stopSearch() {
        isStopped.withLock { $0 = true }
        isSearching = false
        isPaused = false
        searchTask?.cancel()
        searchTask = nil
        Task { await pauseController.resume() }
    }

    // MARK: - Content Rendering

    private func updateRowiContent() {
        guard let rowi = currentRowi else {
            #if os(macOS)
            rowiContentText = .init("")
            onRowiContentUpdated?(.init(""))
            #elseif os(iOS)
            rowiContentText = ""
            #endif
            return
        }

        switch displayMode {
        case .tilmidz: renderContent(rowi.telmez ?? nullText, for: rowi)
        case .syaikh: renderContent(rowi.sheok ?? nullText, for: rowi)
        case .takdil: renderContent(rowi.aqual ?? nullText, for: rowi)
        case .mulakhosh: renderMulakhosh(for: rowi)
        }
    }

    // MARK: - Shared

    private func renderContent(_ text: String, for rowi: Rowi) {
        let result = renderAttributed(text)
        finalizeRender(for: result)
    }

    private func mulakhoshFields(for rowi: Rowi) -> [(label: String, value: String?)] {
        [
            ("الإسم: ", rowi.name),
            ("الطبقة: ", rowi.tabaqa?.convertedTabaqa()),
            ("الولادة: ", rowi.wulida),
            ("الوفاة: ", rowi.tuwuffi),
            ("رُوي له: ", rowi.who),
            ("رتبة عند ابن حجر: ", rowi.rotba),
            ("رتبة عند الذهبي: ", rowi.rZahbi),
        ]
    }

    private func renderMulakhosh(for rowi: Rowi) {
        var result = AttributedString()

        for (label, value) in mulakhoshFields(for: rowi) {
            guard let value, !value.isEmpty else { continue }
            var labelAttr = AttributedString(label)
            #if os(macOS)
            var container = AttributeContainer(TextViewState.shared.boldAttributes)
            container.appKit.foregroundColor = TextViewState.shared.readerHighlightColor
            labelAttr.mergeAttributes(container)
            #elseif os(iOS)
            labelAttr.foregroundColor = TextViewState.shared.readerHighlightColor
            #endif
            result.append(labelAttr)
            result.append(renderAttributed(value))
            result.append(AttributedString("\n"))
        }

        // Hapus trailing newline
        if result.characters.last == "\n" {
            result.removeSubrange(result.characters.index(before: result.endIndex)...)
        }

        finalizeRender(for: result)
    }

    func renderAttributed(_ text: String) -> AttributedString {
        let state = TextViewState.shared
        let attributed = renderer.render(
            text: text,
            highlightColor: state.readerHighlightColor,
            showHarakat: state.showHarakat,
            isMultiLanguage: false
        )

        #if os(macOS)
        return (try? AttributedString(attributed.attributedString, including: \.appKit)) ?? AttributedString(text)
        #else
        return (try? AttributedString(attributed.attributedString, including: \.uiKit)) ?? AttributedString(text)
        #endif
    }

    private func finalizeRender(for result: AttributedString) {
        #if os(macOS)
        onRowiContentUpdated?(result)
        #endif
        rowiContentText = result
    }
}

// MARK: - AuthorViewModel Restoration

extension NarratorViewModel {
    /// Memulihkan status pencarian perawi (Rowi) dari `ReaderState` ke dalam properti ViewModel.
    /// - Parameter state: Objek `ReaderState` yang menyimpan status pencarian tokoh/perawi.
    func restore(from state: ReaderState) {
        if let savedRowi = state.currentRowi {
            currentRowi = savedRowi
            dataManager.loadRowiData(savedRowi)
            updateRowiContent()
        }

        if let savedAuthorQuery = state.authorSearchQuery {
            searchText = savedAuthorQuery
        }
    }

    /// Menyimpan status tokoh/perawi ke dalam referensi `ReaderState`.
    /// - Parameter state: Referensi inout `ReaderState` yang akan diperbarui.
    func updateState(_ state: inout ReaderState) {
        state.currentRowi = currentRowi
        state.authorSearchQuery = searchText
    }

    /// Membersihkan state data tokoh/perawi di dalam ViewModel.
    func cleanUpState() {
        reset()
        currentRowi = nil
        searchText = ""
        rowiContentText = .init("")
    }
}
