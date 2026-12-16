//
//  AnnotationsOutlineDataSource+Dragging.swift
//  Maktabah
//
//  Created by Ays on 17/12/26.
//

import Cocoa
import UniformTypeIdentifiers

private struct DragPreviewSource {
    let text: String
    let font: NSFont
    let textField: NSTextField?
    let isAnnotationRow: Bool
}

private struct DragPreviewText {
    let text: String
    let lineHeight: CGFloat
    let naturalWidth: CGFloat
    let isRTL: Bool
}

private struct DragPreviewLayout {
    let previewFrame: NSRect
    let pillFrame: NSRect
    let isRTL: Bool
    let isTruncated: Bool
    let textHeight: CGFloat
    let font: NSFont
}

extension AnnotationOutlineDataSource {
    private static let dragPlaceholderType = NSPasteboard.PasteboardType("com.maktabah.annotation.drag-placeholder")
    private static let previewHorizontalPadding: CGFloat = 1
    private static let nonWhitespaceCharacters = CharacterSet.whitespacesAndNewlines.inverted

    // MARK: - Drag Source (NSOutlineViewDataSource)

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let node = item as? AnnotationNode,
              node.containsAnnotations
        else { return nil }

        let row = outlineView.row(forItem: node)
        guard row != -1 else { return nil }

        let selectedRows = outlineView.selectedRowIndexes
        guard selectedRows.contains(row) else {
            return makeFilePromiseProvider(for: [node])
        }

        guard let firstRow = firstAnnotationRow(in: selectedRows, outlineView: outlineView) else {
            return nil
        }

        // Hanya baris valid pertama yang membawa file promise + payload RTF/Markdown gabungan;
        // baris lainnya memakai placeholder agar AppKit menampilkan badge jumlah native.
        if row == firstRow {
            guard let provider = makeFilePromiseProvider(for: nodes(at: selectedRows)) else {
                primaryDragDidFail = true
                return nil
            }
            primaryDragDidFail = false
            return provider
        }

        guard !primaryDragDidFail else { return nil }
        return makePlaceholderPasteboardItem()
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        draggingSession session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint,
        forItems draggedItems: [Any]
    ) {
        session.draggingFormation = .stack
        primaryDragDidFail = false

        let sessionID = ObjectIdentifier(session)
        let hadPendingDrag = (pendingDragID != nil)
        if let pendingDragID {
            sessionDragIDs[sessionID] = pendingDragID
            self.pendingDragID = nil
        }

        if !didApplyPreviewBeforeSession, hadPendingDrag {
            let pointer = outlineView.window.map {
                outlineView.convert($0.convertPoint(fromScreen: screenPoint), from: nil)
            }
            var items: [NSDraggingItem] = []
            session.enumerateDraggingItems(
                options: [],
                for: outlineView,
                classes: [NSPasteboardItem.self],
                searchOptions: [:]
            ) { draggingItem, _, _ in
                items.append(draggingItem)
            }
            configurePreviews(
                for: items,
                pointer: pointer,
                in: outlineView,
                draggedItems: draggedItems
            )
        }
        pendingDragFileName = nil
        didApplyPreviewBeforeSession = false
    }

    func applyCompactDragPreview(
        to items: [NSDraggingItem],
        event: NSEvent,
        in outlineView: NSOutlineView
    ) {
        guard pendingDragID != nil, !items.isEmpty else { return }

        pendingDragFileName = nil
        configurePreviews(
            for: items,
            pointer: outlineView.convert(event.locationInWindow, from: nil),
            in: outlineView
        )
        didApplyPreviewBeforeSession = true
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        draggingSession session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        primaryDragDidFail = false

        let sessionID = ObjectIdentifier(session)
        guard let dragID = sessionDragIDs.removeValue(forKey: sessionID) ?? pendingDragID else {
            return
        }
        if pendingDragID == dragID {
            pendingDragID = nil
            pendingDragFileName = nil
        }

        // Pada pembatalan/hasil kosong, tetap beri jeda singkat bila receiver browser
        // sempat memanggil writePromiseTo tepat setelah endedAt.
        let delay: Int = operation.isEmpty ? 5 : 60
        scheduleCleanupFallback(for: dragID, seconds: delay)
    }

    // MARK: - Helpers

    private func firstAnnotationRow(in selectedRows: IndexSet, outlineView: NSOutlineView) -> Int? {
        selectedRows.first { row in
            (outlineView.item(atRow: row) as? AnnotationNode)?.containsAnnotations == true
        }
    }

    private func makeFilePromiseProvider(for dragNodes: [AnnotationNode]) -> AnnotationFilePromiseProvider? {
        let exportableNodes = dragNodes.filter(\.containsAnnotations)
        guard !exportableNodes.isEmpty else { return nil }

        // Hitung payload immutable lebih awal agar delegate file promise bebas hop MainActor/deadlock.
        let rtfData = AnnotationExportFormatter.rtfData(for: exportableNodes, calendar: calendar)
        let markdown = AnnotationExportFormatter.markdown(for: exportableNodes, calendar: calendar)
        guard rtfData != nil || !markdown.isEmpty else { return nil }

        // Bersihkan provider sebelumnya bila belum sempat diklaim draggingSession.
        if let staleID = pendingDragID {
            releaseDragPromise(for: staleID)
            pendingDragID = nil
            pendingDragFileName = nil
        }

        let fileName = Self.suggestedFileName(for: exportableNodes, fileExtension: "rtf")
        let dragID = UUID()
        let delegate = AnnotationExportPromiseDelegate(
            rtfData: rtfData,
            markdown: markdown,
            fileName: fileName,
            onWriteStarted: { [weak self] in
                Task { @MainActor in
                    self?.cancelCleanup(for: dragID)
                }
            },
            onWriteFinished: { [weak self] in
                Task { @MainActor in
                    self?.releaseDragPromise(for: dragID)
                }
            }
        )
        let provider = AnnotationFilePromiseProvider(
            fileType: UTType.rtf.identifier,
            delegate: delegate
        )

        activeDragPromises[dragID] = AnnotationDragPromiseHandle(provider: provider, delegate: delegate)
        pendingDragID = dragID
        pendingDragFileName = fileName
        return provider
    }

    private func makePlaceholderPasteboardItem() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(Data(), forType: Self.dragPlaceholderType)
        return item
    }

    private func scheduleCleanupFallback(for dragID: UUID, seconds: Int) {
        guard let handle = activeDragPromises[dragID] else { return }
        handle.cleanupTask?.cancel()
        handle.cleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.releaseDragPromise(for: dragID)
        }
    }

    private func cancelCleanup(for dragID: UUID) {
        activeDragPromises[dragID]?.cleanupTask?.cancel()
        activeDragPromises[dragID]?.cleanupTask = nil
    }

    private func releaseDragPromise(for dragID: UUID) {
        guard let handle = activeDragPromises.removeValue(forKey: dragID) else { return }
        handle.cleanupTask?.cancel()
        handle.cleanupTask = nil
    }

    // MARK: - Drag Preview

    private func configurePreviews(
        for items: [NSDraggingItem],
        pointer: NSPoint?,
        in outlineView: NSOutlineView,
        draggedItems: [Any]? = nil
    ) {
        guard let column = previewColumn(at: pointer, in: outlineView) else { return }
        let rows = resolveDraggedRows(
            for: items,
            pointer: pointer,
            in: outlineView,
            draggedItems: draggedItems
        )
        guard !rows.isEmpty, rows.count == items.count else { return }

        for (item, row) in zip(items, rows) {
            configureDragPreview(
                item,
                row: row,
                column: column,
                pointer: pointer,
                in: outlineView
            )
        }
    }

    private func resolveDraggedRows(
        for items: [NSDraggingItem],
        pointer: NSPoint?,
        in outlineView: NSOutlineView,
        draggedItems: [Any]?
    ) -> [Int] {
        if let draggedItems, draggedItems.count == items.count {
            let rows = draggedItems.compactMap { item -> Int? in
                let row = outlineView.row(forItem: item)
                guard row >= 0, (item as? AnnotationNode)?.containsAnnotations == true else { return nil }
                return row
            }
            if rows.count == items.count {
                return rows
            }
        }
        if items.count == 1, let pointer {
            let row = outlineView.row(at: pointer)
            if row >= 0, (outlineView.item(atRow: row) as? AnnotationNode)?.containsAnnotations == true {
                return [row]
            }
        }
        return outlineView.selectedRowIndexes.filter { row in
            (outlineView.item(atRow: row) as? AnnotationNode)?.containsAnnotations == true
        }
    }

    private func configureDragPreview(
        _ draggingItem: NSDraggingItem,
        row: Int,
        column: Int,
        pointer: NSPoint?,
        in outlineView: NSOutlineView
    ) {
        guard let node = outlineView.item(atRow: row) as? AnnotationNode else { return }

        let cellRect = outlineView.frameOfCell(atColumn: column, row: row)
        guard cellRect.width > 0, cellRect.height > 0 else { return }

        let cellView = outlineView.view(atColumn: column, row: row, makeIfNecessary: false)
        let source = Self.previewSource(from: cellView, node: node)
        let liveTextRect = Self.liveTextRect(for: source.textField, in: outlineView)
        let isRTL = Self.isRightToLeftText(source.text, textField: source.textField, outlineView: outlineView)
        guard let previewText = Self.previewText(from: source, node: node, isRTL: isRTL) else { return }

        let layout = Self.makePreviewLayout(
            cellRect: cellRect,
            liveTextRect: liveTextRect,
            text: previewText,
            source: source,
            pointer: pointer
        )
        let image = Self.makePreviewImage(
            text: previewText.text,
            layout: layout,
            appearance: outlineView.effectiveAppearance
        )
        draggingItem.setDraggingFrame(layout.previewFrame, contents: image)
    }

    private static func liveTextRect(for textField: NSTextField?, in outlineView: NSOutlineView) -> NSRect? {
        guard let textField,
              textField.isDescendant(of: outlineView),
              textField.bounds.width > 0
        else { return nil }
        return outlineView.convert(textField.bounds, from: textField)
    }

    private static func previewText(
        from source: DragPreviewSource,
        node: AnnotationNode,
        isRTL: Bool
    ) -> DragPreviewText? {
        let text = singleLineText(source.text, fallback: node.title)
        guard !text.isEmpty else { return nil }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: source.font,
            .paragraphStyle: paragraphStyle(isRTL: isRTL),
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        return DragPreviewText(
            text: text,
            lineHeight: ceil(max(textSize.height, source.font.ascender - source.font.descender)),
            naturalWidth: ceil(textSize.width) + 1,
            isRTL: isRTL
        )
    }

    private static func makePreviewLayout(
        cellRect: NSRect,
        liveTextRect: NSRect?,
        text: DragPreviewText,
        source: DragPreviewSource,
        pointer: NSPoint?
    ) -> DragPreviewLayout {
        let textRect = liveTextRect ?? cellRect.insetBy(dx: 8, dy: 0)
        let pillHeight = source.isAnnotationRow
            ? text.lineHeight
            : (liveTextRect != nil ? ceil(max(textRect.height, text.lineHeight)) : max(20, text.lineHeight + 2))
        let previewHeight = (source.isAnnotationRow || cellRect.height > pillHeight + 8)
            ? pillHeight
            : max(pillHeight, cellRect.height)

        let leftLimit = cellRect.minX + 4
        let rightLimit = text.isRTL
            ? min(cellRect.maxX, textRect.maxX)
            : cellRect.maxX - 4
        let availableWidth = max(24, rightLimit - leftLimit)
        let maxPillWidth = liveTextRect != nil
            ? min(availableWidth, textRect.width + previewHorizontalPadding * 2)
            : availableWidth
        let maxTextWidth = max(16, maxPillWidth - previewHorizontalPadding * 2)
        let isTruncated = text.naturalWidth > maxTextWidth
        let pillWidth = min(max(24, text.naturalWidth + previewHorizontalPadding * 2), maxPillWidth)

        let originX = max(leftLimit, rightLimit - pillWidth)
        let originY = previewOriginY(
            cellRect: cellRect,
            liveTextRect: liveTextRect,
            previewHeight: previewHeight,
            isAnnotationRow: source.isAnnotationRow
        )
        let previewFrame = NSRect(x: originX, y: originY, width: pillWidth, height: previewHeight)
        let pillFrame = NSRect(
            x: 0,
            y: (previewHeight - pillHeight) / 2,
            width: pillWidth,
            height: pillHeight
        )
        return DragPreviewLayout(
            previewFrame: previewFrame,
            pillFrame: pillFrame,
            isRTL: text.isRTL,
            isTruncated: isTruncated,
            textHeight: text.lineHeight,
            font: source.font
        )
    }

    private static func previewOriginY(
        cellRect: NSRect,
        liveTextRect: NSRect?,
        previewHeight: CGFloat,
        isAnnotationRow: Bool
    ) -> CGFloat {
        if isAnnotationRow {
            return liveTextRect?.minY ?? (cellRect.minY + 10)
        }
        return cellRect.minY + (cellRect.height - previewHeight) / 2
    }

    private func previewColumn(at pointer: NSPoint?, in outlineView: NSOutlineView) -> Int? {
        let count = outlineView.tableColumns.count
        guard count > 0 else { return nil }
        let fallback = outlineView.outlineTableColumn
            .flatMap { outlineView.tableColumns.firstIndex(of: $0) } ?? 0
        guard let pointer else { return fallback }
        let column = outlineView.column(at: pointer)
        return (0 ..< count).contains(column) ? column : fallback
    }

    private static func previewSource(
        from cellView: NSView?,
        node: AnnotationNode
    ) -> DragPreviewSource {
        let isAnnotationRow = cellView is AnnotationCellView || node.annotation != nil
        if let cell = cellView as? AnnotationCellView {
            let context = cell.context.stringValue
            if hasNonWhitespace(context) {
                return DragPreviewSource(
                    text: context,
                    font: cell.context.font ?? ReusableFunc.bundledArabicFont(ofSize: 17),
                    textField: cell.context,
                    isAnnotationRow: isAnnotationRow
                )
            }
            let note = cell.note.stringValue
            if hasNonWhitespace(note) {
                return DragPreviewSource(
                    text: note,
                    font: cell.note.font ?? ReusableFunc.bundledArabicFont(ofSize: 15),
                    textField: cell.note,
                    isAnnotationRow: isAnnotationRow
                )
            }
        }
        if let cell = cellView as? NSTableCellView, let field = cell.textField {
            let font = ReusableFunc.bundledArabicFont(ofSize: field.font?.pointSize ?? 16)
            return DragPreviewSource(
                text: field.stringValue,
                font: font,
                textField: field,
                isAnnotationRow: isAnnotationRow
            )
        }
        let isAnnotation = node.annotation != nil
        return DragPreviewSource(
            text: node.title,
            font: ReusableFunc.bundledArabicFont(ofSize: isAnnotation ? 17 : 16),
            textField: nil,
            isAnnotationRow: isAnnotationRow
        )
    }

    private static func singleLineText(_ text: String, fallback: String) -> String {
        func collapse(_ value: String) -> String {
            let cutoff = value.index(value.startIndex, offsetBy: 300, limitedBy: value.endIndex) ?? value.endIndex
            return value[..<cutoff]
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        let collapsed = collapse(text)
        return collapsed.isEmpty ? collapse(fallback) : collapsed
    }
    private static func hasNonWhitespace(_ value: String) -> Bool {
        value.rangeOfCharacter(from: nonWhitespaceCharacters) != nil
    }

    private static func paragraphStyle(isRTL: Bool) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = isRTL ? .rightToLeft : .natural
        return style
    }

    private static func isRightToLeftText(
        _ text: String,
        textField: NSTextField?,
        outlineView: NSOutlineView
    ) -> Bool {
        if let textField {
            if textField.baseWritingDirection == .rightToLeft || textField.alignment == .right {
                return true
            }
            if textField.alignment == .left {
                return false
            }
        }
        if outlineView.userInterfaceLayoutDirection == .rightToLeft {
            return true
        }
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if (0x0590 ... 0x08FF).contains(value)
                || (0xFB1D ... 0xFDFF).contains(value)
                || (0xFE70 ... 0xFEFF).contains(value)
            {
                return true
            }
            if (0x0041 ... 0x005A).contains(value) || (0x0061 ... 0x007A).contains(value) {
                return false
            }
        }
        return false
    }

    private static func makePreviewImage(
        text: String,
        layout: DragPreviewLayout,
        appearance: NSAppearance
    ) -> NSImage {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = layout.isRTL ? .rightToLeft : .natural
        style.alignment = layout.isTruncated ? (layout.isRTL ? .right : .natural) : .center
        style.lineBreakMode = .byTruncatingTail
        style.allowsDefaultTighteningForTruncation = true

        let attributes: [NSAttributedString.Key: Any] = [
            .font: layout.font,
            .foregroundColor: NSColor.white,
            .paragraphStyle: style,
        ]

        return NSImage(size: layout.previewFrame.size, flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                let cornerRadius = layout.pillFrame.height / 2
                let path = NSBezierPath(
                    roundedRect: layout.pillFrame,
                    xRadius: cornerRadius,
                    yRadius: cornerRadius
                )
                NSColor.selectedContentBackgroundColor.setFill()
                path.fill()

                let textRect = NSRect(
                    x: layout.pillFrame.minX + previewHorizontalPadding,
                    y: layout.pillFrame.minY + (layout.pillFrame.height - layout.textHeight) / 2,
                    width: layout.pillFrame.width - previewHorizontalPadding * 2,
                    height: layout.textHeight
                )
                (text as NSString).draw(in: textRect, withAttributes: attributes)
            }
            return true
        }
    }

    private static func suggestedFileName(for nodes: [AnnotationNode], fileExtension: String = "rtf") -> String {
        let rawBaseName: String
        if nodes.count == 1, let only = nodes.first {
            if only.annotation != nil, let bookTitle = only.bookTitle, !bookTitle.isEmpty {
                rawBaseName = bookTitle
            } else {
                rawBaseName = only.title
            }
        } else {
            rawBaseName = "Annotations (\(nodes.count))"
        }

        let sanitized = sanitizeFileNameComponent(rawBaseName)
        return "\(sanitized).\(fileExtension)"
    }

    private static func sanitizeFileNameComponent(_ value: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:?%*|\"<>")
            .union(.newlines)
            .union(.controlCharacters)
        let cleaned = value
            .components(separatedBy: illegal)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        guard !cleaned.isEmpty else { return "Exported_Annotations" }
        return String(cleaned.prefix(120))
    }
}
