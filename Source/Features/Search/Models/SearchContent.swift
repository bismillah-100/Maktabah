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
        self.chapterTitle = chapterTitle
    }
}
