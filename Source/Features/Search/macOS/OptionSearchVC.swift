//
//  OptionSearchVC.swift
//  maktab
//
//  Created by MacBook on 03/12/25.
//

@preconcurrency import Combine
import OSLog
import SwiftUI

@MainActor
class OptionSearchVC: NSViewController {
    @IBOutlet weak var tableView: NSTableView!
    @IBOutlet weak var stackView: NSStackView!
    @IBOutlet weak var progressTable: NSProgressIndicator!
    @IBOutlet weak var searchField: DSFSearchField!
    @IBOutlet weak var startButton: NSButton!
    @IBOutlet weak var stopButton: NSButton!
    @IBOutlet weak var optionsSegment: NSSegmentedControl!
    @IBOutlet weak var helpButton: NSButton!
    @IBOutlet weak var cleanUpButton: NSButton!
    @IBOutlet weak var ismKitabColumn: NSTableColumn!
    @IBOutlet weak var displayResults: NSButton!
    @IBOutlet weak var insertNewResults: NSButton!

    private static let groupHeaderCellIdentifier = NSUserInterfaceItemIdentifier("SearchGroupHeaderCell")
    private static let contentCellIdentifier = NSUserInterfaceItemIdentifier("SearchContentCell")

    /// Menu Item Copy
    lazy var copyMenuItem: NSMenuItem = {
        let item = NSMenuItem()
        item.title = String(localized: "Copy")
        item.action = #selector(copy(_:))
        item.target = self
        return item
    }()

    /// Menu Item Delete (baris terpilih atau seluruh grup kitab)
    lazy var deleteMenuItem: NSMenuItem = {
        let item = NSMenuItem()
        item.title = String(localized: "Delete")
        item.action = #selector(deleteClickedRows(_:))
        item.target = self
        return item
    }()

    lazy var viewModel: SearchViewModel = .init()

    var results: [SearchResultItem] {
        viewModel.results
    }

    var searchText: String = .init() {
        didSet {
            viewModel.query = searchText
        }
    }

    weak var delegate: LibraryDelegate?
    weak var itemDelegate: OptionSearchDelegate?
    weak var libraryViewManager: LibraryViewManager?

    var bkId: String = "" {
        didSet {
            viewModel.targetBookId = bkId
            updateGroupingVisibility()
        }
    }

    var onSelectedItem: (@MainActor (Int, String, SearchMode, String) -> Void)?
    var onCleanUp: (@MainActor () -> Void)?

    var compactConfigured: Bool = false

    private enum ResolutionTarget {
        case chapter
        case snippet
    }

    private final class CellTaskBox {
        let task: Task<Void, Never>

        init(_ task: Task<Void, Never>) {
            self.task = task
        }
    }

    private final class DisplayLinkTarget {
        private let handler: (CADisplayLink) -> Void

        init(handler: @escaping (CADisplayLink) -> Void) {
            self.handler = handler
        }

        @objc func tick(_ link: CADisplayLink) {
            handler(link)
        }
    }
    private var titleUpdateDisplayLink: CADisplayLink?
    private lazy var defaultChapterTitle = String(localized: "Chapter")

    private var tableModel = SearchTableModel()
    private var cancellables = Set<AnyCancellable>()
    private var lifecycleSubscription: LifecycleSubscription?
    private var resultsLoadingTask: Task<Void, Never>?
    private let cellTasks = NSMapTable<NSTableCellView, CellTaskBox>.weakToStrongObjects()
    private var migrationButton: NSView?
    private var nearDistanceField: NSTextField?
    private var nearDistanceWidthConstraint: NSLayoutConstraint?

    private func cancelAllCellTasks() {
        if let enumerator = cellTasks.objectEnumerator() {
            while let box = enumerator.nextObject() as? CellTaskBox {
                box.task.cancel()
            }
        }
        cellTasks.removeAllObjects()
    }

    private func cancelCellTask(for cell: NSTableCellView) {
        cellTasks.object(forKey: cell)?.task.cancel()
        cellTasks.removeObject(forKey: cell)
    }

    private func updateGroupingVisibility() {
        let shouldShow = bkId.isEmpty && !compactConfigured
        guard tableModel.showsGroupHeaders != shouldShow else { return }
        tableModel.showsGroupHeaders = shouldShow
        if !viewModel.results.isEmpty {
            cancelAllCellTasks()
            tableModel.rebuild(from: viewModel.results)
            tableView?.reloadData()
        }
        updateChapterColumnTitleForVisibleTopRow()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupTableView()
        updateGroupingVisibility()
        resetProgressBar()
        searchField.focusRingType = .none
        searchField.recentsAutosaveName = "SearchInSelectedBooks"
        searchField.delegate = self
        tableView.userInterfaceLayoutDirection = .leftToRight
        ReusableFunc.setupSearchField(searchField)
        if #available(macOS 26.0, *) {
            progressTable.controlSize = .small
            optionsSegment.borderShape = .capsule
            let btn = [
                cleanUpButton, startButton, stopButton, insertNewResults,
                displayResults,
            ]
            for button in btn {
                button?.borderShape = .capsule
            }
        } else {
            progressTable.controlSize = .regular
            // Fallback on earlier versions
        }

        let menu = NSMenu()
        menu.addItem(copyMenuItem)
        menu.addItem(deleteMenuItem)
        menu.delegate = self
        tableView.menu = menu

        tableView.allowsMultipleSelection = true

        bindViewModelPublishers()
        setupNearDistanceControl()
        observeBookLifecycle()
    }

    private func observeBookLifecycle() {
        lifecycleSubscription = BookLifecycleBus.shared.subscribe(phase: .presentation) { [weak self] event in
            self?.handleBookLifecycleEvent(event)
        }
    }

    private func handleBookLifecycleEvent(_ event: BookLifecycleEvent) {
        switch event {
        case let .idChanged(oldId, newId, _, _):
            let oldPrefixed = BookTableName.prefixedTableName(from: String(oldId))
            if bkId == oldPrefixed {
                bkId = BookTableName.prefixedTableName(from: String(newId))
            } else if bkId == String(oldId) {
                bkId = String(newId)
            }

        case .libraryFolderChanged, .bundledDataCleaned:
            cleanUpState()
            migrationButton?.removeFromSuperview()
            migrationButton = nil
            setupMigrationButtonIfNeeded()

        case .deleted, .updated, .integrated:
            break
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if viewModel.state == .loaded { return }
        setupUI()
    }

    private func setupMigrationButtonIfNeeded() {
        let ftsManager = FtsMigrationManager.shared
        ftsManager.checkNeedsMigration()

        let isHidden = UserDefaults.standard.bool(forKey: "hideFtsMigrationBannerv5")
        guard let stackView = optionsSegment.superview as? NSStackView,
              ftsManager.needsMigration,
              migrationButton == nil,
              !isHidden
        else { return }

        let targetArchiveId: Int? = !bkId.isEmpty
            ? Int(bkId).flatMap { try? DatabaseManager.shared.fetchBook(byId: $0) }?.archive
            : nil

        if let targetArchiveId, !ftsManager.doesArchiveNeedAction(targetArchiveId) {
            return
        }

        let isOptimizeOnly: Bool = if let targetArchiveId {
            ftsManager.isArchiveOptimizationOnly(targetArchiveId)
        } else {
            ftsManager.isOptimizationOnly
        }

        let title: String = if isOptimizeOnly {
            bkId.isEmpty
                ? String(localized: "Optimize Index")
                : String(localized: .ftsOptimizationAvailableBook)
        } else {
            bkId.isEmpty
                ? String(localized: .updateIndex)
                : String(localized: .ftsMigrationAvailableBook)
        }

        let segmentedControl = NSSegmentedControl()
        segmentedControl.segmentCount = 2
        segmentedControl.trackingMode = .selectAny

        segmentedControl.setLabel(title, forSegment: 0)

        if let menuImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil) {
            segmentedControl.setImage(menuImage, forSegment: 1)
        }

        segmentedControl.setWidth(30, forSegment: 1)

        segmentedControl.target = self
        segmentedControl.action = #selector(migrationSegmentClicked(_:))

        stackView.insertArrangedSubview(segmentedControl, at: 0)
        migrationButton = segmentedControl
    }

    @objc private func migrationSegmentClicked(_ sender: NSSegmentedControl) {
        if sender.isSelected(forSegment: 0) {
            sender.setSelected(false, forSegment: 0)
            startMigration(sender)
        }

        if sender.isSelected(forSegment: 1) {
            sender.setSelected(false, forSegment: 1)
            showMigrationOptions(sender)
        }
    }

    @objc private func showMigrationOptions(_ sender: NSView) {
        let menu = NSMenu()
        let hideItem = NSMenuItem(title: String(localized: .ftsMigrationHideBannerBtn), action: #selector(hideMigrationBanner), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)

        let point = NSPoint(x: sender.bounds.minX, y: sender.bounds.maxY)
        menu.popUp(positioning: nil, at: point, in: sender)
    }

    @objc private func hideMigrationBanner() {
        UserDefaults.standard.set(true, forKey: "hideFtsMigrationBannerv5")
        migrationButton?.isHidden = true
        migrationButton?.removeFromSuperview()
        migrationButton = nil

        ReusableFunc.showAlert(
            title: String(localized: .ftsMigrationAlertTitle),
            message: String(localized: .ftsMigrationAlertMessage),
            style: .informational
        )
    }

    @objc private func startMigration(_ sender: NSView) {
        let archiveId: Int? = !bkId.isEmpty
            ? Int(bkId).flatMap { try? DatabaseManager.shared.fetchBook(byId: $0) }?.archive
            : nil

        SettingsActions.showFtsMigrationModal(archiveId: archiveId) { [weak self] in
            self?.migrationButton?.isHidden = true
            self?.migrationButton?.removeFromSuperview()
            self?.migrationButton = nil
        }
    }

    private func setupUI() {
        setupIndeterminateProgress()
        Task { [weak self] in
            guard let self else { return }
            await viewModel.loadLibraryDataForDisplay(libraryViewManager: libraryViewManager) { [weak self] in
                self?.resetIndeterminateProgress(true)
                self?.setupMigrationButtonIfNeeded()
            }
        }
    }

    func compactButton() {
        if compactConfigured { return }
        guard let stackView = optionsSegment
            .superview as? NSStackView
        else { return }

        stackView.spacing = 4
        helpButton.isHidden = true
        searchField.placeholderString = "searchInThisBook".localized
        compactConfigured = true
        updateGroupingVisibility()
        tableView.sizeToFit()
    }

    private func bindViewModelPublishers() {
        bindSearchLifecyclePublishers()
        bindSearchProgressPublishers()

        viewModel.onStateChanged = { [weak self] state in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let loaded = state == .loaded
                loaded
                    ? resetIndeterminateProgress(loaded)
                    : setupUI()
            }
        }
    }

    private func bindSearchLifecyclePublishers() {
        viewModel.searchDidInitialize
            .receive(on: DispatchQueue.main)
            .sink { [weak self] total in
                guard let self else { return }
                updateStartButton(systemSymbolName: "pause.fill", state: .on)

                resetIndeterminateProgress(false)
                progressTable.maxValue = max(Double(total), 1)
                progressTable.doubleValue = 0
                progressTable.isHidden = false

                cancelAllCellTasks()
                tableModel.reset()
                tableView.reloadData()
                tableView.sortDescriptors.removeAll()
                updateChapterColumnTitleForVisibleTopRow()
            }
            .store(in: &cancellables)

        viewModel.searchDidComplete
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                updateStartButton(state: .off)
                resetProgressBar()
            }
            .store(in: &cancellables)

        viewModel.searchNeedsReload
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                cancelAllCellTasks()
                tableModel.rebuild(from: viewModel.results)
                tableView.reloadData()
                updateChapterColumnTitleForVisibleTopRow()
            }
            .store(in: &cancellables)
    }

    private func bindSearchProgressPublishers() {
        viewModel.searchDidReceiveResult
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                appendUnprojectedResults()
            }
            .store(in: &cancellables)

        viewModel.searchProgressDidUpdate
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress in
                guard let self else { return }
                progressTable.maxValue = Double(progress.total)
                progressTable.doubleValue = Double(progress.completed)
            }
            .store(in: &cancellables)

        viewModel.rowProgressDidUpdate
            .receive(on: RunLoop.main)
            .sink { [weak self] progress in
                guard let self else { return }
                if viewModel.totalTables <= 1, progress.total > 0 {
                    progressTable.maxValue = Double(progress.total)
                    progressTable.doubleValue = Double(progress.completed)
                }
            }
            .store(in: &cancellables)
    }

    private func appendUnprojectedResults() {
        let prevCount = tableModel.projectedResultCount
        let newCount = viewModel.results.count
        guard newCount > prevCount else { return }

        let insertedRange = tableModel.append(viewModel.results[prevCount ..< newCount])
        if !insertedRange.isEmpty {
            tableView.insertRows(at: IndexSet(insertedRange))
            updateChapterColumnTitleForVisibleTopRow()
        }
    }

    private func setupTableView() {
        tableView.delegate = self
        tableView.dataSource = self
        tableView.target = self
        tableView.floatsGroupRows = false
        tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("Content"))?.sortDescriptorPrototype = nil
        ismKitabColumn?.title = String(localized: "Chapter")
        ismKitabColumn?.sortDescriptorPrototype = nil
        ReusableFunc.registerNib(
            tableView: tableView,
            nibName: .resultNib,
            cellIdentifier: .resultAndOutlineChild
        )

        if let clipView = tableView.enclosingScrollView?.contentView {
            clipView.postsBoundsChangedNotifications = true
            NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: clipView)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.scheduleChapterColumnTitleUpdate()
                    }
                }
                .store(in: &cancellables)
        }
    }

    private func scheduleChapterColumnTitleUpdate() {
        guard isViewLoaded else { return }

        if titleUpdateDisplayLink == nil {
            let target = DisplayLinkTarget { [weak self] link in
                guard let self else {
                    link.invalidate()
                    return
                }
                link.isPaused = true
                updateChapterColumnTitleForVisibleTopRow()
            }

            let link = view.displayLink(target: target, selector: #selector(DisplayLinkTarget.tick(_:)))
            link.add(to: .main, forMode: .common)
            titleUpdateDisplayLink = link
        }

        titleUpdateDisplayLink?.isPaused = false
    }

    private func updateChapterColumnTitleForVisibleTopRow() {
        guard isViewLoaded, let ismKitabColumn else { return }
        guard tableModel.showsGroupHeaders, !tableModel.isEmpty else {
            if ismKitabColumn.title != defaultChapterTitle {
                ismKitabColumn.title = defaultChapterTitle
                tableView.headerView?.needsDisplay = true
            }
            return
        }

        let topY: CGFloat = if let clipView = tableView.enclosingScrollView?.contentView {
            max(0, clipView.documentVisibleRect.minY + clipView.contentInsets.top + 2)
        } else {
            max(0, tableView.visibleRect.minY + 2)
        }

        let detectedRow = tableView.row(at: CGPoint(x: 0, y: topY))
        let topRow = detectedRow >= 0 ? detectedRow : 0
        let newTitle: String = switch tableModel.row(at: topRow) {
        case let .groupHeader(_, bookTitle):
            bookTitle
        case let .result(item):
            item.bookTitle
        case nil:
            defaultChapterTitle
        }

        if ismKitabColumn.title != newTitle {
            ismKitabColumn.title = newTitle
            tableView.headerView?.needsDisplay = true
        }
    }

    @IBAction func saveResults(_ sender: NSButton) {
        let sr = ResultWriter()
        sr.query = searchField.stringValue
        sr.searchMode = viewModel.searchMode
        sr.searchViewModel = viewModel
        let popover = NSPopover()
        popover.contentViewController = sr
        popover.behavior = .semitransient
        popover.show(
            relativeTo: sender.bounds,
            of: sender,
            preferredEdge: .minY
        )
        sr.results = results
    }

    @IBAction func cleanUp(_ sender: Any) {
        stopSearch(sender)
        cancelAllCellTasks()
        viewModel.clearResults()
        tableModel.reset()
        searchField.stringValue = ""
        searchText = ""
        tableView.reloadData()
        tableView.sortDescriptors.removeAll()
        updateChapterColumnTitleForVisibleTopRow()
        onCleanUp?()
        if !bkId.isEmpty {
            libraryViewManager = nil
        }
    }

    @IBAction func displayBookmark(_ sender: Any?) {
        let bm = SavedResults()
        bm.delegate = self
        let window = NSWindow(contentViewController: bm)
        window.setFrameAutosaveName("searchResultsSheetWindowFrame")
        window.isReleasedWhenClosed = false
        view.window?.beginSheet(window)
    }

    @MainActor
    func updateStartButton(
        systemSymbolName: String = "play.fill",
        state: NSControl.StateValue
    ) {
        startButton.image = NSImage(
            systemSymbolName: systemSymbolName,
            accessibilityDescription: .none
        )
        startButton.state = state
    }

    private func startSearchEngine() {
        if let lvm = libraryViewManager {
            viewModel.setSelectedBooks(lvm.viewModel.selectedBookIds)
        } else if !bkId.isEmpty {
            viewModel.setTargetBook(bkId)
        }
        Task { await viewModel.startSearch() }
    }

    func resetProgressBar() {
        progressTable.stopAnimation(nil)
        progressTable.isIndeterminate = false
        progressTable.isHidden = true
        progressTable.doubleValue = 0
    }

    func setupIndeterminateProgress() {
        progressTable.isIndeterminate = true
        progressTable.startAnimation(nil)
        progressTable.isHidden = false
    }

    func resetIndeterminateProgress(_ hide: Bool) {
        progressTable.stopAnimation(nil)
        progressTable.isHidden = hide
        progressTable.isIndeterminate = false
    }

    @IBAction func startSearch(_ sender: Any) {
        if searchText.isEmpty || (compactConfigured && bkId.isEmpty) { return }
        ReusableFunc.updateBuiltInRecents(with: searchText, in: searchField)

        let isPaused = viewModel.isPaused
        let isRunning = viewModel.isSearching

        if !isRunning, !isPaused {
            resetIndeterminateProgress(false)
        }

        startSearchEngine()

        if isPaused {
            updateStartButton(systemSymbolName: "pause.fill", state: .on)
        } else {
            updateStartButton(state: .on)
        }
    }

    @IBAction func stopSearch(_ sender: Any?) {
        viewModel.stopSearch()
        updateStartButton(state: .off)
        resetProgressBar()
        resultsLoadingTask?.cancel()
        resultsLoadingTask = nil
        cancelAllCellTasks()
    }

    private func setupNearDistanceControl() {
        guard let stackView = optionsSegment.superview as? NSStackView else { return }

        let field = NSTextField(string: "\(viewModel.nearDistance)")
        field.focusRingType = .none
        field.placeholderString = String(localized: "nearDistancePlaceholder")
        field.font = NSFont.systemFont(ofSize: 11)
        field.alignment = .center
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.isHidden = true
        field.translatesAutoresizingMaskIntoConstraints = false

        let widthConstraint = field.widthAnchor.constraint(
            equalToConstant: viewModel.searchMode != .near ? 0 : 45
        )
        widthConstraint.isActive = true
        nearDistanceWidthConstraint = widthConstraint

        field.target = self
        field.action = #selector(distanceFieldChanged(_:))

        if let index = stackView.arrangedSubviews.firstIndex(of: optionsSegment) {
            stackView.insertArrangedSubview(field, at: index + 1)
        } else {
            stackView.addArrangedSubview(field)
        }
        nearDistanceField = field
    }

    @objc private func distanceFieldChanged(_ sender: NSTextField) {
        if let val = Int(sender.stringValue), val > 0 {
            viewModel.nearDistance = val
        } else {
            sender.stringValue = "\(viewModel.nearDistance)"
        }
    }

    @IBAction func optionsSegmentDidCange(_ sender: NSSegmentedControl) {
        viewModel.setSearchModeFromSegment(sender.selectedSegment)
        let isNear = viewModel.searchMode == .near
        if isNear {
            nearDistanceField?.stringValue = ""
            nearDistanceField?.isHidden = false
        }
        NSAnimationContext.runAnimationGroup { [weak self] ctx in
            guard let self else { return }
            ctx.duration = 0.15
            ctx.allowsImplicitAnimation = true
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            nearDistanceWidthConstraint?.animator().constant = isNear ? 45 : 0
            stackView.animator().layoutSubtreeIfNeeded()
        } completionHandler: {
            MainActor.assumeIsolated { [weak self] in
                guard let self, let nearDistanceField else { return }
                if isNear { nearDistanceField.stringValue = .init(viewModel.nearDistance) }
            }
        }
    }

    @IBAction func searchFieldDidChange(_ sender: NSSearchField) {
        searchText = sender.stringValue
    }

    @IBAction func helpSearchOpt(_ sender: NSButton) {
        ReusableFunc.helpSearchOpt(sender)
    }

    @IBAction func performFindPanelAction(_ sender: Any) {
        searchField.becomeFirstResponder()
    }

    @IBAction func copy(_ sender: Any?) {
        let clickedRow = tableView.clickedRow
        let selectedRows = tableView.selectedRowIndexes

        let targetRows: IndexSet = if clickedRow >= 0, !selectedRows.contains(clickedRow) {
            IndexSet(integer: clickedRow)
        } else {
            selectedRows
        }

        let itemsToCopy: [SearchResultItem] = targetRows.compactMap { rowIndex in
            guard let item = tableModel.resultItem(at: rowIndex) else { return nil }
            if item.hasResolvedSnippet {
                return item
            }
            if let cachedSnippet = SearchHitResolver.shared.cachedSnippet(for: item) {
                return SearchResultItem(
                    archive: item.archive,
                    tableName: item.tableName,
                    bookId: item.bookId,
                    bookTitle: item.bookTitle,
                    page: item.page,
                    part: item.part,
                    chapterTitle: item.chapterTitle,
                    attributedText: cachedSnippet
                )
            }
            return item
        }

        guard !itemsToCopy.isEmpty else {
            ReusableFunc.showAlert(
                title: String(localized: "noSelection"),
                message: String(localized: "pleaseSelectARow")
            )
            return
        }

        itemsToCopy.copyToClipboard(at: IndexSet(itemsToCopy.indices))
    }

    @objc private func deleteClickedRows(_ sender: Any?) {
        let clickedRow = tableView.clickedRow
        guard let clickedDisplayRow = tableModel.row(at: clickedRow) else { return }

        let removal: (removedTableRows: IndexSet, removedItemIds: Set<String>)
        switch clickedDisplayRow {
        case .groupHeader:
            removal = tableModel.removeGroup(at: clickedRow)
        case .result:
            let selectedRows = tableView.selectedRowIndexes
            let targetRows = selectedRows.contains(clickedRow)
                ? selectedRows
                : IndexSet(integer: clickedRow)
            removal = tableModel.removeResultRows(at: targetRows)
        }

        guard !removal.removedTableRows.isEmpty else { return }
        viewModel.removeResults(withIds: removal.removedItemIds)
        tableView.removeRows(at: removal.removedTableRows, withAnimation: .slideUp)
        updateChapterColumnTitleForVisibleTopRow()
    }

    deinit {
        Logger.search.debug("deinit OptionSearchVC")
        cancellables.removeAll()
        resultsLoadingTask?.cancel()
        resultsLoadingTask = nil
    }
}

// MARK: - NSTableViewDataSource & Delegate

extension OptionSearchVC: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        tableModel.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        tableModel.isGroupHeader(at: row)
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !tableModel.isGroupHeader(at: row)
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard let displayRow = tableModel.row(at: row) else { return nil }

        switch displayRow {
        case let .groupHeader(_, bookTitle): return makeGroupHeaderCell(in: tableView, title: bookTitle)
        case let .result(item):
            guard let identifier = tableColumn?.identifier else { return nil }

            if identifier.rawValue == "Content" {
                return makeContentCell(in: tableView, item: item)
            }

            guard let cell = tableView.makeView(
                withIdentifier: NSUserInterfaceItemIdentifier(CellIViewIdentifier.resultAndOutlineChild.rawValue),
                owner: self
            ) as? NSTableCellView else { return nil }

            if identifier.rawValue == "Book" {
                if let chapter = item.chapterTitle ?? SearchHitResolver.shared.cachedChapterTitle(for: item) {
                    cancelCellTask(for: cell)
                    cell.textField?.stringValue = chapter
                } else {
                    scheduleHitResolution(for: cell, item: item, target: .chapter)
                }
                return cell
            } else if identifier.rawValue == "Page" {
                cancelCellTask(for: cell)
                cell.textField?.stringValue = "\(item.page)"
                return cell
            } else if identifier.rawValue == "Part" {
                cancelCellTask(for: cell)
                cell.textField?.stringValue = "\(item.part)"
                return cell
            }

            return nil
        }
    }

    private func makeGroupHeaderCell(in tableView: NSTableView, title: String) -> NSTableCellView {
        let cell: SearchGroupHeaderCellView
        if let existing = tableView.makeView(
            withIdentifier: Self.groupHeaderCellIdentifier,
            owner: self
        ) as? SearchGroupHeaderCellView {
            cell = existing
        } else {
            cell = SearchGroupHeaderCellView()
            cell.identifier = Self.groupHeaderCellIdentifier
        }

        cell.titleLabel.stringValue = title
        return cell
    }

    private func makeContentCell(in tableView: NSTableView, item: SearchResultItem) -> NSTableCellView {
        let cell: SearchContentCellView
        if let existing = tableView.makeView(
            withIdentifier: Self.contentCellIdentifier, owner: self
        ) as? SearchContentCellView {
            cell = existing
        } else {
            cell = SearchContentCellView()
            cell.identifier = Self.contentCellIdentifier
        }

        if item.hasResolvedSnippet {
            cancelCellTask(for: cell)
            cell.textField?.attributedStringValue = item.attributedText
            cell.setRemainingCount(0)
        } else if let hit = SearchHitResolver.shared.cachedHit(for: item) {
            cancelCellTask(for: cell)
            cell.textField?.attributedStringValue = hit.snippet
            cell.setRemainingCount(hit.remainingCount)
        } else {
            scheduleHitResolution(for: cell, item: item, target: .snippet)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let sd = tableView.sortDescriptors.first, let sdKey = sd.key,
              let key = SearchSortKey(rawValue: sdKey) else { return }
        viewModel.sortResults(by: key, ascending: sd.ascending)
        cancelAllCellTasks()
        tableModel.rebuild(from: viewModel.results)
        tableView.reloadData()
        updateChapterColumnTitleForVisibleTopRow()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard tableModel.resultItem(at: row) != nil else {
            return
        }
        Task { await didSelectItem(row) }
        if !bkId.isEmpty {
            view.window?.performClose(nil)
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tableModel.isGroupHeader(at: row) ? 26 : 24
    }

    @inline(__always)
    private func scheduleHitResolution(
        for cell: NSTableCellView,
        item: SearchResultItem,
        target: ResolutionTarget
    ) {
        cell.textField?.stringValue = target == .snippet ? "..." : ""
        let itemId = item.id

        cancelCellTask(for: cell)

        let loadTask = Task { @MainActor [weak self, weak cell] in
            do {
                try await Task.sleep(for: .seconds(0.05))
            } catch {
                return
            }

            guard let self, let cell, !Task.isCancelled else { return }
            let currentRow = tableView.row(for: cell)
            guard tableModel.resultItem(at: currentRow)?.id == itemId else { return }

            let keywords = FtsQueryParser.extractKeywords(query: viewModel.query, mode: viewModel.searchMode)
            if let resolved = await SearchHitResolver.shared.resolveHit(
                for: item,
                keywords: keywords,
                mode: viewModel.searchMode,
                nearDistance: viewModel.nearDistance
            ) {
                guard !Task.isCancelled else { return }
                let finalRow = tableView.row(for: cell)
                guard tableModel.resultItem(at: finalRow)?.id == itemId else { return }

                switch target {
                case .chapter:
                    cell.textField?.stringValue = resolved.chapterTitle
                case .snippet:
                    cell.textField?.attributedStringValue = resolved.snippet
                    (cell as? SearchContentCellView)?.setRemainingCount(resolved.remainingCount)
                }
            }
        }
        cellTasks.setObject(CellTaskBox(loadTask), forKey: cell)
    }
}

extension OptionSearchVC: NSSearchFieldDelegate {
    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)),
             #selector(NSResponder.insertLineBreak(_:)):
            startSearch(commandSelector)
            return true
        default: return false
        }
    }
}

extension OptionSearchVC: LibraryViewDelegate {
    func didSelectItem(_ row: Int) async {
        guard let book = tableModel.resultItem(at: row) else {
            Logger.search.debug("selected row is not a result item")
            return
        }

        guard let bookData = viewModel.resolveBook(from: book) else {
            Logger.search.debug("bookData not cached")
            return
        }

        let shouldRecord = UserDefaults.standard.recordSearchHistory
        if let ibarotVC = delegate as? IbarotTextVC {
            ibarotVC.viewModel.recordHistory = ibarotVC.viewModel.currentBook?.id == bookData.id
                ? (ibarotVC.viewModel.recordHistory || shouldRecord)
                : shouldRecord
        }

        if shouldRecord {
            HistoryViewModel.shared.addBookToHistory(bookData.id)
        }

        await delegate?.didSelectBook(for: bookData, loadContent: false)
        await itemDelegate?.didSelectResult(
            for: book.bookId,
            highlightText: searchText,
            mode: viewModel.searchMode,
            nearDistance: viewModel.nearDistance
        )
        onSelectedItem?(
            book.bookId,
            searchField.stringValue,
            viewModel.searchMode,
            nearDistanceField?.stringValue ?? "10"
        )
    }
}

extension OptionSearchVC: ResultsDelegate {
    func didSelect(savedResults: [SavedResultsItem]) {
        if let sheet = view.window?.attachedSheet {
            view.window?.endSheet(sheet)
        }
        viewModel.clearResults()
        tableModel.reset()
        tableView.reloadData()
        updateChapterColumnTitleForVisibleTopRow()
        stopSearch(nil)
        resultsLoadingTask?.cancel()
        resultsLoadingTask = nil
        cancelAllCellTasks()

        guard !savedResults.isEmpty else { return }

        searchField.stringValue = savedResults.first?.query ?? ""
        searchText = searchField.stringValue

        if let first = savedResults.first,
           let mode = SearchMode(rawValue: first.searchMode)
        {
            viewModel.setSearchMode(mode)
            optionsSegment?.selectedSegment = mode.rawValue
            viewModel.nearDistance = first.nearDistance
            nearDistanceField?.stringValue = "\(first.nearDistance)"
            nearDistanceField?.isHidden = mode != .near
            nearDistanceWidthConstraint?.constant = mode == .near ? 45 : 0
        }

        resultsLoadingTask = viewModel.loadSavedResults(
            savedResults,
            onProgress: { [weak self] total in
                self?.progressTable.isHidden = false
                self?.progressTable.maxValue = total
            },
            onInsert: { [weak self] prev, newCount in
                guard let self else { return }
                progressTable.doubleValue += Double(newCount - prev)
                appendUnprojectedResults()
            },
            onFinish: { [weak self] in
                guard let self else { return }
                progressTable.doubleValue = progressTable.maxValue
                Task {
                    try? await Task.sleep(nanoseconds: 955_000_000)
                    self.resetProgressBar()
                }
            }
        )
    }
}

extension OptionSearchVC: ReaderStateComponent {
    func updateState(_ state: inout ReaderState) {
        viewModel.updateState(&state)
    }

    func restore(from state: ReaderState) {
        resultsLoadingTask?.cancel()
        resultsLoadingTask = nil
        cancelAllCellTasks()

        guard let savedResults = state.searchResults,
              !savedResults.isEmpty
        else {
            cleanUpState()
            return
        }

        viewModel.restore(from: state)
        tableModel.rebuild(from: viewModel.results)

        tableView.reloadData()
        updateChapterColumnTitleForVisibleTopRow()
        searchField.stringValue = viewModel.query
        searchText = viewModel.query

        optionsSegment?.selectedSegment = viewModel.searchMode.rawValue
        nearDistanceField?.stringValue = "\(viewModel.nearDistance)"
        nearDistanceField?.isHidden = viewModel.searchMode != .near
        nearDistanceWidthConstraint?.constant = viewModel.searchMode == .near ? 45 : 0
    }

    func cleanUpState() {
        resultsLoadingTask?.cancel()
        resultsLoadingTask = nil
        cancelAllCellTasks()
        viewModel.cleanUpState()
        tableModel.reset()
        searchField?.stringValue = ""
        searchText = ""
        tableView?.sortDescriptors.removeAll()
        updateChapterColumnTitleForVisibleTopRow()
        optionsSegment?.selectedSegment = SearchMode.phrase.rawValue
        nearDistanceField?.stringValue = "\(viewModel.nearDistance)"
        nearDistanceField?.isHidden = true
        nearDistanceWidthConstraint?.constant = 0
        if startButton != nil {
            updateStartButton(state: .off)
        }
        if progressTable != nil {
            resetProgressBar()
        }
        tableView?.reloadData()
    }
}

extension OptionSearchVC: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        let clickedRow = tableView.clickedRow
        guard let displayRow = tableModel.row(at: clickedRow) else {
            copyMenuItem.isHidden = true
            deleteMenuItem.isHidden = true
            return
        }

        switch displayRow {
        case .groupHeader:
            copyMenuItem.isHidden = true
            deleteMenuItem.isHidden = false
            deleteMenuItem.title = String(localized: "Delete Book Results")
        case .result:
            copyMenuItem.isHidden = false
            deleteMenuItem.isHidden = false
            deleteMenuItem.title = String(localized: "Delete")
        }
    }
}
