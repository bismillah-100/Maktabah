//
//  AnnotationExportFormatterTests.swift
//  MaktabahTests
//

import AppKit
import Foundation
@testable import Maktabah_Debug
import Testing

@Suite("Annotation Export Formatter Tests")
@MainActor
struct AnnotationExportFormatterTests {
    private let calendar = Calendar(identifier: .gregorian)

    @Test("Markdown keeps Arabic text and includes the annotation deep link")
    func markdownContent() {
        let annotation = makeAnnotation(context: "بِسْمِ اللَّهِ الرَّحْمَٰنِ الرَّحِيمِ")
        let node = makeNode(annotation: annotation, bookTitle: "تفسير الطبري")
        let markdown = AnnotationExportFormatter.markdown(for: [node], calendar: calendar)
        let url = WidgetDeepLink.annotation(id: 42).url.absoluteString

        #expect(markdown.contains("بِسْمِ اللَّهِ الرَّحْمَٰنِ الرَّحِيمِ"))
        #expect(markdown.contains("تفسير الطبري"))
        #expect(markdown.contains("[تفسير الطبري • الجزء: ٣ • الصفحة: ١٢](\(url))"))
    }

    @Test("Markdown omits the deep link when the annotation has no id")
    func markdownWithoutDeepLink() {
        let annotation = makeAnnotation(id: nil)
        let markdown = AnnotationExportFormatter.markdown(
            for: [makeNode(annotation: annotation)],
            calendar: calendar
        )

        #expect(!markdown.contains("]("))
    }

    @Test("All characters carry an explicit font and body elements share one size")
    func consistentRTFFontSizes() {
        let context = "قصير"
        let child = makeNode(annotation: makeAnnotation(context: context))
        let parent = AnnotationNode(title: "تفسير الطبري", kind: .book)
        parent.children = [child]

        let attributed = AnnotationExportFormatter.attributedString(for: [parent], calendar: calendar)
        let fullRange = NSRange(location: 0, length: attributed.length)
        attributed.enumerateAttribute(.font, in: fullRange) { value, _, _ in
            let font = value as? NSFont
            #expect(font != nil)
            if let font {
                #expect(font.pointSize == 14 || font.pointSize == 20)
            }
        }

        let nsString = attributed.string as NSString
        let headerRange = nsString.range(of: "تفسير الطبري")
        let contextRange = nsString.range(of: context)
        let metadataRange = nsString.range(of: "الجزء:")

        let headerFont = attributed.attribute(.font, at: headerRange.location, effectiveRange: nil) as? NSFont
        let contextFont = attributed.attribute(.font, at: contextRange.location, effectiveRange: nil) as? NSFont
        let metadataFont = attributed.attribute(.font, at: metadataRange.location, effectiveRange: nil) as? NSFont

        #expect(headerFont?.pointSize == 20)
        #expect(contextFont?.pointSize == 14)
        #expect(metadataFont?.pointSize == 14)
    }

    @Test("Highlight, underline, and link attributes do not leak onto trailing newlines")
    func attributesDoNotLeakToNewlines() {
        let node = makeNode(annotation: makeAnnotation(context: "النص"))
        let attributed = AnnotationExportFormatter.attributedString(for: [node], calendar: calendar)
        let nsString = attributed.string as NSString

        let contextRange = nsString.range(of: "النص")
        let contextNewlineIndex = NSMaxRange(contextRange)
        #expect(nsString.substring(with: NSRange(location: contextNewlineIndex, length: 1)) == "\n")
        #expect(attributed.attribute(.backgroundColor, at: contextNewlineIndex, effectiveRange: nil) == nil)
        #expect(attributed.attribute(.underlineStyle, at: contextNewlineIndex, effectiveRange: nil) == nil)

        var linkRange = NSRange(location: NSNotFound, length: 0)
        attributed.enumerateAttribute(
            .link,
            in: NSRange(location: 0, length: attributed.length)
        ) { value, range, _ in
            if value != nil { linkRange = range }
        }
        #expect(linkRange.location != NSNotFound)
        let linkNewlineIndex = NSMaxRange(linkRange)
        #expect(nsString.substring(with: NSRange(location: linkNewlineIndex, length: 1)) == "\n")
        #expect(attributed.attribute(.link, at: linkNewlineIndex, effectiveRange: nil) == nil)
    }

    @Test("Markdown output is deterministic")
    func deterministicMarkdown() {
        let nodes = [makeNode(annotation: makeAnnotation())]

        let first = AnnotationExportFormatter.markdown(for: nodes, calendar: calendar)
        let second = AnnotationExportFormatter.markdown(for: nodes, calendar: calendar)

        #expect(first == second)
    }

    @Test("Empty groups produce no export")
    func emptyGroup() {
        let group = AnnotationNode(title: "Empty", kind: .tag)

        #expect(AnnotationExportFormatter.markdown(for: [group], calendar: calendar).isEmpty)
        #expect(AnnotationExportFormatter.attributedString(for: [group], calendar: calendar).length == 0)
        #expect(AnnotationExportFormatter.rtfData(for: [group], calendar: calendar) == nil)
    }

    @Test("Duplicate annotations are exported once")
    func duplicateAnnotations() {
        let annotation = makeAnnotation(context: "Konteks unik")
        let child = makeNode(annotation: annotation)
        let parent = AnnotationNode(title: "Fiqh", kind: .tag, bookTitle: "Kitab")
        parent.children = [child]

        let markdown = AnnotationExportFormatter.markdown(for: [parent, child], calendar: calendar)
        let occurrences = markdown.components(separatedBy: "Konteks unik").count - 1

        #expect(occurrences == 1)
    }

    @Test("Group header is omitted when all its annotations were already exported")
    func deduplicatedGroupOmitsEmptyHeader() {
        let shared = makeAnnotation(id: 99, context: "Konteks bersama")
        let groupA = AnnotationNode(title: "Fiqh", kind: .tag)
        groupA.children = [makeNode(annotation: shared)]
        let groupB = AnnotationNode(title: "Hadith", kind: .tag)
        groupB.children = [makeNode(annotation: shared)]

        let markdown = AnnotationExportFormatter.markdown(for: [groupA, groupB], calendar: calendar)
        let attributed = AnnotationExportFormatter.attributedString(for: [groupA, groupB], calendar: calendar)

        #expect(markdown.contains("# Fiqh"))
        #expect(!markdown.contains("# Hadith"))
        #expect(!attributed.string.contains("Hadith"))
    }

    @Test("Multiline note preserves line breaks")
    func multilineNote() {
        var annotation = makeAnnotation()
        annotation.note = "Baris satu\nBaris dua"
        let markdown = AnnotationExportFormatter.markdown(
            for: [makeNode(annotation: annotation)],
            calendar: calendar
        )

        #expect(markdown.contains("Baris satu\nBaris dua\n"))
        #expect(!markdown.contains("> Baris"))
    }

    @Test("Arabic context uses a right-to-left paragraph")
    func rightToLeftParagraph() {
        let context = "الفقرة الأولى"
        let node = makeNode(annotation: makeAnnotation(context: context))
        let attributed = AnnotationExportFormatter.attributedString(for: [node], calendar: calendar)
        let range = (attributed.string as NSString).range(of: context)
        let style = attributed.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle

        #expect(style?.baseWritingDirection == .rightToLeft)
    }

    @Test("Suggested file name falls back to title when book title is empty")
    func suggestedFileNameEmptyBookTitle() {
        let node = AnnotationNode(
            title: "Judul Anotasi",
            kind: .annotation,
            annotation: makeAnnotation(),
            bookTitle: ""
        )

        #expect(AnnotationExportFormatter.suggestedFileName(for: [node]) == "Judul Anotasi.rtf")
    }

    @Test("Suggested file name counts unique annotations across groups")
    func suggestedFileNameCountsUniqueAnnotations() {
        let bookA = AnnotationNode(title: "Kitab A", kind: .book)
        bookA.children = [
            makeNode(annotation: makeAnnotation(id: 1)),
            makeNode(annotation: makeAnnotation(id: 2)),
        ]
        let bookB = AnnotationNode(title: "Kitab B", kind: .book)
        bookB.children = [
            makeNode(annotation: makeAnnotation(id: 3)),
            makeNode(annotation: makeAnnotation(id: 4)),
        ]

        #expect(AnnotationExportFormatter.suggestedFileName(for: [bookA, bookB]) == "Annotations (4).rtf")
    }

    private func makeAnnotation(
        id: Int64? = 42,
        context: String = "Konteks uji"
    ) -> Annotation {
        Annotation(
            id: id,
            bkId: 1,
            contentId: 2,
            range: NSRange(location: 0, length: 4),
            rangeDiacritics: NSRange(location: 0, length: 4),
            colorHex: "#FFFF00",
            type: .highlight,
            note: "Catatan uji",
            createdAt: 1_700_000_000,
            context: context,
            page: 12,
            part: 3,
            pageArb: "١٢",
            partArb: "٣",
            tags: ["fiqh", "hadith"],
            ckRecordId: nil,
            lastModified: nil
        )
    }

    private func makeNode(annotation: Annotation, bookTitle: String = "Kitab Uji") -> AnnotationNode {
        AnnotationNode(
            title: annotation.displayTitle,
            kind: .annotation,
            annotation: annotation,
            bookTitle: bookTitle
        )
    }
}
