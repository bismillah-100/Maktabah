//
//  IbarotTextView.swift
//  maktab
//
//  Created by MacBook on 06/12/25.
//

@preconcurrency import Cocoa
@preconcurrency import Combine
import OSLog
import QuartzCore

class IbarotTextView: NSTextView {
    let state = TextViewState.shared
    let renderer = ArabicTextRenderer()
    var viewModel: ReaderViewModel?

    var onAddAnnotation: ((NSRange, NSColor, AnnotationMode, String) -> Void)?
    var onUpdateAnnotation: ((Annotation) -> Void)?
    var onDeleteAnnotation: ((Int64) -> Void)?

    // Pull-to-navigate callbacks
    var onNavigateNext: (() -> Void)? {
        didSet { updatePullToNavigateSetup() }
    }

    var onNavigatePrev: (() -> Void)? {
        didSet { updatePullToNavigateSetup() }
    }

    var annotations: [Annotation] {
        viewModel?.currentAnnotations ?? []
    }

    var diacriticsText: String? {
        viewModel?.diacriticsText ?? ""
    }

    private(set) var currentRenderResult: ArabicRenderResult?
    private(set) var footnoteRanges: [NSRange] = []
    private var annotationClickSetting: NSObjectProtocol?
    private var annotationCancellable: AnyCancellable?
    private let taskQueue = SerialTaskQueue()
    private var loadGeneration = 0
    private var progressOverlayTask: Task<Void, Never>?

    // Pull-to-navigate state
    private weak var observedScrollView: NSScrollView?
    private weak var observedClipView: NSClipView?
    private var boundsDidChangeObserver: NSObjectProtocol?
    private var originalVerticalScrollElasticity: NSScrollView.Elasticity?
    private weak var topPullIndicator: PullNavigationIndicatorView?
    private weak var bottomPullIndicator: PullNavigationIndicatorView?
    private weak var pullIndicatorContainer: NSView?
    private let pullThreshold: CGFloat = 150
    private let pullDeadZone: CGFloat = 16
    private let maxPullDeltaPerEvent: CGFloat = 10
    private let thresholdHoldDuration: Duration = .milliseconds(180)
    private var thresholdHoldTask: Task<Void, Never>?
    private var isTrackingScroll = false
    private var accumulatedPullDelta: CGFloat = 0
    private var hasReachedPullThreshold = false
    private var gestureStartedAtTop = false
    private var gestureStartedAtBottom = false
    private var activePullDirection: PullDirection?

    override var string: String {
        didSet {
            currentRenderResult = nil
            let attributedString = NSMutableAttributedString(
                string: string,
                attributes: state.defaultAttributes
            )
            textStorage?.setAttributedString(attributedString)
        }
    }

    var bkId: Int? {
        viewModel?.currentBook?.id
    }

    var contentId: Int? {
        viewModel?.currentContentId
    }

    var page: Int? {
        viewModel?.currentPage
    }

    var part: Int? {
        viewModel?.currentPart
    }

    lazy var colorMenuView: AnnotationColorMenuView = {
        let view = AnnotationColorMenuView(target: self)
        let frame = view.frame
        let newFrame = NSRect(x: 16, y: frame.origin.y,
                              width: frame.width,
                              height: frame.height)
        view.frame = newFrame
        view.colorAction = #selector(menuDidSelectColor(_:))
        view.underlineAction = #selector(menuDidSelectUnderline(_:))
        return view
    }()

    private lazy var colorMenuItem: NSMenuItem = {
        let item = NSMenuItem()
        item.view = colorMenuView
        return item
    }()

    func contentKey() -> ContentKey? {
        guard let b = bkId, let c = contentId else { return nil }
        return ContentKey(bkId: b, contentId: c)
    }

    override func awakeFromNib() {
        super.awakeFromNib()
        MainActor.assumeIsolated {
            initialize()
        }
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        guard state.clickableAnnotation else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // single click → tampilkan popover
            if let urlStr = link as? String,
               let id = Int64(urlStr),
               let ann = AnnotationStore.shared.loadAnnotationById(id)
            {
                let charRange = NSRange(location: charIndex, length: 1)
                presentAnnotationEditor(ann, displayedRange: charRange)
            }
        }
    }

    override func printView(_ sender: Any?) {
        let attrString = attributedString()
        // Ambil print info default
        let printInfo = NSPrintInfo.shared
        printInfo.isHorizontallyCentered = true
        printInfo.isVerticallyCentered = false
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.scalingFactor = 1.0

        // Buat NSTextView sementara untuk menggambar attributed string
        let tmpTextView = NSTextView(usingTextLayoutManager: true)
        tmpTextView.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        tmpTextView.textStorage?.setAttributedString(attrString)
        tmpTextView.textLayoutManager?.ensureFullDocumentLayout()

        // Jalankan print operation
        let op = NSPrintOperation(view: tmpTextView, printInfo: printInfo)

        /* Langsung ekspor ke pdf
         op.showsPrintPanel = false
         op.showsProgressPanel = false
         op.printInfo.dictionary()[NSPrintJobDisposition] = NSPrintJobDispositionSave
         op.printInfo.dictionary()[NSPrintJobSavingURL] = URL(fileURLWithPath: "/path/to/output.pdf")
         op.run()
         */

        if let window {
            op.runModal(
                for: window,
                delegate: nil,
                didRun: nil,
                contextInfo: nil
            )
        }

        op.cleanUp()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        updatePullToNavigateSetup()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePullToNavigateSetup()
    }

    override func scrollWheel(with event: NSEvent) {
        let pullEnabled = onNavigatePrev != nil || onNavigateNext != nil

        if pullEnabled, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty {
            let phase = event.phase
            if phase.contains(.ended) {
                let pendingDirection = consumePendingPullNavigation()
                super.scrollWheel(with: event)
                if let pendingDirection {
                    triggerPullNavigation(pendingDirection)
                }
                return
            } else if phase.contains(.cancelled) {
                resetPullStateAndIndicators()
                super.scrollWheel(with: event)
                return
            } else if phase.contains(.began) || (phase.contains(.changed) && !isTrackingScroll) {
                beginPullTracking()
            }
        } else if pullEnabled, !event.momentumPhase.isEmpty, event.phase.isEmpty {
            if isTrackingScroll {
                let pendingDirection = consumePendingPullNavigation()
                super.scrollWheel(with: event)
                if let pendingDirection {
                    triggerPullNavigation(pendingDirection)
                }
                return
            }
        }

        super.scrollWheel(with: event)

        if pullEnabled,
           isTrackingScroll,
           event.hasPreciseScrollingDeltas,
           event.momentumPhase.isEmpty,
           !event.phase.isEmpty
        {
            accumulatePullScrollDelta(event)
        }
    }

    deinit {
        Logger.reader.debug("deinit IbarotTextView")
        thresholdHoldTask?.cancel()
        if let annotationClickSetting {
            NotificationCenter.default.removeObserver(annotationClickSetting)
        }
        annotationClickSetting = nil
        if let boundsDidChangeObserver {
            NotificationCenter.default.removeObserver(boundsDidChangeObserver)
        }
        boundsDidChangeObserver = nil
    }

    private func initialize() {
        setupTextView()

        annotationCancellable = AnnotationStore.shared.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handleAnnotationEvent(event)
                }
            }

        annotationClickSetting = NotificationCenter.default.addObserver(
            forName: .didChangeClickableAnnotation,
            object: nil,
            queue: .main,
            using: { [weak self] notification in
                guard let userInfo = notification.userInfo,
                      let enable = userInfo["enable"] as? Bool
                else { return }
                MainActor.assumeIsolated {
                    self?.editAnnotationOnClick(enable)
                }
            }
        )
    }

    private func setupTextView() {
        // Setup untuk teks Arab
        textLayoutManager?.delegate = self
        alignment = .natural // RTL untuk Arab
        isEditable = false
        isAutomaticLinkDetectionEnabled = false
        linkTextAttributes = [:]
        displaysLinkToolTips = false
        textContainerInset = NSSize(width: 8, height: 4)
        wantsLayer = true
        enclosingScrollView?.autohidesScrollers = true
        enclosingScrollView?.hasVerticalScroller = true
        enclosingScrollView?.hasHorizontalScroller = false

        linkTextAttributes = [
            .cursor: NSCursor.pointingHand,
        ]
    }

    func editAnnotationOnClick(_ enable: Bool) {
        guard let ts = textStorage else { return }

        // Collect all annotation ranges first
        var annotationRanges: [(id: Int64, range: NSRange)] = []
        let fullRange = NSRange(location: 0, length: ts.length)

        ts.enumerateAttribute(
            NSAttributedString.Key("annotationID"),
            in: fullRange,
            options: []
        ) { value, range, _ in
            if let id = value as? Int64 {
                annotationRanges.append((id, range))
            }
        }

        if enable {
            guard !annotations.isEmpty || !annotationRanges.isEmpty else {
                window?.invalidateCursorRects(for: self)
                return
            }
            refreshAnnotations()
        } else {
            guard !annotationRanges.isEmpty else {
                window?.invalidateCursorRects(for: self)
                return
            }
            ts.beginEditing()
            for annotation in annotationRanges {
                ts.removeAttribute(.link, range: annotation.range)
            }
            ts.endEditing()
        }

        textLayoutManager?.ensureFullDocumentLayout()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func loadText(_ text: String) {
        currentRenderResult = nil
        let attributedString = NSMutableAttributedString(
            string: text,
            attributes: state.defaultAttributes
        )
        textStorage?.setAttributedString(attributedString)
    }

    func preservingScrollPosition(_ action: () -> Void) {
        guard let scrollView = enclosingScrollView else {
            action()
            return
        }
        let percentage = scrollView.scrollPercentage
        let originX = scrollView.documentVisibleRect.origin.x
        action()
        textLayoutManager?.ensureFullDocumentLayout()
        scrollView.restoreScrollPosition(percentage: percentage, originX: originX)
    }

    func updateLineHeight() {
        guard let ts = textStorage else { return }
        preservingScrollPosition {
            renderer.updateLineHeight(in: ts)
        }
    }

    override func changeFont(_ sender: Any?) {
        guard let fontManager = sender as? NSFontManager else { return }
        let newFont = fontManager.convert(state.currentFont)
        let fontName = newFont.fontName
        state.setFont(fontName)
    }

    /// Fungsi yang diperbarui: menerima data dari viewModel
    func displayAuthor(_ attributedString: AttributedString) {
        currentRenderResult = nil
        do {
            let ns = try NSAttributedString(attributedString, including: \.appKit)
            textStorage?.setAttributedString(ns)
        } catch {
            Logger.reader.error("error converting NSAttributedString on displayAuthor: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func removeAnnotationsLinks(
        clickedCharIndex: Int?,
        removedLinks: inout [(range: NSRange, value: Any)]
    ) {
        guard state.clickableAnnotation,
              !annotations.isEmpty,
              let ts = textStorage
        else { return }

        // 1. Single clicked link
        if let charIndex = clickedCharIndex, charIndex < ts.length {
            var effRange = NSRange()
            if let val = ts.attribute(
                .link,
                at: charIndex,
                longestEffectiveRange: &effRange,
                in: NSRange(location: 0, length: ts.length)
            ) {
                removedLinks.append((effRange, val))
            }
        }

        // 2. Selected range links (if active)
        let sel = selectedRange()
        if sel.length > 0 {
            ts.enumerateAttribute(.link, in: sel, options: []) { value, range, _ in
                if let value, !removedLinks.contains(
                    where: { $0.range.location == range.location && $0.range.length == range.length }
                ) {
                    removedLinks.append((range, value))
                }
            }
        }

        if !removedLinks.isEmpty {
            ts.beginEditing()
            for linkInfo in removedLinks {
                ts.removeAttribute(.link, range: linkInfo.range)
            }
            ts.endEditing()
        }
    }

    private func insertRemovedLinks(removedLinks: [(range: NSRange, value: Any)]) {
        guard state.clickableAnnotation, !annotations.isEmpty,
              let ts = textStorage, !removedLinks.isEmpty
        else { return }

        DispatchQueue.main.async { [weak ts] in
            guard let ts else { return }
            ts.beginEditing()
            for linkInfo in removedLinks {
                guard linkInfo.range.location + linkInfo.range.length <= ts.length else { continue }
                ts.addAttribute(.link, value: linkInfo.value, range: linkInfo.range)
            }
            ts.endEditing()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        var removedLinks: [(range: NSRange, value: Any)] = []

        let pointInView = convert(event.locationInWindow, from: nil)
        let clickedCharIndex = characterIndexForPoint(pointInView)

        removeAnnotationsLinks(clickedCharIndex: clickedCharIndex, removedLinks: &removedLinks)

        defer {
            insertRemovedLinks(removedLinks: removedLinks)
        }

        guard let menu = super.menu(for: event),
              contentKey() != nil, selectedRange().length > 0
        else {
            return menu
        }

        let filtered = filterMenuItems(menu)
        let groupA = buildHighlightGroup()
        let editItems = buildNoteItem(clickedCharIndex: clickedCharIndex)
        let categorized = categorizeMenuItems(filtered)

        menu.removeAllItems()
        addItemsToMenu(
            menu,
            groupA: groupA,
            editItems: editItems,
            categorized: categorized
        )

        return menu
    }

    // MARK: - Private Helpers

    private func filterMenuItems(_ menu: NSMenu) -> [NSMenuItem] {
        let actionsToHide: Set<Selector> = [
            #selector(NSText.cut(_:)),
            #selector(NSText.paste(_:)),
            #selector(NSText.selectAll(_:)),
            #selector(NSTextView.startSpeaking(_:)),
            #selector(NSTextView.stopSpeaking(_:)),
            #selector(NSText.showGuessPanel(_:)),
            #selector(NSTextView.orderFrontSubstitutionsPanel(_:)),
            #selector(NSTextView.pasteAsPlainText(_:)),
        ]

        let identifierKeywords = [
            "cut", "paste", "selectall",
            "speech", "spelling", "substitution",
            "openlink", "copylink", "search",
        ]

        return menu.items.compactMap { item in
            guard !item.isSeparatorItem else { return nil }

            // 1. Action (paling stabil, RTL-safe)
            if let action = item.action, actionsToHide.contains(action) {
                return nil
            }

            // 2. Identifier (stabil, tidak dilokalisasi)
            if let id = item.identifier?.rawValue.lowercased(),
               identifierKeywords.contains(where: id.contains)
            {
                return nil
            }

            // 3. Struktur submenu sistem (Spelling / Speech)
            if item.hasSubmenu {
                return nil
            }

            return item.copy() as? NSMenuItem
        }
    }

    var isRtl: Bool {
        superview?.userInterfaceLayoutDirection == .rightToLeft
    }

    lazy var quoteImage: NSImage? = isRtl
        ? .init(
            systemSymbolName: "quote.opening",
            accessibilityDescription: nil
        )
        : NSImage(
            systemSymbolName: "quote.closing",
            accessibilityDescription: nil
        )

    private func buildNoteItem(clickedCharIndex: Int?) -> [NSMenuItem] {
        guard bkId != nil, contentId != nil else { return [] }
        var extraItems: [NSMenuItem] = []

        let displayedSelection = selectedRange()
        if let found = findAnnotationAtLocationOrSelection(clickedCharIndex: clickedCharIndex, displayedSelection: displayedSelection) {
            if let noteId = found.existing.id {
                extraItems.append(buildEditNoteItem(noteId: noteId, charIndex: found.charIndex, annotation: found.existing))
            }
            extraItems.append(buildDeleteItem(found.existing))
        } else {
            let noteItem = NSMenuItem(title: String(localized: .Annotation.addNote), action: #selector(annotateSelection(_:)), keyEquivalent: "")
            noteItem.image = quoteImage
            noteItem.target = self
            extraItems.append(noteItem)
        }

        return extraItems
    }

    private func findAnnotationAtLocationOrSelection(
        clickedCharIndex: Int?,
        displayedSelection: NSRange
    ) -> (existing: Annotation, charIndex: Int)? {
        if let charIndex = clickedCharIndex,
           let ts = textStorage,
           charIndex >= 0, charIndex < ts.length,
           let noteId = ts.attribute(NSAttributedString.Key("annotationID"), at: charIndex, effectiveRange: nil) as? Int64,
           let existing = annotations.first(where: { $0.id == noteId })
        {
            return (existing, charIndex)
        }

        let selection = sourceRange(forDisplayedRange: displayedSelection)
        if selection.length > 0 {
            let overlapping = annotations.first {
                let r = state.showHarakat ? $0.rangeDiacritics : $0.range
                return NSIntersectionRange(r, selection).length > 0
            }
            if let existing = overlapping {
                return (existing, displayedSelection.location)
            }
        }
        return nil
    }

    private struct CategorizedMenuItems {
        var standard: [NSMenuItem] = []
        var share: NSMenuItem?
        var remaining: [NSMenuItem] = []
    }

    private func categorizeMenuItems(_ filtered: [NSMenuItem]) -> CategorizedMenuItems {
        var result = CategorizedMenuItems()
        var hasAddedCopyWithReference = false

        for item in filtered {
            let title = item.title

            if item.action == #selector(NSText.copy(_:)) ||
                title.localizedStandardContains("Copy") ||
                title.localizedStandardContains("Salin") ||
                title.localizedStandardContains("نسخ")
            {
                item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
                result.standard.append(item)
                if !hasAddedCopyWithReference {
                    hasAddedCopyWithReference = true
                    result.standard.append(.separator())
                    result.standard.append(buildCopyWithReferenceItem())
                }
            } else if title.localizedStandardContains("Look") ||
                title.localizedStandardContains("Cari") ||
                title.localizedStandardContains("بحث")
            {
                item.image = NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: nil)
                result.standard.append(item)
            } else if title.localizedStandardContains("Translate") ||
                title.localizedStandardContains("Terjemah") ||
                title.localizedStandardContains("ترجمة")
            {
                item.image = NSImage(systemSymbolName: "character.bubble", accessibilityDescription: nil)
                result.standard.append(item)
            } else if title.localizedStandardContains("Share") ||
                title.localizedStandardContains("Bagikan") ||
                title.localizedStandardContains("مشاركة")
            {
                item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
                result.share = item
            } else {
                result.remaining.append(item)
            }
        }

        return result
    }

    private func buildCopyWithReferenceItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: String(localized: .copyWithReference),
            action: #selector(IbarotTextVC.copyWith(_:)),
            keyEquivalent: ""
        )
        item.image = NSImage(
            systemSymbolName: "doc.on.clipboard",
            accessibilityDescription: nil
        )
        item.target = nil
        return item
    }

    private struct NoteMenuItemContext {
        let noteId: Int64
        let charIndex: Int
        let annotation: Annotation
    }

    private func buildEditNoteItem(
        noteId: Int64,
        charIndex: Int,
        annotation: Annotation
    ) -> NSMenuItem {
        let item = NSMenuItem(
            title: String(localized: .Annotation.editNote),
            action: #selector(showNoteFromMenu(_:)),
            keyEquivalent: ""
        )
        item.image = NSImage(
            systemSymbolName: "quote.bubble",
            accessibilityDescription: ""
        )
        item.representedObject = NoteMenuItemContext(noteId: noteId, charIndex: charIndex, annotation: annotation)
        item.target = self
        return item
    }

    private func buildDeleteItem(_ annotation: Annotation) -> NSMenuItem {
        let title =
            annotation.note == nil
                ? String(localized: .Annotation.deleteHighlight) : String(localized: .Annotation.deleteHighlightNote)

        let item = NSMenuItem(
            title: title,
            action: #selector(deleteAnnotationMenuItem(_:)),
            keyEquivalent: ""
        )
        item.image = NSImage(
            systemSymbolName: "trash",
            accessibilityDescription: nil
        )
        item.representedObject = annotation.id as Any
        item.target = self

        return item
    }

    private func addItemsToMenu(
        _ menu: NSMenu,
        groupA: [NSMenuItem],
        editItems: [NSMenuItem],
        categorized: CategorizedMenuItems
    ) {
        // Add highlight group
        groupA.forEach { menu.addItem($0) }

        // Add edit note if exists
        if !editItems.isEmpty {
            editItems.forEach { menu.addItem($0) }
        }

        // Add standard items (Copy, Copy with reference, Look Up, Translate)
        if !categorized.standard.isEmpty {
            menu.addItem(.separator())
            categorized.standard.forEach { menu.addItem($0) }
        }

        // Find and add share item
        if let shareItem = categorized.share {
            menu.addItem(.separator())
            menu.addItem(shareItem)
        }

        // Add remaining items
        if !categorized.remaining.isEmpty {
            menu.addItem(.separator())
            categorized.remaining.forEach { menu.addItem($0) }
        }
    }

    private func characterIndexForPoint(_ point: NSPoint) -> Int? {
        guard let tlm = textLayoutManager else { return nil }

        let containerOrigin = textContainerOrigin
        let pointInTextContainer = NSPoint(
            x: point.x - containerOrigin.x,
            y: point.y - containerOrigin.y
        )

        guard let fragment = tlm.textLayoutFragment(for: pointInTextContainer) else { return nil }
        guard let textElement = fragment.textElement,
              let elementRange = textElement.elementRange else { return nil }

        let startLocation = tlm.documentRange.location
        let rangeStartOffset = tlm.offset(from: startLocation, to: elementRange.location)

        let fragmentFrame = fragment.layoutFragmentFrame
        let pointInFragment = CGPoint(
            x: pointInTextContainer.x - fragmentFrame.minX,
            y: pointInTextContainer.y - fragmentFrame.minY
        )

        for lineFragment in fragment.textLineFragments {
            let lineFrame = lineFragment.typographicBounds

            if pointInFragment.y >= lineFrame.minY, pointInFragment.y <= lineFrame.maxY {
                let pointInLine = CGPoint(
                    x: pointInFragment.x - lineFrame.minX,
                    y: pointInFragment.y - lineFrame.minY
                )

                let relativeCharIndex = lineFragment.characterIndex(for: pointInLine)
                return rangeStartOffset + relativeCharIndex
            }
        }

        return rangeStartOffset
    }

    @objc private func deleteAnnotationMenuItem(_ sender: NSMenuItem) {
        guard let idAny = sender.representedObject else { return }
        let id: Int64? = if let i = idAny as? Int64 {
            i
        } else if let i = idAny as? Int {
            Int64(i)
        } else {
            nil
        }

        guard let annId = id else { return }

        onDeleteAnnotation?(annId)
    }

    // MARK: - applyHighlightWithColor

    private func applyAnnotations(
        in selectedRange: NSRange,
        with color: NSColor,
        mode: AnnotationMode
    ) throws {
        defer {
            if selectedRange.length > 0 {
                setSelectedRange(NSRange(location: selectedRange.location, length: 0))
            }
            colorMenuView.reloadColors()
        }

        guard selectedRange.length > 0 else { return }

        let sourceSelection = sourceRange(forDisplayedRange: selectedRange)

        let overlapping = annotations.first {
            let r = state.showHarakat ? $0.rangeDiacritics : $0.range
            return NSIntersectionRange(r, sourceSelection).length > 0
        }

        if var existing = overlapping {
            existing.colorHex = color.hexString()
            existing.type = mode
            onUpdateAnnotation?(existing)
        } else {
            onAddAnnotation?(sourceSelection, color, mode, sourceTextForAnnotations())
        }
    }

    /// Highlight seleksi dengan warna dinamis.
    /// Setelah berhasil disimpan, warna di-push ke urutan pertama UserDefaults.
    func applyHighlightWithColor(_ color: NSColor) {
        let sel = selectedRange()
        do {
            try applyAnnotations(in: sel, with: color, mode: .highlight)
        } catch {
            Logger.annotations.error("Failed to save or update highlight: \(error.localizedDescription, privacy: .public)")
        }
    }

    @IBAction func underlineSelection(_ sender: Any?) {
        let sel = selectedRange()

        do {
            let color = UserDefaults.standard.recentUnderlineColors.first ?? .labelColor
            try applyAnnotations(in: sel, with: color, mode: .underline)
        } catch {
            Logger.annotations.error("Failed to save highlight: \(error.localizedDescription, privacy: .public)")
        }
    }

    @IBAction func annotateSelection(_ sender: Any?) {
        let displayedSelection = selectedRange()
        let selection = sourceRange(forDisplayedRange: displayedSelection)
        guard selection.location != NSNotFound,
              selection.location >= 0,
              selection.length > 0,
              let bkId, let contentId,
              let page, let part
        else { return }

        let overlapping = annotations.first {
            let r = state.showHarakat ? $0.rangeDiacritics : $0.range
            return NSIntersectionRange(r, selection).length > 0
        }

        if let existing = overlapping {
            presentAnnotationEditor(existing, displayedRange: displayedSelection)
            return
        }

        let calculator = ArabicRangeCalculator()

        let ns = sourceTextForAnnotations() as NSString
        guard selection.location + selection.length <= ns.length else { return }
        let selectedText = ns.substring(with: selection)
        let (rangeWithDiacritics, rangeWithoutDiacritics) =
            calculator.calculateRanges(
                for: selection,
                in: sourceTextForAnnotations(),
                selectedText: selectedText,
                diacriticsText: diacriticsText,
                showHarakat: state.showHarakat
            )

        let ann = Annotation(
            id: nil,
            bkId: bkId,
            contentId: contentId,
            range: rangeWithoutDiacritics,
            rangeDiacritics: rangeWithDiacritics,
            colorHex: state.lastUsedColor(),
            type: .highlight,
            note: nil,
            createdAt: Int64(Date().timeIntervalSince1970),
            context: ns.substring(with: selection),
            page: page,
            part: part,
            tags: []
        )

        presentAnnotationEditor(ann, displayedRange: displayedSelection)
    }

    func refreshAnnotations() {
        guard let ts = textStorage else { return }
        let rangesToClear = ts.findAnnotationRanges { $0 != nil }
        guard !rangesToClear.isEmpty || !annotations.isEmpty else { return }

        ts.beginEditing()
        ts.removeAnnotationAttributes(in: rangesToClear)
        renderer.applyAnnotations(
            annotations,
            to: ts,
            showHarakat: state.showHarakat,
            replacementEvents: currentRenderResult?.replacementEvents ?? []
        )
        ts.endEditing()

        textLayoutManager?.ensureFullDocumentLayout()
        needsDisplay = true
    }

    func presentAnnotationEditor(
        _ annotation: Annotation,
        displayedRange: NSRange
    ) {
        let editor = AnnotationEditorVC()
        editor.annotation = annotation

        let pop = NSPopover()
        pop.contentViewController = editor
        pop.behavior = .transient

        editor.onSave = { [weak self, weak pop] updated in
            do {
                if updated.id == nil {
                    try AnnotationStore.shared.addAnnotation(updated)
                } else {
                    try AnnotationStore.shared.updateAnnotation(updated)
                }
            } catch {
                Logger.annotations.error("Gagal menyimpan/update anotasi: \(error.localizedDescription, privacy: .public)")
            }
            if let sel = self?.selectedRange(), sel.length > 0, NSEqualRanges(sel, displayedRange) {
                self?.setSelectedRange(NSRange(location: sel.location, length: 0))
            }
            pop?.performClose(nil)
        }

        editor.onDelete = { [weak pop] id in
            do {
                try AnnotationStore.shared.deleteAnnotation(id: id)
            } catch {
                Logger.annotations.error("Gagal menghapus anotasi: \(error.localizedDescription, privacy: .public)")
            }
            pop?.performClose(nil)
        }

        editor.onCancel = { [weak pop] in
            pop?.performClose(nil)
        }

        // firstRect(forCharacterRange:) returns a rect in screen coordinates —
        // the same API used by the system for autocomplete/tooltip, guaranteed precision.
        var actualRange = displayedRange
        let rectInWindow = firstRect(forCharacterRange: displayedRange, actualRange: &actualRange)
        let anchor: NSRect
        if let window {
            let rectInView = convert(window.convertFromScreen(rectInWindow), from: nil)
            anchor = rectInView == .zero ? bounds : rectInView
        } else {
            anchor = bounds
        }

        pop.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
    }

    @objc private func showNoteFromMenu(_ sender: NSMenuItem) {
        if let context = sender.representedObject as? NoteMenuItemContext {
            let charRange = NSRange(location: context.charIndex, length: 1)
            presentAnnotationEditor(context.annotation, displayedRange: charRange)
        }
    }

    func displayedRange(for annotation: Annotation) -> NSRange {
        let range = state.showHarakat ? annotation.rangeDiacritics : annotation.range
        return displayedRange(forStoredRange: range)
    }

    private func displayedRange(forStoredRange range: NSRange) -> NSRange {
        currentRenderResult?.remapDisplayedRange(range) ?? range
    }

    private func sourceRange(forDisplayedRange range: NSRange) -> NSRange {
        currentRenderResult?.remapSourceRange(range) ?? range
    }

    private func sourceOffset(forDisplayedOffset offset: Int) -> Int {
        currentRenderResult?.sourceOffset(forDisplayedOffset: offset, affinity: .leading) ?? offset
    }

    private func sourceTextForAnnotations() -> String {
        currentRenderResult?.sourceText ?? string
    }

    func handleAnnotationEvent(_ event: AnnotationEvent) {
        guard let ts = textStorage else { return }

        switch event {
        case let .added(ann):
            applyAnnotationsToCurrentPage([ann], in: ts)
        case let .batchAdded(anns):
            applyAnnotationsToCurrentPage(anns, in: ts)
        case let .updated(ann):
            if let id = ann.id { removeAnnotationsFromCurrentPage([id], in: ts) }
            applyAnnotationsToCurrentPage([ann], in: ts)
        case let .batchUpdated(anns):
            let pageAnns = anns.filter(isCurrentPage)
            removeAnnotationsFromCurrentPage(pageAnns.compactMap(\.id), in: ts)
            applyAnnotationsToCurrentPage(pageAnns, in: ts)
        case let .deleted(id, _):
            removeAnnotationsFromCurrentPage([id], in: ts)
        case let .batchDeleted(ids, _):
            removeAnnotationsFromCurrentPage(ids, in: ts)
        case .treeInvalidated:
            refreshAnnotations()
            return
        }

        needsDisplay = true
        colorMenuView.reloadColors()
    }

    private func isCurrentPage(for annotation: Annotation) -> Bool {
        annotation.bkId == bkId && annotation.contentId == contentId
    }

    private func applyAnnotationsToCurrentPage(_ annotations: [Annotation], in ts: NSTextStorage) {
        let pageAnns = annotations.filter(isCurrentPage)
        guard !pageAnns.isEmpty else { return }
        ts.beginEditing()
        renderer.applyAnnotations(
            pageAnns,
            to: ts,
            showHarakat: state.showHarakat,
            replacementEvents: currentRenderResult?.replacementEvents ?? []
        )
        ts.endEditing()
    }

    private func removeAnnotationsFromCurrentPage(_ ids: [Int64], in ts: NSTextStorage) {
        guard !ids.isEmpty else { return }
        ts.beginEditing()
        for id in ids {
            performRemoveAttributes(forAnnotationId: id, in: ts)
        }
        ts.endEditing()
    }

    private func performRemoveAttributes(forAnnotationId id: Int64, in ts: NSTextStorage) {
        let rangesToClear = ts.findAnnotationRanges { ($0 as? Int64) == id }
        guard !rangesToClear.isEmpty else { return }
        ts.removeAnnotationAttributes(in: rangesToClear)
    }
}

extension IbarotTextView: TextViewRenderable {
    func loadIbarotText(
        _ text: String,
        options: IbarotTextOptions = .init()
    ) {
        guard let scrollView = enclosingScrollView else { return }
        taskQueue.cancelAll()

        loadGeneration &+= 1
        let generation = loadGeneration
        scheduleProgressOverlay(for: scrollView, generation: generation)

        var scrollPercentage: CGFloat = 0
        var visibleRect: NSRect = .zero
        if options.keepScrollPosition == true {
            visibleRect = scrollView.documentVisibleRect
            scrollPercentage = scrollView.scrollPercentage
        }

        let targetBkId = options.content != nil ? bkId : (viewModel?.currentBook?.id ?? bkId)
        let targetContentId = options.content?.id ?? (viewModel?.currentContentId ?? contentId)
        let showHarakat = state.showHarakat
        let isMultiLanguage = options.isMultiLanguage ?? false
        let isImported = options.isImported ?? false
        let highlightColor = options.color ?? .header

        taskQueue.enqueue { [weak self, weak scrollView] in
            let renderResult: ArabicRenderResult? = if let self, !Task.isCancelled {
                renderer.render(
                    bookId: targetBkId,
                    contentId: targetContentId,
                    text: text,
                    highlightColor: highlightColor,
                    showHarakat: showHarakat,
                    isMultiLanguage: isMultiLanguage,
                    isImported: isImported
                )
            } else {
                nil
            }

            await MainActor.run { [weak self, weak scrollView] in
                self?.handleRenderFinished(
                    generation: generation,
                    renderResult: renderResult,
                    options: options,
                    scrollState: (scrollPercentage, visibleRect),
                    scrollView: scrollView
                )
            }
        }
    }

    @MainActor
    private func handleRenderFinished(
        generation: Int,
        renderResult: ArabicRenderResult?,
        options: IbarotTextOptions,
        scrollState: (percentage: CGFloat, rect: NSRect),
        scrollView: NSScrollView?
    ) {
        guard generation == loadGeneration else { return }
        progressOverlayTask?.cancel()
        progressOverlayTask = nil
        defer {
            if let contentView = scrollView?.contentView {
                ReusableFunc.closeProgressWindow(contentView)
            }
        }
        guard let renderResult, let scrollView, !Task.isCancelled else { return }
        applyRenderedContent(
            renderResult: renderResult,
            options: options,
            scrollPercentage: scrollState.percentage,
            visibleRect: scrollState.rect,
            scrollView: scrollView
        )
    }

    private func scheduleProgressOverlay(for scrollView: NSScrollView, generation: Int) {
        progressOverlayTask?.cancel()
        progressOverlayTask = Task { @MainActor [weak self, weak scrollView] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, let scrollView, generation == loadGeneration else { return }
            ReusableFunc.showProgressWindow(scrollView.contentView)
        }
    }

    @MainActor
    private func applyRenderedContent(
        renderResult: ArabicRenderResult,
        options: IbarotTextOptions,
        scrollPercentage: CGFloat,
        visibleRect: NSRect,
        scrollView: NSScrollView
    ) {
        guard let textStorage else { return }

        currentRenderResult = renderResult
        footnoteRanges = renderResult.footnoteRanges
        let finalAttributedString = NSMutableAttributedString(attributedString: renderResult.attributedString)

        textStorage.beginEditing()
        textStorage.setAttributedString(finalAttributedString)
        renderer.applyAnnotations(
            annotations, to: textStorage,
            showHarakat: state.showHarakat,
            replacementEvents: renderResult.replacementEvents
        )
        textStorage.endEditing()

        if options.keepScrollPosition == true {
            scrollView.restoreScrollPosition(percentage: scrollPercentage, originX: visibleRect.origin.x)
        } else {
            scrollToBeginningOfDocument(nil)
        }
    }

    @MainActor
    func highlightAndScrollToAnns(_ ann: Annotation) async {
        taskQueue.enqueue { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let r = displayedRange(for: ann)
            scrollAndShowFindIndicator(for: r)
        }
    }

    @MainActor
    func highlightAndScrollToText(_ searchText: String, mode: SearchMode?, nearDistance: Int) async {
        taskQueue.enqueue { @MainActor [weak self] in
            guard let self, !Task.isCancelled,
                  let firstRange = textStorage?.highlightSearchText(
                    searchText: searchText,
                    mode: mode,
                    baseColor: .highlightText,
                    nearDistance: nearDistance
                  ).first else { return }
            scrollAndShowFindIndicator(for: firstRange)
        }
    }

    @MainActor
    func highlightText(_ text: String, mode: SearchMode?, nearDistance: Int) async {
        taskQueue.enqueue { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            textStorage?.highlightSearchText(
                searchText: text,
                mode: mode,
                baseColor: .highlightText,
                nearDistance: nearDistance
            )
        }
    }

    @MainActor
    func scrollToTOC(title: String) async {
        taskQueue.enqueue { @MainActor [weak self] in
            guard let self, !Task.isCancelled,
                  let text = textStorage?.string
            else { return }

            if let range = text.findTOCMatchingRange(title: title) {
                scrollAndShowFindIndicator(for: range)
            } else {
                scrollToBeginningOfDocument(nil)
            }
        }
    }

    func scrollTo(_ scrollPos: CGPoint) async {
        await taskQueue.enqueue { @MainActor [weak self] in
            guard let self, !Task.isCancelled, let scrollView = enclosingScrollView,
                  scrollPos.y > 0, let tlm = textLayoutManager
            else { return }

            let viewportHeight = max(scrollView.contentView.bounds.height, 400)
            let targetY = scrollPos.y + viewportHeight
            tlm.enumerateTextLayoutFragments(
                from: tlm.documentRange.location, options: [.ensuresLayout]
            ) { fragment in
                fragment.layoutFragmentFrame.maxY < targetY
            }
            scrollView.contentView.layoutSubtreeIfNeeded()
            scrollView.contentView.scroll(to: NSPoint(x: .zero, y: max(0, scrollPos.y)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            tlm.textViewportLayoutController.layoutViewport()
        }.value
    }

    func restoreSelectedRange(_ range: NSRange) async {
        await taskQueue.enqueue { @MainActor [weak self] in
            guard let self, !Task.isCancelled,
                  let ts = textStorage, ts.length > 0,
                  range.location != NSNotFound, range.length > 0
            else { return }

            let maxLen = ts.length
            guard range.location < maxLen else { return }
            let clampedLen = min(range.length, maxLen - range.location)
            guard clampedLen > 0 else { return }
            let validRange = NSRange(location: range.location, length: clampedLen)
            textLayoutManager?.ensureLayout(for: validRange)
            setSelectedRange(validRange)
            if window?.isKeyWindow == true {
                window?.makeFirstResponder(self)
            }
        }.value
    }

    private func scrollAndShowFindIndicator(for range: NSRange) {
        let totalLength = textStorage?.length ?? 0
        let targetEnd = min(range.location + range.length, totalLength)
        textLayoutManager?.ensureLayout(for: NSRange(location: 0, length: targetEnd))
        scrollRangeToVisible(range)
        enclosingScrollView?.contentView.layoutSubtreeIfNeeded()
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        showFindIndicator(for: range)
    }
}

extension IbarotTextView {
    // MARK: - buildHighlightGroup (pengganti)

    /// Mengembalikan satu NSMenuItem dengan view horizontal (warna + underline).
    func buildHighlightGroup() -> [NSMenuItem] {
        [colorMenuItem, .separator()]
    }

    // MARK: - Actions dari AnnotationColorMenuView

    /// Dipanggil saat tombol warna ditekan di menu.
    /// sender.tag = index warna di UserDefaults.recentHighlightColors
    @objc func menuDidSelectColor(_ sender: NSButton) {
        // Tutup menu dulu
        dismissMenu(sender)

        let colors = UserDefaults.standard.recentHighlightColors
        guard sender.tag < colors.count else { return }
        let color = colors[sender.tag]

        applyHighlightWithColor(color)
    }

    /// Dipanggil saat tombol underline ditekan di menu.
    @objc func menuDidSelectUnderline(_ sender: NSButton) {
        dismissMenu(sender)
        underlineSelection(sender)
    }

    private func dismissMenu(_ sender: NSView) {
        var current: NSView? = sender
        while let superview = current?.superview {
            if let menuItem = current?.enclosingMenuItem,
               let menu = menuItem.menu
            {
                menu.cancelTracking() // Tutup paksa di sini
                break
            }
            current = superview
        }
    }
}

private extension IbarotTextView {
    func updatePullToNavigateSetup() {
        let isEnabled = onNavigatePrev != nil || onNavigateNext != nil

        guard isEnabled else {
            tearDownPullToNavigate()
            return
        }

        guard let scrollView = enclosingScrollView else {
            tearDownPullToNavigate()
            return
        }

        if observedScrollView !== scrollView {
            cleanUpObservedScrollView()
            observedScrollView = scrollView
            originalVerticalScrollElasticity = scrollView.verticalScrollElasticity
        }
        if scrollView.verticalScrollElasticity != .allowed {
            scrollView.verticalScrollElasticity = .allowed
        }

        let clipView = scrollView.contentView
        if observedClipView !== clipView {
            if let boundsDidChangeObserver {
                NotificationCenter.default.removeObserver(boundsDidChangeObserver)
                self.boundsDidChangeObserver = nil
            }
            clipView.postsBoundsChangedNotifications = true
            observedClipView = clipView
            boundsDidChangeObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleClipViewBoundsDidChange()
                }
            }
        }

        installPullIndicatorsIfNeeded(for: scrollView)
    }

    func installPullIndicatorsIfNeeded(for scrollView: NSScrollView) {
        guard let container = scrollView.superview else {
            removePullIndicators()
            return
        }

        if pullIndicatorContainer !== container {
            removePullIndicators()
            pullIndicatorContainer = container
        }

        if onNavigatePrev != nil, topPullIndicator == nil {
            let topIndicator = PullNavigationIndicatorView(direction: .prev)
            topIndicator.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(topIndicator, positioned: .above, relativeTo: scrollView)
            NSLayoutConstraint.activate([
                topIndicator.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
                topIndicator.topAnchor.constraint(equalTo: scrollView.safeAreaLayoutGuide.topAnchor, constant: 8),
                topIndicator.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            topPullIndicator = topIndicator
        } else if onNavigatePrev == nil {
            topPullIndicator?.removeFromSuperview()
            topPullIndicator = nil
        }

        if onNavigateNext != nil, bottomPullIndicator == nil {
            let bottomIndicator = PullNavigationIndicatorView(direction: .next)
            bottomIndicator.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(bottomIndicator, positioned: .above, relativeTo: scrollView)
            NSLayoutConstraint.activate([
                bottomIndicator.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
                bottomIndicator.bottomAnchor.constraint(equalTo: scrollView.safeAreaLayoutGuide.bottomAnchor, constant: -8),
                bottomIndicator.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            bottomPullIndicator = bottomIndicator
        } else if onNavigateNext == nil {
            bottomPullIndicator?.removeFromSuperview()
            bottomPullIndicator = nil
        }
    }

    func tearDownPullToNavigate() {
        resetPullStateAndIndicators()
        cleanUpObservedScrollView()
        removePullIndicators()
    }

    func cleanUpObservedScrollView() {
        if let boundsDidChangeObserver {
            NotificationCenter.default.removeObserver(boundsDidChangeObserver)
            self.boundsDidChangeObserver = nil
        }
        observedClipView = nil
        if let original = originalVerticalScrollElasticity, let scrollView = observedScrollView {
            scrollView.verticalScrollElasticity = original
        }
        originalVerticalScrollElasticity = nil
        observedScrollView = nil
    }

    func removePullIndicators() {
        topPullIndicator?.removeFromSuperview()
        bottomPullIndicator?.removeFromSuperview()
        topPullIndicator = nil
        bottomPullIndicator = nil
        pullIndicatorContainer = nil
    }

    func handleClipViewBoundsDidChange() {
        guard isTrackingScroll, let scrollView = enclosingScrollView else { return }
        let (isAtTop, isAtBottom) = pullBoundaryState(for: scrollView)
        if !isAtTop {
            gestureStartedAtTop = false
        }
        if !isAtBottom {
            gestureStartedAtBottom = false
        }
        if !isAtTop, !isAtBottom {
            resetPullProgressOnly()
        }
    }

    func beginPullTracking() {
        isTrackingScroll = true
        resetPullProgressOnly()
        if let scrollView = enclosingScrollView {
            let (isAtTop, isAtBottom) = pullBoundaryState(for: scrollView)
            gestureStartedAtTop = isAtTop
            gestureStartedAtBottom = isAtBottom
        } else {
            gestureStartedAtTop = false
            gestureStartedAtBottom = false
        }
    }

    func pullBoundaryState(for scrollView: NSScrollView) -> (
        isAtTop: Bool,
        isAtBottom: Bool
    ) {
        let clipView = scrollView.contentView
        let offsetY = clipView.bounds.origin.y
        let contentHeight = scrollView.documentView?.frame.height ?? bounds.height
        let boundsHeight = clipView.bounds.height
        let topInset = clipView.contentInsets.top
        let bottomInset = clipView.contentInsets.bottom

        let minOffsetY = -topInset
        let maxOffsetY = max(contentHeight + bottomInset - boundsHeight, minOffsetY)
        let edgeTolerance: CGFloat = 1.0

        return (
            offsetY <= minOffsetY + edgeTolerance,
            offsetY >= maxOffsetY - edgeTolerance
        )
    }

    func accumulatePullScrollDelta(_ event: NSEvent) {
        guard let scrollView = enclosingScrollView else { return }
        let (isAtTop, isAtBottom) = pullBoundaryState(for: scrollView)

        if !isAtTop {
            gestureStartedAtTop = false
        }
        if !isAtBottom {
            gestureStartedAtBottom = false
        }

        let canPullPrev = isAtTop && gestureStartedAtTop && onNavigatePrev != nil
        let canPullNext = isAtBottom && gestureStartedAtBottom && onNavigateNext != nil

        guard canPullPrev || canPullNext else {
            resetPullProgressOnly()
            return
        }

        let rawDeltaY = event.scrollingDeltaY
        if accumulatedPullDelta == 0, abs(event.scrollingDeltaX) > abs(rawDeltaY) {
            return
        }

        let deltaY = min(max(rawDeltaY, -maxPullDeltaPerEvent), maxPullDeltaPerEvent)

        var nextDelta = accumulatedPullDelta + deltaY
        if !canPullPrev {
            nextDelta = min(nextDelta, 0)
        }
        if !canPullNext {
            nextDelta = max(nextDelta, 0)
        }

        accumulatedPullDelta = nextDelta
        updatePullIndicatorsForAccumulatedDelta()
    }

    func updatePullIndicatorsForAccumulatedDelta() {
        let effectiveRange = max(pullThreshold - pullDeadZone, 1.0)
        let absDelta = abs(accumulatedPullDelta)
        let rawProgress = min(max((absDelta - pullDeadZone) / effectiveRange, 0), 1)
        let easedProgress = pow(rawProgress, 1.6)

        if accumulatedPullDelta > pullDeadZone, onNavigatePrev != nil {
            bottomPullIndicator?.reset()
            topPullIndicator?.updateProgress(easedProgress)
            activePullDirection = .prev
            updateThresholdReachedState(easedProgress >= 1.0)
        } else if accumulatedPullDelta < -pullDeadZone, onNavigateNext != nil {
            topPullIndicator?.reset()
            bottomPullIndicator?.updateProgress(easedProgress)
            activePullDirection = .next
            updateThresholdReachedState(easedProgress >= 1.0)
        } else {
            topPullIndicator?.reset()
            bottomPullIndicator?.reset()
            activePullDirection = nil
            resetThresholdState()
        }
    }

    func updateThresholdReachedState(_ reached: Bool) {
        if reached {
            guard !hasReachedPullThreshold, thresholdHoldTask == nil else { return }
            let holdDuration = thresholdHoldDuration
            thresholdHoldTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: holdDuration)
                guard !Task.isCancelled, let self else { return }
                self.thresholdHoldTask = nil
                self.hasReachedPullThreshold = true
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
        } else {
            resetThresholdState()
        }
    }

    func resetThresholdState() {
        thresholdHoldTask?.cancel()
        thresholdHoldTask = nil
        hasReachedPullThreshold = false
    }

    func consumePendingPullNavigation() -> PullDirection? {
        let direction = hasReachedPullThreshold ? activePullDirection : nil
        resetPullStateAndIndicators()
        return direction
    }

    func resetPullProgressOnly() {
        accumulatedPullDelta = 0
        activePullDirection = nil
        resetThresholdState()
        topPullIndicator?.reset()
        bottomPullIndicator?.reset()
    }

    func resetPullStateAndIndicators() {
        isTrackingScroll = false
        gestureStartedAtTop = false
        gestureStartedAtBottom = false
        resetPullProgressOnly()
    }

    func triggerPullNavigation(_ direction: PullDirection) {
        switch direction {
        case .prev:
            onNavigatePrev?()
        case .next:
            onNavigateNext?()
        }
    }
}
