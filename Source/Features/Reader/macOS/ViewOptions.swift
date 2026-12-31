//
//  ViewOptions.swift
//  maktab
//
//  Created by MacBook on 30/11/25.
//

import Cocoa
import OSLog

@MainActor
class ViewOptions: NSViewController {
    // MARK: - Properties (taruh di dalam class)

    private lazy var fontSmaller: NSButton = configureFontResizeButton(
        symbolName: "textformat.size.smaller",
        action: #selector(fontSmaller(_:))
    )

    private lazy var fontLarger: NSButton = configureFontResizeButton(
        symbolName: "textformat.size.larger",
        action: #selector(fontLarger(_:))
    )

    private lazy var vSeparator: NSBox = {
        let box = NSBox(frame: NSRect(x: 0, y: 0, width: 1, height: 34))
        box.boxType = .separator
        box.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }()

    private lazy var fontSizeStack: NSStackView = {
        let stack = configureStackView(
            alignment: .centerY,
            orientation: .horizontal,
            spacing: 8,
            setEdgeInset: false
        )
        [fontSmaller, vSeparator, fontLarger].forEach { stack.addArrangedSubview($0) }
        return stack
    }()

    /// Item diisi di setupBackgroundOptions()
    private lazy var hStack: NSStackView = {
        let stack = configureStackView(
            alignment: .centerY,
            orientation: .horizontal,
            spacing: 8
        )
        stack.setHuggingPriority(.init(500), for: .horizontal)
        return stack
    }()

    private lazy var fontOptions: NSPopUpButton = {
        let popup = NSPopUpButton()
        popup.bezelStyle = .rounded
        popup.alignment = .natural
        popup.lineBreakMode = .byTruncatingTail
        popup.isBordered = true
        popup.imageScaling = .scaleProportionallyDown
        popup.font = .messageFont(ofSize: NSFont.systemFontSize)
        popup.setContentHuggingPriority(.defaultHigh, for: .vertical)
        popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return popup
    }()

    private lazy var lineHeightOptions: NSPopUpButton = {
        let popup = NSPopUpButton(frame: .zero, pullsDown: true)
        popup.bezelStyle = .accessoryBar
        popup.isBordered = true
        popup.showsBorderOnlyWhileMouseInside = true
        popup.imageHugsTitle = true
        popup.imagePosition = .imageOnly
        popup.lineBreakMode = .byTruncatingTail
        popup.state = .on
        popup.imageScaling = .scaleProportionallyUpOrDown
        popup.font = .systemFont(ofSize: NSFont.systemFontSize)
        popup.setContentHuggingPriority(.defaultHigh, for: .vertical)
        (popup.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        popup.target = self
        popup.action = #selector(lineHeightDidChange(_:))
        popup.translatesAutoresizingMaskIntoConstraints = false

        let iconItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        iconItem.image = .init(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil)
        iconItem.state = .on
        iconItem.isHidden = true
        popup.menu?.addItem(iconItem)
        return popup
    }()

    private lazy var fontLayoutStack: NSStackView = {
        let stack = configureStackView(
            alignment: .centerY,
            orientation: .horizontal,
            spacing: 2
        )
        stack.addArrangedSubview(fontOptions)
        stack.addArrangedSubview(lineHeightOptions)
        return stack
    }()

    private lazy var harakatCheckbox: NSButton = configureCheckbox(
        .init(localized: "Show Harakat"),
        imagePosition: .imageLeading, initialState: .on,
        action: #selector(displayTasykil(_:))
    )

    private lazy var screenTimeCheckbox: NSButton = configureCheckbox(
        .init(localized: "Keep Screen On for 10 min."),
        imagePosition: .imageLeading, initialState: .off,
        action: #selector(extendScreenTime(_:))
    )

    private lazy var annSetButton: NSButton = configureCheckbox(
        .init(localized: "Clickable Annotations"),
        imagePosition: .imageLeading, initialState: .off,
        action: #selector(annSetBtnDidClick(_:))
    )

    private lazy var enhancedUnderlineCheckbox: NSButton = configureCheckbox(
        .init(localized: "Enhanced Underline"),
        imagePosition: .imageLeading, initialState: .off,
        action: #selector(enhancedUnderlineCheckboxClicked(_:))
    )

    private lazy var checkboxStack: NSStackView = {
        let stack = configureStackView(
            alignment: .width,
            orientation: .vertical,
            spacing: 6
        )
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        [harakatCheckbox, screenTimeCheckbox, annSetButton, enhancedUnderlineCheckbox]
            .forEach { stack.addArrangedSubview($0) }
        return stack
    }()

    private lazy var rootStackView: NSStackView = {
        let stack = configureStackView(
            alignment: .width,
            orientation: .vertical,
            spacing: 8,
            setEdgeInset: false
        )
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        stack.setHuggingPriority(.defaultLow, for: .vertical)

        let topSeparator = makeHorizontalSeparator()
        let middleSeparator = makeHorizontalSeparator()
        let bottomSeparator = makeHorizontalSeparator()

        [fontSizeStack, topSeparator, hStack, middleSeparator,
         fontLayoutStack, bottomSeparator, checkboxStack]
            .forEach { stack.addArrangedSubview($0) }
        stack.setCustomSpacing(7, after: topSeparator)
        stack.setCustomSpacing(14, after: bottomSeparator)
        return stack
    }()

    private lazy var xBtn: NSButton = {
        let button = NSButton()
        button.title = ""
        button.bezelStyle = .smallSquare
        button.setButtonType(.momentaryPushIn)
        button.image = .init(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.alignment = .center
        button.lineBreakMode = .byTruncatingTail
        button.state = .on
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .systemRed
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.keyEquivalent = "\u{1b}"
        button.setContentHuggingPriority(.defaultHigh, for: .vertical)
        button.target = self
        button.action = #selector(handleDismiss(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    /// State
    private let state = TextViewState.shared

    let defaults = UserDefaults.standard

    var isDarkMode: Bool {
        let appearance = NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    var popover: Bool = true

    let screenTimeManager = ScreenTimeManager.shared
    private let fontPanelItemTitle = "Font Panel..."

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        xBtn.isHidden = popover
        setupFontOptions()
        loadSettings()
        setupBackgroundOptions()
        loadHarakatSetting()
        screenTimeCheckbox.state = screenTimeManager.isExtended() ? .on : .off
        loadAnnotationSetting()
        loadEnhancedUnderlineSetting()
        fontOptions.userInterfaceLayoutDirection = .leftToRight
        fontOptions.menu?.userInterfaceLayoutDirection = .leftToRight
    }

    private func setupUI() {
        view.addSubview(rootStackView)
        view.addSubview(xBtn)

        let preferredWidth = rootStackView.widthAnchor.constraint(equalToConstant: 228)
        preferredWidth.priority = .init(350)

        NSLayoutConstraint.activate([
            rootStackView.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            rootStackView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
            rootStackView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rootStackView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            preferredWidth,
            rootStackView.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            rootStackView.widthAnchor.constraint(lessThanOrEqualToConstant: 280),

            checkboxStack.widthAnchor.constraint(equalTo: rootStackView.widthAnchor),
            checkboxStack.centerXAnchor.constraint(equalTo: rootStackView.centerXAnchor),

            xBtn.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            xBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            xBtn.heightAnchor.constraint(equalToConstant: 9),

            fontSizeStack.heightAnchor.constraint(equalToConstant: 34),
            fontSmaller.widthAnchor.constraint(equalTo: fontLarger.widthAnchor),
            vSeparator.widthAnchor.constraint(equalToConstant: 1),
            vSeparator.heightAnchor.constraint(equalTo: fontSizeStack.heightAnchor),

            hStack.heightAnchor.constraint(equalToConstant: 32),
            fontLayoutStack.heightAnchor.constraint(equalToConstant: 32),
            lineHeightOptions.widthAnchor.constraint(equalToConstant: 30)
        ])
    }

    private func configureStackView(
        alignment: NSLayoutConstraint.Attribute,
        orientation: NSUserInterfaceLayoutOrientation,
        spacing: CGFloat,
        setEdgeInset: Bool = true
    ) -> NSStackView {
        let stack = NSStackView()
        stack.alignment = alignment
        stack.distribution = .fill
        stack.orientation = orientation
        stack.spacing = spacing
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        if setEdgeInset {
            stack.edgeInsets = .init(top: 0, left: 20, bottom: 0, right: 20)
        }
        return stack
    }

    private func configureFontResizeButton(
        symbolName: String,
        action: Selector
    ) -> NSButton {
        let button = NSButton()
        button.title = ""
        button.bezelStyle = .smallSquare
        button.isBordered = false
        button.setButtonType(.momentaryPushIn)
        button.controlSize = .large
        button.image = .init(systemSymbolName: symbolName, accessibilityDescription: nil)
        button.imagePosition = .imageOverlaps
        button.alignment = .center
        button.lineBreakMode = .byTruncatingTail
        button.state = .on
        button.imageScaling = .scaleProportionallyDown
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.contentTintColor = .fontResize
        button.symbolConfiguration = .init(pointSize: 18, weight: .regular, scale: .large)
        button.setContentHuggingPriority(.defaultHigh, for: .vertical)
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false

        return button
    }

    private func configureCheckbox(
        _ title: String,
        imagePosition: NSControl.ImagePosition,
        initialState: NSControl.StateValue,
        action: Selector
    ) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: self, action: action)
        button.title = title
        button.bezelStyle = .regularSquare
        button.imagePosition = imagePosition
        button.alignment = .natural
        button.state = initialState
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.setContentHuggingPriority(.defaultHigh, for: .vertical)
        button.target = self
        button.action = action

        return button
    }

    private func makeHorizontalSeparator() -> NSBox {
        let separator = NSBox(frame: .zero)
        separator.boxType = .separator
        separator.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return separator
    }

    @objc private func handleDismiss(_ sender: NSButton) {
        dismiss(sender)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        setupLineHeightPopUpButton()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if NSFontManager.shared.target === self {
            NSFontManager.shared.target = nil
        }
    }

    private func loadHarakatSetting() {
        let showHarakat = UserDefaults.standard.textViewShowHarakat

        harakatCheckbox.state = showHarakat ? .on : .off
    }

    private func loadAnnotationSetting() {
        let enable = UserDefaults.standard.enableAnnotationClick

        annSetButton.state = enable ? .on : .off
    }

    private func loadEnhancedUnderlineSetting() {
        enhancedUnderlineCheckbox.state = state.enhancedUnderline ? .on : .off
    }

    @objc func enhancedUnderlineCheckboxClicked(_ sender: NSButton) {
        let enable = sender.state == .on
        state.setEnhancedUnderline(enable)
    }

    @objc func displayTasykil(_ sender: NSButton) {
        state.toggleHarakat() // ← simpel!
    }

    @objc func extendScreenTime(_ sender: NSButton) {
        let on = sender.state == .on
        on ? ScreenTimeManager.shared.extend() : ScreenTimeManager.shared.cancel()
        UserDefaults.standard.extendScreenTime = on ? true : false
    }

    private func saveColor(_ color: BackgroundColor) {
        let key = isDarkMode ? UserDefaults.TextViewKeys.backgroundColorDark : UserDefaults.TextViewKeys.backgroundColorLight
        UserDefaults.standard.set(color.rawValue, forKey: key)
    }

    /// Mendapatkan warna tersimpan sesuai mode saat ini untuk update UI (lingkaran terpilih)
    private func getSavedColorTag() -> Int {
        if isDarkMode {
            // Cek apakah user pernah set, jika belum (nil), default ke Black (tag 3)
            if UserDefaults.standard.object(forKey: UserDefaults.TextViewKeys.backgroundColorDark) == nil {
                return BackgroundColor.black.rawValue
            }
            return UserDefaults.standard.integer(forKey: UserDefaults.TextViewKeys.backgroundColorDark)
        } else {
            // Default Light mode adalah White (tag 0)
            return UserDefaults.standard.integer(forKey: UserDefaults.TextViewKeys.backgroundColorLight)
        }
    }

    @objc func annSetBtnDidClick(_ sender: NSButton) {
        let enable = sender.state == .on
        state.setClickableAnnotation(enable)
    }

    private func setupFontOptions() {
        // 2. Kosongkan semua item yang mungkin ada sebelumnya
        fontOptions.removeAllItems()

        // 3. Tambahkan semua nama font ke NSComboBox
        for font in ArabicFont.allCases {
            fontOptions.addItem(withTitle: font.rawValue)
        }

        let savedFontName = UserDefaults.standard.string(forKey: UserDefaults.TextViewKeys.fontName)
            ?? state.defaultFontName

        ensureCustomFontItemIfNeeded(fontName: savedFontName)

        if let menu = fontOptions.menu {
            menu.addItem(.separator())
            let fontPanelItem = NSMenuItem(
                title: fontPanelItemTitle,
                action: #selector(openFontPanel(_:)),
                keyEquivalent: ""
            )
            fontPanelItem.target = self
            menu.addItem(fontPanelItem)
        }

        selectFontItem(for: savedFontName)

        // 5. Penting: Setel target dan action untuk menangani pilihan baru
        // Action ini akan dipanggil saat pengguna memilih item dari daftar
        fontOptions.target = self
        fontOptions.action = #selector(fontSelected(_:))
    }

    private func loadSettings() {
        // Load font name
        let fontName = defaults.string(forKey: UserDefaults.TextViewKeys.fontName) ?? state.defaultFontName
        selectFontItem(for: fontName)
    }

    private func setupLineHeightPopUpButton() {
        for i in 0 ..< 6 {
            let double = "1." + String(i)
            let count = lineHeightOptions.numberOfItems
            lineHeightOptions.insertItem(withTitle: double, at: count)
        }

        Logger.reader.debug("lineHeight: \(UserDefaults.standard.lineHeight)")

        lineHeightOptions.selectItem(withTitle: String(UserDefaults.standard.lineHeight))
        lineHeightOptions.selectedItem?.state = .on
    }

    // MARK: - Actions

    @objc func fontSmaller(_ sender: NSButton) {
        state.changeFontSize(by: -2)
    }

    @objc func fontLarger(_ sender: NSButton) {
        state.changeFontSize(by: 2)
    }

    @objc private func fontSelected(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem else { return }
        if item.title == fontPanelItemTitle {
            openFontPanel(sender)
            selectFontItem(for: state.fontName)
            return
        }
        let fontName = (item.representedObject as? String) ?? item.title
        state.setFont(fontName) // ← simpel!
    }

    @objc func lineHeightDidChange(_ sender: NSPopUpButton) {
        guard let selected = sender.titleOfSelectedItem,
              let selectedDouble = Double(selected)
        else { return }

        state.setLineHeight(selectedDouble) // ← simpel!

        sender.menu?.items.forEach { $0.state = .off }
        sender.selectedItem?.state = .on
    }

    // MARK: - Helper Methods

    private func setupBackgroundOptions() {
        let savedTag = getSavedColorTag()
        // Pastikan stackview bersih sebelum menambahkan (opsional)
        hStack.subviews.forEach { $0.removeFromSuperview() }

        // Konfigurasi Spacing StackView
        hStack.spacing = 12
        hStack.orientation = .horizontal
        hStack.distribution = .equalCentering // Menggunakan .equalCentering

        // Ukuran untuk setiap lingkaran
        let itemSize = NSRect(x: 0, y: 0, width: 28, height: 28)

        for item in BackgroundColor.allCases {
            let borderOpt: BorderOptions = item.isDark ? .brighter : .darken
            let optionView = BackgroundOptions(item.nsColor, frame: itemSize, border: borderOpt)

            // MENAMBAHKAN TAG
            if item.rawValue == savedTag {
                optionView.isSelected = true
            }

            optionView.tag = item.rawValue

            // Tambahkan constraint ukuran agar lingkaran tidak gepeng di stackview
            optionView.translatesAutoresizingMaskIntoConstraints = false
            optionView.widthAnchor.constraint(equalToConstant: 28).isActive = true
            optionView.heightAnchor.constraint(equalToConstant: 28).isActive = true

            // Setup Action (Opsional: agar bisa di-klik)
            optionView.target = self
            optionView.action = #selector(backgroundOptionClicked(_:))

            hStack.addArrangedSubview(optionView)
        }
    }

    // MARK: - Font Panel

    @objc private func openFontPanel(_ sender: Any?) {
        let manager = NSFontManager.shared
        manager.target = self
        manager.setSelectedFont(state.currentFont, isMultiple: false)
        manager.orderFrontFontPanel(self)
    }

    @objc func changeFont(_ sender: NSFontManager) {
        let newFont = sender.convert(state.currentFont)
        let fontName = newFont.fontName
        state.setFont(fontName)
        ensureCustomFontItemIfNeeded(fontName: fontName)
        selectFontItem(for: fontName)
    }

    private func selectFontItem(for fontName: String) {
        if let item = fontOptions.item(withTitle: fontName) {
            fontOptions.select(item)
            return
        }
        if let item = fontOptions.menu?.items.first(where: { ($0.representedObject as? String) == fontName }) {
            fontOptions.select(item)
        }
    }

    private func ensureCustomFontItemIfNeeded(fontName: String) {
        if fontOptions.item(withTitle: fontName) != nil {
            return
        }
        if fontOptions.menu?.items.first(where: { ($0.representedObject as? String) == fontName }) != nil {
            return
        }
        let displayTitle = displayNameForFont(fontName)
        let customItem = NSMenuItem(title: displayTitle, action: nil, keyEquivalent: "")
        customItem.representedObject = fontName

        if let menu = fontOptions.menu,
           let insertIndex = menu.items.firstIndex(where: { $0.isSeparatorItem })
        {
            menu.insertItem(customItem, at: insertIndex)
        } else {
            fontOptions.menu?.addItem(customItem)
        }
    }

    private func displayNameForFont(_ fontName: String) -> String {
        let rawName = NSFont(name: fontName, size: 12.0)?.displayName
            ?? NSFont(name: fontName, size: 12.0)?.familyName
            ?? fontName
        let trimmed = stripRegular(from: rawName)
        return trimmed.isEmpty ? fontName : trimmed
    }

    private func stripRegular(from name: String) -> String {
        if name.hasSuffix(" Regular") {
            return String(name.dropLast(" Regular".count))
        }
        if name.hasSuffix("-Regular") {
            return String(name.dropLast("-Regular".count))
        }
        return name
    }

    /// Handler ketika salah satu opsi diklik
    @objc private func backgroundOptionClicked(_ sender: BackgroundOptions) {
        // Reset semua seleksi visual di stackview
        for case let view as BackgroundOptions in hStack.arrangedSubviews {
            view.isSelected = false
        }

        // Set yang diklik menjadi selected
        sender.isSelected = true

        guard let bg = BackgroundColor(rawValue: sender.tag) else { return }
        saveColor(bg)

        NotificationCenter.default.post(name: .didChangeBackground, object: nil)
    }
}
