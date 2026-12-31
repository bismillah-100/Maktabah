//
//  Navigation.swift
//  maktab
//
//  Created by MacBook on 30/11/25.
//

import Cocoa

class Navigation: NSViewController {
    private let sliderWidth: CGFloat = 280

    private lazy var partLabel = makeLabel(
        String(localized: "Part"),
        alignment: .center
    )

    private lazy var pageLabel = makeLabel(
        String(localized: "Page"),
        alignment: .center
    )

    private lazy var juzMin = makeLabel(color: .header)
    private lazy var juzMax = makeLabel(color: .header)

    private lazy var pageMin = makeLabel(color: .header)
    private lazy var pageMax = makeLabel(color: .header)

    private lazy var juzSlider = makeSlider(
        allowsTickMarkValuesOnly: true,
        action: #selector(juzSliderChanged(_:))
    )

    private lazy var pageSlider = makeSlider(
        action: #selector(pageSliderChanged(_:))
    )

    private lazy var hLine: NSBox = {
        let box = NSBox()
        box.boxType = .separator
        box.setContentHuggingPriority(.defaultHigh, for: .vertical)
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }()

    private lazy var optionsLine: NSBox = {
        let box = NSBox()
        box.boxType = .separator
        box.setContentHuggingPriority(.defaultHigh, for: .vertical)
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }()

    private lazy var pullToNavigateCheckbox = makeCheckbox(
        String(localized: "Scroll Gesture to Navigate Pages"),
        initialState: .on,
        action: #selector(pullToNavigateDidChange(_:))
    )

    private lazy var pullToNavigateEdgeStartCheckbox = makeCheckbox(
        String(localized: "Only Start Gesture at Top/Bottom of Page"),
        initialState: .on,
        action: #selector(pullToNavigateEdgeStartDidChange(_:))
    )

    private lazy var pullToNavigateOptionsStack: NSStackView = makeStackView(
        views: [pullToNavigateCheckbox, pullToNavigateEdgeStartCheckbox],
        orientation: .vertical,
        alignment: .leading,
        spacing: 6
    )

    private lazy var juzStack: NSStackView = {
        let header = makeHeaderRow(
            minLabel: juzMin, currentLabel: partLabel, maxLabel: juzMax
        )

        let stack = makeStackView(
            views: [header, juzSlider],
            orientation: .vertical,
            alignment: .width
        )
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        return stack
    }()

    private lazy var pageStack: NSStackView = {
        let header = makeHeaderRow(
            minLabel: pageMin, currentLabel: pageLabel, maxLabel: pageMax
        )

        let stack = makeStackView(
            views: [header, pageSlider],
            orientation: .vertical,
            alignment: .width
        )
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        return stack
    }()

    private lazy var rootStackView: NSStackView = {
        let stack = makeStackView(
            views: [juzStack, hLine, pageStack, optionsLine, pullToNavigateOptionsStack],
            orientation: .vertical,
            alignment: .width,
            spacing: 12
        )
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        stack.setHuggingPriority(.defaultLow, for: .vertical)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var xBtn: NSButton = {
        let btn = NSButton()
        btn.bezelStyle = .smallSquare
        btn.setButtonType(.momentaryPushIn)
        btn.image = .init(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
        btn.imagePosition = .imageOverlaps
        btn.imageScaling = .scaleProportionallyDown
        btn.contentTintColor = .systemRed
        btn.font = .systemFont(ofSize: NSFont.systemFontSize)
        btn.keyEquivalent = "\u{1b}"
        btn.isHidden = true
        btn.target = self
        btn.action = #selector(handleDismiss(_:))
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }()

    let viewModel: ReaderViewModel
    private let state = TextViewState.shared
    var popover: Bool = true

    private var workItem: DispatchWorkItem?
    private var juzWorkItem: DispatchWorkItem?

    init(viewModel: ReaderViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        xBtn.isHidden = popover
        setupCallbacks()
        loadPullToNavigateSettings()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        viewModel.updateNavigationLimits()
    }

    private func setupCallbacks() {
        viewModel.onNavigationLimitsChanged = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                self?.syncSlidersWithViewModel()
            }
        }
    }

    private func setupUI() {
        view.addSubview(rootStackView)
        view.addSubview(xBtn)

        NSLayoutConstraint.activate([
            rootStackView.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            rootStackView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
            rootStackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            rootStackView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            xBtn.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            xBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),

            juzSlider.widthAnchor.constraint(equalToConstant: sliderWidth),
            pageSlider.widthAnchor.constraint(equalToConstant: sliderWidth)
        ])
    }

    private func makeStackView(
        views: [NSView] = [],
        orientation: NSUserInterfaceLayoutOrientation = .horizontal,
        alignment: NSLayoutConstraint.Attribute = .centerY,
        distribution: NSStackView.Distribution = .fill,
        spacing: CGFloat = 8
    ) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = orientation
        stack.alignment = alignment
        stack.distribution = distribution
        stack.spacing = spacing
        stack.detachesHiddenViews = true
        return stack
    }

    private func makeLabel(
        _ text: String = "",
        isBold: Bool = true,
        color: NSColor = .labelColor,
        alignment: NSTextAlignment = .natural
    ) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.focusRingType = .none
        label.font = .monospacedDigitSystemFont(
            ofSize: NSFont.systemFontSize,
            weight: isBold ? .bold : .regular
        )
        label.textColor = color
        label.alignment = alignment
        label.lineBreakMode = .byClipping
        label.setContentHuggingPriority(.init(251), for: .horizontal)
        label.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return label
    }

    private func makeCheckbox(
        _ title: String,
        initialState: NSControl.StateValue,
        action: Selector
    ) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: self, action: action)
        button.bezelStyle = .regularSquare
        button.state = initialState
        button.alignment = .natural
        button.imagePosition = .imageLeading
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return button
    }

    private func makeSlider(
        allowsTickMarkValuesOnly: Bool = false,
        action: Selector
    ) -> NSSlider {
        let slider = NSSlider()
        slider.sliderType = .linear
        slider.controlSize = .small
        slider.isContinuous = true
        slider.tickMarkPosition = .above
        slider.allowsTickMarkValuesOnly = allowsTickMarkValuesOnly
        slider.setContentHuggingPriority(.defaultHigh, for: .vertical)
        slider.target = self
        slider.action = action
        slider.translatesAutoresizingMaskIntoConstraints = false
        return slider
    }

    private func makeHeaderRow(
        minLabel: NSTextField,
        currentLabel: NSTextField,
        maxLabel: NSTextField
    ) -> NSView {
        let header = NSView()
        minLabel.translatesAutoresizingMaskIntoConstraints = false
        currentLabel.translatesAutoresizingMaskIntoConstraints = false
        maxLabel.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(minLabel)
        header.addSubview(currentLabel)
        header.addSubview(maxLabel)

        NSLayoutConstraint.activate([
            currentLabel.topAnchor.constraint(equalTo: header.topAnchor),
            currentLabel.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            currentLabel.centerXAnchor.constraint(equalTo: header.centerXAnchor),

            minLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            minLabel.firstBaselineAnchor.constraint(equalTo: currentLabel.firstBaselineAnchor),

            maxLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            maxLabel.firstBaselineAnchor.constraint(equalTo: currentLabel.firstBaselineAnchor),

            currentLabel.leadingAnchor.constraint(greaterThanOrEqualTo: minLabel.trailingAnchor, constant: 8),
            maxLabel.leadingAnchor.constraint(greaterThanOrEqualTo: currentLabel.trailingAnchor, constant: 8)
        ])

        return header
    }

    private func loadPullToNavigateSettings() {
        let enabled = state.pullToNavigateEnabled
        pullToNavigateCheckbox.state = enabled ? .on : .off
        pullToNavigateEdgeStartCheckbox.state = state.pullToNavigateRequireEdgeStart ? .on : .off
        pullToNavigateEdgeStartCheckbox.isEnabled = enabled
    }

    @objc private func pullToNavigateDidChange(_ sender: NSButton) {
        let enable = sender.state == .on
        state.setPullToNavigateEnabled(enable)
        pullToNavigateEdgeStartCheckbox.isEnabled = enable
    }

    @objc private func pullToNavigateEdgeStartDidChange(_ sender: NSButton) {
        state.setPullToNavigateRequireEdgeStart(sender.state == .on)
    }

    @objc private func handleDismiss(_ sender: NSButton) {
        dismiss(sender)
    }

    func syncSlidersWithViewModel() {
        let totalJuz = max(1, viewModel.totalParts)
        let currentJuz = viewModel.currentPart ?? 1

        juzMin.stringValue = setSlider(with: "1")
        juzMax.stringValue = setSlider(with: "\(totalJuz)")
        juzSlider.minValue = 1
        juzSlider.maxValue = Double(totalJuz)
        juzSlider.integerValue = currentJuz
        updatePartLabel(currentJuz)

        if juzSlider.numberOfTickMarks != totalJuz {
            juzSlider.numberOfTickMarks = totalJuz
            juzSlider.allowsTickMarkValuesOnly = true
        }

        let shouldHide = juzSlider.minValue == juzSlider.maxValue
        juzStack.isHidden = shouldHide
        hLine.isHidden = shouldHide

        let minPage = viewModel.minPageInPart
        let maxPage = max(minPage, viewModel.maxPageInPart)
        let currentPage = viewModel.currentPage ?? minPage

        pageMin.stringValue = setSlider(with: "\(minPage)")
        pageMax.stringValue = setSlider(with: "\(maxPage)")
        pageSlider.minValue = Double(minPage)
        pageSlider.maxValue = Double(maxPage)
        pageSlider.integerValue = currentPage
        updatePageLabel(currentPage)

        rootStackView.layoutSubtreeIfNeeded()
    }

    private func setSlider(with value: String) -> String {
        MainWindow.rtl ? value.convertToArabicDigits() : value
    }

    private func updatePartLabel(_ value: Int) {
        let value = setSlider(with: "\(value)")
        partLabel.stringValue = "\(String(localized: "Part")) \(value)"
    }

    private func updatePageLabel(_ value: Int) {
        let value = setSlider(with: "\(value)")
        pageLabel.stringValue = "\(String(localized: "Page")) \(value)"
    }

    @objc func pageSliderChanged(_ sender: NSSlider) {
        let pageNumber = sender.integerValue
        guard pageNumber != viewModel.currentPage else { return }
        updatePageLabel(pageNumber)

        workItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.viewModel.jumpToPage(pageNumber)
        }
        workItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    @objc func juzSliderChanged(_ sender: NSSlider) {
        let juzNumber = sender.integerValue
        guard juzNumber != viewModel.currentPart else { return }
        updatePartLabel(juzNumber)

        juzWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.viewModel.jumpToPart(juzNumber)
        }
        juzWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }
}
