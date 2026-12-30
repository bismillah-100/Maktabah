//
//  SearchResultsCollectionView.swift
//  Maktabah
//
//  Created by Ays on 10/12/26.
//

import SwiftUI

// MARK: - SwiftUI bridge

struct SearchResultsCollectionView: UIViewControllerRepresentable {
    let results: [SearchResultItem]
    let configuration: SearchResultsViewController.Configuration
    var safeAreaInsets: EdgeInsets = .init()
    let onSelect: (SearchResultItem) -> Void
    var onDelete: ((SearchResultItem) -> Void)?
    var onCopy: ((SearchResultItem) -> Void)?

    func makeUIViewController(context: Context) -> SearchResultsViewController {
        SearchResultsViewController()
    }

    func updateUIViewController(_ vc: SearchResultsViewController, context: Context) {
        vc.onSelect = onSelect
        vc.onDelete = onDelete
        vc.onCopy = onCopy
        vc.updateExternalSafeAreaInsets(
            UIEdgeInsets(
                top: safeAreaInsets.top,
                left: 0,
                bottom: safeAreaInsets.bottom,
                right: 0
            )
        )
        vc.update(results: results, configuration: configuration)
    }
}

// MARK: - View controller

final class SearchResultsViewController: UICollectionViewController, UICollectionViewDataSourcePrefetching {
    private var externalSafeAreaInsets: UIEdgeInsets = .zero
    private var isApplyingSafeAreaInsets = false

    struct Configuration: Equatable {
        var groupsByBook = true
        var keywords: [String] = []
        var mode: SearchMode = .phrase
        var nearDistance = 10
    }

    typealias SectionID = String
    typealias ItemID = String

    var onSelect: ((SearchResultItem) -> Void)?
    var onDelete: ((SearchResultItem) -> Void)?
    var onCopy: ((SearchResultItem) -> Void)?

    private var configuration = Configuration()
    private var currentResults: [SearchResultItem] = []
    private var itemsByID: [ItemID: SearchResultItem] = [:]
    private var sectionTitles: [SectionID: String] = [:]
    private var dataSource: UICollectionViewDiffableDataSource<SectionID, ItemID>!

    private var prefetchTasks: [ItemID: Task<Void, Never>] = [:]
    private var pendingReconfigureIDs: Set<ItemID> = []
    private var reconfigureScheduled = false

    init() {
        super.init(collectionViewLayout: UICollectionViewLayout())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        collectionView.backgroundColor = uiThemeBackground()
        collectionView.contentInsetAdjustmentBehavior = .automatic
        collectionView.prefetchDataSource = self
        collectionView.semanticContentAttribute = .forceRightToLeft
        collectionView.traitOverrides.layoutDirection = .rightToLeft
        configureDataSource()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        syncContentScrollViewRegistration(active: parent != nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        syncContentScrollViewRegistration(active: true)
        applyMissingSafeAreaInsetsIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        syncContentScrollViewRegistration(active: false)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        applyMissingSafeAreaInsetsIfNeeded()
    }

    func updateExternalSafeAreaInsets(_ insets: UIEdgeInsets) {
        guard externalSafeAreaInsets != insets else { return }
        externalSafeAreaInsets = insets
        applyMissingSafeAreaInsetsIfNeeded()
    }

    private func applyMissingSafeAreaInsetsIfNeeded() {
        guard !isApplyingSafeAreaInsets, view.window != nil else { return }
        isApplyingSafeAreaInsets = true
        defer { isApplyingSafeAreaInsets = false }

        let baseTop = view.safeAreaInsets.top - additionalSafeAreaInsets.top
        let baseBottom = view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom
        let needed = UIEdgeInsets(
            top: max(0, externalSafeAreaInsets.top - baseTop),
            left: 0,
            bottom: max(0, externalSafeAreaInsets.bottom - baseBottom),
            right: 0
        )
        if additionalSafeAreaInsets != needed {
            additionalSafeAreaInsets = needed
        }
    }

    private func syncContentScrollViewRegistration(active: Bool) {
        guard let host = navigationController?.topViewController ?? parent,
              host !== self
        else { return }

        if active {
            host.setContentScrollView(collectionView, for: [.top, .bottom])
        } else if host.contentScrollView(for: .top) === collectionView {
            host.setContentScrollView(nil, for: [.top, .bottom])
        }
    }

    private func uiThemeBackground() -> UIColor {
        SettingsViewModel.shared.useDefaultTheme ? .systemGroupedBackground : .appBackground
    }

    // MARK: Update

    func update(results: [SearchResultItem], configuration newConfig: Configuration) {
        loadViewIfNeeded()

        let layoutChanged = configuration.groupsByBook != newConfig.groupsByBook
        let configChanged = configuration != newConfig

        // Fast-path: hanya item baru yang ditambahkan di akhir
        if !layoutChanged, !configChanged, isAppendOnly(newResults: results) {
            appendNewResults(Array(results[currentResults.count...]))
            currentResults = results
            return
        }

        let resultsChanged = !hasSameItems(results, currentResults)
        guard layoutChanged || configChanged || resultsChanged else { return }

        configuration = newConfig
        if layoutChanged {
            collectionView.collectionViewLayout.invalidateLayout()
        }

        if resultsChanged || layoutChanged {
            rebuildSnapshot(with: results)
        } else if configChanged {
            var snapshot = dataSource.snapshot()
            let visibleIDs = collectionView.indexPathsForVisibleItems.compactMap {
                dataSource.itemIdentifier(for: $0)
            }
            if !visibleIDs.isEmpty {
                snapshot.reconfigureItems(visibleIDs)
                dataSource.apply(snapshot, animatingDifferences: false)
            }
        }
    }

    private func rebuildSnapshot(with results: [SearchResultItem]) {
        cancelAllPrefetches()
        currentResults = results

        var seen = Set<ItemID>(minimumCapacity: results.count)
        var unique: [SearchResultItem] = []
        unique.reserveCapacity(results.count)
        itemsByID.removeAll(keepingCapacity: true)

        for item in results where seen.insert(item.id).inserted {
            unique.append(item)
            itemsByID[item.id] = item
        }

        let groups = unique.groupedPreservingOrder {
            configuration.groupsByBook ? $0.tableName : ""
        }

        var snapshot = NSDiffableDataSourceSnapshot<SectionID, ItemID>()
        snapshot.appendSections(groups.map(\.key))
        sectionTitles.removeAll(keepingCapacity: true)

        for group in groups {
            snapshot.appendItems(group.elements.map(\.id), toSection: group.key)
            if configuration.groupsByBook {
                sectionTitles[group.key] = group.elements.first?.bookTitle
            }
        }

        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func isAppendOnly(newResults: [SearchResultItem]) -> Bool {
        !currentResults.isEmpty
            && newResults.count > currentResults.count
            && newResults.starts(with: currentResults)
    }

    private func appendNewResults(_ newItems: [SearchResultItem]) {
        var snapshot = dataSource.snapshot()
        let groups = newItems.groupedPreservingOrder {
            configuration.groupsByBook ? $0.tableName : ""
        }

        for group in groups {
            let freshItems = group.elements.filter { itemsByID[$0.id] == nil }
            guard !freshItems.isEmpty else { continue }

            if snapshot.indexOfSection(group.key) == nil {
                snapshot.appendSections([group.key])
                if configuration.groupsByBook {
                    sectionTitles[group.key] = freshItems.first?.bookTitle
                }
            }

            for item in freshItems {
                itemsByID[item.id] = item
            }
            snapshot.appendItems(freshItems.map(\.id), toSection: group.key)
        }

        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func hasSameItems(_ lhs: [SearchResultItem], _ rhs: [SearchResultItem]) -> Bool {
        lhs.elementsEqual(rhs) { $0 == $1 && $0.bookTitle == $1.bookTitle }
    }

    // MARK: Layout

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] _, environment in
            var list = UICollectionLayoutListConfiguration(appearance: .plain)
            list.showsSeparators = true
            list.backgroundColor = self?.uiThemeBackground()
            list.headerMode = self?.configuration.groupsByBook == true ? .supplementary : .none
            list.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.makeSwipeConfiguration(
                    at: indexPath,
                    style: .normal,
                    title: String(localized: "Copy"),
                    systemImage: "doc.on.doc",
                    backgroundColor: .header
                ) { item in
                    let resolved = item.resolvedForCopy()
                    resolved.copyToClipboard()
                    self?.onCopy?(resolved)
                }
            }
            list.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                guard let self, let onDelete else { return nil }
                return makeSwipeConfiguration(
                    at: indexPath,
                    style: .destructive,
                    title: String(localized: "Delete"),
                    systemImage: "trash",
                    handler: onDelete
                )
            }
            return .list(using: list, layoutEnvironment: environment)
        }
    }

    private func item(at indexPath: IndexPath) -> SearchResultItem? {
        guard let itemID = dataSource?.itemIdentifier(for: indexPath) else { return nil }
        return itemsByID[itemID]
    }

    private func makeSwipeConfiguration(
        at indexPath: IndexPath,
        style: UIContextualAction.Style,
        title: String,
        systemImage: String,
        backgroundColor: UIColor? = nil,
        handler: @escaping (SearchResultItem) -> Void
    ) -> UISwipeActionsConfiguration? {
        guard let item = item(at: indexPath) else { return nil }

        let action = UIContextualAction(style: style, title: title) { _, _, completion in
            handler(item)
            completion(true)
        }
        action.image = UIImage(systemName: systemImage)
        if let backgroundColor {
            action.backgroundColor = backgroundColor
        }

        return UISwipeActionsConfiguration(actions: [action])
    }

    // MARK: Data Source

    private func configureDataSource() {
        let rowBg: Color = SettingsViewModel.shared.useDefaultTheme
            ? Color(uiColor: .systemGroupedBackground) : .appBackground

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, ItemID> {
            [weak self] cell, _, itemID in
            guard let self, let item = itemsByID[itemID] else { return }
            let config = configuration
            let cached = SearchHitResolver.shared.cachedHit(for: item)
            cell.contentConfiguration = UIHostingConfiguration {
                SearchResultRow(
                    item: item,
                    showsBookTitle: false,
                    keywords: config.keywords,
                    mode: config.mode,
                    nearDistance: config.nearDistance,
                    autoResolve: false,
                    cachedHit: cached
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(rowBg)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            guard let self,
                  let sectionID = dataSource.sectionIdentifier(for: indexPath.section)
            else { return }
            let title = sectionTitles[sectionID] ?? ""

            var content = header.defaultContentConfiguration()
            content.text = title
            content.textProperties.font = .init(name: ArabicFont.kfgqpcUthmanTahaNaskh.rawValue, size: 18) ??
                .preferredFont(forTextStyle: .body)
            content.textProperties.color = .label
            content.textProperties.alignment = .natural
            content.textProperties.numberOfLines = 1

            if #unavailable(iOS 26) {
                var bg = UIBackgroundConfiguration.listHeader()
                bg.backgroundColor = .appBackground
                header.backgroundConfiguration = bg
            }

            header.semanticContentAttribute = .forceRightToLeft
            header.contentConfiguration = content
        }

        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) {
            collectionView, indexPath, itemID in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: itemID)
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    // MARK: Prefetch & Snippet Resolution

    override func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if let itemID = dataSource.itemIdentifier(for: indexPath) {
            let isScrolling = collectionView.isDragging || collectionView.isDecelerating
            resolveIfNeeded(itemID: itemID, delayMs: isScrolling ? 50 : 0)
        }
    }

    override func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if let itemID = dataSource.itemIdentifier(for: indexPath) {
            prefetchTasks.removeValue(forKey: itemID)?.cancel()
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let itemID = dataSource.itemIdentifier(for: indexPath) {
                resolveIfNeeded(itemID: itemID, delayMs: 50)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            if let itemID = dataSource.itemIdentifier(for: indexPath) {
                prefetchTasks.removeValue(forKey: itemID)?.cancel()
            }
        }
    }

    private func resolveIfNeeded(itemID: ItemID, delayMs: Int) {
        guard let item = itemsByID[itemID],
              !item.hasResolvedSnippet,
              SearchHitResolver.shared.cachedHit(for: item) == nil,
              prefetchTasks[itemID] == nil,
              !configuration.keywords.isEmpty
        else { return }

        let config = configuration
        prefetchTasks[itemID] = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
            }
            await SearchHitResolver.shared.resolveHit(
                for: item,
                keywords: config.keywords,
                mode: config.mode,
                nearDistance: config.nearDistance
            )
            guard let self, !Task.isCancelled else { return }
            prefetchTasks.removeValue(forKey: itemID)
            enqueueReconfigure(itemID: itemID)
        }
    }

    private func enqueueReconfigure(itemID: ItemID) {
        pendingReconfigureIDs.insert(itemID)
        guard !reconfigureScheduled else { return }
        reconfigureScheduled = true

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self else { return }
            reconfigureScheduled = false
            let ids = pendingReconfigureIDs
            pendingReconfigureIDs.removeAll(keepingCapacity: true)

            var snapshot = dataSource.snapshot()
            let validIDs = ids.filter { snapshot.indexOfItem($0) != nil }
            guard !validIDs.isEmpty else { return }
            snapshot.reconfigureItems(Array(validIDs))
            await dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func cancelAllPrefetches() {
        for task in prefetchTasks.values {
            task.cancel()
        }
        prefetchTasks.removeAll(keepingCapacity: true)
        pendingReconfigureIDs.removeAll(keepingCapacity: true)
    }

    // MARK: Selection

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        if let item = item(at: indexPath) {
            onSelect?(item)
        }
    }
}
