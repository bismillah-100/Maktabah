//
//  SearchContent.swift
//  Maktabah
//
//  Created by Ays on 05/12/26.
//

import Foundation

struct SearchContent: Sendable {
    let content: BookContent?
    let chapterTitle: String?

    init(content: BookContent? = nil, chapterTitle: String? = nil) {
        self.content = content
        self.chapterTitle = chapterTitle == nil ||
            chapterTitle!.isEmpty ? "-" : chapterTitle!
    }
}

struct SearchContentPayload: Sendable {
    let snippet: SnippetResult
    let keywords: [String]
    let chapterTitle: String

    init(snippet: SnippetResult, keywords: [String], chapterTitle: String? = nil) {
        self.snippet = snippet
        self.keywords = keywords
        self.chapterTitle = chapterTitle.flatMap { $0.isEmpty ? nil : $0 } ?? "-"
    }
}
