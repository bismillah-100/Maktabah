//
//  SearchGroupHeaderCellView.swift
//  Maktabah
//
//  Created by Ays on 07/12/26.
//

import Cocoa

final class SearchGroupHeaderCellView: NSTableCellView {
    let titleLabel: NSTextField

    override init(frame frameRect: NSRect) {
        let label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        label.alignment = .right
        label.maximumNumberOfLines = 1
        label.allowsExpansionToolTips = true
        label.translatesAutoresizingMaskIntoConstraints = false
        titleLabel = label

        super.init(frame: frameRect)
        addSubview(label)
        // Penting: JANGAN set `self.textField = label`

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
