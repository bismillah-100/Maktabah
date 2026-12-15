//
//  CopyableResult.swift
//  Maktabah
//
//  Created by MacBook on 25/04/26.
//

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import Foundation

/// Format Results untuk disalin
protocol CopyableResult {
    var bookTitle: String { get }
    var chapterTitle: String? { get }
    var page: Int { get }
    var part: Int { get }
    var attributedText: NSAttributedString { get }
}

extension CopyableResult {
    func formatForClipboard() -> String {
        let pageArab = String(page).convertToArabicDigits()
        let partArab = String(part).convertToArabicDigits()
        let initialTitle: String = if let chapterTitle {
            "\(bookTitle) — \(chapterTitle)"
        } else {
            "\(bookTitle)"
        }

        if page != -1, part != -1 {
            return "\(initialTitle) — ج: \(partArab) • ص: \(pageArab)\n\(attributedText.string)\n\n"
        }

        return "\(initialTitle)\n\(attributedText.string)\n\n"
    }
}

extension SearchResultItem {
    @MainActor
    func resolvedForCopy() -> SearchResultItem {
        guard let cachedHit = SearchHitResolver.shared.cachedHit(for: self) else {
            return self
        }

        return SearchResultItem(
            archive: archive,
            tableName: tableName,
            bookId: bookId,
            bookTitle: bookTitle,
            page: page,
            part: part,
            chapterTitle: chapterTitle ?? cachedHit.chapterTitle,
            attributedText: hasResolvedSnippet ? attributedText : cachedHit.snippet
        )
    }
}

private func writeToClipboard(_ text: String) {
    #if os(macOS)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    #elseif os(iOS)
    UIPasteboard.general.string = text
    #endif
}

extension CopyableResult {
    func copyToClipboard() {
        writeToClipboard(formatForClipboard())
    }
}

extension Sequence where Element: CopyableResult {
    func copyToClipboard() {
        let text = map { $0.formatForClipboard() }.joined()
        guard !text.isEmpty else { return }
        writeToClipboard(text)
    }
}

#if os(macOS)
extension Array where Element: CopyableResult {
    func copyToClipboard(at rows: IndexSet) {
        rows.compactMap { indices.contains($0) ? self[$0] : nil }
            .copyToClipboard()
    }
}

extension ReusableFunc {
    static func copyResults(
        _ items: [some CopyableResult],
        tableView: NSTableView
    ) {
        let clickedRow = tableView.clickedRow
        let selectedRows = tableView.selectedRowIndexes

        guard !selectedRows.isEmpty || clickedRow >= 0 else {
            ReusableFunc.showAlert(
                title: String(localized: "noSelection"),
                message: String(localized: "pleaseSelectARow")
            )
            return
        }

        if clickedRow >= 0, !selectedRows.contains(clickedRow) {
            items.copyToClipboard(at: IndexSet(integer: clickedRow))
            return
        }

        items.copyToClipboard(at: selectedRows)
    }
}
#endif
