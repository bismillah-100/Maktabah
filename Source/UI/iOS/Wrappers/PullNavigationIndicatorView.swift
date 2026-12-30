//
//  PullNavigationIndicatorView.swift
//  Maktabah
//

import UIKit

final class PullNavigationIndicatorView: UIView {
    private let chevronView = UIImageView()
    private let label = UILabel()
    private let stackView = UIStackView()
    private let direction: PullDirection

    init(direction: PullDirection) {
        self.direction = direction
        super.init(frame: .zero)
        setupView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        isUserInteractionEnabled = false

        let config = UIImage.SymbolConfiguration(
            pointSize: PullNavigationStyle.symbolPointSize,
            weight: .semibold
        )
        chevronView.image = UIImage(systemName: direction.symbolName, withConfiguration: config)
        chevronView.tintColor = .secondaryLabel
        chevronView.contentMode = .scaleAspectFit

        label.text = direction.localizedTitle
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.textAlignment = .center

        let arrangedViews: [UIView] = direction == .prev
            ? [chevronView, label]
            : [label, chevronView]
        arrangedViews.forEach { stackView.addArrangedSubview($0) }

        stackView.axis = .vertical
        stackView.alignment = .center
        stackView.spacing = PullNavigationStyle.stackSpacing
        stackView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        alpha = 0
    }

    func updateProgress(_ progress: CGFloat) {
        let clamped = PullNavigationStyle.clamp(progress)
        alpha = clamped
        let scale = PullNavigationStyle.scale(for: clamped)
        transform = CGAffineTransform(scaleX: scale, y: scale)

        let tintColor: UIColor = PullNavigationStyle.isThresholdReached(clamped)
            ? .label
            : .secondaryLabel
        chevronView.tintColor = tintColor
        label.textColor = tintColor
    }

    func reset() {
        chevronView.tintColor = .secondaryLabel
        label.textColor = .secondaryLabel
        UIView.animate(withDuration: PullNavigationStyle.resetDuration) {
            self.alpha = 0
            self.transform = .identity
        }
    }
}
