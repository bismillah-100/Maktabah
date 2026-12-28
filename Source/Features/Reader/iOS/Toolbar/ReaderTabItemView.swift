//
//  ReaderTabItemView.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 28/05/26.
//

import SwiftUI

struct ReaderTabsView: View {
    @Environment(iOSNavigationManager.self) var bManager

    var body: some View {
        tabStrip
            .environment(\.layoutDirection, .rightToLeft)
            .frame(minHeight: 44)
            .background(Color(.systemBackground).opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 30))
    }

    private var tabStrip: some View {
        TabsView(
            bManager: bManager,
            tabs: bManager.openTabs,
            activeTabId: bManager.activeTabId,
            savedScrollPositionId: bManager.tabStripScrollPositionId,
            savedScrollAnchor: bManager.tabStripScrollAnchor,
            onRememberPosition: { id, anchor in
                bManager.tabStripScrollPositionId = id
                bManager.tabStripScrollAnchor = anchor
            },
            onSelect: { id in
                bManager.selectTab(id: id)
            },
            onClose: { id in
                bManager.closeTab(id: id)
            }
        )
    }
}

// MARK: - UIViewRepresentable Wrapper



#Preview {
    let bManager = iOSNavigationManager()
    let mockBook1 = BooksData(id: 1, book: "صحيح البخاري", archive: 0, muallif: 1)
    let mockBook2 = BooksData(id: 2, book: "صحيح المسلم", archive: 0, muallif: 2)

    let mockViewModel1 = ReaderViewModel(book: mockBook1)
    let mockViewModel2 = ReaderViewModel(book: mockBook2)

    let mockTab1 = iOSNavigationManager.ReaderTab(id: UUID(), book: mockBook1, initialContentId: nil, viewModel: mockViewModel1)
    let mockTab2 = iOSNavigationManager.ReaderTab(id: UUID(), book: mockBook2, initialContentId: nil, viewModel: mockViewModel2)

    bManager.openTabs = [mockTab1, mockTab2]
    bManager.activeTabId = mockTab1.id

    return ReaderTabsView()
        .environment(bManager)
        .padding()
}
