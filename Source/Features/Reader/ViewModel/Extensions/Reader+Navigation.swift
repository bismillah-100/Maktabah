//
//  Reader+Navigation.swift
//  Maktabah
//

import Foundation

extension ReaderViewModel {
    // MARK: - Navigation

    enum PageDirection {
        case next
        case prev
    }

    func navigateToPage(direction: PageDirection) -> BookContent? {
        guard let currentBook, let currentId = currentID else { return nil }

        let content: BookContent? = switch direction {
        case .next:
            bookConnection.getNextPage(from: currentBook, contentId: currentId)
        case .prev:
            bookConnection.getPrevPage(from: currentBook, contentId: currentId)
        }

        #if os(macOS)
        onNeedScrollToTop?()
        #endif

        return content
    }

    func goToNextPage() {
        guard let content = navigateToPage(direction: .next) else { return }
        updateContentState(with: content)
    }

    func goToPrevPage() {
        guard let content = navigateToPage(direction: .prev) else { return }
        updateContentState(with: content)
    }

    func fetchContentById(_ contentId: Int) {
        guard let currentBook else { return }
        if let content = bookConnection.getContent(
            bkid: "\(currentBook.id)",
            contentId: contentId,
            quran: false
        ) {
            updateContentState(with: content)
        }
    }

    // MARK: - Navigation Limits

    func resetNavigationLimits() {
        navigationLimitsTask?.cancel()
        navigationLimitsTask = nil
        lastNavigationLimitsKey = nil
        totalParts = 0
        minPageInPart = 0
        maxPageInPart = 0
    }

    func updateNavigationLimits() {
        guard let part = currentPart, let book = currentBook else { return }
        let bookId = book.id
        let bkid = String(bookId)
        let juz = part < 1 ? 1 : part

        if let lastKey = lastNavigationLimitsKey,
           lastKey.bookId == bookId,
           lastKey.part == juz,
           totalParts > 0
        {
            navigationLimitsTask?.cancel()
            #if os(macOS)
            onNavigationLimitsChanged?()
            #endif
            return
        }

        navigationLimitsTask?.cancel()
        navigationLimitsTask = Task.detached { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let total = await bookConnection.getTotalParts(bkid: bkid)
            guard !Task.isCancelled else { return }

            let (minPg, maxPg) = await bookConnection.getPageRangeInPart(bkid: bkid, part: juz)
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self else { return }
                let activeJuz = (self.currentPart ?? 0) < 1 ? 1 : (self.currentPart ?? 0)
                guard !Task.isCancelled, self.currentBook?.id == bookId, activeJuz == juz else { return }
                self.totalParts = total
                self.minPageInPart = minPg
                self.maxPageInPart = maxPg
                self.lastNavigationLimitsKey = (bookId: bookId, part: juz)
                #if os(macOS)
                self.onNavigationLimitsChanged?()
                #endif
            }
        }
    }

    func jumpToPart(_ part: Int) {
        guard let book = currentBook else { return }
        let bkid = String(book.id)
        Task.detached { [weak self] in
            guard let self else { return }
            let minPage = await bookConnection.getMinPagesInPart(bkid: bkid, part: part)
            guard let result = await bookConnection.getContent(
                bkid: bkid, part: part, page: minPage
            )
            else { return }

            await MainActor.run { [weak self, result] in
                self?.updateContentState(with: result)
                #if os(macOS)
                self?.updateNavigationLimits()
                #endif
            }
        }
    }

    func jumpToPage(_ page: Int) {
        guard let book = currentBook else { return }
        let bkid = String(book.id)
        let part = currentPart ?? -1 <= 1 ? 1 : currentPart!
        Task.detached { [weak self] in
            guard let self else { return }
            guard let result = await bookConnection.getContent(
                bkid: bkid, part: part, page: page
            )
            else { return }

            await MainActor.run { [weak self, result] in
                self?.updateContentState(with: result)
            }
        }
    }
}
