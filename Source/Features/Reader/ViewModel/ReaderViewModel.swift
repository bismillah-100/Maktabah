//
//  ReaderViewModel.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 18/06/26.
//

import Combine
import Foundation
import Observation
import OSLog
import SwiftUI
import Synchronization

@Observable
class ReaderViewModel: ViewModelBase {
    // MARK: - Shared State

    var currentBook: BooksData?
    var currentPage: Int?
    var currentPart: Int?
    var currentContentId: Int = 0
    var recordHistory: Bool = true

    var contentText: String = ""
    #if os(macOS)
    var contentPayload: ContentRenderPayload = .init(
        text: "", keepScrollPosition: false
    )

    /// macOS Annotations Support.
    /// Dibuat sebagai computed property yang didelegasikan langsung ke `AnnotationManager.shared`
    /// sebagai single source of truth. Performa tetap optimal karena `loadAnnotations` sudah di-cache in-memory.
    var currentAnnotations: [Annotation] {
        guard let bkId = currentBook?.id else { return .init() }
        return annotationStore.loadAnnotations(
            bkId: bkId, contentId: currentContentId
        )
    }
    #else
    var currentAnnotations: [Annotation] = []
    #endif

    var state: ViewModelState = .idle
    var totalParts: Int = 0
    var minPageInPart: Int = 0
    var maxPageInPart: Int = 0
    @ObservationIgnored
    var navigationLimitsTask: Task<Void, Never>?
    @ObservationIgnored
    var lastNavigationLimitsKey: (bookId: Int, part: Int)?

    // MARK: - macOS-Only State

    #if os(macOS)
    var windowTitle: String = ""
    var windowSubtitle: String = ""

    enum ReaderPresentationResetKind {
        case clearUI
        case fullReset
    }

    /// Called when content changes — UI should update text view
    var onContentChanged: ((BookContent) -> Void)?
    /// Called when page should scroll to top
    var onNeedScrollToTop: (() -> Void)?
    /// Called when error occurs
    var onError: ((Error) -> Void)?
    /// Called when window title should be updated
    var onWindowTitleChanged: ((String, String) -> Void)?
    /// Callen when ``contentPayload`` changed.
    var onPayloadChanged: ((ContentRenderPayload) -> Void)?
    /// Called when navigation limits/page/part update
    var onNavigationLimitsChanged: (() -> Void)?
    /// Called when lifecycle mutation requires clearing or resetting macOS reader UI
    var onPresentationReset: ((ReaderPresentationResetKind) -> Void)?
    #endif

    // MARK: - iOS-Only State

    #if os(iOS)
    @ObservationIgnored let id = UUID()
    @ObservationIgnored var stateClosureOwnerId: UUID?

    static let kfgqpc = Font.custom(ArabicFont.kfgqpcUthmanTahaNaskh.rawValue, size: 16)
    static let kfgqpcTitle = Font.custom(ArabicFont.kfgqpcUthmanTahaNaskh.rawValue, size: 18)
    static let kfgqpcList = Font.custom(ArabicFont.kfgqpcUthmanTahaNaskh.rawValue, size: 20)

    var searchEvent: ReaderHighlightEvent?
    var annotationEvent: ReaderAnnotationEvent?
    var searchMode: SearchMode?
    var nearDistance: Int = UserDefaults.standard.searchNearDistance {
        didSet {
            UserDefaults.standard.searchNearDistance = nearDistance
        }
    }

    var searchViewModel = SearchViewModel(tracksCatalogHierarchy: false)
    var bookAnnotationsViewModel = BookAnnotationsViewModel()
    @ObservationIgnored
    var readerState: ReaderState = .init()
    @ObservationIgnored
    var needsScrollRestore: Bool = false
    @ObservationIgnored
    var handledSearchEventId: UUID?
    @ObservationIgnored
    var fetchScrollPosition: (() -> CGPoint?)?
    @ObservationIgnored
    var fetchSelectedRange: (() -> NSRange?)?
    var isShowingNavigationPopover: Bool = false
    var isShowingOptionsPopover: Bool = false
    var isPopoverPresented: Bool {
        isShowingNavigationPopover || isShowingOptionsPopover
    }
    #endif

    // MARK: - Computed Properties

    @ObservationIgnored
    lazy var tocViewModel: BookTOCViewModel = .init(connFactory: { [weak self] in
        guard let self else { return BookConnection() }
        return bookConnectionMutex.withLock { $0 }
    })

    @ObservationIgnored
    var bookConnection: BookConnection {
        bookConnectionMutex.withLock { $0 }
    }

    /// Tasykil/Harokat
    var showHarakat: Bool {
        TextViewState.shared.showHarakat
    }

    /// Cross-platform subtitle string (author/page/part info)
    var statusSubtitle: String {
        makeSubtitle(
            book: currentBook,
            page: currentPage,
            part: currentPart,
            compact: true
        )
    }

    var diacriticsText: String {
        currentBookContent?.nash ?? ""
    }

    var currentBookContent: BookContent? {
        guard let bkId = currentBook?.id else { return nil }
        return BookPageCache.shared.get(bookId: bkId, contentId: currentContentId)
    }

    // MARK: - Dependencies

    let bookConnectionMutex = Mutex(BookConnection())
    let historyVM: HistoryViewModel = .shared
    let annotationStore: AnnotationStore = .shared
    let annotationCoordinator: AnnotationCoordinator = .init()
    @ObservationIgnored var annotationCancellable: AnyCancellable?

    // MARK: - Private Properties

    var _currentID: Int?

    var currentID: Int? {
        get { _currentID }
        set { _currentID = newValue }
    }

    // MARK: - Initialization

    init(book: BooksData? = nil) {
        super.init()
        if let book {
            currentBook = book
            #if os(iOS)
            bookAnnotationsViewModel.bookId = book.id
            #endif
        }
        setupNotificationObservers()
    }

    // MARK: - Book ID Migration

    func migrateBookId(from oldId: Int, to newId: Int) {
        guard let current = currentBook, current.id == oldId else { return }
        guard let newBookData = LibraryCatalogStore.shared.booksById[newId] else { return }

        resetNavigationLimits()
        currentBook = newBookData
        #if os(iOS)
        bookAnnotationsViewModel.bookId = newId
        Task { [weak self] in
            await self?.bookAnnotationsViewModel.loadBookAnnotations(bookId: newId)
        }
        #endif
        BookPageCache.shared.remove(bookId: oldId)
        BookPageCache.shared.remove(bookId: newId)
        BookConnection.invalidateTOC(for: oldId)
        BookConnection.invalidateTOC(for: newId)
        BookConnection.totalPartsCache.removeObject(forKey: NSString(string: String(oldId)))
        BookConnection.totalPartsCache.removeObject(forKey: NSString(string: String(newId)))

        do {
            try bookConnection.connect(archive: newBookData.archive, force: true)
        } catch {
            Logger.reader.error("Failed to reconnect after migrateBookId: \(error.localizedDescription, privacy: .public)")
        }

        loadTOC(book: newBookData)

        if let content = bookConnection.getContent(bkid: String(newId), contentId: currentContentId) {
            updateContentState(with: content)
        } else {
            getFirstBookContent(for: newBookData)
        }
    }

    // MARK: - Content State Update

    func updateContentState(
        with content: BookContent,
        targetScrollOrigin: CGPoint? = nil
    ) {
        contentText = content.nash
        #if os(macOS)
        contentPayload = ContentRenderPayload(
            bookId: currentBook?.id,
            text: content.nash,
            content: content,
            keepScrollPosition: false,
            targetScrollOrigin: targetScrollOrigin
        )
        onPayloadChanged?(contentPayload)
        #endif
        currentPart = content.part
        currentPage = content.page
        currentID = content.id
        currentContentId = content.id

        if recordHistory, let bookId = currentBook?.id {
            historyVM.updateLastContentId(content.id, for: bookId)
        }

        loadAnnotations()

        #if os(macOS)
        onContentChanged?(content)
        updateWindowTitle(
            book: currentBook, page: currentPage, part: currentPart
        )
        #endif

        #if os(iOS)
        if let searchEvent, searchEvent.contentId != content.id {
            self.searchEvent = nil
        }
        if let annotationEvent, annotationEvent.annotation.contentId != content.id {
            self.annotationEvent = nil
        }
        // Sync to state
        readerState.currentBook = currentBook
        readerState.currentID = content.id
        readerState.currentPart = content.part
        readerState.currentPage = content.page
        // Clear saved scroll/selection so it scrolls to top on page change
        readerState.scrollPosition = nil
        readerState.selectedRange = nil
        updateNavigationLimits()
        #endif
    }

    func makeSubtitle(
        book: BooksData?,
        page: Int?,
        part: Int?,
        includeAuthor: Bool = true,
        compact: Bool = false
    ) -> String {
        guard let book else { return "صفحة" }
        var components: [String] = []
        let author = includeAuthor ? (LibraryCatalogStore.shared.getAuthor(book.muallif)?.nama ?? "") : ""

        if let page {
            let pageArb = String(page).convertToArabicDigits()
            components.append(compact ? "ص \(pageArb)" : "الصفحة \(pageArb)")
            if let part, part != -1 {
                let partArb = String(part).convertToArabicDigits()
                components.append(compact ? "ج \(partArb)" : "الجزء \(partArb)")
            }
        }
        if !author.isEmpty {
            components.append(author)
        }
        if components.isEmpty {
            components.append("صفحة")
        }
        return components.joined(separator: " ・ ")
    }
}
