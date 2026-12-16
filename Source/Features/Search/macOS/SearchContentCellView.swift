//
//  SearchContentCellView.swift
//  Maktabah
//
//  Created by Ays on 09/12/26.
//

import Cocoa

final class SearchContentCellView: NSTableCellView {
    private lazy var countLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.textColor = .secondaryLabelColor
        label.isHidden = true
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()

    private lazy var text: NSTextField = {
        let text = NSTextField(labelWithString: "")
        text.allowsExpansionToolTips = true
        text.lineBreakMode = .byTruncatingTail
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return text
    }()

    private lazy var stack: NSStackView = {
        let stack = NSStackView(views: [text, countLabel])
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.userInterfaceLayoutDirection = .rightToLeft
        return stack
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        textField = text
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setRemainingCount(_ count: Int) {
        countLabel.isHidden = count <= 0
        countLabel.stringValue = count > 0
            ? "+" + String(count).convertToArabicDigits(isMultilingual: false)
            : ""
    }
}
