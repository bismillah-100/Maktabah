//
//  TabContainer.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import SwiftUI

final class TabContainer: UIView {
    private struct ScrollBounds {
        let minX: CGFloat
        let maxX: CGFloat
        let leftInset: CGFloat
        let rightInset: CGFloat
        let visibleWidth: CGFloat
    }

    private static let edgePadding: CGFloat = 4
    private static let itemSpacing: CGFloat = 4
    private static let tolerance: CGFloat = 0.5

    var onRememberPosition: ((UUID?, UnitPoint) -> Void)?
    var onShowAll: ((UIView) -> Void)?
    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?

    private let scrollView = TabStripScrollView()
    private let contentContainerView = UIView()
    private let stackView = UIStackView()

    private var tabViewsById: [UUID: TabCapsule] = [:]
    private var lastTabSignatures: [(UUID, String)] = []
    private var activeTabId: UUID?
    private var savedScrollPositionId: UUID?
    private var savedScrollAnchor: UnitPoint = .center
    private var hasPerformedInitialPositioning = false
    private var isSyncingScrollLayout = false

    private var scrollLeft: NSLayoutConstraint!
    private var contentMinWidth: NSLayoutConstraint!

    private static let menuWidth: CGFloat = 34
    private let menuContainer = UIView()
    private let menuButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        backgroundColor = .clear
        semanticContentAttribute = .forceRightToLeft

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.semanticContentAttribute = .forceRightToLeft
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.bounces = true
        scrollView.delaysContentTouches = true
        scrollView.onLayout = { [weak self] in
            self?.syncScrollLayoutIfReady()
        }

        if #available(iOS 27, *) {
            scrollView.leftEdgeEffect.style = .soft
            scrollView.rightEdgeEffect.style = .soft
        }

        contentContainerView.translatesAutoresizingMaskIntoConstraints = false
        contentContainerView.backgroundColor = .clear
        contentContainerView.semanticContentAttribute = .forceRightToLeft

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.distribution = .fill
        stackView.spacing = Self.itemSpacing
        stackView.semanticContentAttribute = .forceRightToLeft
        stackView.setContentHuggingPriority(.required, for: .horizontal)
        stackView.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(scrollView)
        scrollView.addSubview(contentContainerView)
        contentContainerView.addSubview(stackView)
        activateLayoutConstraints()
        setupMenu()
    }

    private func activateLayoutConstraints() {
        let stackTop = stackView.topAnchor.constraint(greaterThanOrEqualTo: contentContainerView.topAnchor, constant: 4)
        stackTop.priority = .init(999)
        let stackBottom = stackView.bottomAnchor.constraint(lessThanOrEqualTo: contentContainerView.bottomAnchor, constant: -4)
        stackBottom.priority = .init(999)

        scrollLeft = scrollView.leftAnchor.constraint(equalTo: leftAnchor)
        contentMinWidth = contentContainerView.widthAnchor.constraint(
            greaterThanOrEqualTo: scrollView.frameLayoutGuide.widthAnchor
        )

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollLeft,
            scrollView.rightAnchor.constraint(equalTo: rightAnchor),

            contentContainerView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentContainerView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentContainerView.leftAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leftAnchor),
            contentContainerView.rightAnchor.constraint(equalTo: scrollView.contentLayoutGuide.rightAnchor),
            contentContainerView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            contentMinWidth,

            // Gunakan rightAnchor/leftAnchor fisik agar tab selalu menempel ke tepi kanan (awal RTL)
            // ketika total lebar stack masih lebih kecil dari lebar viewport.
            stackView.rightAnchor.constraint(equalTo: contentContainerView.rightAnchor, constant: -Self.edgePadding),
            stackView.leftAnchor.constraint(greaterThanOrEqualTo: contentContainerView.leftAnchor, constant: Self.edgePadding),
            stackView.centerYAnchor.constraint(equalTo: contentContainerView.centerYAnchor),
            stackTop,
            stackBottom
        ])
    }

    private func setupMenu() {
        let symbolConfig = UIImage.SymbolConfiguration(textStyle: .caption1)
            .applying(UIImage.SymbolConfiguration(weight: .heavy))

        menuContainer.translatesAutoresizingMaskIntoConstraints = false
        menuButton.translatesAutoresizingMaskIntoConstraints = false
        menuButton.setImage(.init(systemName: "chevron.down"), for: .normal)
        menuButton.setPreferredSymbolConfiguration(symbolConfig, forImageIn: .normal)
        menuButton.accessibilityLabel = String(localized: "Opened Books")
        menuButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            onShowAll?(menuButton)
        }, for: .touchUpInside)

        addSubview(menuContainer)
        menuContainer.addSubview(menuButton)
        NSLayoutConstraint.activate([
            menuContainer.leftAnchor.constraint(equalTo: leftAnchor),
            menuContainer.topAnchor.constraint(equalTo: topAnchor),
            menuContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            menuContainer.widthAnchor.constraint(equalToConstant: Self.menuWidth),
            menuButton.leftAnchor.constraint(equalTo: menuContainer.leftAnchor),
            menuButton.rightAnchor.constraint(equalTo: menuContainer.rightAnchor),
            menuButton.topAnchor.constraint(equalTo: menuContainer.topAnchor),
            menuButton.bottomAnchor.constraint(equalTo: menuContainer.bottomAnchor)
        ])

        if #available(iOS 27, *) {
            scrollView.contentInset.left = Self.menuWidth
            contentMinWidth.constant = -Self.menuWidth

            let interaction = UIScrollEdgeElementContainerInteraction()
            interaction.scrollView = scrollView
            interaction.edge = .left
            menuContainer.addInteraction(interaction)
        } else {
            scrollLeft.constant = Self.menuWidth
        }
    }

    @available(iOS 27, *)
    func setEdgeStyle(_ style: UIScrollEdgeEffect.Style) {
        scrollView.leftEdgeEffect.style = style
        scrollView.rightEdgeEffect.style = style
    }

    func preferredContentWidth() -> CGFloat {
        let fitting = stackView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return ceil(fitting.width + (Self.edgePadding * 2) + Self.menuWidth)
    }

    func update(
        tabs: [iOSNavigationManager.ReaderTab],
        activeTabId: UUID?,
        savedScrollPositionId: UUID?,
        savedScrollAnchor: UnitPoint
    ) {
        let newSignatures = tabs.map { ($0.id, $0.book.book) }
        let tabsChanged = !Self.signaturesEqual(lastTabSignatures, newSignatures)
        let activeChanged = self.activeTabId != activeTabId

        self.activeTabId = activeTabId
        self.savedScrollPositionId = savedScrollPositionId
        self.savedScrollAnchor = savedScrollAnchor
        lastTabSignatures = newSignatures

        let validIds = Set(tabs.map(\.id))
        for (id, view) in tabViewsById where !validIds.contains(id) {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
            tabViewsById.removeValue(forKey: id)
        }

        for (index, tab) in tabs.enumerated() {
            let tabId = tab.id
            let isActive = (tabId == activeTabId)
            let capsuleView: TabCapsule

            if let existing = tabViewsById[tabId] {
                capsuleView = existing
            } else {
                let created = TabCapsule()
                created.onSelect = { [weak self] in
                    self?.rememberPosition(of: tabId)
                    self?.onSelect?(tabId)
                }
                created.onClose = { [weak self] in
                    self?.onClose?(tabId)
                }
                tabViewsById[tabId] = created
                capsuleView = created
            }

            capsuleView.configure(title: tab.book.book, isActive: isActive)

            if stackView.arrangedSubviews.count <= index || stackView.arrangedSubviews[index] !== capsuleView {
                stackView.insertArrangedSubview(capsuleView, at: index)
            }
        }

        guard tabsChanged || activeChanged else { return }

        setNeedsLayout()
        guard scrollView.bounds.width > 0 else { return }
        layoutIfNeeded()
        syncScrollLayoutIfReady()

        if hasPerformedInitialPositioning,
           activeChanged,
           let activeTabId,
           let activeView = tabViewsById[activeTabId]
        {
            ensureTabVisible(activeView, animated: true)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard scrollView.bounds.width > 0 else { return }
        scrollView.layoutIfNeeded()
        syncScrollLayoutIfReady()
    }

    private func syncScrollLayoutIfReady() {
        guard !isSyncingScrollLayout else { return }
        isSyncingScrollLayout = true
        defer { isSyncingScrollLayout = false }

        guard scrollView.bounds.width > 0 else { return }

        contentContainerView.layoutIfNeeded()
        stackView.layoutIfNeeded()

        // Tunggu sampai contentSize UIScrollView sinkron dengan contentContainerView
        // agar isScrollEnabled tidak terkunci false dan posisi awal tidak terbuang.
        if abs(scrollView.contentSize.width - contentContainerView.bounds.width) > Self.tolerance {
            scrollView.setNeedsLayout()
            return
        }

        guard lastTabSignatures.isEmpty ||
                (scrollView.contentSize.width > Self.tolerance &&
                 stackView.arrangedSubviews.allSatisfy { $0.isHidden || $0.bounds.width > 0 })
        else { return }

        updateScrollabilityAndClamp()

        if !hasPerformedInitialPositioning, !lastTabSignatures.isEmpty {
            performInitialPositioningIfReady()
        }
    }

    private func performInitialPositioningIfReady() {
        guard scrollView.bounds.width > 0 else { return }
        hasPerformedInitialPositioning = true

        let bounds = scrollBounds()
        guard bounds.maxX > bounds.minX + Self.tolerance else {
            resetToMinOffsetIfNeeded(bounds.minX)
            return
        }

        guard let activeTabId, let activeView = tabViewsById[activeTabId] else {
            // Tanpa tab aktif, mulai dari sisi leading RTL (tepi kanan).
            setClampedOffsetX(bounds.maxX, bounds: bounds, animated: false)
            return
        }

        if activeTabId == savedScrollPositionId {
            restoreSavedPosition(for: activeView, bounds: bounds)
        } else {
            ensureTabVisible(activeView, animated: false)
        }
    }

    private func scrollBounds() -> ScrollBounds {
        let leftInset = scrollView.adjustedContentInset.left
        let rightInset = scrollView.adjustedContentInset.right
        let minX = -leftInset
        let maxX = max(minX, scrollView.contentSize.width + rightInset - scrollView.bounds.width)
        let visibleWidth = max(0, scrollView.bounds.width - leftInset - rightInset)
        return ScrollBounds(
            minX: minX,
            maxX: maxX,
            leftInset: leftInset,
            rightInset: rightInset,
            visibleWidth: visibleWidth
        )
    }

    private func updateScrollabilityAndClamp() {
        let bounds = scrollBounds()
        let isOverflowing = bounds.maxX > bounds.minX + Self.tolerance

        if scrollView.isScrollEnabled != isOverflowing {
            scrollView.isScrollEnabled = isOverflowing
        }

        guard !scrollView.isDragging, !scrollView.isDecelerating else { return }

        if !isOverflowing {
            resetToMinOffsetIfNeeded(bounds.minX)
        } else {
            setClampedOffsetX(scrollView.contentOffset.x, bounds: bounds, animated: false)
        }
    }

    private func rememberPosition(of id: UUID) {
        layoutIfNeeded()
        let bounds = scrollBounds()
        guard bounds.maxX > bounds.minX + Self.tolerance,
              let tabView = tabViewsById[id]
        else {
            onRememberPosition?(nil, .center)
            return
        }

        let frame = contentContainerView.convert(tabView.bounds, from: tabView)
        let visibleMinX = scrollView.contentOffset.x + bounds.leftInset
        let room = bounds.visibleWidth - frame.width
        // Nilai 1.0 mengunci ke sisi kanan (leading RTL) bila tab lebih lebar dari viewport
        let anchorX: CGFloat = room > 0
            ? min(max((frame.minX - visibleMinX) / room, 0), 1)
            : 1
        onRememberPosition?(id, UnitPoint(x: anchorX, y: 0.5))
    }

    private func restoreSavedPosition(
        for tabView: UIView,
        bounds: ScrollBounds
    ) {
        let frame = contentContainerView.convert(tabView.bounds, from: tabView)
        let room = bounds.visibleWidth - frame.width
        let targetOffsetX: CGFloat

        if room > 0 {
            let clampedAnchorX = min(max(savedScrollAnchor.x, 0), 1)
            let desiredOffsetInVisible = room * clampedAnchorX
            targetOffsetX = frame.minX - desiredOffsetInVisible - bounds.leftInset
        } else {
            // Tab lebih lebar dari viewport: sejajarkan sisi leading (kanan pada RTL)
            targetOffsetX = frame.maxX - bounds.visibleWidth - bounds.leftInset
        }

        setClampedOffsetX(targetOffsetX, bounds: bounds, animated: false)
    }

    private func ensureTabVisible(_ tabView: UIView, animated: Bool) {
        let bounds = scrollBounds()
        guard bounds.maxX > bounds.minX + Self.tolerance else {
            resetToMinOffsetIfNeeded(bounds.minX)
            return
        }

        let visibleMinX = scrollView.contentOffset.x + bounds.leftInset
        let visibleMaxX = visibleMinX + bounds.visibleWidth
        let frame = contentContainerView.convert(tabView.bounds, from: tabView)

        let targetOffsetX: CGFloat
        if frame.width > bounds.visibleWidth {
            // Tab lebih lebar dari viewport: ambil sisi leading (kanan pada RTL)
            targetOffsetX = frame.maxX - bounds.visibleWidth - bounds.leftInset
        } else if frame.maxX > visibleMaxX + Self.tolerance {
            // Terpotong di sisi kanan (leading RTL)
            targetOffsetX = frame.maxX + Self.edgePadding - bounds.visibleWidth - bounds.leftInset
        } else if frame.minX < visibleMinX - Self.tolerance {
            // Terpotong di sisi kiri (trailing RTL)
            targetOffsetX = frame.minX - Self.edgePadding - bounds.leftInset
        } else {
            return // Sudah tampil penuh
        }

        setClampedOffsetX(targetOffsetX, bounds: bounds, animated: animated)
    }

    private func resetToMinOffsetIfNeeded(_ minX: CGFloat) {
        guard abs(scrollView.contentOffset.x - minX) > Self.tolerance else { return }
        scrollView.setContentOffset(CGPoint(x: minX, y: 0), animated: false)
    }

    private func setClampedOffsetX(
        _ targetOffsetX: CGFloat,
        bounds: ScrollBounds,
        animated: Bool
    ) {
        let clampedX = min(max(targetOffsetX, bounds.minX), bounds.maxX)
        guard abs(clampedX - scrollView.contentOffset.x) > Self.tolerance else { return }
        scrollView.setContentOffset(CGPoint(x: clampedX, y: 0), animated: animated)
    }

    private static func signaturesEqual(_ lhs: [(UUID, String)], _ rhs: [(UUID, String)]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }
}

final class TabStripScrollView: UIScrollView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        if view is UIControl {
            return true
        }
        return super.touchesShouldCancel(in: view)
    }
}
