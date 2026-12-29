//
//  HistoryHorizontalLayout.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import UIKit

final class HistoryHorizontalLayout: UICollectionViewLayout {
    var rowCount: Int = 1 {
        didSet {
            if oldValue != rowCount {
                needsBaseRebuild = true
                invalidateLayout()
            }
        }
    }

    var cardHeight: CGFloat = HistoryGridMetrics.cardHeight {
        didSet {
            if oldValue != cardHeight {
                needsBaseRebuild = true
                invalidateLayout()
            }
        }
    }

    var cardSpacing: CGFloat = HistoryGridMetrics.cardSpacing {
        didSet {
            if oldValue != cardSpacing {
                needsBaseRebuild = true
                invalidateLayout()
            }
        }
    }

    /// `true`: baris yang lebih pendek dari lebar layar tetap menempel di tepi awal.
    /// `false`: baris pendek ikut bergeser agar ujung akhirnya tetap sejajar di tepi akhir.
    var pinShortRowsToLeading: Bool = true {
        didSet {
            if oldValue != pinShortRowsToLeading {
                invalidateLayout()
            }
        }
    }

    var widthProvider: ((Int) -> CGFloat)?

    private var baseAttributes: [UICollectionViewLayoutAttributes] = []
    private var rowWidths: [CGFloat] = []
    private var maxRowWidth: CGFloat = 0
    private var contentSize: CGSize = .zero

    private var needsBaseRebuild = true
    private var lastViewportWidth: CGFloat = -1
    private var lastItemCount: Int = -1

    private var previousAttributesByIndexPath: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    private var insertingIndexPaths: Set<IndexPath> = []
    private var deletingIndexPaths: Set<IndexPath> = []
    private var movedFromByNewIndexPath: [IndexPath: IndexPath] = [:]
    private var pendingScrollProgress: (id: Int, progress: CGFloat)?
    private var batchUpdateID = 0

    var hasPendingUpdate: Bool {
        pendingScrollProgress != nil
    }

    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    override var developmentLayoutDirection: UIUserInterfaceLayoutDirection { .leftToRight }
    override var collectionViewContentSize: CGSize { contentSize }

    func markNeedsDataRebuild() {
        needsBaseRebuild = true
        invalidateLayout()
    }

    /// Panggil SEBELUM mengubah `rowCount` agar posisi lama tetap tercatat dengan jumlah baris lama.
    @discardableResult
    func beginBatchUpdate(targetProgress: CGFloat, in collectionView: UICollectionView) -> Int {
        let oldProgress = scrollProgress(in: collectionView)
        var snapshot: [IndexPath: UICollectionViewLayoutAttributes] = [:]
        snapshot.reserveCapacity(baseAttributes.count)

        for base in baseAttributes {
            snapshot[base.indexPath] = shiftedAttribute(
                from: base,
                progress: oldProgress,
                collectionView: collectionView
            )
        }

        batchUpdateID += 1
        previousAttributesByIndexPath = snapshot
        pendingScrollProgress = (batchUpdateID, targetProgress)
        needsBaseRebuild = true
        return batchUpdateID
    }

    func clearBatchUpdateState(id: Int) {
        if pendingScrollProgress?.id == id {
            pendingScrollProgress = nil
        }
    }

    func clearBatchUpdateState() {
        pendingScrollProgress = nil
    }

    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        guard let collectionView,
              let targetProgress = pendingScrollProgress?.progress,
              !collectionView.isDragging,
              !collectionView.isDecelerating
        else {
            return proposedContentOffset
        }

        let targetX = contentOffsetX(forProgress: targetProgress, in: collectionView)
        return CGPoint(x: targetX, y: -collectionView.contentInset.top)
    }

    override func prepare(forCollectionViewUpdates updateItems: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        insertingIndexPaths.removeAll(keepingCapacity: true)
        deletingIndexPaths.removeAll(keepingCapacity: true)
        movedFromByNewIndexPath.removeAll(keepingCapacity: true)

        for item in updateItems {
            switch item.updateAction {
            case .insert:
                if let after = item.indexPathAfterUpdate {
                    insertingIndexPaths.insert(after)
                }
            case .delete:
                if let before = item.indexPathBeforeUpdate {
                    deletingIndexPaths.insert(before)
                }
            case .move:
                if let before = item.indexPathBeforeUpdate,
                   let after = item.indexPathAfterUpdate
                {
                    movedFromByNewIndexPath[after] = before
                }
            default:
                break
            }
        }
    }

    override func initialLayoutAttributesForAppearingItem(
        at itemIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard let collectionView else {
            return super.initialLayoutAttributesForAppearingItem(at: itemIndexPath)
        }

        if insertingIndexPaths.contains(itemIndexPath),
           itemIndexPath.section == 0,
           itemIndexPath.item < baseAttributes.count
        {
            let targetProgress = pendingScrollProgress?.progress ?? scrollProgress(in: collectionView)
            let attr = shiftedAttribute(
                from: baseAttributes[itemIndexPath.item],
                progress: targetProgress,
                collectionView: collectionView
            )
            attr.alpha = 0
            attr.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
            attr.zIndex = -1
            return attr
        }

        if let oldIndexPath = movedFromByNewIndexPath[itemIndexPath],
           let oldAttr = previousAttributesByIndexPath[oldIndexPath]?.copy() as? UICollectionViewLayoutAttributes
        {
            oldAttr.indexPath = itemIndexPath
            oldAttr.zIndex = 10
            return oldAttr
        }

        return super.initialLayoutAttributesForAppearingItem(at: itemIndexPath)
    }

    override func finalLayoutAttributesForDisappearingItem(
        at itemIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        if deletingIndexPaths.contains(itemIndexPath),
           let oldAttr = previousAttributesByIndexPath[itemIndexPath]?.copy() as? UICollectionViewLayoutAttributes
        {
            oldAttr.alpha = 0
            oldAttr.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
            oldAttr.zIndex = -1
            return oldAttr
        }
        return super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        insertingIndexPaths.removeAll(keepingCapacity: true)
        deletingIndexPaths.removeAll(keepingCapacity: true)
        movedFromByNewIndexPath.removeAll(keepingCapacity: true)
        previousAttributesByIndexPath.removeAll(keepingCapacity: true)
    }

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        if context.invalidateEverything || context.invalidateDataSourceCounts {
            needsBaseRebuild = true
        }
        super.invalidateLayout(with: context)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let collectionView else { return false }
        return newBounds.size != collectionView.bounds.size
            || abs(newBounds.origin.x - collectionView.bounds.origin.x) > 0.01
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }

        let itemCount = collectionView.numberOfSections > 0
            ? collectionView.numberOfItems(inSection: 0)
            : 0
        let viewport = viewportWidth(for: collectionView)

        let shouldRebuild = needsBaseRebuild
            || itemCount != lastItemCount
            || abs(viewport - lastViewportWidth) > 0.5

        guard shouldRebuild else { return }

        needsBaseRebuild = false
        lastItemCount = itemCount
        lastViewportWidth = viewport

        guard itemCount > 0, rowCount > 0 else {
            baseAttributes = []
            rowWidths = []
            maxRowWidth = 0
            contentSize = .zero
            return
        }

        var attrs: [UICollectionViewLayoutAttributes] = []
        attrs.reserveCapacity(itemCount)

        var rowCurrentX = Array(repeating: CGFloat(0), count: rowCount)

        for item in 0 ..< itemCount {
            let row = item % rowCount
            let width = widthProvider?(item) ?? 180
            let x = rowCurrentX[row]
            let y = CGFloat(row) * (cardHeight + cardSpacing)

            let attr = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: item, section: 0))
            attr.frame = CGRect(x: x, y: y, width: width, height: cardHeight)
            attrs.append(attr)

            rowCurrentX[row] = x + width + cardSpacing
        }

        rowWidths = rowCurrentX.map { width in
            width > 0 ? max(0, width - cardSpacing) : 0
        }
        maxRowWidth = rowWidths.max() ?? 0

        let totalHeight = CGFloat(rowCount) * cardHeight + CGFloat(rowCount - 1) * cardSpacing
        baseAttributes = attrs
        contentSize = CGSize(width: max(maxRowWidth, viewport), height: totalHeight)
    }

    func viewportWidth(for collectionView: UICollectionView) -> CGFloat {
        max(0, collectionView.bounds.width - collectionView.contentInset.left - collectionView.contentInset.right)
    }

    func maxScrollDistance(in collectionView: UICollectionView) -> CGFloat {
        max(0, contentSize.width - viewportWidth(for: collectionView))
    }

    func contentOffsetX(
        forProgress progress: CGFloat,
        in collectionView: UICollectionView,
        clamped: Bool = true
    ) -> CGFloat {
        let minX = -collectionView.contentInset.left
        let maxScroll = maxScrollDistance(in: collectionView)
        guard maxScroll > 0 else { return minX }

        let maxX = contentSize.width - collectionView.bounds.width + collectionView.contentInset.right
        let isRTL = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let rawX = isRTL ? (maxX - progress * maxScroll) : (minX + progress * maxScroll)
        return clamped ? min(maxX, max(minX, rawX)) : rawX
    }

    /// Progres gulir dari tepi awal (0.0) ke tepi akhir (1.0).
    /// Boleh < 0 atau > 1 saat bounce.
    func scrollProgress(in collectionView: UICollectionView, clamped: Bool = false) -> CGFloat {
        let maxScroll = maxScrollDistance(in: collectionView)
        guard maxScroll > 0 else { return 0 }

        let isRTL = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let raw: CGFloat
        if isRTL {
            let maxX = contentSize.width - collectionView.bounds.width + collectionView.contentInset.right
            raw = (maxX - collectionView.contentOffset.x) / maxScroll
        } else {
            raw = (collectionView.contentOffset.x + collectionView.contentInset.left) / maxScroll
        }
        return clamped ? min(1, max(0, raw)) : raw
    }

    private func shiftX(forRow row: Int, progress: CGFloat, collectionView: UICollectionView) -> CGFloat {
        guard row < rowWidths.count else { return 0 }

        let viewport = viewportWidth(for: collectionView)
        let maxScroll = max(0, contentSize.width - viewport)
        guard maxScroll > 0 else { return 0 }

        if pinShortRowsToLeading {
            let rowScroll = max(0, rowWidths[row] - viewport)
            return progress * (maxScroll - rowScroll)
        } else {
            return progress * (maxRowWidth - rowWidths[row])
        }
    }

    private func shiftedAttribute(
        from base: UICollectionViewLayoutAttributes,
        progress: CGFloat,
        collectionView: UICollectionView
    ) -> UICollectionViewLayoutAttributes {
        guard let copy = base.copy() as? UICollectionViewLayoutAttributes else {
            return base
        }
        let row = base.indexPath.item % rowCount
        copy.frame.origin.x += shiftX(forRow: row, progress: progress, collectionView: collectionView)
        return copy
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let collectionView, !baseAttributes.isEmpty, rowCount > 0 else { return [] }
        let progress = scrollProgress(in: collectionView)
        let rowShifts = (0 ..< rowCount).map {
            shiftX(forRow: $0, progress: progress, collectionView: collectionView)
        }

        var result: [UICollectionViewLayoutAttributes] = []
        for base in baseAttributes {
            let dx = rowShifts[base.indexPath.item % max(1, rowCount)]
            guard base.frame.offsetBy(dx: dx, dy: 0).intersects(rect),
                  let copy = base.copy() as? UICollectionViewLayoutAttributes
            else { continue }
            copy.frame.origin.x += dx
            result.append(copy)
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let collectionView,
              indexPath.section == 0,
              indexPath.item < baseAttributes.count
        else { return nil }

        let progress = scrollProgress(in: collectionView)
        return shiftedAttribute(from: baseAttributes[indexPath.item], progress: progress, collectionView: collectionView)
    }
}
