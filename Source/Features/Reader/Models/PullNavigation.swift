//
//  PullNavigation.swift
//  Maktabah
//

import CoreGraphics
import Foundation

enum PullDirection {
    case prev, next

    var symbolName: String {
        switch self {
        case .prev: "chevron.compact.up"
        case .next: "chevron.compact.down"
        }
    }

    var localizedTitle: String {
        switch self {
        case .prev: String(localized: "Previous Page")
        case .next: String(localized: "Next Page")
        }
    }
}

enum PullNavigationStyle {
    static let symbolPointSize: CGFloat = 22
    static let stackSpacing: CGFloat = 2
    static let indicatorHeight: CGFloat = 44
    static let edgePadding: CGFloat = 8
    static let resetDuration: TimeInterval = 0.2
    static let minScale: CGFloat = 0.8
    static let scaleRange: CGFloat = 0.2

    static func clamp(_ progress: CGFloat) -> CGFloat {
        min(max(progress, 0), 1)
    }

    static func scale(for progress: CGFloat) -> CGFloat {
        minScale + scaleRange * clamp(progress)
    }

    static func isThresholdReached(_ progress: CGFloat) -> Bool {
        clamp(progress) >= 1.0
    }
}

enum PullNavigationConfig {
    enum MacOS {
        static let threshold: CGFloat = 150
        static let ignoredPullDelta: CGFloat = 16
        static let maxDeltaPerEvent: CGFloat = 10
        static let easingExponent: CGFloat = 1.6
    }

    enum IOS {
        static let threshold: CGFloat = 80
    }
}
