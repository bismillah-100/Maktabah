//
//  iOSReaderTabsPopoverView.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 28/05/26.
//

import SwiftUI

struct iOSReaderTabsPopoverView: View {
    var bManager: iOSNavigationManager
    @Binding var isPresented: Bool

    @State private var highlightedTabId: UUID?
    private let cardHeight: CGFloat = 50

    private var currentTabId: UUID? {
        highlightedTabId ?? bManager.activeTabId
    }

    var body: some View {
        NavigationStack {
            ThemeList(bManager.openTabs, id: \.id) { tab in
                Button(action: {
                    if tab.id != bManager.activeTabId {
                        bManager.selectTab(id: tab.id)
                    }
                    isPresented = false
                }) {
                    HStack(spacing: 8) {
                        if currentTabId == tab.id {
                            Circle()
                                .fill(
                                    Color(
                                        uiColor: .systemGreen.adjustBrightness(
                                            to: 0.75
                                        )
                                    )
                                )
                                .frame(width: 10, height: 10)
                        }
                        Text(tab.book.book)
                            .font(ReaderViewModel.kfgqpcTitle)
                            .lineLimit(1)
                            .foregroundColor(
                                currentTabId == tab.id
                                    ? .accentColor : .primary
                            )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: cardHeight)
                    .padding(.horizontal, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 30)
                            .fill(Color.appCellBackground)
                            .shadow(color: Color.black.opacity(0.03), radius: 4, x: 0, y: 2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 30)
                            .stroke(Color(.secondarySystemFill), lineWidth: 0.3)
                    )
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .swipeActions(content: {
                    Button(role: .destructive) {
                        withAnimation {
                            bManager.closeTab(id: tab.id)
                            if bManager.openTabs.isEmpty {
                                isPresented = false
                            } else if tab.id == highlightedTabId {
                                highlightedTabId = bManager.activeTabId
                            }
                        }
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .tint(.red)
                })
            }
            .navigationTitle("Opened Books")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.layoutDirection, .rightToLeft)
            .animation(.easeInOut(duration: 0.3), value: bManager.openTabs)
            .onAppear {
                highlightedTabId = bManager.activeTabId
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        isPresented = false
                    }
                }

                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) {
                        withAnimation {
                            bManager.closeAllTabs()
                            isPresented = false
                        }
                    } label: {
                        Label(.closeAll, systemImage: "rectangle.stack.badge.minus")
                    }
                    .tint(.red)
                    .disabled(bManager.openTabs.isEmpty)
                }
            }
        }
    }
}

#Preview {
    let mockBook = BooksData(
        id: 1,
        book: "صحيح البخاري",
        archive: 0,
        muallif: 1
    )

    let mockBook1 = BooksData(
        id: 1,
        book: "صحيح المسلم",
        archive: 0,
        muallif: 1
    )

    let mockViewModel = ReaderViewModel(book: mockBook)

    let mockViewModel1 = ReaderViewModel(book: mockBook1)

    let mockTab = iOSNavigationManager.ReaderTab(
        id: UUID(),
        book: mockBook,
        initialContentId: nil,
        viewModel: mockViewModel
    )

    let mockTab1 = iOSNavigationManager.ReaderTab(
        id: UUID(),
        book: mockBook1,
        initialContentId: nil,
        viewModel: mockViewModel1
    )

    let manager = iOSNavigationManager()
    manager.openTabs = [mockTab, mockTab1]
    manager.activeTabId = mockTab.id

    return iOSReaderTabsPopoverView(bManager: manager, isPresented: .constant(true))
        .environment(manager)
}
