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

    var cardHeight: CGFloat = 50 {
        didSet {
            if oldValue != cardHeight {
                needsBaseRebuild = true
                invalidateLayout()
            }
        }
    }

    var cardSpacing: CGFloat = 10 {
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

    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    override var developmentLayoutDirection: UIUserInterfaceLayoutDirection { .leftToRight }
    override var collectionViewContentSize: CGSize { contentSize }

    func markNeedsDataRebuild() {
        needsBaseRebuild = true
        invalidateLayout()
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

        let itemCount = collectionView.numberOfItems(inSection: 0)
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

    private func viewportWidth(for collectionView: UICollectionView) -> CGFloat {
        max(0, collectionView.bounds.width - collectionView.contentInset.left - collectionView.contentInset.right)
    }

    /// Progres gulir dari tepi awal (0.0) ke tepi akhir (1.0).
    /// Boleh < 0 atau > 1 saat bounce.
    private func scrollProgress(in collectionView: UICollectionView) -> CGFloat {
        let viewport = viewportWidth(for: collectionView)
        let maxScroll = max(0, contentSize.width - viewport)
        guard maxScroll > 0 else { return 0 }

        let isRTL = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
        if isRTL {
            let maxOffsetX = contentSize.width - collectionView.bounds.width + collectionView.contentInset.right
            return (maxOffsetX - collectionView.contentOffset.x) / maxScroll
        } else {
            return (collectionView.contentOffset.x + collectionView.contentInset.left) / maxScroll
        }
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
        guard let collectionView, !baseAttributes.isEmpty else { return [] }
        let progress = scrollProgress(in: collectionView)

        var result: [UICollectionViewLayoutAttributes] = []
        result.reserveCapacity(baseAttributes.count)

        for base in baseAttributes {
            // Uji interseksi setelah origin.x digeser agar cell di tepi tidak hilang
            let shifted = shiftedAttribute(from: base, progress: progress, collectionView: collectionView)
            if shifted.frame.intersects(rect) {
                result.append(shifted)
            }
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
