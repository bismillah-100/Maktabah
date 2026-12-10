//
//  SearchResultItem.swift
//  Maktabah
//

import Foundation

struct SnippetResult: Sendable {
    let text: String
    let remainingCount: Int
}

struct SearchHit: Sendable, Identifiable, Hashable {
    let archive: String
    let tableName: String
    let rowId: Int
    let page: Int
    let part: Int

    var id: String { "\(archive)_\(tableName)_\(rowId)" }
}

struct SearchResultItem: Codable, CopyableResult, Hashable, Sendable, Identifiable {
    let archive: String
    let tableName: String
    let bookId: Int
    let bookTitle: String
    let page: Int
    let part: Int
    let chapterTitle: String?
    private nonisolated(unsafe) let rawAttributedText: NSAttributedString?

    var attributedText: NSAttributedString {
        rawAttributedText ?? NSAttributedString(string: "")
    }

    var hasResolvedSnippet: Bool {
        rawAttributedText != nil
    }

    /// Creates a migrated item pointing to `newTableName` while preserving lazy-resolution state
    /// (`nil` stays `nil` rather than turning into an empty attributed string).
    func migratingBook(toTable newTableName: String, bookTitle updatedTitle: String?) -> SearchResultItem {
        SearchResultItem(
            archive: archive,
            tableName: newTableName,
            bookId: bookId,
            bookTitle: updatedTitle ?? bookTitle,
            page: page,
            part: part,
            chapterTitle: chapterTitle,
            attributedText: rawAttributedText
        )
    }

    let id: String
    var uniqueId: String { id }

    enum CodingKeys: String, CodingKey {
        case archive
        case tableName
        case bookId
        case bookTitle
        case page
        case part
        case chapterTitle
        case attributedText
    }

    init(
        archive: String,
        tableName: String,
        bookId: Int,
        bookTitle: String,
        page: Int,
        part: Int,
        chapterTitle: String? = nil,
        attributedText: NSAttributedString? = nil
    ) {
        self.archive = archive
        self.tableName = tableName
        self.bookId = bookId
        self.bookTitle = bookTitle
        self.page = page
        self.part = part
        self.chapterTitle = chapterTitle
        rawAttributedText = attributedText
        id = "\(archive)_\(tableName)_\(bookId)"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        try container.encode(archive, forKey: .archive)
        try container.encode(tableName, forKey: .tableName)
        try container.encode(bookId, forKey: .bookId)
        try container.encode(bookTitle, forKey: .bookTitle)
        try container.encode(page, forKey: .page)
        try container.encode(part, forKey: .part)
        try container.encodeIfPresent(chapterTitle, forKey: .chapterTitle)
        if let rawAttributedText {
            try container.encode(rawAttributedText.archivedData(), forKey: .attributedText)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        archive = try container.decode(String.self, forKey: .archive)
        tableName = try container.decode(String.self, forKey: .tableName)
        bookId = try container.decode(Int.self, forKey: .bookId)
        bookTitle = try container.decode(String.self, forKey: .bookTitle)
        page = try container.decode(Int.self, forKey: .page)
        part = try container.decode(Int.self, forKey: .part)
        chapterTitle = try container.decodeIfPresent(String.self, forKey: .chapterTitle)
        id = "\(archive)_\(tableName)_\(bookId)"

        if let data = try container.decodeIfPresent(Data.self, forKey: .attributedText) {
            rawAttributedText = NSAttributedString.unarchiveSecure(from: data)
        } else {
            rawAttributedText = nil
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(archive)
        hasher.combine(tableName)
        hasher.combine(bookId)
    }

    static func == (lhs: SearchResultItem, rhs: SearchResultItem) -> Bool {
        lhs.archive == rhs.archive &&
            lhs.tableName == rhs.tableName &&
            lhs.bookId == rhs.bookId
    }
}
