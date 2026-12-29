//
//  HistoryBookCell.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import UIKit

final class HistoryBookCell: UICollectionViewCell {
    static let reuseIdentifier = "HistoryBookCell"
    static let horizontalPadding: CGFloat = 12
    static let itemSpacing: CGFloat = 8
    static let starButtonSize: CGFloat = 24
    static let textFittingTolerance: CGFloat = 3
    static let starHitInset = UIEdgeInsets(top: -13, left: -8, bottom: -13, right: -4)

    private let titleLabel = UILabel()
    private let starButton = UIButton(type: .system)

    var onToggleFavorite: (() -> Void)?

    static func fittingWidth(for title: String, font: UIFont) -> CGFloat {
        let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        return textWidth + textFittingTolerance + horizontalPadding * 2 + itemSpacing + starButtonSize
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: contentView.layer.cornerRadius
        ).cgPath

        let effect = UIFocusHaloEffect(roundedRect: bounds, cornerRadius: contentView.layer.cornerRadius, curve: .continuous)
        effect.referenceView = self
        focusEffect = effect
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01, bounds.contains(point) else {
            return nil
        }

        if !starButton.isHidden, starButton.isUserInteractionEnabled {
            let starFrame = starButton.convert(starButton.bounds, to: self)
                .inset(by: Self.starHitInset)
            if starFrame.contains(point) {
                return starButton
            }
        }

        return super.hitTest(point, with: event)
    }

    private func setupViews() {
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.03
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        layer.masksToBounds = false

        contentView.backgroundColor = .appCellBackground
        contentView.layer.cornerRadius = 25
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = 0.3
        contentView.layer.borderColor = UIColor.secondarySystemFill.cgColor
        contentView.clipsToBounds = true

        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textColor = .label
        titleLabel.textAlignment = .right

        starButton.setContentHuggingPriority(.required, for: .horizontal)
        starButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        starButton.addAction(UIAction { [weak self] _ in
            self?.onToggleFavorite?()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLabel, starButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = Self.itemSpacing
        stack.semanticContentAttribute = .forceRightToLeft
        stack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leftAnchor.constraint(equalTo: contentView.leftAnchor, constant: Self.horizontalPadding),
            stack.rightAnchor.constraint(equalTo: contentView.rightAnchor, constant: -Self.horizontalPadding),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            starButton.widthAnchor.constraint(equalToConstant: Self.starButtonSize),
            starButton.heightAnchor.constraint(equalToConstant: Self.starButtonSize),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in
            cell.contentView.layer.borderColor = UIColor.secondarySystemFill.cgColor
        }
    }

    func configure(title: String, font: UIFont, isFavorite: Bool) {
        titleLabel.text = title
        titleLabel.font = font

        let imageName = isFavorite ? "star.fill" : "star"
        starButton.setImage(UIImage(systemName: imageName), for: .normal)
        starButton.tintColor = isFavorite ? .systemYellow : .systemGray
        starButton.accessibilityLabel = isFavorite
            ? String(localized: "Remove Favorite")
            : String(localized: "Add Favorite")
    }
}
