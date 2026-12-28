//
//  TabCapsule.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import UIKit

final class TabCapsule: UIView {
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?

    private let contentStackView = UIStackView()
    private let closeButton = HitExpandedCloseButton(type: .system)
    private let titleControl = TabTitle()

    private var currentTitle: String?
    private var currentIsActive: Bool?
    private var rightConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        translatesAutoresizingMaskIntoConstraints = false
        semanticContentAttribute = .forceRightToLeft
        layer.cornerCurve = .continuous
        clipsToBounds = true

        contentStackView.translatesAutoresizingMaskIntoConstraints = false
        contentStackView.axis = .horizontal
        contentStackView.alignment = .center
        contentStackView.spacing = 6
        contentStackView.semanticContentAttribute = .forceRightToLeft

        closeButton.setImage(.init(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.tintColor = .secondaryLabel
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.accessibilityLabel = String(localized: "Close Tab")
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        closeButton.addAction(UIAction { [weak self] _ in
            self?.onClose?()
        }, for: .touchUpInside)

        titleControl.addAction(UIAction { [weak self] _ in
            self?.onSelect?()
        }, for: .touchUpInside)

        contentStackView.addArrangedSubview(closeButton)
        contentStackView.addArrangedSubview(titleControl)
        addSubview(contentStackView)

        rightConstraint = contentStackView.rightAnchor.constraint(equalTo: rightAnchor, constant: -12)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),

            contentStackView.topAnchor.constraint(equalTo: topAnchor),
            contentStackView.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentStackView.leftAnchor.constraint(equalTo: leftAnchor, constant: 12),
            rightConstraint
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    func configure(title: String, isActive: Bool) {
        guard currentTitle != title || currentIsActive != isActive else { return }
        currentTitle = title
        currentIsActive = isActive

        closeButton.isHidden = !isActive
        rightConstraint.constant = isActive ? -6 : -12
        backgroundColor = isActive ? UIColor.tertiarySystemFill : .clear
        titleControl.configure(title: title, isActive: isActive)
    }
}

final class HitExpandedCloseButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden, alpha > 0.01 else { return false }
        return bounds.insetBy(dx: -4, dy: -8).contains(point)
    }
}
