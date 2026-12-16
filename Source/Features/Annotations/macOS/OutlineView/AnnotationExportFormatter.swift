//
//  AnnotationExportFormatter.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 25/08/26.
//

import Cocoa

@MainActor
enum AnnotationExportFormatter {
    private static let headerFontSize: CGFloat = 20
    private static let bodyFontSize: CGFloat = 14

    private static let lineHeightMultiple: CGFloat = 1.3
    private static let headerSpacingBefore: CGFloat = 6
    private static let headerSpacingAfter: CGFloat = 8
    private static let contextSpacingAfter: CGFloat = 6
    private static let noteSpacingAfter: CGFloat = 6
    private static let metadataSpacingAfter: CGFloat = 2
    private static let annotationSpacingAfter: CGFloat = 14

    private static var headerFont: NSFont {
        NSFont.boldSystemFont(ofSize: headerFontSize)
    }

    private static var bodyFont: NSFont {
        NSFont.systemFont(ofSize: bodyFontSize)
    }

    private static var noteFont: NSFont {
        NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
    }

    // MARK: - Selection Helpers

    /// Menghitung jumlah anotasi unik sesuai aturan deduplikasi ekspor.
    static func annotationCount(in nodes: [AnnotationNode]) -> Int {
        var seenIDs = Set<Int64>()
        var count = 0

        func visit(_ items: [AnnotationNode]) {
            for node in items {
                if let annotation = node.annotation {
                    if let id = annotation.id {
                        if seenIDs.insert(id).inserted {
                            count += 1
                        }
                    } else {
                        count += 1
                    }
                } else if !node.children.isEmpty {
                    visit(node.children)
                }
            }
        }

        visit(AnnotationNode.topLevelNodes(nodes))
        return count
    }

    /// Menghasilkan nama file aman beserta ekstensi untuk drop ke Finder / ekspor file.
    static func suggestedFileName(for nodes: [AnnotationNode], fileExtension: String = "rtf") -> String {
        let topLevel = AnnotationNode.topLevelNodes(nodes)
        let rawBaseName: String
        if topLevel.count == 1, let only = topLevel.first {
            if only.annotation == nil {
                rawBaseName = only.title
            } else if let bookTitle = only.bookTitle, !bookTitle.isEmpty {
                rawBaseName = bookTitle
            } else {
                rawBaseName = only.title
            }
        } else {
            let count = annotationCount(in: topLevel)
            rawBaseName = count > 0 ? "Annotations (\(count))" : "Exported_Annotations"
        }

        let sanitized = sanitizeFileNameComponent(rawBaseName)
        return "\(sanitized).\(fileExtension)"
    }

    // MARK: - Markdown

    static func markdown(for nodes: [AnnotationNode], calendar: Calendar) -> String {
        var result = ""
        var seenIDs = Set<Int64>()
        let dateFormatter = makeDateFormatter(calendar: calendar)
        appendMarkdown(
            nodes,
            to: &result,
            seenIDs: &seenIDs,
            dateFormatter: dateFormatter,
            headingLevel: 1
        )
        return result
    }

    private static func appendMarkdown(
        _ nodes: [AnnotationNode],
        to result: inout String,
        seenIDs: inout Set<Int64>,
        dateFormatter: DateFormatter,
        headingLevel: Int
    ) {
        for node in nodes {
            guard let annotation = node.annotation else {
                guard node.containsAnnotations else { continue }
                let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
                var childOutput = ""
                appendMarkdown(
                    node.children,
                    to: &childOutput,
                    seenIDs: &seenIDs,
                    dateFormatter: dateFormatter,
                    headingLevel: title.isEmpty ? headingLevel : headingLevel + 1
                )
                guard !childOutput.isEmpty else { continue }

                if !title.isEmpty {
                    let hashes = String(repeating: "#", count: min(max(headingLevel, 1), 6))
                    appendSection("\(hashes) \(title)", to: &result)
                }
                appendSection(childOutput, to: &result)
                continue
            }

            if let id = annotation.id, !seenIDs.insert(id).inserted {
                continue
            }

            let blocks = markdownBlocks(for: node, annotation: annotation, dateFormatter: dateFormatter)
            appendSection(blocks.joined(separator: "\n\n"), to: &result)
        }
    }

    private static func markdownBlocks(
        for node: AnnotationNode,
        annotation: Annotation,
        dateFormatter: DateFormatter
    ) -> [String] {
        var blocks: [String] = []

        let normalizedContext = normalizedNewlines(in: annotation.context)
            .trimmingCharacters(in: .newlines)
        if !normalizedContext.trimmingCharacters(in: .whitespaces).isEmpty {
            blocks.append(markdownQuote(for: normalizedContext))
        }

        if let rawNote = annotation.note {
            let normalizedNote = normalizedNewlines(in: rawNote)
                .trimmingCharacters(in: .newlines)
            if !normalizedNote.trimmingCharacters(in: .whitespaces).isEmpty {
                blocks.append(normalizedNote)
            }
        }

        var metadataLines: [String] = []
        let reference = referenceText(for: node, annotation: annotation)
        if let url = deepLinkURL(for: annotation) {
            let escaped = escapedMarkdownLinkText(reference)
            metadataLines.append("- [\(escaped)](\(url.absoluteString))")
        } else {
            metadataLines.append("- \(reference)")
        }

        let tags = formattedTagsText(for: annotation)
        if !tags.isEmpty {
            metadataLines.append("- \(tags)")
        }

        metadataLines.append("- \(dateText(for: annotation, dateFormatter: dateFormatter))")
        blocks.append(metadataLines.joined(separator: "\n"))

        return blocks
    }

    private static func appendSection(_ section: String, to result: inout String) {
        guard !section.isEmpty else { return }
        if !result.isEmpty {
            result += "\n\n"
        }
        result += section
    }

    private static func markdownQuote(for value: String) -> String {
        value
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                line.trimmingCharacters(in: .whitespaces).isEmpty ? ">" : "> \(line)"
            }
            .joined(separator: "\n")
    }

    private static func escapedMarkdownLinkText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }

    // MARK: - RTF

    static func rtfData(for nodes: [AnnotationNode], calendar: Calendar) -> Data? {
        let attributed = attributedString(for: nodes, calendar: calendar)
        guard attributed.length > 0 else { return nil }
        do {
            return try attributed.data(
                from: NSRange(location: 0, length: attributed.length),
                documentAttributes: [
                    .documentType: NSAttributedString.DocumentType.rtf,
                    .characterEncoding: String.Encoding.utf8.rawValue,
                ]
            )
        } catch {
            return nil
        }
    }

    static func attributedString(for nodes: [AnnotationNode], calendar: Calendar) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var seenIDs = Set<Int64>()
        let dateFormatter = makeDateFormatter(calendar: calendar)
        appendAttributed(nodes, to: result, seenIDs: &seenIDs, dateFormatter: dateFormatter)
        return result
    }

    private static func appendAttributed(
        _ nodes: [AnnotationNode],
        to result: NSMutableAttributedString,
        seenIDs: inout Set<Int64>,
        dateFormatter: DateFormatter
    ) {
        for node in nodes {
            guard let annotation = node.annotation else {
                guard node.containsAnnotations else { continue }
                let childOutput = NSMutableAttributedString()
                appendAttributed(node.children, to: childOutput, seenIDs: &seenIDs, dateFormatter: dateFormatter)
                guard childOutput.length > 0 else { continue }

                let spacingBefore = result.length > 0 ? headerSpacingBefore : 0
                result.append(headerString(for: node, spacingBefore: spacingBefore))
                result.append(childOutput)
                continue
            }

            if let id = annotation.id, !seenIDs.insert(id).inserted {
                continue
            }

            result.append(contextString(for: annotation))
            result.append(noteString(for: annotation))
            result.append(metadataString(for: node, annotation: annotation, dateFormatter: dateFormatter))
        }
    }

    // MARK: - Shared Content

    private static func makeDateFormatter(calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }

    private static func headerString(for node: AnnotationNode, spacingBefore: CGFloat) -> NSAttributedString {
        let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            return NSAttributedString()
        }
        let base = NSAttributedString.autoDirectionString(
            title,
            font: headerFont,
            color: .black
        )
        let result = NSMutableAttributedString(attributedString: base)
        result.append(paragraphBreak(inheritingFrom: result, font: headerFont, color: .black))
        applyParagraphStyle(
            to: result,
            lineHeightMultiple: lineHeightMultiple,
            spacingBefore: spacingBefore,
            finalSpacingAfter: headerSpacingAfter
        )
        return result
    }

    private static func contextString(for annotation: Annotation) -> NSAttributedString {
        let normalizedContext = normalizedNewlines(in: annotation.context)
            .trimmingCharacters(in: .newlines)
        guard !normalizedContext.trimmingCharacters(in: .whitespaces).isEmpty else {
            return NSAttributedString()
        }
        let color = NSColor(hex: annotation.colorHex) ?? .yellow
        let base = NSAttributedString.autoDirectionContextString(
            normalizedContext,
            font: bodyFont,
            mode: annotation.type,
            effectiveColor: color
        )
        let context = NSMutableAttributedString(attributedString: base)
        if context.length > 0 {
            context.addAttribute(
                .foregroundColor,
                value: NSColor.black,
                range: NSRange(location: 0, length: context.length)
            )
        }
        context.append(paragraphBreak(inheritingFrom: context, font: bodyFont, color: .black))
        applyParagraphStyle(
            to: context,
            lineHeightMultiple: lineHeightMultiple,
            finalSpacingAfter: contextSpacingAfter
        )
        return context
    }

    private static func noteString(for annotation: Annotation) -> NSAttributedString {
        guard let rawNote = annotation.note else {
            return NSAttributedString()
        }
        let normalizedNote = normalizedNewlines(in: rawNote)
            .trimmingCharacters(in: .newlines)
        guard !normalizedNote.trimmingCharacters(in: .whitespaces).isEmpty else {
            return NSAttributedString()
        }
        let base = NSAttributedString.autoDirectionString(
            "\"\(normalizedNote)\"",
            font: noteFont,
            color: .gray
        )
        let result = NSMutableAttributedString(attributedString: base)
        result.append(paragraphBreak(inheritingFrom: result, font: noteFont, color: .gray))
        applyParagraphStyle(
            to: result,
            lineHeightMultiple: lineHeightMultiple,
            finalSpacingAfter: noteSpacingAfter
        )
        return result
    }

    private static func metadataString(
        for node: AnnotationNode,
        annotation: Annotation,
        dateFormatter: DateFormatter
    ) -> NSAttributedString {
        let reference = referenceText(for: node, annotation: annotation)
        let infoLine = metadataLine(
            reference,
            linkURL: deepLinkURL(for: annotation),
            spacingAfter: metadataSpacingAfter
        )

        let tags = formattedTagsText(for: annotation)
        if !tags.isEmpty {
            infoLine.append(metadataLine(tags, spacingAfter: metadataSpacingAfter))
        }

        infoLine.append(
            metadataLine(
                dateText(for: annotation, dateFormatter: dateFormatter),
                spacingAfter: annotationSpacingAfter
            )
        )
        return infoLine
    }

    private static func metadataLine(
        _ text: String,
        linkURL: URL? = nil,
        spacingAfter: CGFloat
    ) -> NSMutableAttributedString {
        let line = NSMutableAttributedString(
            attributedString: NSAttributedString.autoDirectionString(
                text,
                font: bodyFont,
                color: .darkGray
            )
        )
        if let linkURL {
            // Gunakan range(of:) agar tetap akurat jika autoDirectionString menyisipkan karakter kontrol BiDi
            let linkRange = (line.string as NSString).range(of: text)
            if linkRange.location != NSNotFound {
                line.addAttribute(.link, value: linkURL, range: linkRange)
            }
        }
        line.append(paragraphBreak(inheritingFrom: line, font: bodyFont, color: .darkGray))
        applyParagraphStyle(
            to: line,
            lineHeightMultiple: lineHeightMultiple,
            finalSpacingAfter: spacingAfter
        )
        return line
    }

    private static func applyParagraphStyle(
        to attributed: NSMutableAttributedString,
        lineHeightMultiple: CGFloat,
        spacingBefore: CGFloat = 0,
        internalSpacingAfter: CGFloat = 0,
        finalSpacingAfter: CGFloat
    ) {
        let nsString = attributed.string as NSString
        let fullLength = nsString.length
        guard fullLength > 0 else { return }

        var paragraphRanges: [NSRange] = []
        var searchStart = 0
        while searchStart < fullLength {
            let range = nsString.paragraphRange(for: NSRange(location: searchStart, length: 0))
            paragraphRanges.append(range)
            let nextStart = NSMaxRange(range)
            guard nextStart > searchStart else { break }
            searchStart = nextStart
        }

        for (index, range) in paragraphRanges.enumerated() {
            let isFirst = index == 0
            let isLast = index == paragraphRanges.count - 1
            let existingStyle = attributed.attribute(
                .paragraphStyle,
                at: range.location,
                effectiveRange: nil
            ) as? NSParagraphStyle
            let style = (existingStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.lineHeightMultiple = lineHeightMultiple
            // Pastikan maximumLineHeight tidak mengunci tinggi baris agar harakat Arab tidak terpotong
            style.maximumLineHeight = 0
            style.paragraphSpacingBefore = isFirst ? spacingBefore : 0
            style.paragraphSpacing = isLast ? finalSpacingAfter : internalSpacingAfter
            attributed.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    private static func paragraphBreak(
        inheritingFrom attributed: NSAttributedString,
        font: NSFont,
        color: NSColor
    ) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        if attributed.length > 0,
           let paragraphStyle = attributed.attribute(.paragraphStyle, at: attributed.length - 1, effectiveRange: nil)
        {
            attributes[.paragraphStyle] = paragraphStyle
        } else {
            attributes[.paragraphStyle] = NSParagraphStyle.default
        }
        return NSAttributedString(string: "\n", attributes: attributes)
    }

    private static func normalizedNewlines(in value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    private static func referenceText(for node: AnnotationNode, annotation: Annotation) -> String {
        let book = node.bookTitle ?? "<Unknown Book>"
        return "\(book) • الجزء: \(annotation.partArb ?? "-") • الصفحة: \(annotation.pageArb ?? "-")"
    }

    private static func formattedTagsText(for annotation: Annotation) -> String {
        annotation.tags
            .compactMap { rawTag -> String? in
                let stripped = rawTag.drop { $0 == "#" || $0.isWhitespace }
                let normalized = stripped
                    .split(whereSeparator: \.isWhitespace)
                    .joined(separator: "_")
                guard !normalized.isEmpty else { return nil }
                return "#\(normalized)"
            }
            .joined(separator: " ")
    }

    private static func dateText(for annotation: Annotation, dateFormatter: DateFormatter) -> String {
        dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(annotation.createdAt)))
    }

    private static func deepLinkURL(for annotation: Annotation) -> URL? {
        guard let id = annotation.id else { return nil }
        return WidgetDeepLink.annotation(id: id).url
    }

    private static func sanitizeFileNameComponent(_ value: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:?%*|\"<>")
            .union(.newlines)
            .union(.controlCharacters)
        let cleaned = value
            .components(separatedBy: illegal)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        guard !cleaned.isEmpty else { return "Exported_Annotations" }
        return String(cleaned.prefix(120))
    }
}
