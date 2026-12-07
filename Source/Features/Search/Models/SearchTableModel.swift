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

    /// Menghapus baris hasil pada `targetRows`.
    /// Group header yang kehilangan seluruh baris hasilnya otomatis ikut dihapus.
    mutating func removeResultRows(
        at targetRows: IndexSet
    ) -> (removedTableRows: IndexSet, removedItemIds: Set<String>) {
        var removedTableRows = IndexSet()
        var removedItemIds = Set<String>()

        for index in targetRows where rows.indices.contains(index) {
            if case let .result(item) = rows[index] {
                removedTableRows.insert(index)
                removedItemIds.insert(item.id)
            }
        }

        guard !removedTableRows.isEmpty else {
            return (IndexSet(), [])
        }

        if showsGroupHeaders {
            var idx = 0
            while idx < rows.count {
                if case .groupHeader = rows[idx] {
                    var next = idx + 1
                    var hasRemainingResult = false
                    while next < rows.count {
                        if case .groupHeader = rows[next] { break }
                        if !removedTableRows.contains(next) {
                            hasRemainingResult = true
                            break
                        }
                        next += 1
                    }
                    if !hasRemainingResult {
                        removedTableRows.insert(idx)
                    }
                    idx = next
                } else {
                    idx += 1
                }
            }
        }

        removeIndices(removedTableRows)
        projectedResultCount = max(0, projectedResultCount - removedItemIds.count)
        return (removedTableRows, removedItemIds)
    }

    /// Menghapus satu group header beserta seluruh baris hasil di bawahnya.
    mutating func removeGroup(
        at headerIndex: Int
    ) -> (removedTableRows: IndexSet, removedItemIds: Set<String>) {
        guard case .groupHeader = row(at: headerIndex) else {
            return (IndexSet(), [])
        }

        var removedTableRows = IndexSet(integer: headerIndex)
        var removedItemIds = Set<String>()

        var next = headerIndex + 1
        while next < rows.count {
            if case let .result(item) = rows[next] {
                removedTableRows.insert(next)
                removedItemIds.insert(item.id)
                next += 1
            } else {
                break
            }
        }

        removeIndices(removedTableRows)
        projectedResultCount = max(0, projectedResultCount - removedItemIds.count)
        return (removedTableRows, removedItemIds)
    }

    private mutating func removeIndices(_ indices: IndexSet) {
        var remaining: [SearchDisplayRow] = []
        remaining.reserveCapacity(max(0, rows.count - indices.count))
        for (index, row) in rows.enumerated() where !indices.contains(index) {
            remaining.append(row)
        }
        rows = remaining
    }
}

// Sequence+Grouping.swift
extension Sequence {
    /// Mengelompokkan elemen berdasarkan key, mempertahankan urutan kemunculan pertama.
    func groupedPreservingOrder<Key: Hashable>(
        by keyFor: (Element) -> Key
    ) -> [(key: Key, elements: [Element])] {
        var indexByKey: [Key: Int] = [:]
        var groups: [(key: Key, elements: [Element])] = []

        for element in self {
            let key = keyFor(element)
            if let i = indexByKey[key] {
                groups[i].elements.append(element)
            } else {
                indexByKey[key] = groups.count
                groups.append((key, [element]))
            }
        }
        return groups
    }
}
