//
//  HistoryGridMetrics.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import UIKit

enum HistoryGridMetrics {
    static let cardHeight: CGFloat = 50
    static let cardSpacing: CGFloat = 10
    static let maxCardWidth: CGFloat = 250
    static let minCardWidth: CGFloat = 84
    static let contentInset = UIEdgeInsets(top: 4, left: 16, bottom: 4, right: 16)
    static let titleFont = UIFont(name: ArabicFont.kfgqpcUthmanTahaNaskh.rawValue, size: 20)
            ?? .preferredFont(forTextStyle: .body)

    static func rowCount(for bookCount: Int) -> Int {
        switch bookCount {
        case 0 ... 4: 1
        case 5 ... 8: 2
        default: 3
        }
    }

    static func totalHeight(for rowCount: Int) -> CGFloat {
        let rows = CGFloat(rowCount)
        return rows * cardHeight
            + CGFloat(max(0, rowCount - 1)) * cardSpacing
            + contentInset.top + contentInset.bottom
    }
}
