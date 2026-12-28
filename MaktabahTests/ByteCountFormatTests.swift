//
//  ByteCountFormatTests.swift
//  MaktabahTests
//
//  Created by Antigravity on 18/10/26.
//

import Foundation
@testable import Maktabah_Debug
import Testing

@Suite("ByteCountFormat Extension Tests")
struct ByteCountFormatTests {
    @Test("Format berbagai ukuran byte count dengan tipe BinaryInteger")
    func testByteCountFormatting() {
        let zero = 0
        #expect(!zero.formattedByteCount.isEmpty)

        let oneKB: Int64 = 1024
        let kbString = oneKB.formattedByteCount
        #expect(kbString.localizedCaseInsensitiveContains("kb") || kbString.localizedCaseInsensitiveContains("byte"))

        let tenMB: UInt64 = 10 * 1024 * 1024
        let mbString = tenMB.formattedByteCount
        #expect(mbString.localizedCaseInsensitiveContains("mb"))

        let oneGB = 1024 * 1024 * 1024
        let gbString = oneGB.formattedByteCount
        #expect(gbString.localizedCaseInsensitiveContains("gb"))

        let smallInt: Int16 = 512
        #expect(!smallInt.formattedByteCount.isEmpty)
    }

    @Test("DownloadProgressMetrics menghitung progres dan detail secara aman")
    func testDownloadProgressMetrics() {
        let normal = DownloadProgressMetrics(written: 512, total: 1024)
        #expect(normal.progress == 0.5)
        #expect(normal.detail.contains(" / "))

        let unknownTotal = DownloadProgressMetrics(written: 512, total: 0)
        #expect(unknownTotal.progress == 0)
        #expect(!unknownTotal.detail.contains(" / "))

        let overflow = DownloadProgressMetrics(written: 2048, total: 1024)
        #expect(overflow.progress == 1.0)

        let negative = DownloadProgressMetrics(written: -512, total: 1024)
        #expect(negative.progress == 0)
        #expect(negative.detail == "0 KB / \(Int64(1024).formattedByteCount)" || !negative.detail.contains("-"))
    }
}
