//
//  Reader+macOS.swift
//  Maktabah
//

import Foundation

struct ContentRenderPayload: Equatable, Sendable {
    let bookId: Int?
    let text: String
    let content: BookContent?
    let keepScrollPosition: Bool
    let targetScrollOrigin: CGPoint?

    init(
        bookId: Int? = nil,
        text: String,
        content: BookContent? = nil,
        keepScrollPosition: Bool = false,
        targetScrollOrigin: CGPoint? = nil
    ) {
        self.bookId = bookId
        self.text = text
        self.content = content
        self.keepScrollPosition = keepScrollPosition
        self.targetScrollOrigin = targetScrollOrigin
    }

    static func == (lhs: ContentRenderPayload, rhs: ContentRenderPayload) -> Bool {
        lhs.bookId == rhs.bookId &&
            lhs.content?.id == rhs.content?.id &&
            lhs.keepScrollPosition == rhs.keepScrollPosition &&
            lhs.targetScrollOrigin == rhs.targetScrollOrigin &&
            lhs.text == rhs.text
    }
}

extension ReaderViewModel {
    // MARK: - Content Management

    func updateContentState(
        with content: BookContent,
        targetScrollOrigin: CGPoint?
    ) {
        contentText = content.nash
        emitContentPayload(for: content, targetScrollOrigin: targetScrollOrigin)
        applyContentMetadata(for: content)
    }

    func emitContentPayload(
        for content: BookContent,
        targetScrollOrigin: CGPoint?
    ) {
        contentPayload = ContentRenderPayload(
            bookId: currentBook?.id,
            text: content.nash,
            content: content,
            keepScrollPosition: false,
            targetScrollOrigin: targetScrollOrigin
        )
        onPayloadChanged?(contentPayload)
    }

    // MARK: - State Management

    func updateState(_ state: inout ReaderState) {
        state.edit {
            $0.currentBook = currentBook
            $0.currentPage = currentPage
            $0.currentID = currentID
            $0.currentPart = currentPart
        }
    }

    @discardableResult
    func restore(from state: ReaderState) -> BookContent? {
        guard state.hasContent else {
            cleanUpState()
            return nil
        }

        guard let stateBook = state.currentBook,
              let book = LibraryCatalogStore.shared.booksById[stateBook.id]
        else {
            cleanUpState()
            return nil
        }

        do {
            try bookConnection.connect(archive: book.archive)
            if AppConfig.isUsingBundleMode,
               !IntegrationCache.shared.isBookIntegrated(book)
            {
                cleanUpState()
                return nil
            } else if currentBook !== book {
                currentBook = book
            }

            loadTOC(book: book)

            if let id = state.currentID,
               let content = bookConnection.getContent(bkid: String(book.id), contentId: id)
            {
                updateContentState(with: content, targetScrollOrigin: state.scrollPosition)
                return content
            }
        } catch {
            onError?(error)
        }

        return nil
    }

    func resetContentState() {
        resetNavigationLimits()
        contentText = ""
        currentPage = nil
        currentPart = nil
        currentID = nil
        currentContentId = 0
    }

    func cleanUpState() {
        resetContentState()
        currentBook = nil
        windowTitle = ""
        windowSubtitle = ""
        bookConnectionMutex.withLock { c in
            c = .init()
        }
    }

    func refreshCurrentPage(keepScrollPosition: Bool = true) {
        guard let currentBook, let currentID,
              let content = bookConnection.getContent(
                  bkid: "\(currentBook.id)",
                  contentId: currentID
              )
        else { return }

        contentPayload = ContentRenderPayload(bookId: currentBook.id, text: content.nash, content: content, keepScrollPosition: keepScrollPosition)
        onPayloadChanged?(contentPayload)
        onContentChanged?(content)
    }

    // MARK: - macOS: Window Title

    func updateWindowTitle(book: BooksData?, page: Int?, part: Int?) {
        guard let book else {
            windowTitle = ""
            windowSubtitle = ""
            onWindowTitleChanged?("", "")
            return
        }

        let title = book.book
        let subtitle = makeSubtitle(book: book, page: page, part: part, compact: false)
        windowTitle = title
        windowSubtitle = subtitle
        onWindowTitleChanged?(title, subtitle)
    }

    /// Connects to book archive with bundle fallback (macOS only)
    func connectBookWithBundleFallback(_ book: BooksData) async throws {
        try await BookIntegrateModalCenter.shared.ensureIntegrated(book: book)
        try bookConnection.connect(archive: book.archive)
    }

    func handleLibraryFolderChanged() {
        cleanUpState()
    }
}
