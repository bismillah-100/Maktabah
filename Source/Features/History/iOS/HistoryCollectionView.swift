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
    private var didSetInitialRTLOffset = false

    override func layoutSubviews() {
        super.layoutSubviews()
        let viewportWidth = bounds.width - contentInset.left - contentInset.right
        if isRTL, !didSetInitialRTLOffset, bounds.width > 0, contentSize.width > viewportWidth {
            didSetInitialRTLOffset = true
            let maxX = contentSize.width - bounds.width + contentInset.right
            setContentOffset(CGPoint(x: maxX, y: -contentInset.top), animated: false)
        }
    }
}

// MARK: - History Collection View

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
            guard
                let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: HistoryBookCell.reuseIdentifier,
                    for: indexPath
                ) as? HistoryBookCell,
                let coordinator,
                let book = coordinator.booksById[bookId]
            else {
                return UICollectionViewCell()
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
            let oldIds = orderedBookIds
            let oldFavorites = lastFavoriteIds
            let oldBooksById = booksById
            let newIds = newParent.books.map(\.id)
            let newFavorites = newParent.favoriteIds
            let changedTitles = Set(newParent.books.compactMap { book -> Int? in
                guard let oldBook = oldBooksById[book.id] else { return nil }
                return oldBook.book != book.book ? book.id : nil
            })

            parent = newParent
            booksById = Dictionary(uniqueKeysWithValues: newParent.books.map { ($0.id, $0) })

            guard let dataSource, let collectionView, let layout else { return }

            let orderChanged = oldIds != newIds
            let changedFavorites = oldFavorites.symmetricDifference(newFavorites).filter { booksById[$0] != nil }
            let idsToReconfigure = changedFavorites.union(changedTitles)

            lastFavoriteIds = newFavorites

            if orderChanged {
                let oldViewport = max(
                    0,
                    collectionView.bounds.width - collectionView.contentInset.left - collectionView.contentInset.right
                )
                let oldMaxScroll = max(0, collectionView.contentSize.width - oldViewport)
                let oldMaxOffsetX = collectionView.contentSize.width - collectionView.bounds.width
                    + collectionView.contentInset.right

                let oldProgress: CGFloat
                if oldMaxScroll > 0 {
                    let raw = newParent.isRTL
                        ? (oldMaxOffsetX - collectionView.contentOffset.x)
                        : (collectionView.contentOffset.x + collectionView.contentInset.left)
                    oldProgress = min(1, max(0, raw / oldMaxScroll))
                } else {
                    oldProgress = 0
                }

                let existingIds = Set(oldIds)
                orderedBookIds = newIds
                layout.rowCount = newParent.rowCount
                layout.markNeedsDataRebuild()

                var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
                snapshot.appendSections([0])
                snapshot.appendItems(newIds, toSection: 0)
                let existingToReconfigure = idsToReconfigure.filter { existingIds.contains($0) }
                if !existingToReconfigure.isEmpty {
                    snapshot.reconfigureItems(Array(existingToReconfigure))
                }

                dataSource.apply(snapshot, animatingDifferences: animated) { [weak collectionView] in
                    guard let collectionView,
                          !collectionView.isDragging,
                          !collectionView.isDecelerating
                    else { return }
                    collectionView.layoutIfNeeded()

                    let newViewport = max(
                        0,
                        collectionView.bounds.width - collectionView.contentInset.left
                            - collectionView.contentInset.right
                    )
                    let newMaxScroll = max(0, collectionView.contentSize.width - newViewport)
                    let minX = -collectionView.contentInset.left
                    let maxX = collectionView.contentSize.width - collectionView.bounds.width
                        + collectionView.contentInset.right

                    guard newMaxScroll > 0 else {
                        collectionView.setContentOffset(
                            CGPoint(x: minX, y: -collectionView.contentInset.top),
                            animated: false
                        )
                        return
                    }

                    let targetX = newParent.isRTL
                        ? (maxX - oldProgress * newMaxScroll)
                        : (minX + oldProgress * newMaxScroll)
                    let clampedX = min(maxX, max(minX, targetX))
                    collectionView.setContentOffset(
                        CGPoint(x: clampedX, y: -collectionView.contentInset.top),
                        animated: false
                    )
                }
            } else {
                if !changedTitles.isEmpty {
                    layout.markNeedsDataRebuild()
                }

                if !idsToReconfigure.isEmpty {
                    var snapshot = dataSource.snapshot()
                    let valid = idsToReconfigure.filter { snapshot.indexOfItem($0) != nil }
                    if !valid.isEmpty {
                        snapshot.reconfigureItems(Array(valid))
                        dataSource.apply(snapshot, animatingDifferences: false)
                    }
                }
            }
        }

        // MARK: - Selection & Menu

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard indexPath.item < orderedBookIds.count,
                  let book = booksById[orderedBookIds[indexPath.item]]
            else { return }
            parent.onOpen(book)
        }

        func collectionView(
            _ collectionView: UICollectionView,
            contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
            point: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let indexPath = indexPaths.first,
                  indexPath.item < orderedBookIds.count,
                  let book = booksById[orderedBookIds[indexPath.item]]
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
