//
//  TabTitle.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import UIKit

final class TabTitle: UIControl {
    private let titleLabel = UILabel()
    private var currentTitle = ""
    private var currentIsActive = false

    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.5 : 1.0
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        semanticContentAttribute = .forceRightToLeft
        isAccessibilityElement = true
        accessibilityTraits = .button

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.semanticContentAttribute = .forceRightToLeft
        titleLabel.numberOfLines = 1
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.isUserInteractionEnabled = false
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleLabel.leftAnchor.constraint(equalTo: leftAnchor),
            titleLabel.rightAnchor.constraint(equalTo: rightAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 250)
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, isActive: Bool) {
        let needsTextUpdate = currentTitle != title || currentIsActive != isActive
        currentTitle = title
        currentIsActive = isActive

        accessibilityLabel = title
        accessibilityTraits = isActive ? [.button, .selected] : .button

        guard needsTextUpdate else { return }
        applyStyledTitle()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        if currentIsActive {
            titleLabel.textColor = tintColor
        }
    }

    private func applyStyledTitle() {
        let baseFont = UIFont.systemFont(
            ofSize: 19,
            weight: currentIsActive ? .medium : .regular
        )
        let scaledFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: baseFont)

        let paragraph = NSMutableParagraphStyle()
        paragraph.baseWritingDirection = .rightToLeft
        paragraph.alignment = .right
        paragraph.lineBreakMode = .byTruncatingTail

        titleLabel.attributedText = NSAttributedString(
            string: currentTitle,
            attributes: [
                .font: scaledFont,
                .foregroundColor: currentIsActive ? (tintColor ?? .systemBlue) : UIColor.label,
                .paragraphStyle: paragraph
            ]
        )
    }
}
