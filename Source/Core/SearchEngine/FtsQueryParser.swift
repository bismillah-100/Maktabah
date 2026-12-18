//
//  FtsQueryParser.swift
//  Maktabah
//
//  Created by Antigravity on 07/08/26.
//

import Foundation

enum FtsQueryParser {
    /// Builds a safe, normalized, and stemmed FTS5 MATCH query string.
    static func buildFtsQuery(query: String, mode: SearchMode, nearDistance: Int = 10) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // Check if user manually typed explicit NEAR syntax regardless of mode
        if hasExplicitNearSyntax(trimmed) {
            if let nearQuery = parseExplicitNearSyntax(trimmed, fallbackDistance: nearDistance) {
                return nearQuery
            }
        }

        let terms = extractCleanTerms(trimmed)
        guard !terms.isEmpty else { return "" }

        switch mode {
        case .phrase:
            return "\"" + terms.joined(separator: " ") + "\""
        case .contains:
            return terms.map { "\"\($0)\"" }.joined(separator: " AND ")
        case .or:
            return terms.map { "\"\($0)\"" }.joined(separator: " OR ")
        case .near:
            return formatNearQuery(terms: terms, distance: nearDistance)
        }
    }

    /// Extracts clean keywords for snippet highlighting (harakat stripped, not stemmed).
    static func extractKeywords(query: String, mode: SearchMode) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Normalize compatibility forms (presentation forms, ligatures, fullwidth)
        let normalizedQuery = trimmed.precomposedStringWithCompatibilityMapping

        // Strip explicit NEAR tokens to leave actual search words
        let cleanedQuery = normalizedQuery
            .replacingOccurrences(of: #"(?i)\bNEAR(/\d+)?\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[(),'"]"#, with: " ", options: .regularExpression)

        let rawTerms = cleanedQuery.components(separatedBy: CharacterSet(charactersIn: ",\n\t "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).removingHarakat() }
            .filter { !$0.isEmpty }

        switch mode {
        case .phrase:
            if !rawTerms.isEmpty {
                return [rawTerms.joined(separator: " ")]
            }
            return []
        case .contains, .or, .near:
            return rawTerms
        }
    }

    /// Extracts the NEAR distance from the query if it contains explicit NEAR syntax.
    static func extractNearDistance(query: String) -> Int? {
        let normalizedQuery = query.convertArabicIndicDigitsToASCII()
        let pattern = #"(?i)(?:NEAR\s*\(\s*[^,\)]+(?:,\s*(\d+))?\s*\)|[^\s]+\s+NEAR(?:/(\d+))?\s+[^\s]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }

        let nsText = normalizedQuery as NSString
        if let match = regex.firstMatch(in: normalizedQuery, options: [], range: NSRange(location: 0, length: nsText.length)) {
            if match.range(at: 1).location != NSNotFound, let k = Int(nsText.substring(with: match.range(at: 1))) {
                return k
            } else if match.range(at: 2).location != NSNotFound, let k = Int(nsText.substring(with: match.range(at: 2))) {
                return k
            }
        }
        return nil
    }

    // MARK: - Private Helpers

    private static func hasExplicitNearSyntax(_ text: String) -> Bool {
        let pattern = #"(?i)(?:\bNEAR\s*\(|\bNEAR\s*/|\s+NEAR\s+)"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func parseExplicitNearSyntax(_ text: String, fallbackDistance: Int) -> String? {
        let pattern = #"(?i)(?:NEAR\s*\(\s*([^,\)]+)(?:,\s*(\d+))?\s*\)|([^\s]+(?:\s+[^\s]+)*?)\s+NEAR(?:/(\d+))?\s+([^\s]+(?:\s+[^\s]+)*))"#

        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }

        let normalizedText = text.convertArabicIndicDigitsToASCII()
        let nsText = normalizedText as NSString
        let matches = regex.matches(in: normalizedText, options: [], range: NSRange(location: 0, length: nsText.length))

        if let match = matches.first {
            let (words, distance) = extractWordsAndDistance(from: match, nsText: nsText, fallbackDistance: fallbackDistance)
            guard words.count >= 2 else { return nil }
            return formatNearQuery(terms: words, distance: distance)
        }

        return nil
    }

    private static func extractWordsAndDistance(
        from match: NSTextCheckingResult,
        nsText: NSString,
        fallbackDistance: Int
    ) -> (words: [String], distance: Int) {
        var distance = fallbackDistance
        var words: [String] = []

        if match.range(at: 1).location != NSNotFound {
            let termStr = nsText.substring(with: match.range(at: 1))
            if match.range(at: 2).location != NSNotFound,
               let k = Int(nsText.substring(with: match.range(at: 2)))
            {
                distance = k
            }
            words = extractCleanTerms(termStr)
        } else if match.range(at: 3).location != NSNotFound, match.range(at: 5).location != NSNotFound {
            let leftStr = nsText.substring(with: match.range(at: 3))
            let rightStr = nsText.substring(with: match.range(at: 5))
            if match.range(at: 4).location != NSNotFound,
               let k = Int(nsText.substring(with: match.range(at: 4)))
            {
                distance = k
            }
            words = extractCleanTerms(leftStr) + extractCleanTerms(rightStr)
        }

        return (words, max(1, distance))
    }

    private static func formatNearQuery(terms: [String], distance: Int) -> String {
        if terms.count <= 1 {
            return terms.first.map { "\"\($0)\"" } ?? ""
        }
        let joined = terms.map { "\"\($0)\"" }.joined(separator: " ")
        return "NEAR(\(joined), \(max(1, distance)))"
    }

    private static func extractCleanTerms(_ text: String) -> [String] {
        // Normalize compatibility forms (presentation forms, ligatures, fullwidth) and NFD
        let normalized = text.precomposedStringWithCompatibilityMapping

        // Remove NEAR keywords, punctuation, and FTS operators
        let sanitized = normalized
            .replacingOccurrences(of: #"(?i)\bNEAR(/\d+)?\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[^\w\s\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]"#, with: " ", options: .regularExpression)

        return sanitized.components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).stemArabicLight10() }
            .filter { !$0.isEmpty }
    }
}
