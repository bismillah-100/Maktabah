//
//  HistoryCollectionView.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import SwiftUI

// MARK: - RTL Container

final class HistoryCollectionViewContainer: UICollectionView {
    var isRTL = true
    private(set) var didSetInitialRTLOffset = false

    func markInitialRTLOffsetApplied() {
        didSetInitialRTLOffset = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let hasPendingUpdate = (collectionViewLayout as? HistoryHorizontalLayout)?.hasPendingUpdate ?? false
        let viewportWidth = bounds.width - contentInset.left - contentInset.right

        if isRTL,
           !didSetInitialRTLOffset,
           !hasPendingUpdate,
           bounds.width > 0,
           contentSize.width > viewportWidth
        {
            didSetInitialRTLOffset = true
            let maxX = contentSize.width - bounds.width + contentInset.right
            setContentOffset(CGPoint(x: maxX, y: -contentInset.top), animated: false)
        }
    }
}

// MARK: - History Collection View

private struct BooksState {
    let ids: [Int]
    let booksById: [Int: BooksData]
    let changedTitles: Set<Int>
}

struct HistoryCollectionView: UIViewRepresentable {
    let books: [BooksData]
    let favoriteIds: Set<Int>
    let titleFont: UIFont
    let isRTL: Bool
    let cardHeight: CGFloat = 50
    let cardSpacing: CGFloat = 10
    let maxCardWidth: CGFloat = 250

    let onOpen: (BooksData) -> Void
    let onToggleFavorite: (Int) -> Void
    let onShowInfo: (BooksData) -> Void
    let onRemoveHistory: (Int) -> Void

    private var rowCount: Int {
        switch books.count {
        case 0 ... 4: 1
        case 5 ... 8: 2
        default: 3
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> HistoryCollectionViewContainer {
        let layout = HistoryHorizontalLayout()
        layout.cardHeight = cardHeight
        layout.cardSpacing = cardSpacing
        layout.rowCount = rowCount

        let cv = HistoryCollectionViewContainer(frame: .zero, collectionViewLayout: layout)
        cv.isRTL = isRTL
        cv.backgroundColor = .clear
        cv.showsHorizontalScrollIndicator = false
        cv.showsVerticalScrollIndicator = false
        cv.alwaysBounceVertical = false
        cv.contentInsetAdjustmentBehavior = .never
        cv.contentInset = UIEdgeInsets(top: 4, left: 16, bottom: 4, right: 16)
        cv.semanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight
        cv.clipsToBounds = false
        cv.delegate = context.coordinator

        layout.widthProvider = { [weak coordinator = context.coordinator] item in
            coordinator?.widthForItem(at: item) ?? 180
        }

        cv.register(HistoryBookCell.self, forCellWithReuseIdentifier: HistoryBookCell.reuseIdentifier)

        let dataSource = UICollectionViewDiffableDataSource<Int, Int>(collectionView: cv) {
            [weak coordinator = context.coordinator] collectionView, indexPath, bookId in
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: HistoryBookCell.reuseIdentifier,
                for: indexPath
            ) as? HistoryBookCell else {
                preconditionFailure("HistoryBookCell must be registered")
            }

            guard let coordinator, let book = coordinator.booksById[bookId] else {
                return cell
            }

            cell.configure(
                title: book.book,
                font: coordinator.parent.titleFont,
                isFavorite: coordinator.parent.favoriteIds.contains(bookId)
            )
            cell.onToggleFavorite = {
                coordinator.parent.onToggleFavorite(bookId)
            }
            return cell
        }

        context.coordinator.collectionView = cv
        context.coordinator.layout = layout
        context.coordinator.dataSource = dataSource
        context.coordinator.updateData(parent: self, animated: false)

        return cv
    }

    func updateUIView(_ uiView: HistoryCollectionViewContainer, context: Context) {
        uiView.isRTL = isRTL
        let targetSemantics: UISemanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight
        if uiView.semanticContentAttribute != targetSemantics {
            uiView.semanticContentAttribute = targetSemantics
        }
        context.coordinator.updateData(parent: self, animated: true)
    }

    final class Coordinator: NSObject, UICollectionViewDelegate {
        var parent: HistoryCollectionView
        weak var collectionView: HistoryCollectionViewContainer?
        weak var layout: HistoryHorizontalLayout?
        var dataSource: UICollectionViewDiffableDataSource<Int, Int>?

        private(set) var orderedBookIds: [Int] = []
        private(set) var booksById: [Int: BooksData] = [:]
        private var lastFavoriteIds: Set<Int> = []
        private var pendingUpdate: (parent: HistoryCollectionView, animated: Bool)?
        private var isUpdateScheduled = false
        private var latestUpdateToken = 0

        init(parent: HistoryCollectionView) {
            self.parent = parent
        }

        func widthForItem(at index: Int) -> CGFloat {
            guard index < orderedBookIds.count,
                  let book = booksById[orderedBookIds[index]]
            else { return 120 }

            let computed = HistoryBookCell.fittingWidth(for: book.book, font: parent.titleFont)
            return min(parent.maxCardWidth, max(84, computed))
        }

        func updateData(parent newParent: HistoryCollectionView, animated: Bool) {
            guard animated else {
                pendingUpdate = nil
                applyUpdate(parent: newParent, animated: false)
                return
            }

            pendingUpdate = (newParent, true)
            guard !isUpdateScheduled else { return }
            isUpdateScheduled = true

            // SwiftUI memanggil updateUIView di dalam transaksi tanpa animasi.
            // Tunda apply satu tick agar animasi batch UICollectionView tidak ditekan.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                isUpdateScheduled = false
                guard let update = pendingUpdate else { return }
                pendingUpdate = nil
                applyUpdate(parent: update.parent, animated: update.animated)
            }
        }

        private func applyUpdate(parent newParent: HistoryCollectionView, animated: Bool) {
            let oldIds = orderedBookIds
            let oldFavorites = lastFavoriteIds
            let parsed = extractBooksState(from: newParent.books, previousBooksById: booksById)

            parent = newParent
            booksById = parsed.booksById

            guard dataSource != nil, collectionView != nil, layout != nil else { return }

            let orderChanged = oldIds != parsed.ids
            let changedFavorites = oldFavorites
                .symmetricDifference(newParent.favoriteIds)
                .filter { booksById[$0] != nil }
            let idsToReconfigure = changedFavorites.union(parsed.changedTitles)

            lastFavoriteIds = newParent.favoriteIds

            if orderChanged {
                applyOrderChange(
                    newParent: newParent,
                    newIds: parsed.ids,
                    oldIds: oldIds,
                    idsToReconfigure: idsToReconfigure,
                    animated: animated
                )
            } else {
                reconfigureItemsWithoutReordering(
                    idsToReconfigure: idsToReconfigure,
                    changedTitles: parsed.changedTitles
                )
            }
        }

        private func extractBooksState(
            from books: [BooksData],
            previousBooksById: [Int: BooksData]
        ) -> BooksState {
            var newIds: [Int] = []
            var newBooksById: [Int: BooksData] = [:]
            newIds.reserveCapacity(books.count)
            newBooksById.reserveCapacity(books.count)

            for book in books where newBooksById[book.id] == nil {
                newIds.append(book.id)
                newBooksById[book.id] = book
            }

            let changedTitles = Set(newIds.compactMap { id -> Int? in
                guard let oldBook = previousBooksById[id], let newBook = newBooksById[id] else {
                    return nil
                }
                return oldBook.book != newBook.book ? id : nil
            })

            return BooksState(ids: newIds, booksById: newBooksById, changedTitles: changedTitles)
        }

        private func applyOrderChange(
            newParent: HistoryCollectionView,
            newIds: [Int],
            oldIds: [Int],
            idsToReconfigure: Set<Int>,
            animated: Bool
        ) {
            guard let dataSource, let collectionView, let layout else { return }

            let oldViewport = max(
                0,
                collectionView.bounds.width - collectionView.contentInset.left - collectionView.contentInset.right
            )
            let oldMaxScroll = max(0, collectionView.contentSize.width - oldViewport)
            let oldMaxOffsetX = collectionView.contentSize.width - collectionView.bounds.width
                + collectionView.contentInset.right

            let oldProgress: CGFloat
            if newParent.isRTL, !collectionView.didSetInitialRTLOffset {
                oldProgress = 0
            } else if oldMaxScroll > 0 {
                let raw = newParent.isRTL
                    ? (oldMaxOffsetX - collectionView.contentOffset.x)
                    : (collectionView.contentOffset.x + collectionView.contentInset.left)
                oldProgress = min(1, max(0, raw / oldMaxScroll))
            } else {
                oldProgress = 0
            }

            latestUpdateToken += 1
            let updateToken = latestUpdateToken
            let existingIds = Set(oldIds)
            let shouldAnimate = animated
                && !oldIds.isEmpty
                && collectionView.window != nil
                && !UIAccessibility.isReduceMotionEnabled

            orderedBookIds = newIds
            let batchUpdateID = prepareLayoutForOrderChange(
                layout: layout,
                collectionView: collectionView,
                shouldAnimate: shouldAnimate,
                oldProgress: oldProgress,
                rowCount: newParent.rowCount
            )

            var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
            snapshot.appendSections([0])
            snapshot.appendItems(newIds, toSection: 0)
            let existingToReconfigure = idsToReconfigure.filter { existingIds.contains($0) }
            if !existingToReconfigure.isEmpty {
                snapshot.reconfigureItems(Array(existingToReconfigure))
            }

            dataSource.apply(snapshot, animatingDifferences: shouldAnimate) { [weak self] in
                self?.handleOrderChangeCompletion(
                    updateToken: updateToken,
                    batchUpdateID: batchUpdateID,
                    newParent: newParent,
                    oldProgress: oldProgress
                )
            }
        }

        private func prepareLayoutForOrderChange(
            layout: HistoryHorizontalLayout,
            collectionView: HistoryCollectionViewContainer,
            shouldAnimate: Bool,
            oldProgress: CGFloat,
            rowCount: Int
        ) -> Int? {
            let batchUpdateID: Int?
            if shouldAnimate {
                batchUpdateID = layout.beginBatchUpdate(targetProgress: oldProgress, in: collectionView)
            } else {
                layout.clearBatchUpdateState()
                layout.markNeedsDataRebuild()
                batchUpdateID = nil
            }
            layout.rowCount = rowCount
            return batchUpdateID
        }

        private func handleOrderChangeCompletion(
            updateToken: Int,
            batchUpdateID: Int?,
            newParent: HistoryCollectionView,
            oldProgress: CGFloat
        ) {
            guard let layout, latestUpdateToken == updateToken else { return }

            if let batchUpdateID {
                layout.clearBatchUpdateState(id: batchUpdateID)
            } else {
                layout.clearBatchUpdateState()
            }

            guard let collectionView, collectionView.bounds.width > 0 else { return }

            let newViewport = max(
                0,
                collectionView.bounds.width - collectionView.contentInset.left
                    - collectionView.contentInset.right
            )
            if newParent.isRTL, collectionView.contentSize.width > newViewport {
                collectionView.markInitialRTLOffsetApplied()
            }

            guard !collectionView.isDragging, !collectionView.isDecelerating else { return }

            let newMaxScroll = max(0, collectionView.contentSize.width - newViewport)
            let minX = -collectionView.contentInset.left
            let maxX = collectionView.contentSize.width - collectionView.bounds.width
                + collectionView.contentInset.right
            let clampedX = newMaxScroll > 0
                ? min(
                    maxX,
                    max(
                        minX,
                        newParent.isRTL
                            ? (maxX - oldProgress * newMaxScroll)
                            : (minX + oldProgress * newMaxScroll)
                    )
                )
                : minX

            if abs(collectionView.contentOffset.x - clampedX) > 1 {
                collectionView.setContentOffset(
                    CGPoint(x: clampedX, y: -collectionView.contentInset.top),
                    animated: false
                )
            }
        }

        private func reconfigureItemsWithoutReordering(
            idsToReconfigure: Set<Int>,
            changedTitles: Set<Int>
        ) {
            guard let dataSource, let layout else { return }

            if !changedTitles.isEmpty {
                layout.markNeedsDataRebuild()
            }

            guard !idsToReconfigure.isEmpty else { return }

            var snapshot = dataSource.snapshot()
            let valid = idsToReconfigure.filter { snapshot.indexOfItem($0) != nil }
            if !valid.isEmpty {
                snapshot.reconfigureItems(Array(valid))
                dataSource.apply(snapshot, animatingDifferences: false)
            }
        }

        // MARK: - Selection & Menu

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard let bookId = dataSource?.itemIdentifier(for: indexPath),
                  let book = booksById[bookId]
            else { return }
            parent.onOpen(book)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let indexPath = indexPaths.first,
                  let bookId = dataSource?.itemIdentifier(for: indexPath),
                  let book = booksById[bookId]
            else { return nil }

            return UIContextMenuConfiguration(
                identifier: book.id as NSNumber,
                previewProvider: nil
            ) { [weak self] _ in
                self?.makeMenu(for: book)
            }
        }

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfiguration configuration: UIContextMenuConfiguration,
            highlightPreviewForItemAt indexPath: IndexPath
        ) -> UITargetedPreview? {
            makeTargetedPreview(in: collectionView, at: indexPath)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfiguration configuration: UIContextMenuConfiguration,
            dismissalPreviewForItemAt indexPath: IndexPath
        ) -> UITargetedPreview? {
            makeTargetedPreview(in: collectionView, at: indexPath)
        }

        private func makeTargetedPreview(
            in collectionView: UICollectionView,
            at indexPath: IndexPath
        ) -> UITargetedPreview? {
            guard let cell = collectionView.cellForItem(at: indexPath),
                  cell.contentView.window != nil
            else { return nil }

            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(
                roundedRect: cell.contentView.bounds,
                cornerRadius: cell.contentView.layer.cornerRadius
            )
            return UITargetedPreview(view: cell.contentView, parameters: parameters)
        }

        func makeMenu(for book: BooksData) -> UIMenu {
            let infoAction = UIAction(
                title: String(localized: .Library.bookInfo),
                image: UIImage(systemName: "info.circle")
            ) { [weak self] _ in
                self?.parent.onShowInfo(book)
            }

            let removeAction = UIAction(
                title: String(localized: "Remove from History"),
                image: UIImage(systemName: "clock.badge.xmark"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.parent.onRemoveHistory(book.id)
            }

            return UIMenu(children: [infoAction, removeAction])
        }
    }
}
