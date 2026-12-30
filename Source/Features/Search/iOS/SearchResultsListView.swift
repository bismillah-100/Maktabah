import SwiftUI

struct SearchResultsListView: View {
    let results: [SearchResultItem]
    var showsBookTitle: Bool = true
    var query: String = ""
    var mode: SearchMode = .phrase
    var nearDistance: Int = 10
    let onSelect: (SearchResultItem) -> Void
    var onDelete: ((SearchResultItem) -> Void)? = nil

    var body: some View {
        SearchResultsCollectionView(
            results: results,
            configuration: .init(
                groupsByBook: showsBookTitle,
                keywords: FtsQueryParser.extractKeywords(query: query, mode: mode),
                mode: mode,
                nearDistance: nearDistance
            ),
            onSelect: onSelect,
            onDelete: onDelete
        )
        .ignoresSafeArea(.container, edges: .vertical)
    }
}

struct SearchResultRow: View {
    let item: SearchResultItem
    private let searchHitResolver = SearchHitResolver.shared
    var showsBookTitle: Bool = true
    var keywords: [String] = []
    var mode: SearchMode = .phrase
    var nearDistance: Int = 10
    var autoResolve: Bool = true
    var cachedHit: CachedSearchHit? = nil

    @State private var resolvedSnippet: NSAttributedString?

    private var resolvedCache: CachedSearchHit? {
        cachedHit ?? searchHitResolver.cachedHit(for: item)
    }

    private var displayedSnippet: NSAttributedString? {
        if item.hasResolvedSnippet { return item.attributedText }
        return resolvedSnippet ?? resolvedCache?.snippet
    }

    private var displayedRemainingCount: Int {
        resolvedCache?.remainingCount ?? 0
    }

    var body: some View {
        ThemeVStack(alignment: .leading, spacing: 4) {
            HStack {
                if showsBookTitle {
                    Text(item.bookTitle)
                        .font(ReaderViewModel.kfgqpcTitle)
                        .foregroundColor(.primary)
                    Divider()
                        .frame(maxHeight: 18)
                }

                if let chapterTitle = item.chapterTitle ?? resolvedCache?.chapterTitle {
                    Text(chapterTitle)
                        .font(ReaderViewModel.kfgqpcTitle)
                        .foregroundStyle(.secondary)
                    Divider()
                        .frame(maxHeight: 18)
                }

                Text(
                    "ص: \(item.page)".convertToArabicDigits() +
                    " -" + "ج: \(item.part)".convertToArabicDigits()
                )
                .font(.caption)
                .foregroundColor(.secondary)
            }
            .lineLimit(1)
            .multilineTextAlignment(.leading)

            if let snippet = displayedSnippet {
                Text(AttributedString(snippet))
                    .font(ReaderViewModel.kfgqpc)
                    .lineLimit(3)
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottomTrailing) {
                        if displayedRemainingCount > 0 {
                            remainingBadge(
                                text: "+ " + String(displayedRemainingCount).convertToArabicDigits(),
                                textColor: .primary,
                                background: .appCellBackground
                            )
                        }
                    }
            } else if autoResolve {
                placeholderView
                    .task(id: item.id) {
                        try? await Task.sleep(for: .seconds(0.05))
                        guard !Task.isCancelled, !keywords.isEmpty else { return }
                        if let resolved = await searchHitResolver.resolveSnippet(
                            for: item,
                            config: (keywords, nearDistance),
                            mode: mode
                        ) {
                            resolvedSnippet = resolved
                        }
                    }
            } else {
                placeholderView
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .contentShape(Rectangle())
    }

    private var placeholderView: some View {
        Text("...")
            .font(ReaderViewModel.kfgqpc)
            .foregroundColor(.secondary)
    }

    func remainingBadge(text: String, textColor: Color, background: Color = .blue) -> some View {
        Text(text)
            .font(.caption)
            .fontWeight(.medium)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(background)
            .foregroundColor(textColor)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(textColor.opacity(0.3), lineWidth: 1)
            )
    }
}

#Preview {
    let items = [
        SearchResultItem(
            archive: "1",
            tableName: "t1",
            bookId: 1,
            bookTitle: "كتاب الإيمان",
            page: 12,
            part: 1,
            attributedText: NSAttributedString(string: "هذا نص تجريبي للبحث الأول يوضح كيفية ظهور نتائج البحث.")
        ),
        SearchResultItem(
            archive: "1",
            tableName: "t1",
            bookId: 2,
            bookTitle: "صحيح البخاري",
            page: 45,
            part: 2,
            attributedText: NSAttributedString(string: "مثال آخر لنتيجة البحث يحتوي على بعض الكلمات المفتاحية.")
        ),
        SearchResultItem(
            archive: "1",
            tableName: "t1",
            bookId: 3,
            bookTitle: "فتح الباري",
            page: 108,
            part: 3,
            attributedText: NSAttributedString(string: "النص الثالث والأخير في المعاينة لتأكيد جودة التصميم والترتيب.")
        )
    ]

    return SearchResultsListView(results: items, onSelect: { _ in })
}
