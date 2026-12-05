//
//  SearchTableModel.swift
//  Maktabah
//
//  Created by Ays on 05/12/26.
//

import Foundation

enum SearchDisplayRow {
    case groupHeader(tableName: String, bookTitle: String)
    case result(SearchResultItem)
}

struct SearchTableModel {
    private(set) var rows: [SearchDisplayRow] = []
    private(set) var projectedResultCount: Int = 0
    var showsGroupHeaders: Bool = true

    var count: Int { rows.count }
    var isEmpty: Bool { rows.isEmpty }

    func row(at index: Int) -> SearchDisplayRow? {
        guard rows.indices.contains(index) else { return nil }
        return rows[index]
    }

    func isGroupHeader(at index: Int) -> Bool {
        if case .groupHeader = row(at: index) { return true }
        return false
    }

    func resultItem(at index: Int) -> SearchResultItem? {
        if case let .result(item) = row(at: index) { return item }
        return nil
    }

    mutating func reset() {
        rows.removeAll()
        projectedResultCount = 0
    }

    mutating func rebuild(from results: [SearchResultItem]) {
        rows.removeAll(keepingCapacity: true)
        projectedResultCount = 0
        _ = append(results[...])
    }

    mutating func append(_ newItems: ArraySlice<SearchResultItem>) -> Range<Int> {
        let startIndex = rows.count
        guard !newItems.isEmpty else { return startIndex ..< startIndex }

        var lastTableName: String? = switch rows.last {
        case let .result(item):
            item.tableName
        case let .groupHeader(tableName, _):
            tableName
        case nil:
            nil
        }

        for item in newItems {
            if showsGroupHeaders, item.tableName != lastTableName {
                rows.append(.groupHeader(tableName: item.tableName, bookTitle: item.bookTitle))
                lastTableName = item.tableName
            }
            rows.append(.result(item))
        }

        projectedResultCount += newItems.count
        return startIndex ..< rows.count
    }
}
