//
//  PullNavigationIndicatorView.swift
//  Maktabah
//
//  Created by Ays on 30/12/26.
//

import Cocoa

final class PullNavigationIndicatorView: NSView {
    private let chevronView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let direction: PullDirection
    private var isShowing = false

    private lazy var stackView: NSStackView = .init()
    private lazy var labelContainer: CapsuleView = .init()

    init(direction: PullDirection) {
        self.direction = direction
        super.init(frame: .zero)
        setupView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func setupView() {
        wantsLayer = true

        let config = NSImage.SymbolConfiguration(
            pointSize: PullNavigationStyle.symbolPointSize,
            weight: .semibold
        )
        chevronView.image = NSImage(systemSymbolName: direction.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        chevronView.contentTintColor = .secondaryLabelColor
        chevronView.imageScaling = .scaleNone

        label.stringValue = direction.localizedTitle
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabelColor
        label.alignment = .center

        label.translatesAutoresizingMaskIntoConstraints = false
        labelContainer.addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: labelContainer.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: labelContainer.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: labelContainer.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: labelContainer.bottomAnchor, constant: -4),
        ])

        let arrangedViews: [NSView] = direction == .prev
            ? [chevronView, labelContainer]
            : [labelContainer, chevronView]
        arrangedViews.forEach { stackView.addArrangedSubview($0) }

        stackView.orientation = .vertical
        stackView.alignment = .centerX
        stackView.spacing = PullNavigationStyle.stackSpacing
        stackView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            stackView.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            stackView.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        alphaValue = 0
    }

    func updateProgress(_ progress: CGFloat) {
        let clamped = PullNavigationStyle.clamp(progress)
        let wasShowing = isShowing
        isShowing = clamped > 0

        if !wasShowing, isShowing {
            layer?.removeAllAnimations()
        }

        let scale = PullNavigationStyle.scale(for: clamped)
        let centerX = bounds.midX
        let centerY = bounds.midY
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, centerX, centerY, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -centerX, -centerY, 0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        alphaValue = clamped
        layer?.transform = transform
        CATransaction.commit()

        let tintColor: NSColor = PullNavigationStyle.isThresholdReached(clamped)
            ? .labelColor
            : .secondaryLabelColor
        chevronView.contentTintColor = tintColor
        label.textColor = tintColor
    }

    func reset() {
        guard isShowing else { return }
        isShowing = false
        chevronView.contentTintColor = .secondaryLabelColor
        label.textColor = .secondaryLabelColor
        NSAnimationContext.runAnimationGroup { context in
            context.duration = PullNavigationStyle.resetDuration
            context.allowsImplicitAnimation = true
            animator().alphaValue = 0
            layer?.transform = CATransform3DIdentity
        }
    }
}

private final class CapsuleView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}
