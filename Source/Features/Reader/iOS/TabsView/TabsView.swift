//
//  TabsView.swift
//  Maktabah
//
//  Created by Ays on 29/12/26.
//

import SwiftUI

struct TabsView: UIViewRepresentable {
    let bManager: iOSNavigationManager
    let tabs: [iOSNavigationManager.ReaderTab]
    let activeTabId: UUID?
    let savedScrollPositionId: UUID?
    let savedScrollAnchor: UnitPoint
    let onRememberPosition: (UUID?, UnitPoint) -> Void
    let onSelect: (UUID) -> Void
    let onClose: (UUID) -> Void

    var onShowAll: ((UIView) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> TabContainer {
        let view = TabContainer()
        let coordinator = context.coordinator
        view.onRememberPosition = { id, anchor in
            coordinator.parent.onRememberPosition(id, anchor)
        }
        view.onShowAll = { source in
            coordinator.showAllTabs(from: source)
        }
        view.onSelect = { id in
            coordinator.parent.onSelect(id)
        }
        view.onClose = { id in
            coordinator.parent.onClose(id)
        }
        return view
    }

    func updateUIView(_ uiView: TabContainer, context: Context) {
        context.coordinator.parent = self
        uiView.update(
            tabs: tabs,
            activeTabId: activeTabId,
            savedScrollPositionId: savedScrollPositionId,
            savedScrollAnchor: savedScrollAnchor
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: TabContainer,
        context: Context
    ) -> CGSize? {
        let fitting = uiView.preferredContentWidth()
        return CGSize(
            width: min(proposal.width ?? fitting, fitting),
            height: proposal.height ?? 44
        )
    }

    @MainActor
    final class Coordinator {
        var parent: TabsView
        private weak var popover: UIViewController?

        init(parent: TabsView) {
            self.parent = parent
        }

        func showAllTabs(from source: UIView) {
            var responder: UIResponder? = source
            while let current = responder, !(current is UIViewController) {
                responder = current.next
            }
            guard let presenter = responder as? UIViewController,
                  presenter.presentedViewController == nil else { return }

            let bManager = parent.bManager
            let isPresented = Binding<Bool>(
                get: { true },
                set: { [weak self] value in
                    if !value { self?.popover?.dismiss(animated: true) }
                }
            )

            let host = UIHostingController(
                rootView: iOSReaderTabsPopoverView(bManager: bManager, isPresented: isPresented)
                    .environment(bManager)
                    .themeTint()
            )
            host.modalPresentationStyle = .popover
            host.preferredContentSize = CGSize(width: 400, height: 420)
            host.popoverPresentationController?.sourceView = source
            host.popoverPresentationController?.sourceRect = source.bounds
            // di layar sempit otomatis menjadi sheet
            host.popoverPresentationController?.adaptiveSheetPresentationController.detents = [.medium(), .large()]

            popover = host
            presenter.present(host, animated: true)
        }
    }
}
