//
//  SearchResultsSorter.swift
//  Maktabah
//

import Foundation

enum SearchResultsSorter {
    private enum Field { case title, table, part, page }

    static func sort(_ results: inout [SearchResultItem], by key: SearchSortKey, ascending asc: Bool) {
        let directional: Set<Field> = switch key {
        case .bookTitle: [.title, .table, .part, .page]
        case .page: [.page]
        case .part: [.part]
        }

        results.sort { lhs, rhs in
            for field in [Field.title, .table, .part, .page] {
                let cmp = compare(lhs, rhs, field: field)
                guard cmp != .orderedSame else { continue }
                let flip = directional.contains(field) && !asc
                return flip ? cmp == .orderedDescending : cmp == .orderedAscending
            }
            return false
        }
    }

    private static func compare(_ a: SearchResultItem, _ b: SearchResultItem, field: Field) -> ComparisonResult {
        switch field {
        case .title: a.bookTitle.localizedStandardCompare(b.bookTitle)
        case .table: a.tableName.compare(b.tableName)
        case .part: a.part < b.part ? .orderedAscending : (a.part > b.part ? .orderedDescending : .orderedSame)
        case .page: a.page < b.page ? .orderedAscending : (a.page > b.page ? .orderedDescending : .orderedSame)
        }
    }
}
