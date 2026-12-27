//
//  ByteCountFormat.swift
//  Maktabah
//
//  Created by Ays on 15/10/26.
//

import Foundation

extension BinaryInteger {
    var formattedByteCount: String {
        ByteCountFormatter.string(fromByteCount: Int64(self), countStyle: .file)
    }
}

struct DownloadProgressMetrics {
    let detail: String
    let progress: Double

    init(written: Int64, total: Int64) {
        let safeWritten = max(0, written)
        let writtenString = safeWritten.formattedByteCount
        let totalString = total > 0 ? total.formattedByteCount : ""
        detail = total > 0 ? "\(writtenString) / \(totalString)" : writtenString
        progress = total > 0 ? min(1.0, Double(safeWritten) / Double(total)) : 0
    }
}
