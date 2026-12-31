//
//  PullToNavigateController.swift
//  Maktabah
//

@preconcurrency import Cocoa
import QuartzCore

@MainActor
final class PullToNavigateController {
    var onNavigateNext: (() -> Void)? {
        didSet { updateSetup() }
    }

    var onNavigatePrev: (() -> Void)? {
        didSet { updateSetup() }
    }

    var isEnabled: Bool = true {
        didSet {
            guard isEnabled != oldValue else { return }
            resetPullStateAndIndicators()
            updateSetup()
        }
    }

    var requiresEdgeStart: Bool = true {
        didSet {
            guard requiresEdgeStart != oldValue else { return }
            resetPullStateAndIndicators()
        }
    }

    private var isPullEnabled: Bool {
        isEnabled && (onNavigatePrev != nil || onNavigateNext != nil)
    }

    private weak var textView: NSTextView?
    private weak var observedScrollView: NSScrollView?
    private weak var observedClipView: NSClipView?
    private nonisolated(unsafe) var boundsDidChangeObserver: NSObjectProtocol?
    private var originalVerticalScrollElasticity: NSScrollView.Elasticity?
    private weak var topPullIndicator: PullNavigationIndicatorView?
    private weak var bottomPullIndicator: PullNavigationIndicatorView?
    private weak var pullIndicatorContainer: NSView?

    private var isTrackingScroll = false
    private var accumulatedPullDelta: CGFloat = 0
    private var hasReachedPullThreshold = false
    private var gestureStartedAtTop = false
    private var gestureStartedAtBottom = false
    private var activePullDirection: PullDirection?

    init(textView: NSTextView) {
        self.textView = textView
    }

    deinit {
        if let boundsDidChangeObserver {
            NotificationCenter.default.removeObserver(boundsDidChangeObserver)
        }
    }

    func updateSetup() {
        guard isPullEnabled else {
            tearDown()
            return
        }

        guard let scrollView = textView?.enclosingScrollView else {
            tearDown()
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
            removeBoundsObserver()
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

    func handleScrollWheel(_ event: NSEvent, forwardScroll: (NSEvent) -> Void) {
        let pullEnabled = isPullEnabled

        if pullEnabled, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty {
            let phase = event.phase
            if phase.contains(.ended) {
                let pendingDirection = consumePendingPullNavigation()
                forwardScroll(event)
                if let pendingDirection {
                    triggerPullNavigation(pendingDirection)
                }
                return
            } else if phase.contains(.cancelled) {
                resetPullStateAndIndicators()
                forwardScroll(event)
                return
            } else if phase.contains(.began) || (phase.contains(.changed) && !isTrackingScroll) {
                beginPullTracking()
            }
        } else if pullEnabled, !event.momentumPhase.isEmpty, event.phase.isEmpty {
            if isTrackingScroll {
                let pendingDirection = consumePendingPullNavigation()
                forwardScroll(event)
                if let pendingDirection {
                    triggerPullNavigation(pendingDirection)
                }
                return
            }
        }

        forwardScroll(event)

        if pullEnabled,
           isTrackingScroll,
           event.hasPreciseScrollingDeltas,
           event.momentumPhase.isEmpty,
           !event.phase.isEmpty
        {
            accumulatePullScrollDelta(event)
        }
    }

    private func installPullIndicatorsIfNeeded(for scrollView: NSScrollView) {
        guard let container = scrollView.superview else {
            removeIndicators()
            return
        }

        if pullIndicatorContainer !== container {
            removeIndicators()
            pullIndicatorContainer = container
        }

        if onNavigatePrev != nil, topPullIndicator == nil {
            let topIndicator = PullNavigationIndicatorView(direction: .prev)
            topIndicator.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(topIndicator, positioned: .above, relativeTo: scrollView)
            NSLayoutConstraint.activate([
                topIndicator.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
                topIndicator.topAnchor.constraint(
                    equalTo: scrollView.safeAreaLayoutGuide.topAnchor,
                    constant: PullNavigationStyle.edgePadding
                ),
                topIndicator.heightAnchor.constraint(
                    greaterThanOrEqualToConstant: PullNavigationStyle.indicatorHeight
                ),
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
                bottomIndicator.bottomAnchor.constraint(
                    equalTo: scrollView.safeAreaLayoutGuide.bottomAnchor,
                    constant: -PullNavigationStyle.edgePadding
                ),
                bottomIndicator.heightAnchor.constraint(
                    greaterThanOrEqualToConstant: PullNavigationStyle.indicatorHeight
                ),
            ])
            bottomPullIndicator = bottomIndicator
        } else if onNavigateNext == nil {
            bottomPullIndicator?.removeFromSuperview()
            bottomPullIndicator = nil
        }
    }

    private func tearDown() {
        resetPullStateAndIndicators()
        cleanUpObservedScrollView()
        removeIndicators()
    }

    private func cleanUpObservedScrollView() {
        removeBoundsObserver()
        observedClipView = nil
        if let original = originalVerticalScrollElasticity, let scrollView = observedScrollView {
            scrollView.verticalScrollElasticity = original
        }
        originalVerticalScrollElasticity = nil
        observedScrollView = nil
    }

    private func removeBoundsObserver() {
        if let boundsDidChangeObserver {
            NotificationCenter.default.removeObserver(boundsDidChangeObserver)
            self.boundsDidChangeObserver = nil
        }
    }

    private func removeIndicators() {
        topPullIndicator?.removeFromSuperview()
        bottomPullIndicator?.removeFromSuperview()
        topPullIndicator = nil
        bottomPullIndicator = nil
        pullIndicatorContainer = nil
    }

    private func handleClipViewBoundsDidChange() {
        guard isTrackingScroll, let scrollView = observedScrollView else { return }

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

    private func beginPullTracking() {
        isTrackingScroll = true
        resetPullProgressOnly()
        if let scrollView = observedScrollView {
            let (isAtTop, isAtBottom) = pullBoundaryState(for: scrollView)
            gestureStartedAtTop = isAtTop
            gestureStartedAtBottom = isAtBottom
        } else {
            gestureStartedAtTop = false
            gestureStartedAtBottom = false
        }
    }

    private func pullBoundaryState(for scrollView: NSScrollView) -> (
        isAtTop: Bool,
        isAtBottom: Bool
    ) {
        let clipView = scrollView.contentView
        let offsetY = clipView.bounds.origin.y
        let contentHeight = scrollView.documentView?.frame.height ?? textView?.bounds.height ?? 0
        let boundsHeight = clipView.bounds.height
        let topInset = clipView.contentInsets.top
        let bottomInset = clipView.contentInsets.bottom

        let minOffsetY = -topInset
        let maxOffsetY = max(contentHeight + bottomInset - boundsHeight, minOffsetY)
        let edgeTolerance: CGFloat = 1.0

        return (
            offsetY <= minOffsetY + edgeTolerance,
            offsetY >= maxOffsetY - edgeTolerance,
        )
    }

    private func accumulatePullScrollDelta(_ event: NSEvent) {
        guard let scrollView = observedScrollView else { return }
        let (isAtTop, isAtBottom) = pullBoundaryState(for: scrollView)

        if !isAtTop {
            gestureStartedAtTop = false
        }
        if !isAtBottom {
            gestureStartedAtBottom = false
        }

        let canPullPrev = isAtTop
            && (!requiresEdgeStart || gestureStartedAtTop)
            && onNavigatePrev != nil
        let canPullNext = isAtBottom
            && (!requiresEdgeStart || gestureStartedAtBottom)
            && onNavigateNext != nil

        guard canPullPrev || canPullNext else {
            resetPullProgressOnly()
            return
        }

        let rawDeltaY = event.scrollingDeltaY
        if accumulatedPullDelta == 0, abs(event.scrollingDeltaX) > abs(rawDeltaY) {
            return
        }

        let maxDelta = PullNavigationConfig.MacOS.maxDeltaPerEvent
        let deltaY = min(max(rawDeltaY, -maxDelta), maxDelta)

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

    private func updatePullIndicatorsForAccumulatedDelta() {
        let ignoredPullDelta = PullNavigationConfig.MacOS.ignoredPullDelta
        let threshold = PullNavigationConfig.MacOS.threshold
        let effectiveRange = max(threshold - ignoredPullDelta, 1.0)
        let absDelta = abs(accumulatedPullDelta)
        let rawProgress = PullNavigationStyle.clamp((absDelta - ignoredPullDelta) / effectiveRange)
        let easedProgress = pow(rawProgress, PullNavigationConfig.MacOS.easingExponent)

        if accumulatedPullDelta > ignoredPullDelta, onNavigatePrev != nil {
            bottomPullIndicator?.reset()
            topPullIndicator?.updateProgress(easedProgress)
            activePullDirection = .prev
            updateThresholdReachedState(PullNavigationStyle.isThresholdReached(easedProgress))
        } else if accumulatedPullDelta < -ignoredPullDelta, onNavigateNext != nil {
            topPullIndicator?.reset()
            bottomPullIndicator?.updateProgress(easedProgress)
            activePullDirection = .next
            updateThresholdReachedState(PullNavigationStyle.isThresholdReached(easedProgress))
        } else {
            topPullIndicator?.reset()
            bottomPullIndicator?.reset()
            activePullDirection = nil
            resetThresholdState()
        }
    }

    private func updateThresholdReachedState(_ reached: Bool) {
        if reached {
            guard !hasReachedPullThreshold else { return }
            hasReachedPullThreshold = true
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        } else {
            resetThresholdState()
        }
    }

    private func resetThresholdState() {
        hasReachedPullThreshold = false
    }

    private func consumePendingPullNavigation() -> PullDirection? {
        let direction = hasReachedPullThreshold ? activePullDirection : nil
        resetPullStateAndIndicators()
        return direction
    }

    private func resetPullProgressOnly() {
        accumulatedPullDelta = 0
        activePullDirection = nil
        resetThresholdState()
        topPullIndicator?.reset()
        bottomPullIndicator?.reset()
    }

    private func resetPullStateAndIndicators() {
        isTrackingScroll = false
        gestureStartedAtTop = false
        gestureStartedAtBottom = false
        resetPullProgressOnly()
    }

    private func triggerPullNavigation(_ direction: PullDirection) {
        switch direction {
        case .prev:
            onNavigatePrev?()
        case .next:
            onNavigateNext?()
        }
    }
}
