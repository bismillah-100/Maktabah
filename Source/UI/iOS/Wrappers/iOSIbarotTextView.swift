import SwiftUI

/// A customized UITextView designed specifically for Arabic text and annotations, mirroring AppKit's IbarotTextView behavior.
class iOSCustomIbarotTextView: UITextView {
    var onHighlight: ((NSRange, String) -> Void)?
    var onUnderline: ((NSRange, String) -> Void)?

    var currentRenderResult: ArabicRenderResult?

    let state = TextViewState.shared

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        setupView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        textLayoutManager?.delegate = self
        isEditable = false
        isSelectable = true
        textAlignment = .natural
        semanticContentAttribute = .unspecified
        backgroundColor = state.backgroundColor.nsColor

        // Disable scrolling if we want SwiftUI ScrollView to handle it,
        // or enable it if this textView takes the whole screen.
        isScrollEnabled = true
        contentInsetAdjustmentBehavior = .always
        textContainerInset = UIEdgeInsets(
            top: 10, left: 10, bottom: 10, right: 10
        )
        linkTextAttributes = [:]

        // Font setup defaults
        font = state.currentFont
    }

    // MARK: - Actions for UIMenuController (Pre-iOS 16)

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(highlightSelection) || action == #selector(underlineSelection) {
            return selectedRange.length > 0
        }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc func highlightSelection() {
        guard selectedRange.length > 0 else { return }
        let sourceRange = currentRenderResult?.remapSourceRange(selectedRange) ?? selectedRange
        let sourceText = currentRenderResult?.sourceText ?? text ?? ""
        onHighlight?(sourceRange, sourceText)
    }

    @objc func underlineSelection() {
        guard selectedRange.length > 0 else { return }
        let sourceRange = currentRenderResult?.remapSourceRange(selectedRange) ?? selectedRange
        let sourceText = currentRenderResult?.sourceText ?? text ?? ""
        onUnderline?(sourceRange, sourceText)
    }

    var pendingRestoreOffset: CGFloat?
    var isRestoringScroll: Bool = false
    var pendingRestoreSelectedRange: NSRange?
    var isRestoringSelection: Bool = false
    private weak var activePopupOverlay: UIView?

    @MainActor
    func removeActivePopupOverlay() {
        activePopupOverlay?.layer.removeAllAnimations()
        activePopupOverlay?.removeFromSuperview()
        activePopupOverlay = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, bounds.height > 0, pendingRestoreSelectedRange != nil {
            applyPendingSelectionRestore()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if pendingRestoreOffset != nil {
            applyPendingScrollRestore()
        }
        if window != nil, bounds.height > 0, pendingRestoreSelectedRange != nil {
            applyPendingSelectionRestore()
        }
    }

    @MainActor
    func applyPendingSelectionRestore() {
        guard let range = pendingRestoreSelectedRange,
              window != nil,
              bounds.height > 0,
              textStorage.length > 0
        else { return }
        pendingRestoreSelectedRange = nil
        guard range.location != NSNotFound,
              range.location >= 0,
              range.location + range.length <= textStorage.length
        else { return }

        isRestoringSelection = true
        selectedRange = range
        DispatchQueue.main.async { [weak self] in
            self?.activateSelectionIfNeeded(for: range)
        }
    }

    @MainActor
    private func activateSelectionIfNeeded(for range: NSRange) {
        guard range.length > 0, window != nil, selectedRange == range, !isFirstResponder else {
            isRestoringSelection = false
            return
        }

        if let coordinator = activeDismissingTransitionCoordinator() {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                guard let self else { return }
                if window != nil, selectedRange == range, !isFirstResponder {
                    becomeFirstResponder()
                }
                isRestoringSelection = false
            }
        } else {
            becomeFirstResponder()
            isRestoringSelection = false
        }
    }

    private func activeDismissingTransitionCoordinator() -> UIViewControllerTransitionCoordinator? {
        var current = window?.rootViewController
        while let vc = current {
            if let presented = vc.presentedViewController {
                if let coordinator = presented.transitionCoordinator {
                    return coordinator
                }
                current = presented
            } else {
                break
            }
        }
        return nil
    }

    @MainActor
    func clearSelection() {
        let wasRestoring = isRestoringSelection
        isRestoringSelection = true
        selectedRange = .init(location: 0, length: 0)
        isRestoringSelection = wasRestoring
    }

    @MainActor
    func applyPendingScrollRestore() {
        guard let targetDocY = pendingRestoreOffset, bounds.height > 0 else { return }
        pendingRestoreOffset = nil
        isRestoringScroll = true

        let effectiveTopInset = max(adjustedContentInset.top, safeAreaInsets.top)
        if targetDocY <= 0 {
            let topOffset = CGPoint(x: 0, y: -effectiveTopInset)
            setContentOffset(topOffset, animated: false)
            isRestoringScroll = false
            return
        }

        if let tlm = textLayoutManager {
            let viewportHeight = max(bounds.height, 400)
            let targetLayoutY = targetDocY + viewportHeight
            tlm.enumerateTextLayoutFragments(
                from: tlm.documentRange.location,
                options: [.ensuresLayout]
            ) { fragment in
                fragment.layoutFragmentFrame.maxY < targetLayoutY
            }

            let laidOutHeight = tlm.usageBoundsForTextContainer.height + textContainerInset.top + textContainerInset.bottom
            if laidOutHeight > contentSize.height {
                contentSize = CGSize(width: bounds.width, height: laidOutHeight)
            }
        }

        let targetOffsetY = targetDocY - effectiveTopInset
        setContentOffset(CGPoint(x: 0, y: targetOffsetY), animated: false)
        textLayoutManager?.textViewportLayoutController.layoutViewport()

        DispatchQueue.main.async { [weak self] in
            self?.isRestoringScroll = false
        }
    }

    @MainActor
    func highlighAndScrollToAnns(_ ann: Annotation) async {
        let range = displayedRange(for: ann)
        guard range.location >= 0, range.length > 0 else { return }
        textLayoutManager?.ensureLayout(for: range)
        scrollRangeToVisible(range)
        await popupText(for: [range])
    }

    @MainActor
    func popupText(for ranges: [NSRange]) async {
        textLayoutManager?.ensureLayout(for: ranges)

        try? await Task.sleep(for: .seconds(0.15))
        guard !Task.isCancelled else { return }

        let nsString = textStorage.string as NSString
        guard let firstRange = ranges.first,
              firstRange.location >= 0,
              firstRange.length > 0,
              firstRange.location + firstRange.length <= nsString.length else { return }

        let path = calculateHighlightPath(for: ranges)
        let totalRect = path.bounds
        guard !totalRect.isNull, totalRect.width > 0, totalRect.height > 0 else { return }

        removeActivePopupOverlay()
        let containerView = makePopupOverlay(ranges: ranges, path: path, totalRect: totalRect)
        animatePopupOverlay(containerView)
    }

    @MainActor
    private func makePopupOverlay(
        ranges: [NSRange],
        path: UIBezierPath,
        totalRect: CGRect
    ) -> UIView {
        let containerView = UIView(frame: totalRect)
        containerView.alpha = 0
        containerView.transform = CGAffineTransform(scaleX: 1.35, y: 1.4)

        let bgLayer = CAShapeLayer()
        let shiftedPath = UIBezierPath(cgPath: path.cgPath)
        shiftedPath.apply(CGAffineTransform(translationX: -totalRect.minX, y: -totalRect.minY))
        bgLayer.path = shiftedPath.cgPath
        bgLayer.fillColor = UIColor.systemYellow.cgColor
        containerView.layer.addSublayer(bgLayer)

        let textOverlay = createOverlayTextView(for: ranges, totalRect: totalRect)
        containerView.addSubview(textOverlay)
        addSubview(containerView)
        activePopupOverlay = containerView
        return containerView
    }

    @MainActor
    private func animatePopupOverlay(_ containerView: UIView) {
        UIView.animate(
            withDuration: 0.25, delay: 0,
            usingSpringWithDamping: 0.45, initialSpringVelocity: 1.2,
            options: [],
            animations: { [weak containerView] in
                containerView?.alpha = 1
                containerView?.transform = .identity
            }
        ) { [weak self, weak containerView] finished in
            guard let self, let containerView, finished, self.activePopupOverlay === containerView else {
                containerView?.removeFromSuperview()
                return
            }
            UIView.animate(
                withDuration: 0.25, delay: 0,
                options: .curveEaseIn,
                animations: { [weak containerView] in
                    containerView?.alpha = 0
                    containerView?.transform = CGAffineTransform(scaleX: 0.95, y: 0.95)
                }
            ) { [weak self, weak containerView] _ in
                containerView?.removeFromSuperview()
                if self?.activePopupOverlay === containerView {
                    self?.activePopupOverlay = nil
                }
            }
        }
    }

    private func calculateHighlightPath(
        for ranges: [NSRange],
        in targetView: UITextView? = nil
    ) -> UIBezierPath {
        let tv = targetView ?? self
        let path = UIBezierPath()
        for range in ranges {
            guard let startPos = tv.position(from: tv.beginningOfDocument, offset: range.location),
                  let endPos = tv.position(from: startPos, offset: range.length),
                  let textRange = tv.textRange(from: startPos, to: endPos) else { continue }

            let rects = tv.selectionRects(for: textRange)
            for selectionRect in rects {
                let rect = selectionRect.rect
                guard rect.width > 0, rect.height > 0 else { continue }
                path.append(UIBezierPath(rect: rect.insetBy(dx: -2, dy: -2)))
            }
        }
        return path
    }

    private func createOverlayTextView(for ranges: [NSRange], totalRect: CGRect) -> UITextView {
        let fullText = textStorage.string as NSString
        let validRanges = ranges.filter {
            $0.location >= 0 && $0.length > 0 && $0.location + $0.length <= fullText.length
        }
        guard let first = validRanges.first else { return UITextView() }

        // 1. Ambil batas paragraf penuh yang menaungi ranges agar word-wrap & RTL identik
        let combinedRange = validRanges.dropFirst().reduce(first) { NSUnionRange($0, $1) }
        let paragraphRange = fullText.paragraphRange(for: combinedRange)

        // 2. Salin hanya attributed string untuk paragraf tersebut
        let attrText = NSMutableAttributedString(
            attributedString: textStorage.attributedSubstring(from: paragraphRange)
        )
        let fullRangeLocal = NSRange(location: 0, length: attrText.length)

        attrText.addAttribute(.foregroundColor, value: UIColor.clear, range: fullRangeLocal)
        attrText.removeAttribute(.link, range: fullRangeLocal)
        attrText.removeAttribute(.backgroundColor, range: fullRangeLocal)
        attrText.removeAttribute(.underlineStyle, range: fullRangeLocal)
        attrText.removeAttribute(.underlineColor, range: fullRangeLocal)

        let localRanges: [NSRange] = validRanges.map {
            NSRange(location: $0.location - paragraphRange.location, length: $0.length)
        }
        for rng in localRanges {
            guard rng.location >= 0, rng.location + rng.length <= attrText.length else { continue }
            attrText.addAttribute(.foregroundColor, value: UIColor.black, range: rng)
        }

        // 3. Konfigurasi properti UITextView SEBELUM mengisi attributedText
        // agar UIKit tidak menimpa NSParagraphStyle (lineHeight).
        let textOverlay = UITextView(
            frame: CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, totalRect.height * 2))
        )
        textOverlay.backgroundColor = .clear
        textOverlay.isScrollEnabled = false
        textOverlay.isEditable = false
        textOverlay.isSelectable = false
        textOverlay.textAlignment = textAlignment
        textOverlay.semanticContentAttribute = semanticContentAttribute
        textOverlay.textContainerInset = textContainerInset
        textOverlay.textContainer.lineFragmentPadding = textContainer.lineFragmentPadding
        textOverlay.clipsToBounds = false

        textOverlay.attributedText = attrText

        // 4. Pastikan TextKit 2 merampungkan layout untuk paragraf ini
        let fitSize = textOverlay.sizeThatFits(
            CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        )
        textOverlay.frame.size = CGSize(width: bounds.width, height: max(fitSize.height, totalRect.height))
        textOverlay.textLayoutManager?.ensureLayout(for: localRanges)
        textOverlay.layoutIfNeeded()

        // 5. Anchor langsung menggunakan koordinat selectionRects di dalam textOverlay sendiri
        let overlayRect = calculateHighlightPath(for: localRanges, in: textOverlay).bounds
        if !overlayRect.isNull, overlayRect.width > 0, overlayRect.height > 0 {
            textOverlay.frame.origin = CGPoint(x: -overlayRect.minX, y: -overlayRect.minY)
        } else {
            textOverlay.frame.origin = CGPoint(x: -totalRect.minX, y: -totalRect.minY)
        }

        return textOverlay
    }

    func displayedRange(for annotation: Annotation) -> NSRange {
        let state = TextViewState.shared
        let range = state.showHarakat ? annotation.rangeDiacritics : annotation.range
        return displayedRange(forStoredRange: range)
    }

    private func displayedRange(forStoredRange range: NSRange) -> NSRange {
        currentRenderResult?.remapDisplayedRange(range) ?? range
    }
}

final class IbarotContainerView: UIView {
    weak var scrollView: UIScrollView?
    private weak var registeredHost: UIViewController?
    private weak var styledHostView: UIView?
    private var originalHostBackgroundColor: UIColor?
    private weak var styledTopView: UIView?
    private var originalTopBackgroundColor: UIColor?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncContentScrollViewRegistration(active: window != nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil {
            syncContentScrollViewRegistration(active: true)
        }
    }

    func syncHostBackgroundColor() {
        guard window != nil,
              let color = backgroundColor,
              let hostingVC = findHostingViewController()
        else { return }

        if styledHostView !== hostingVC.view {
            restoreStyledHostBackgroundColor()
            styledHostView = hostingVC.view
            originalHostBackgroundColor = hostingVC.view.backgroundColor
        }
        if hostingVC.view.backgroundColor != color {
            hostingVC.view.backgroundColor = color
        }

        let topView = hostingVC.navigationController?.topViewController
            .flatMap { topVC in
                topVC !== hostingVC && isDescendant(of: topVC.view) ? topVC.view : nil
            }

        if styledTopView !== topView {
            restoreStyledTopBackgroundColor()
            styledTopView = topView
            originalTopBackgroundColor = topView?.backgroundColor
        }
        if let topView, topView.backgroundColor != color {
            topView.backgroundColor = color
        }
    }

    private func syncContentScrollViewRegistration(active: Bool) {
        if active {
            guard let scrollView, let host = findHostingViewController() else { return }
            if registeredHost !== host {
                restoreStyledBackgroundColors()
            }
            if registeredHost !== host ||
                host.contentScrollView(for: .top) !== scrollView ||
                host.contentScrollView(for: .bottom) !== scrollView
            {
                host.setContentScrollView(scrollView, for: [.top, .bottom])
                registeredHost = host
            }
            syncHostBackgroundColor()
        } else {
            if let host = registeredHost {
                if host.contentScrollView(for: .top) === scrollView {
                    host.setContentScrollView(nil, for: .top)
                }
                if host.contentScrollView(for: .bottom) === scrollView {
                    host.setContentScrollView(nil, for: .bottom)
                }
            }
            restoreStyledBackgroundColors()
            registeredHost = nil
        }
    }

    private func restoreStyledBackgroundColors() {
        restoreStyledHostBackgroundColor()
        restoreStyledTopBackgroundColor()
    }

    private func restoreStyledHostBackgroundColor() {
        if let view = styledHostView,
           view.backgroundColor == backgroundColor
        {
            view.backgroundColor = originalHostBackgroundColor
        }
        styledHostView = nil
        originalHostBackgroundColor = nil
    }

    private func restoreStyledTopBackgroundColor() {
        if let view = styledTopView,
           view.backgroundColor == backgroundColor
        {
            view.backgroundColor = originalTopBackgroundColor
        }
        styledTopView = nil
        originalTopBackgroundColor = nil
    }

    private func findHostingViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController {
                return vc
            }
            responder = next
        }
        return nil
    }
}

// MARK: - Pull Navigation Indicator

enum PullDirection {
    case prev, next
}

class PullNavigationIndicatorView: UIView {
    private let chevronView = UIImageView()
    private let label = UILabel()
    private let stackView = UIStackView()
    private let direction: PullDirection

    init(direction: PullDirection) {
        self.direction = direction
        super.init(frame: .zero)
        setupView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        let symbolName = direction == .prev ? "chevron.compact.up" : "chevron.compact.down"
        let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        chevronView.image = UIImage(systemName: symbolName, withConfiguration: config)
        chevronView.tintColor = .secondaryLabel
        chevronView.contentMode = .scaleAspectFit

        label.text = direction == .prev
            ? String(localized: "Previous Page")
            : String(localized: "Next Page")
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.textAlignment = .center

        if direction == .prev {
            stackView.addArrangedSubview(chevronView)
            stackView.addArrangedSubview(label)
        } else {
            stackView.addArrangedSubview(label)
            stackView.addArrangedSubview(chevronView)
        }
        stackView.axis = .vertical
        stackView.alignment = .center
        stackView.spacing = 2
        stackView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        alpha = 0
    }

    func updateProgress(_ progress: CGFloat) {
        let clamped = min(max(progress, 0), 1)
        alpha = clamped
        let scale = 0.8 + 0.2 * clamped
        transform = CGAffineTransform(scaleX: scale, y: scale)

        if clamped >= 1.0 {
            chevronView.tintColor = .label
            label.textColor = .label
        } else {
            chevronView.tintColor = .secondaryLabel
            label.textColor = .secondaryLabel
        }
    }

    func reset() {
        UIView.animate(withDuration: 0.2) {
            self.alpha = 0
            self.transform = .identity
        }
    }
}

/// SwiftUI Wrapper for iOSCustomIbarotTextView
struct iOSIbarotTextView: UIViewRepresentable {
    @Binding var text: String
    var annotations: [Annotation] = []
    var searchEvent: ReaderHighlightEvent?
    var annotationEvent: ReaderAnnotationEvent?
    var isMultiLanguage: Bool = false
    var isImported: Bool = false
    var enhancedUnderline: Bool = false

    var viewModel: ReaderViewModel

    // Callbacks for the ViewModel to handle menu actions
    var onAddAnnotation: ((NSRange, AnnotationMode, String, UIColor) -> Void)?
    var onTapAnnotation: ((Int64) -> Void)?

    // Pull-to-navigate callbacks
    var onNavigateNext: (() -> Void)?
    var onNavigatePrev: (() -> Void)?

    var state = TextViewState.shared

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIView {
        let container = IbarotContainerView()
        let textView = iOSCustomIbarotTextView()

        applyBackgroundColor(state.backgroundColor.nsColor,
                             to: container, textView: textView)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.delegate = context.coordinator
        textView.alwaysBounceVertical = true
        container.scrollView = textView
        context.coordinator.textView = textView

        setupClosure(for: textView, context: context)
        container.addSubview(textView)

        // Pull navigation indicators
        let topIndicator = PullNavigationIndicatorView(direction: .prev)
        topIndicator.translatesAutoresizingMaskIntoConstraints = false
        topIndicator.tag = 1001
        container.addSubview(topIndicator)

        let bottomIndicator = PullNavigationIndicatorView(direction: .next)
        bottomIndicator.translatesAutoresizingMaskIntoConstraints = false
        bottomIndicator.tag = 1002
        container.addSubview(bottomIndicator)

        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: container.topAnchor),
            textView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            topIndicator.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            topIndicator.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 8),
            topIndicator.heightAnchor.constraint(equalToConstant: 44),

            bottomIndicator.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            bottomIndicator.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            bottomIndicator.heightAnchor.constraint(equalToConstant: 44),
        ])

        context.coordinator.topIndicator = topIndicator
        context.coordinator.bottomIndicator = bottomIndicator

        return container
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.cancelAnimation()
        if coordinator.currentViewModel?.stateClosureOwnerId == coordinator.ownerId {
            coordinator.flushStateToCurrentViewModel()
            coordinator.currentViewModel?.fetchScrollPosition = nil
            coordinator.currentViewModel?.fetchSelectedRange = nil
            coordinator.currentViewModel?.stateClosureOwnerId = nil
        }
        coordinator.currentViewModel = nil
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let container = uiView as? IbarotContainerView,
              let textView = container.scrollView as? iOSCustomIbarotTextView
        else { return }

        applyBackgroundColor(state.backgroundColor.nsColor,
                             to: container, textView: textView)

        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.currentViewModelId != viewModel.id {
            if let oldViewModel = coordinator.currentViewModel,
               oldViewModel.stateClosureOwnerId == coordinator.ownerId
            {
                coordinator.flushStateToCurrentViewModel()
                oldViewModel.fetchScrollPosition = nil
                oldViewModel.fetchSelectedRange = nil
                oldViewModel.stateClosureOwnerId = nil
            }
            coordinator.currentViewModelId = viewModel.id
            coordinator.currentViewModel = viewModel
            coordinator.lastKnownScrollPosition = viewModel.readerState.scrollPosition
            coordinator.lastKnownSelectedRange = viewModel.readerState.selectedRange
            coordinator.cancelAnimation()
        }

        updateTextAlignmentAndSemantics(for: textView)
        setupViewModelClosure(for: textView, context: context)

        if coordinator.lastBackgroundColorIndex != state.backgroundColorIndex {
            coordinator.lastBackgroundColorIndex = state.backgroundColorIndex
            if let tlm = textView.textLayoutManager {
                tlm.invalidateLayout(for: tlm.documentRange)
                textView.setNeedsDisplay()
            }
        }

        let rendered = resolveRenderedContent(textView: textView, context: context)

        restoreScrollAndSelectionIfNeeded(textView: textView, context: context)
        handleTargetAnnotationAndSearchHighlight(
            textView: textView,
            context: context,
            searchRanges: rendered.searchRanges
        )
    }

    private func setupClosure(for textView: iOSCustomIbarotTextView, context: Context) {
        textView.onHighlight = { sourceRange, sourceText in
            let color = UserDefaults.standard.recentHighlightColors.first ?? .yellow
            onAddAnnotation?(sourceRange, .highlight, sourceText, color)
        }
        textView.onUnderline = { sourceRange, sourceText in
            let color = UserDefaults.standard.recentUnderlineColors.first ?? .label
            onAddAnnotation?(sourceRange, .underline, sourceText, color)
        }

        setupViewModelClosure(for: textView, context: context)
    }

    private func setupViewModelClosure(for textView: iOSCustomIbarotTextView, context: Context) {
        viewModel.stateClosureOwnerId = context.coordinator.ownerId
        viewModel.fetchScrollPosition = { [weak textView, weak coordinator = context.coordinator] in
            guard let textView,
                  textView.window != nil,
                  !textView.isRestoringScroll,
                  textView.bounds.height > 0
            else {
                return coordinator?.lastKnownScrollPosition
            }

            let effectiveTopInset = max(textView.adjustedContentInset.top, textView.safeAreaInsets.top)
            let liveDocY = max(0, textView.contentOffset.y + effectiveTopInset)

            if liveDocY <= 0, let cached = coordinator?.lastKnownScrollPosition, cached.y > 0 {
                return cached
            }

            let pos = CGPoint(x: 0, y: liveDocY)
            coordinator?.lastKnownScrollPosition = pos
            return pos
        }
        viewModel.fetchSelectedRange = { [weak textView, weak coordinator = context.coordinator] in
            guard let textView,
                  textView.window != nil,
                  !textView.isRestoringScroll,
                  !textView.isRestoringSelection,
                  textView.bounds.height > 0
            else {
                return coordinator?.lastKnownSelectedRange
            }

            let range = textView.selectedRange
            if range.location != NSNotFound, range.length > 0 {
                coordinator?.lastKnownSelectedRange = range
                return range
            }
            return coordinator?.lastKnownSelectedRange
        }
    }

    private func resolveRenderedContent(
        textView: iOSCustomIbarotTextView,
        context: Context
    ) -> RenderedAttributedContent {
        let isSearchEventForThisContent = searchEvent != nil && searchEvent?.contentId == viewModel.currentContentId
        let activeSearchEventId = isSearchEventForThisContent ? searchEvent?.id : nil

        let currentKey = RenderCacheKey(
            bookId: viewModel.currentBook?.id,
            contentId: viewModel.currentContentId,
            text: text,
            annotations: annotations,
            searchEventId: activeSearchEventId,
            showHarakat: state.showHarakat,
            clickableAnnotation: state.clickableAnnotation,
            enhancedUnderline: enhancedUnderline,
            isMultiLanguage: isMultiLanguage,
            isImported: isImported,
            fontName: state.fontName,
            fontSize: state.fontSize,
            lineHeight: state.lineHeight
        )

        if let lastKey = context.coordinator.lastRenderKey, lastKey == currentKey,
           let cached = context.coordinator.lastRenderedContent
        {
            return cached
        }

        let newlyRendered = renderAttributedContent(
            textView: textView,
            context: context,
            isSearchEventForThisContent: isSearchEventForThisContent
        )
        context.coordinator.lastRenderKey = currentKey
        context.coordinator.lastRenderedContent = newlyRendered

        let wasRestoringSelection = textView.isRestoringSelection
        textView.isRestoringSelection = true
        textView.attributedText = newlyRendered.attributedString
        textView.isRestoringSelection = wasRestoringSelection
        textView.invalidateIntrinsicContentSize()
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        return newlyRendered
    }

    private func updateTextAlignmentAndSemantics(for textView: iOSCustomIbarotTextView) {
        let targetAlignment: NSTextAlignment = isMultiLanguage ? .natural : .right
        if textView.textAlignment != targetAlignment {
            textView.textAlignment = targetAlignment
        }

        let targetSemantic: UISemanticContentAttribute = isMultiLanguage ? .unspecified : .forceRightToLeft
        if textView.semanticContentAttribute != targetSemantic {
            textView.semanticContentAttribute = targetSemantic
        }
    }

    struct RenderCacheKey: Equatable {
        let bookId: Int?
        let contentId: Int
        let text: String
        let annotations: [Annotation]
        let searchEventId: UUID?
        let showHarakat: Bool
        let clickableAnnotation: Bool
        let enhancedUnderline: Bool
        let isMultiLanguage: Bool
        let isImported: Bool
        let fontName: String
        let fontSize: CGFloat
        let lineHeight: Double
    }

    struct RenderedAttributedContent {
        let attributedString: NSMutableAttributedString
        let searchRanges: [NSRange]
    }

    private func renderAttributedContent(
        textView: iOSCustomIbarotTextView,
        context: Context,
        isSearchEventForThisContent: Bool
    ) -> RenderedAttributedContent {
        let renderer = ArabicTextRenderer()
        let renderResult = renderer.render(
            bookId: viewModel.currentBook?.id,
            contentId: viewModel.currentContentId,
            text: text,
            highlightColor: UIColor.header,
            showHarakat: state.showHarakat,
            isMultiLanguage: isMultiLanguage,
            isImported: isImported
        )

        textView.currentRenderResult = renderResult
        context.coordinator.currentRenderResult = renderResult

        let attributedString = NSMutableAttributedString(attributedString: renderResult.attributedString)
        renderer.applyAnnotations(
            annotations,
            to: attributedString,
            showHarakat: state.showHarakat,
            replacementEvents: renderResult.replacementEvents
        )

        if state.clickableAnnotation {
            applyClickableAnnotationLinks(to: attributedString)
        }

        var searchRanges: [NSRange] = []

        if isSearchEventForThisContent, let event = searchEvent, !event.query.isEmpty {
            if event.isTOC {
                if let range = attributedString.string.findTOCMatchingRange(title: event.query) {
                    searchRanges = [range]
                }
            } else {
                searchRanges = attributedString.highlightSearchText(
                    searchText: event.query,
                    mode: event.mode,
                    baseColor: .highlightText,
                    nearDistance: event.nearDistance
                )
            }
        }

        return RenderedAttributedContent(
            attributedString: attributedString,
            searchRanges: searchRanges
        )
    }

    private func applyBackgroundColor(
        _ color: UIColor,
        to container: IbarotContainerView,
        textView: iOSCustomIbarotTextView
    ) {
        let containerChanged = container.backgroundColor != color
        if containerChanged {
            container.backgroundColor = color
        }
        if textView.backgroundColor != color {
            textView.backgroundColor = color
        }
        if containerChanged {
            container.syncHostBackgroundColor()
        }
    }

    private func applyClickableAnnotationLinks(to attributedString: NSMutableAttributedString) {
        attributedString.enumerateAttribute(
            NSAttributedString.Key("annotationID"),
            in: NSRange(location: 0, length: attributedString.length)
        ) { value, range, _ in
            if let id = value as? Int64, let url = URL(string: "annotation://\(id)") {
                attributedString.addAttribute(.link, value: url, range: range)
            }
        }
    }

    private func restoreScrollAndSelectionIfNeeded(textView: iOSCustomIbarotTextView, context: Context) {
        let isNewContent = context.coordinator.restoredContentId != viewModel.currentContentId
            || context.coordinator.restoredBookId != viewModel.currentBook?.id
        guard isNewContent || viewModel.needsScrollRestore else { return }

        let targetDocY = viewModel.readerState.scrollPosition?.y ?? (isNewContent ? 0 : nil)
        if let targetDocY {
            context.coordinator.lastKnownScrollPosition = CGPoint(x: 0, y: targetDocY)
            textView.pendingRestoreOffset = targetDocY
            if textView.bounds.height > 0 {
                textView.applyPendingScrollRestore()
            }
        }

        if let range = viewModel.readerState.selectedRange,
           range.location != NSNotFound,
           range.location >= 0,
           range.length > 0,
           range.location + range.length <= textView.textStorage.length
        {
            context.coordinator.lastKnownSelectedRange = range
            textView.pendingRestoreSelectedRange = range
            if textView.window != nil, textView.bounds.height > 0 {
                textView.applyPendingSelectionRestore()
            }
        } else if textView.textStorage.length > 0 {
            context.coordinator.lastKnownSelectedRange = nil
            textView.pendingRestoreSelectedRange = nil
            textView.clearSelection()
        }
        viewModel.needsScrollRestore = false
        context.coordinator.restoredContentId = viewModel.currentContentId
        context.coordinator.restoredBookId = viewModel.currentBook?.id
    }

    private func handleTargetAnnotationAndSearchHighlight(
        textView: iOSCustomIbarotTextView,
        context: Context,
        searchRanges: [NSRange]
    ) {
        guard textView.window != nil else { return }

        if let event = annotationEvent,
           event.annotation.contentId == viewModel.currentContentId,
           context.coordinator.lastHandledAnnotationEventId != event.id
        {
            context.coordinator.lastHandledAnnotationEventId = event.id
            context.coordinator.animationTask?.cancel()
            context.coordinator.animationTask = Task { @MainActor [weak textView] in
                await textView?.highlighAndScrollToAnns(event.annotation)
            }
        }

        if let event = searchEvent,
           event.contentId == viewModel.currentContentId,
           !searchRanges.isEmpty || event.isTOC,
           viewModel.handledSearchEventId != event.id
        {
            viewModel.handledSearchEventId = event.id
            context.coordinator.animationTask?.cancel()
            context.coordinator.animationTask = Task { @MainActor [weak textView] in
                if let firstRange = searchRanges.first {
                    textView?.textLayoutManager?.ensureLayout(for: firstRange)
                    textView?.scrollRangeToVisible(firstRange)
                    await textView?.popupText(for: searchRanges)
                } else if event.isTOC, let tv = textView {
                    let effectiveTopInset = max(tv.adjustedContentInset.top, tv.safeAreaInsets.top)
                    tv.setContentOffset(CGPoint(x: 0, y: -effectiveTopInset), animated: true)
                }
            }
        }
    }

    class Coordinator: NSObject, UITextViewDelegate {
        let ownerId = UUID()
        var parent: iOSIbarotTextView
        var currentRenderResult: ArabicRenderResult?
        var restoredBookId: Int?
        var restoredContentId: Int?
        var lastKnownScrollPosition: CGPoint?
        var lastKnownSelectedRange: NSRange?
        var lastHandledAnnotationEventId: UUID?
        var currentViewModelId: UUID?
        weak var currentViewModel: ReaderViewModel?
        weak var textView: iOSCustomIbarotTextView?
        var lastRenderKey: RenderCacheKey?
        var lastRenderedContent: RenderedAttributedContent?
        var lastBackgroundColorIndex: Int?
        var animationTask: Task<Void, Never>?

        // Pull-to-navigate state
        weak var topIndicator: PullNavigationIndicatorView?
        weak var bottomIndicator: PullNavigationIndicatorView?
        private let pullThreshold: CGFloat = 80
        private var hasTriggeredHaptic = false
        private var activePullDirection: PullDirection?
        private let hapticGenerator = UIImpactFeedbackGenerator(style: .medium)

        init(_ parent: iOSIbarotTextView) {
            self.parent = parent
            self.currentViewModelId = parent.viewModel.id
            self.currentViewModel = parent.viewModel
            self.lastKnownScrollPosition = parent.viewModel.readerState.scrollPosition
            self.lastKnownSelectedRange = parent.viewModel.readerState.selectedRange
        }

        @MainActor
        func flushStateToCurrentViewModel() {
            guard let vm = currentViewModel,
                  vm.currentBook?.id == restoredBookId,
                  vm.currentContentId == restoredContentId
            else { return }
            if let scroll = lastKnownScrollPosition {
                vm.readerState.scrollPosition = scroll
            }
            vm.readerState.selectedRange = lastKnownSelectedRange
        }

        deinit {
            animationTask?.cancel()
        }

        @MainActor
        func cancelAnimation() {
            animationTask?.cancel()
            animationTask = nil
            lastHandledAnnotationEventId = nil
            textView?.removeActivePopupOverlay()
        }

        // MARK: - Pull-to-Navigate Scroll Detection

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking {
                updateLastKnownScrollPosition(from: scrollView)
            }

            let offsetY = scrollView.contentOffset.y
            let contentHeight = scrollView.contentSize.height
            let boundsHeight = scrollView.bounds.height
            let adjustedTopInset = scrollView.adjustedContentInset.top
            let adjustedBottomInset = scrollView.adjustedContentInset.bottom

            // 1. Batas Atas (Previous Page)
            let topOverscroll = -(offsetY + adjustedTopInset)
            let isTopOverscrolling = handleOverscroll(
                topOverscroll,
                direction: .prev,
                scrollView: scrollView,
                onUpdate: { [weak self] progress in self?.topIndicator?.updateProgress(progress) },
                onReset: { [weak self] in self?.topIndicator?.reset() }
            )

            if isTopOverscrolling { return }

            // 2. Batas Bawah (Next Page)
            let maxOffsetY = contentHeight + adjustedBottomInset - boundsHeight
            let effectiveMaxOffsetY = max(maxOffsetY, -adjustedTopInset)
            let bottomOverscroll = offsetY - effectiveMaxOffsetY

            let isBottomOverscrolling = handleOverscroll(
                bottomOverscroll,
                direction: .next,
                scrollView: scrollView,
                onUpdate: { [weak self] progress in self?.bottomIndicator?.updateProgress(progress) },
                onReset: { [weak self] in self?.bottomIndicator?.reset() }
            )

            if isBottomOverscrolling { return }

            // Bersihkan state jika dilepas di posisi tengah/normal
            if !scrollView.isTracking {
                activePullDirection = nil
            }
        }

        private func handleOverscroll(
            _ overscroll: CGFloat,
            direction: PullDirection,
            scrollView: UIScrollView,
            onUpdate: (CGFloat) -> Void,
            onReset: () -> Void
        ) -> Bool {
            if overscroll > 0 {
                if scrollView.isTracking {
                    let progress = min(overscroll / pullThreshold, 1.0)
                    onUpdate(progress)
                    activePullDirection = direction

                    if overscroll >= pullThreshold {
                        if !hasTriggeredHaptic {
                            hasTriggeredHaptic = true
                            hapticGenerator.impactOccurred()
                        }
                    } else {
                        hasTriggeredHaptic = false
                    }

                    if !hasTriggeredHaptic {
                        hapticGenerator.prepare()
                    }
                }
                return true // Mengembalikan true untuk menandakan state sedang overscroll
            } else {
                onReset()
                return false
            }
        }

        func updateLastKnownScrollPosition(from scrollView: UIScrollView) {
            guard let customTextView = scrollView as? iOSCustomIbarotTextView,
                  !customTextView.isRestoringScroll,
                  scrollView.window != nil,
                  scrollView.bounds.height > 0
            else { return }
            let topInset = max(scrollView.adjustedContentInset.top, scrollView.safeAreaInsets.top)
            let docY = max(0, scrollView.contentOffset.y + topInset)
            let pos = CGPoint(x: 0, y: docY)
            lastKnownScrollPosition = pos
            parent.viewModel.readerState.scrollPosition = pos
        }

        func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
            updateLastKnownScrollPosition(from: scrollView)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            updateLastKnownScrollPosition(from: scrollView)

            defer {
                hasTriggeredHaptic = false
                activePullDirection = nil
                topIndicator?.reset()
                bottomIndicator?.reset()
            }

            guard hasTriggeredHaptic, let direction = activePullDirection else { return }

            switch direction {
            case .prev:
                parent.onNavigatePrev?()
            case .next:
                parent.onNavigateNext?()
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            updateLastKnownScrollPosition(from: scrollView)
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            updateLastKnownScrollPosition(from: scrollView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let customTextView = textView as? iOSCustomIbarotTextView,
                  !customTextView.isRestoringScroll,
                  !customTextView.isRestoringSelection,
                  textView.window != nil,
                  textView.bounds.height > 0
            else { return }

            let range = textView.selectedRange
            let normalized: NSRange? = (range.location != NSNotFound && range.length > 0) ? range : nil
            lastKnownSelectedRange = normalized
            parent.viewModel.readerState.selectedRange = normalized
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            // 1. Check if the item is a link
            if case let .link(url) = textItem.content {
                // 2. Extract your custom logic
                if url.scheme == "annotation",
                   let idString = url.host,
                   let annId = Int64(idString)
                {
                    // 3. Return an action that performs your logic
                    return UIAction { [weak self] _ in
                        self?.parent.onTapAnnotation?(annId)
                    }
                }
            }

            // 4. Return the default action for normal links
            return defaultAction
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0 else { return nil }

            let sourceRange = currentRenderResult?.remapSourceRange(range) ?? range
            let sourceText = currentRenderResult?.sourceText ?? textView.text ?? ""

            let menuChildren: [UIMenuElement] = if let existing = parent.viewModel.findBestAnnotation(for: sourceRange) {
                buildExistingAnnotationMenuChildren(for: existing)
            } else {
                buildNewAnnotationMenuChildren(sourceRange: sourceRange, sourceText: sourceText)
            }

            var actions = suggestedActions
            if let shareContent = shareContent(sourceText: sourceText, sourceRange: sourceRange) {
                let shareAction = UIAction(
                    title: String(localized: "Share with Reference"),
                    image: UIImage(systemName: "square.and.arrow.up")
                ) { [weak self, weak textView] _ in
                    guard let self, let textView else { return }
                    presentShareSheet(content: shareContent, from: textView, selectedRange: range)
                }
                actions.insert(shareAction, at: 1)
            }

            let customMenu = UIMenu(
                title: String(localized: .annotation),
                image: UIImage(systemName: "highlighter"),
                children: menuChildren
            )
            actions.insert(customMenu, at: 1)
            return UIMenu(children: actions)
        }

        private func buildExistingAnnotationMenuChildren(for existing: Annotation) -> [UIMenuElement] {
            let editAction = UIAction(
                title: String(localized: .Annotation.editNote),
                image: UIImage(systemName: "square.and.pencil")
            ) { [weak self] _ in
                if let id = existing.id {
                    self?.parent.onTapAnnotation?(id)
                }
            }

            let deleteTitle = existing.note == nil ? String(localized: .Annotation.deleteHighlight) : String(localized: .Annotation.deleteHighlightNote)
            let deleteAction = UIAction(
                title: deleteTitle,
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                if let id = existing.id {
                    try? self?.parent.viewModel.deleteAnnotation(id: id)
                }
            }

            return [editAction, deleteAction]
        }

        private func buildNewAnnotationMenuChildren(sourceRange: NSRange, sourceText: String) -> [UIMenuElement] {
            let colors = Array(UserDefaults.standard.recentHighlightColors.prefix(UserDefaults.maxRecentColors))
            let highlightActions = colors.map { color in
                UIAction(
                    title: color.accessibilityName.capitalized,
                    image: UIImage(systemName: "circle.fill")?.withTintColor(color, renderingMode: .alwaysOriginal)
                ) { [weak self] _ in
                    self?.parent.onAddAnnotation?(sourceRange, .highlight, sourceText, color)
                }
            }

            let highlightMenu = UIMenu(
                title: String(localized: .Annotation.highlight),
                options: .displayInline,
                children: highlightActions
            )

            let underlineColor = UserDefaults.standard.recentUnderlineColors.first ?? .label
            let conf = UIImage.SymbolConfiguration(paletteColors: [underlineColor, .label])
            let underlineImage = UIImage(systemName: "underline")?.applyingSymbolConfiguration(conf)
            let underlineAction = UIAction(
                title: String(localized: "Underline"),
                image: underlineImage
            ) { [weak self] _ in
                self?.parent.onAddAnnotation?(sourceRange, .underline, sourceText, underlineColor)
            }

            return [highlightMenu, underlineAction]
        }

        private func shareContent(sourceText: String, sourceRange: NSRange) -> String? {
            guard let selectedText = substring(sourceText, in: sourceRange)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !selectedText.isEmpty else { return nil }

            return parent.viewModel.getShareReference(for: selectedText)
        }

        private func substring(_ text: String, in range: NSRange) -> String? {
            guard range.location >= 0,
                  range.length > 0,
                  range.location + range.length <= (text as NSString).length else { return nil }

            return (text as NSString).substring(with: range)
        }

        private func presentShareSheet(
            content: String,
            from textView: UITextView,
            selectedRange: NSRange
        ) {
            guard let topVC = ReusableFunc.getTopViewController() else { return }

            let activityVC = UIActivityViewController(
                activityItems: [content],
                applicationActivities: nil
            )

            if let popover = activityVC.popoverPresentationController {
                popover.sourceView = textView
                popover.sourceRect = selectionRect(in: textView, range: selectedRange)
                popover.permittedArrowDirections = [.up, .down]
            }

            topVC.present(activityVC, animated: true)
        }

        private func selectionRect(in textView: UITextView, range: NSRange) -> CGRect {
            guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                  let end = textView.position(from: start, offset: range.length),
                  let textRange = textView.textRange(from: start, to: end)
            else {
                return CGRect(
                    x: textView.bounds.midX,
                    y: textView.bounds.midY,
                    width: 1,
                    height: 1
                )
            }

            let rect = textView.firstRect(for: textRange)
            guard !rect.isNull, !rect.isInfinite else {
                return CGRect(
                    x: textView.bounds.midX,
                    y: textView.bounds.midY,
                    width: 1,
                    height: 1
                )
            }
            return rect
        }
    }
}
