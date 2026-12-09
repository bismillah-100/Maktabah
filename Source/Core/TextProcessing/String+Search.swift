//
//  String+Search.swift
//  Maktabah
//
//  Created by MacBook on 06/12/25.
//

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

extension String {
    func findArabicMatchingRanges(keywords: [String]) -> [NSRange] {
        findArabicMatchingRangesWithIndex(keywords: keywords).map(\.range)
    }

    private struct ArabicSearchTextWord {
        let text: String
        let core: String
        let normStartIdx: Int
        let normEndIdx: Int
    }

    private struct ArabicSearchQueryWord {
        let norm: String
        let core: String
    }

    private struct NormalizedArabicScalarMap {
        let normalizedText: String
        let indexMap: [Int]
        let totalUtf16Length: Int
    }

    @inline(__always)
    private static func normalizeArabicScalar(_ scalar: UnicodeScalar) -> UnicodeScalar {
        switch scalar.value {
        case 0x0623, 0x0625, 0x0622, 0x0671:
            UnicodeScalar(0x0627)! // ا
        case 0x0629:
            UnicodeScalar(0x0647)! // ه
        case 0x0649:
            UnicodeScalar(0x064A)! // ي
        default:
            scalar
        }
    }

    private func buildNormalizedArabicScalarMap() -> NormalizedArabicScalarMap {
        var normalizedScalars: [UnicodeScalar] = []
        normalizedScalars.reserveCapacity(unicodeScalars.count)
        var indexMap: [Int] = []
        indexMap.reserveCapacity(unicodeScalars.count)

        var utf16Offset = 0
        for scalar in unicodeScalars {
            let scalarLen = scalar.utf16.count
            let val = scalar.value

            if scalar.isArabicHarakat || val == 0x0640 {
                utf16Offset += scalarLen
                continue
            }

            let normalizedScalar = Self.normalizeArabicScalar(scalar)
            indexMap.append(utf16Offset)
            normalizedScalars.append(normalizedScalar)
            utf16Offset += scalarLen
        }

        let normalizedText = String(String.UnicodeScalarView(normalizedScalars))
        return NormalizedArabicScalarMap(normalizedText: normalizedText, indexMap: indexMap, totalUtf16Length: utf16Offset)
    }

    private static func extractArabicSearchWords(from normalizedText: String) -> [ArabicSearchTextWord] {
        var textWords: [ArabicSearchTextWord] = []
        textWords.reserveCapacity(normalizedText.count / 5)

        var wordStartCharIdx: String.Index?
        var wordStartScalarOffset = 0
        var currentScalarOffset = 0

        for idx in normalizedText.indices {
            let ch = normalizedText[idx]
            if ch.isWhitespace || ch.isPunctuation {
                if let start = wordStartCharIdx {
                    let wordStr = String(normalizedText[start ..< idx])
                    let core = wordStr.stemArabicLight10()
                    textWords.append(ArabicSearchTextWord(text: wordStr, core: core, normStartIdx: wordStartScalarOffset, normEndIdx: currentScalarOffset))
                    wordStartCharIdx = nil
                }
            } else {
                if wordStartCharIdx == nil {
                    wordStartCharIdx = idx
                    wordStartScalarOffset = currentScalarOffset
                }
            }
            currentScalarOffset += ch.unicodeScalars.count
        }

        if let start = wordStartCharIdx {
            let wordStr = String(normalizedText[start...])
            let core = wordStr.stemArabicLight10()
            textWords.append(ArabicSearchTextWord(text: wordStr, core: core, normStartIdx: wordStartScalarOffset, normEndIdx: currentScalarOffset))
        }

        return textWords
    }

    private static func normalizeArabicSearchToken(_ token: Substring) -> String {
        var norm = ""
        for scalar in token.unicodeScalars {
            if scalar.isArabicHarakat || scalar.value == 0x0640 { continue }
            let normalized = Self.normalizeArabicScalar(scalar)
            norm.unicodeScalars.append(normalized)
        }
        return norm
    }

    private static func parseArabicQueryWords(from keyword: String) -> [ArabicSearchQueryWord] {
        let trimmed = keyword.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }

        let rawTokens = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
        return rawTokens.compactMap { token -> ArabicSearchQueryWord? in
            let norm = normalizeArabicSearchToken(token)
            guard !norm.isEmpty else { return nil }
            return ArabicSearchQueryWord(norm: norm, core: norm.stemArabicLight10())
        }
    }

    private struct ArabicMatchHit {
        let range: NSRange
        let keywordIndex: Int
        let wordStartIdx: Int
        let wordEndIdx: Int
        let isExactOrPrefix: Bool
    }

    private static func isExactOrArticleMatch(tw: ArabicSearchTextWord, qw: ArabicSearchQueryWord) -> Bool {
        if tw.text == qw.norm { return true }
        let diff = tw.text.count - qw.norm.count
        guard (1 ... 3).contains(diff), tw.text.hasSuffix(qw.norm) else { return false }
        let prefix = tw.text.prefix(diff)
        return prefix == "ال" || prefix == "و" || prefix == "ف" || prefix == "ب" ||
            prefix == "ك" || prefix == "ل" || prefix == "وال" || prefix == "بال" ||
            prefix == "فال" || prefix == "كال" || prefix == "لل"
    }

    private static func isWordMatch(tw: ArabicSearchTextWord, qw: ArabicSearchQueryWord) -> Bool {
        tw.text == qw.norm || tw.core == qw.core || tw.text == qw.core || tw.core == qw.norm
    }

    private static func findQueryWordMatches(
        queryWords: [ArabicSearchQueryWord],
        textWords: [ArabicSearchTextWord],
        indexMap: [Int],
        totalUtf16Length: Int,
        keywordIndex: Int
    ) -> [ArabicMatchHit] {
        let m = queryWords.count
        guard m <= textWords.count else { return [] }

        var result: [ArabicMatchHit] = []

        for i in 0 ... (textWords.count - m) {
            let sequenceMatches = (0 ..< m).allSatisfy { j in
                isWordMatch(tw: textWords[i + j], qw: queryWords[j])
            }

            guard sequenceMatches else { continue }
            let isExact = (0 ..< m).allSatisfy { j in
                isExactOrArticleMatch(tw: textWords[i + j], qw: queryWords[j])
            }

            let firstWord = textWords[i]
            let lastWord = textWords[i + m - 1]
            let normStartIdx = firstWord.normStartIdx
            let normEndIdx = lastWord.normEndIdx

            guard normStartIdx < indexMap.count else { continue }
            let rawUtf16Start = indexMap[normStartIdx]
            let rawUtf16End = normEndIdx < indexMap.count ? indexMap[normEndIdx] : totalUtf16Length
            guard rawUtf16End > rawUtf16Start else { continue }

            result.append(
                ArabicMatchHit(
                    range: NSRange(location: rawUtf16Start, length: rawUtf16End - rawUtf16Start),
                    keywordIndex: keywordIndex,
                    wordStartIdx: i,
                    wordEndIdx: i + m - 1,
                    isExactOrPrefix: isExact
                )
            )
        }

        return result
    }

    private func findArabicMatchHits(keywords: [String]) -> [ArabicMatchHit] {
        guard !keywords.isEmpty, !isEmpty else { return [] }

        let scalarMap = buildNormalizedArabicScalarMap()
        let textWords = Self.extractArabicSearchWords(from: scalarMap.normalizedText)
        guard !textWords.isEmpty else { return [] }

        var hits: [ArabicMatchHit] = []

        for (keywordIndex, keyword) in keywords.enumerated() {
            let queryWords = Self.parseArabicQueryWords(from: keyword)
            guard !queryWords.isEmpty else { continue }
            let matchHits = Self.findQueryWordMatches(
                queryWords: queryWords,
                textWords: textWords,
                indexMap: scalarMap.indexMap,
                totalUtf16Length: scalarMap.totalUtf16Length,
                keywordIndex: keywordIndex
            )
            hits.append(contentsOf: matchHits)
        }

        hits.sort { $0.range.location < $1.range.location }
        return hits
    }

    func findArabicMatchingRangesWithIndex(keywords: [String]) -> [(range: NSRange, keywordIndex: Int)] {
        findArabicMatchHits(keywords: keywords).map { (range: $0.range, keywordIndex: $0.keywordIndex) }
    }

    func snippetAround(keywords: [String], contextLength: Int = 60) -> SnippetResult {
        let hits = findArabicMatchHits(keywords: keywords)
        guard !hits.isEmpty else {
            return SnippetResult(text: fallbackPrefixSnippet(contextLength: contextLength),
                                 remainingCount: 0)
        }
        let windows = buildAroundWindows(from: hits, contextLength: contextLength)
        return buildMultiWindowSnippet(windows: windows, baseContextLength: contextLength)
    }

    private func buildAroundWindows(
        from sortedHits: [ArabicMatchHit],
        contextLength: Int
    ) -> [(range: NSRange, score: Int)] {
        var windows: [(range: NSRange, score: Int)] = []
        let maxSpanUtf16 = contextLength * 2
        var i = 0

        while i < sortedHits.count {
            let startLoc = sortedHits[i].range.location
            var endLoc = startLoc + sortedHits[i].range.length
            var kwMask = 1 << min(sortedHits[i].keywordIndex, 62)
            var exactBonus = sortedHits[i].isExactOrPrefix ? 1 : 0

            var j = i + 1
            while j < sortedHits.count {
                let nextEnd = sortedHits[j].range.location + sortedHits[j].range.length
                guard nextEnd - startLoc <= maxSpanUtf16 else { break }
                endLoc = nextEnd
                kwMask |= (1 << min(sortedHits[j].keywordIndex, 62))
                if sortedHits[j].isExactOrPrefix { exactBonus += 1 }
                j += 1
            }

            let score = (kwMask.nonzeroBitCount * 1000) + (exactBonus * 100)
            windows.append((NSRange(location: startLoc, length: endLoc - startLoc), score))
            i = j
        }

        return windows
    }

    private func countWordsBetweenBounds(startBound: String.Index, endBound: String.Index) -> Int {
        let textBetween = self[startBound ..< endBound]
        return textBetween.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.count
    }

    private func buildSnippetString(targetStart: String.Index, targetEnd: String.Index, contextLength: Int) -> String {
        var startIdx = index(targetStart, offsetBy: -contextLength, limitedBy: startIndex) ?? startIndex
        var endIdx = index(targetEnd, offsetBy: contextLength, limitedBy: endIndex) ?? endIndex

        if startIdx > startIndex, let spaceIdx = range(of: " ", options: .backwards, range: startIndex ..< startIdx)?.upperBound {
            startIdx = spaceIdx
        }

        if endIdx < endIndex, let spaceIdx = range(of: " ", range: endIdx ..< endIndex)?.lowerBound {
            endIdx = spaceIdx
        }

        var rawSnippet = String(self[startIdx ..< endIdx])
        if startIdx > startIndex { rawSnippet = "..." + rawSnippet }
        if endIdx < endIndex { rawSnippet += "..." }
        return rawSnippet
    }

    private func collapseWhitespaceIfNeeded(_ text: String) -> String {
        if text.contains("\n") || text.contains("\r") || text.contains("\t") || text.contains("  ") {
            return text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }
        return text
    }

    private func fallbackPrefixSnippet(contextLength: Int) -> String {
        let limit = min(count, contextLength * 2)
        return collapseWhitespaceIfNeeded(String(prefix(limit)))
    }

    private func buildMultiWindowSnippet(
        windows: [(range: NSRange, score: Int)],
        baseContextLength: Int
    ) -> SnippetResult {
        let maxVisible = 3
        let sorted = windows.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.range.location < $1.range.location
        }
        var accepted: [NSRange] = []
        let minGap = baseContextLength
        for item in sorted {
            let overlaps = accepted.contains { existing in
                let lhsEnd = existing.location + existing.length + minGap
                let rhsEnd = item.range.location + item.range.length + minGap
                return item.range.location < lhsEnd && existing.location < rhsEnd
            }
            if !overlaps {
                accepted.append(item.range)
            }
        }
        let selected = Array(accepted.prefix(maxVisible))
        let remainingCount = accepted.count - selected.count
        let perClusterContext: Int = switch selected.count {
        case 1: baseContextLength
        case 2: max(25, baseContextLength / 2)
        default: max(18, baseContextLength / 3)
        }

        let pieces: [String] = selected.compactMap { nsRange in
            guard let range = Range(nsRange, in: self) else { return nil }
            return buildSnippetString(
                targetStart: range.lowerBound,
                targetEnd: range.upperBound,
                contextLength: perClusterContext
            )
        }

        guard !pieces.isEmpty else {
            return .init(
                text: fallbackPrefixSnippet(contextLength: baseContextLength),
                remainingCount: 0
            )
        }

        return .init(
            text: collapseWhitespaceIfNeeded(pieces.joined(separator: " ~ ")),
            remainingCount: remainingCount
        )
    }

    func snippetNear(keywords: [String], nearDistance: Int, contextLength: Int = 60) -> SnippetResult {
        let hits = findArabicMatchHits(keywords: keywords)
        guard !hits.isEmpty else {
            return .init(text: fallbackPrefixSnippet(contextLength: contextLength),
                         remainingCount: 0)
        }

        let uniqueKeywordsCount = Set(hits.map(\.keywordIndex)).count
        guard uniqueKeywordsCount > 1 else {
            let windows = buildAroundWindows(from: hits, contextLength: contextLength)
            return buildMultiWindowSnippet(windows: windows, baseContextLength: contextLength)
        }

        let maxAllowedDistance = nearDistance * (uniqueKeywordsCount - 1) + 5
        var windows: [(range: NSRange, score: Int)] = []

        for i in 0 ..< hits.count {
            var kwMask = 0
            var exactMask = 0

            for j in i ..< hits.count {
                let bit = 1 << min(hits[j].keywordIndex, 62)
                kwMask |= bit
                if hits[j].isExactOrPrefix { exactMask |= bit }
                guard kwMask.nonzeroBitCount == uniqueKeywordsCount else { continue }

                let wordsBetween = max(0, hits[j].wordStartIdx - hits[i].wordEndIdx - 1)
                if wordsBetween <= maxAllowedDistance {
                    let startLoc = hits[i].range.location
                    let endLoc = hits[j].range.location + hits[j].range.length
                    let score = (exactMask.nonzeroBitCount * 1000) - wordsBetween
                    windows.append((NSRange(location: startLoc, length: endLoc - startLoc), score))
                }
                break
            }
        }

        if windows.isEmpty {
            return buildMultiWindowSnippet(
                windows: [(hits[0].range, 0)],
                baseContextLength: contextLength
            )
        }

        return buildMultiWindowSnippet(windows: windows, baseContextLength: contextLength)
    }

    private func shrinkWindowLeft(
        sortedRanges: [(range: NSRange, keywordIndex: Int)],
        left: inout Int,
        countMap: inout [Int: Int],
        uniqueKeywordsCount: Int,
        satisfiedTypes: Int
    ) {
        while satisfiedTypes == uniqueKeywordsCount {
            let leftKw = sortedRanges[left].keywordIndex
            guard let c = countMap[leftKw], c > 1 else { break }
            countMap[leftKw] = c - 1
            left += 1
        }
    }

    private func evaluateNearWindow(
        left: Int,
        right: Int,
        sortedRanges: [(range: NSRange, keywordIndex: Int)],
        maxAllowedDistance: Int,
        validRanges: inout Set<NSRange>
    ) {
        let startRange = sortedRanges[left].range
        let endRange = sortedRanges[right].range

        if startRange == endRange {
            validRanges.insert(startRange)
            return
        }

        guard let startBound = Range(startRange, in: self)?.upperBound,
              let endBound = Range(endRange, in: self)?.lowerBound,
              startBound <= endBound else { return }

        let wordsBetween = countWordsBetweenBounds(startBound: startBound, endBound: endBound)
        if wordsBetween <= maxAllowedDistance {
            for k in left ... right {
                validRanges.insert(sortedRanges[k].range)
            }
        }
    }

    func filterRangesForNearMode(rangesWithIndex: [(range: NSRange, keywordIndex: Int)], keywordsCount: Int, nearDistance: Int) -> [NSRange] {
        guard rangesWithIndex.count >= 2, keywordsCount > 1 else { return rangesWithIndex.map(\.range) }

        let sortedRanges = rangesWithIndex.sorted(by: { $0.range.location < $1.range.location })
        let uniqueKeywordsCount = Set(sortedRanges.map(\.keywordIndex)).count
        guard uniqueKeywordsCount > 1 else { return [] }

        let maxAllowedDistance = nearDistance * (uniqueKeywordsCount - 1) + 5
        var validRanges = Set<NSRange>()

        var left = 0
        var countMap: [Int: Int] = [:]
        var satisfiedTypes = 0

        for right in 0 ..< sortedRanges.count {
            let rightKw = sortedRanges[right].keywordIndex
            countMap[rightKw, default: 0] += 1
            if countMap[rightKw] == 1 { satisfiedTypes += 1 }

            shrinkWindowLeft(
                sortedRanges: sortedRanges,
                left: &left,
                countMap: &countMap,
                uniqueKeywordsCount: uniqueKeywordsCount,
                satisfiedTypes: satisfiedTypes
            )

            guard satisfiedTypes == uniqueKeywordsCount else { continue }

            evaluateNearWindow(
                left: left,
                right: right,
                sortedRanges: sortedRanges,
                maxAllowedDistance: maxAllowedDistance,
                validRanges: &validRanges
            )
        }

        return sortedRanges.map(\.range).filter { validRanges.contains($0) }
    }

    func highlightedAttributedText(keywords: [String], nearDistance: Int? = nil) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: self)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byTruncatingTail
        paragraphStyle.alignment = .right

        attributed.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: attributed.length))

        var ranges: [NSRange]

        if let nearDistance, keywords.count > 1 {
            let rangesWithIndex = findArabicMatchingRangesWithIndex(keywords: keywords)
            ranges = filterRangesForNearMode(rangesWithIndex: rangesWithIndex, keywordsCount: keywords.count, nearDistance: nearDistance)
        } else {
            ranges = findArabicMatchingRanges(keywords: keywords)
        }

        for range in ranges where range.location + range.length <= attributed.length {
            attributed.addAttribute(.backgroundColor, value: PlatformColor.systemYellow.withAlphaComponent(0.4), range: range)
        }

        return attributed
    }

    func findTOCMatchingRange(title: String) -> NSRange? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !isEmpty else { return nil }

        let nsString = self as NSString
        let totalLen = nsString.length

        // Priority 1: Direct match at paragraph start
        if let match = searchTOCExact(target: trimmedTitle, in: nsString, totalLen: totalLen, onlyParagraphStart: true) {
            return match
        }

        // Priority 2: Direct match anywhere on the page
        if let match = searchTOCExact(target: trimmedTitle, in: nsString, totalLen: totalLen, onlyParagraphStart: false) {
            return match
        }

        // Priority 3: Prefix fallbacks at paragraph start
        let words = trimmedTitle.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.count > 2 {
            let prefix3 = words.prefix(3).joined(separator: " ")
            if let match = searchTOCExact(target: prefix3, in: nsString, totalLen: totalLen, onlyParagraphStart: true) {
                return match
            }
        }
        if words.count > 1 {
            let prefix2 = words.prefix(2).joined(separator: " ")
            if let match = searchTOCExact(target: prefix2, in: nsString, totalLen: totalLen, onlyParagraphStart: true) {
                return match
            }
        }

        return nil
    }

    private func searchTOCExact(target: String, in nsString: NSString, totalLen: Int, onlyParagraphStart: Bool) -> NSRange? {
        guard !target.isEmpty else { return nil }
        let ranges = findArabicMatchingRanges(keywords: [target])
        guard !ranges.isEmpty else { return nil }

        if onlyParagraphStart {
            return ranges.first { r in
                r.location + r.length <= totalLen && isAtParagraphStart(r, in: nsString)
            }
        } else {
            return ranges.first
        }
    }

    private func isAtParagraphStart(_ range: NSRange, in nsString: NSString) -> Bool {
        guard range.location > 0 else { return true }
        let prefixRange = NSRange(location: 0, length: range.location)
        let substring = nsString.substring(with: prefixRange)
        for char in substring.reversed() {
            if char == "\n" || char == "\r" {
                return true
            }
            if char.isLetter || char.isNumber {
                return false
            }
        }
        return true
    }
}
