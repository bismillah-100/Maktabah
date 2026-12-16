//
//  AnnotationMenu.swift
//  Maktabah
//
//  Created by Ghoys Mawahib on 25/08/26.
//

import Cocoa
import OSLog

extension AnnotationOutlineDataSource: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let outlineView else { return }

        let nodes = effectiveNodes(for: outlineView)
        if hideMenuOnGroupRow(nodes: nodes) { return }

        let annotationIDs = prepareContextMenuSelection()
        let hasAnnotations = nodes.contains { $0.annotation != nil }
        let hasTagRoots = nodes.contains { $0.kind == .tag }
        let hasBookRoots = nodes.contains { $0.kind == .book }
        let hasUntaggedRoot = nodes.contains { $0.kind == .untagged }

        let shouldHideDelete = nodes.isEmpty || hasUntaggedRoot

        let isSingleAnnotation = nodes.count == 1 && nodes.first?.annotation != nil
        editMenuItem.isHidden = !isSingleAnnotation
        editMenuItem.target = self
        editMenuItem.action = #selector(editAnnotationClicked(_:))

        deleteMenuItem.isHidden = shouldHideDelete
        deleteMenuItem.target = self
        deleteMenuItem.action = #selector(deleteItem(_:))
        deleteMenuItem.representedObject = nil

        if !shouldHideDelete {
            updateDeleteMenuItemTitle(hasAnnotations: hasAnnotations, hasTagRoots: hasTagRoots, hasBookRoots: hasBookRoots)
        }

        copyMenuItem.isHidden = outlineView.clickedRow == -1
        copyMenuItem.target = self
        copyMenuItem.action = #selector(copyClickedAnnotation(_:))

        addTagMenuItem.isHidden = annotationIDs.isEmpty
        addTagMenuItem.target = self
        addTagMenuItem.action = #selector(addTagClicked(_:))

        removeTagMenuItem.isHidden = annotationIDs.isEmpty
        removeTagMenuItem.target = self
        removeTagMenuItem.action = #selector(removeTagClicked(_:))

        let isSingleTagRoot = nodes.count == 1 && nodes.first?.kind == .tag
        renameTagMenuItem.isHidden = !isSingleTagRoot || groupingMode != .tag
        renameTagMenuItem.target = self
        renameTagMenuItem.action = #selector(renameTagClicked(_:))
    }

    private func updateDeleteMenuItemTitle(hasAnnotations: Bool, hasTagRoots: Bool, hasBookRoots: Bool) {
        if groupingMode == .tag, hasTagRoots {
            deleteMenuItem.title = hasAnnotations ? String(localized: .Annotation.deleteTagAnnotation) : String(localized: .Annotation.deleteTag)
        } else if groupingMode == .book, hasBookRoots, hasAnnotations {
            deleteMenuItem.title = String(localized: .Annotation.deleteAnnotation)
        } else {
            deleteMenuItem.title = String(localized: "Delete")
        }
    }

    private func hideMenuOnGroupRow(nodes: [AnnotationNode]) -> Bool {
        let isDateBucketClick = nodes.count == 1 && nodes.first?.kind == .dateBucket
        if isDateBucketClick {
            editMenuItem.isHidden = true
            deleteMenuItem.isHidden = true
            copyMenuItem.isHidden = true
            addTagMenuItem.isHidden = true
            removeTagMenuItem.isHidden = true
            renameTagMenuItem.isHidden = true
        }

        return isDateBucketClick
    }

    func setupOutlineMenu() {
        menu.delegate = self

        let itemsToAdd: [NSMenuItem] = [
            editMenuItem,
            .separator(),
            addTagMenuItem,
            removeTagMenuItem,
            renameTagMenuItem,
            .separator(),
            copyMenuItem,
            .separator(),
            deleteMenuItem,
        ]

        menu.removeAllItems()
        for item in itemsToAdd {
            menu.addItem(item)
        }

        outlineView?.menu = menu
    }

    // MARK: - Actions

    @objc private func editAnnotationClicked(_: NSMenuItem) {
        guard let outlineView else { return }
        let nodes = effectiveNodes(for: outlineView)
        guard nodes.count == 1,
              let node = nodes.first,
              let annotation = node.annotation
        else { return }

        let row = outlineView.row(forItem: node)
        guard row != -1 else { return }

        let anchor = outlineView.cellAnchor(forRow: row)
        presentAnnotationEditorPopover(for: annotation, relativeTo: anchor.rect, of: anchor.view)
    }

    private func presentAnnotationEditorPopover(
        for annotation: Annotation,
        relativeTo positioningRect: NSRect,
        of positioningView: NSView
    ) {
        editorPopover?.performClose(nil)

        let editorVC = AnnotationEditorVC()
        editorVC.annotation = annotation

        let popover = NSPopover()
        popover.contentViewController = editorVC
        popover.behavior = .transient
        popover.show(relativeTo: positioningRect, of: positioningView, preferredEdge: .maxY)
        editorPopover = popover

        editorVC.onSave = { [weak popover] updated in
            do {
                try AnnotationStore.shared.updateAnnotation(updated)
            } catch {
                Logger.annotations.error("Gagal menyimpan/update anotasi: \(error.localizedDescription, privacy: .public)")
            }
            popover?.performClose(nil)
        }

        editorVC.onDelete = { [weak popover] id in
            do {
                try AnnotationStore.shared.deleteAnnotation(id: id)
            } catch {
                Logger.annotations.error("Gagal menghapus anotasi: \(error.localizedDescription, privacy: .public)")
            }
            popover?.performClose(nil)
        }

        editorVC.onCancel = { [weak popover] in
            popover?.performClose(nil)
        }
    }

    @objc func copyClickedAnnotation(_: NSMenuItem) {
        let nodes = exportNodes()
        guard !nodes.isEmpty,
              let rtfData = AnnotationExportFormatter.rtfData(for: nodes, calendar: calendar),
              let markdown = exportMarkdown(for: nodes)
        else { return }

        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setData(rtfData, forType: .rtf)
        pasteboardItem.setString(markdown, forType: .string)

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([pasteboardItem])
    }

    @objc private func addTagClicked(_: NSMenuItem) {
        let annotationIDs = prepareContextMenuSelection()
        guard !annotationIDs.isEmpty else { return }
        onAddTagsRequested?(annotationIDs, outlineView?.contextMenuAnchorRect() ?? .zero)
    }

    @objc private func removeTagClicked(_: NSMenuItem) {
        let annotationIDs = prepareContextMenuSelection()
        guard !annotationIDs.isEmpty else { return }
        onRemoveTagsRequested?(annotationIDs, outlineView?.contextMenuAnchorRect() ?? .zero)
    }

    @objc private func renameTagClicked(_ sender: NSMenuItem) {
        guard let outlineView else { return }
        let nodes = effectiveNodes(for: outlineView)
        guard nodes.count == 1,
              let tagNode = nodes.first,
              tagNode.kind == .tag
        else { return }

        let row = outlineView.row(forItem: tagNode)
        guard row != -1,
              let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView,
              let textField = cell.textField
        else { return }

        textField.isEditable = true
        textField.target = self
        textField.action = #selector(tagRenameDidComplete(_:))
        outlineView.window?.makeFirstResponder(textField)
    }

    @objc private func tagRenameDidComplete(_ sender: NSTextField) {
        sender.isEditable = false
        sender.target = nil
        sender.action = nil

        guard let outlineView else { return }
        let row = outlineView.row(for: sender)
        guard row != -1,
              let tagNode = outlineView.item(atRow: row) as? AnnotationNode,
              tagNode.kind == .tag
        else { return }

        let currentName = tagNode.title
        let newName = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != currentName else {
            sender.stringValue = currentName
            return
        }

        let existingTags = AnnotationStore.shared.allTagNames()
        let wouldMerge = existingTags.contains {
            $0.caseInsensitiveCompare(newName) == .orderedSame && $0.caseInsensitiveCompare(currentName) != .orderedSame
        }

        if wouldMerge {
            presentTagMergePopover(from: currentName, to: newName, sender: sender)
        } else {
            performTagRename(from: currentName, to: newName, sender: sender)
        }
    }

    private func performTagRename(from currentName: String, to newName: String, sender: NSTextField) {
        do {
            try viewModel.renameTag(from: currentName, to: newName)
        } catch {
            sender.stringValue = currentName
            let errorAlert = NSAlert()
            errorAlert.messageText = String(localized: "Rename Failed")
            errorAlert.informativeText = error.localizedDescription
            errorAlert.runModal()
        }
    }

    private func presentTagMergePopover(from currentName: String, to newName: String, sender: NSTextField) {
        sender.stringValue = currentName
        let tagMergePopoverVC = TagMergePopoverVC(oldName: currentName, newName: newName)
        let popover = NSPopover()
        popover.contentViewController = tagMergePopoverVC
        popover.behavior = .transient
        popover.show(relativeTo: sender.frame, of: sender, preferredEdge: .maxY)

        tagMergePopoverVC.onConfirm = { [weak self, weak popover] in
            popover?.performClose(nil)
            self?.performTagRename(from: currentName, to: newName, sender: sender)
        }

        tagMergePopoverVC.onCancel = { [weak sender, weak popover] in
            sender?.stringValue = currentName
            popover?.performClose(nil)
        }
    }

    // MARK: - Export

    func exportNodes(_ nodes: [AnnotationNode]? = nil) -> [AnnotationNode] {
        if let nodes { return nodes }
        guard let outlineView else { return [] }
        let row = outlineView.clickedRow == -1 ? outlineView.selectedRow : outlineView.clickedRow
        guard let item = outlineView.item(atRow: row) as? AnnotationNode else { return [] }
        return [item]
    }

    func exportToRTF(nodes: [AnnotationNode]? = nil) -> Data? {
        let nodes = exportNodes(nodes)
        guard !nodes.isEmpty else { return nil }
        return AnnotationExportFormatter.rtfData(for: nodes, calendar: calendar)
    }

    func exportMarkdown(for nodes: [AnnotationNode]) -> String? {
        guard !nodes.isEmpty else { return nil }
        return AnnotationExportFormatter.markdown(for: nodes, calendar: calendar)
    }

    // MARK: - Delete Action

    @objc func deleteItem(_ sender: NSMenuItem) {
        defer { sender.representedObject = nil }
        guard let outlineView else { return }

        let nodes: [AnnotationNode] = if let row = sender.representedObject as? Int,
                                         let node = outlineView.item(atRow: row) as? AnnotationNode
        {
            [node]
        } else {
            effectiveNodes(for: outlineView)
        }

        guard !nodes.isEmpty, !nodes.contains(where: { $0.kind == .untagged }) else { return }

        let annotationNodes = nodes.filter { $0.annotation != nil }
        let tagRootNodes = nodes.filter { $0.kind == .tag }
        let bookRootNodes = nodes.filter { $0.kind == .book }

        if groupingMode == .tag {
            performDeleteTagRoots(tagRootNodes)
            performDeleteAnnotations(annotationNodes)
        } else {
            let bookChildren = bookRootNodes.flatMap(\.children)
            performDeleteAnnotations(annotationNodes + bookChildren)
        }
    }

    private func performDeleteTagRoots(_ nodes: [AnnotationNode]) {
        for node in nodes where node.kind == .tag {
            do {
                try viewModel.deleteTag(named: node.title)
            } catch {
                Logger.annotations.error("Error deleting tag '\(node.title, privacy: .public)': \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func performDeleteAnnotations(_ nodes: [AnnotationNode]) {
        var seen = Set<Int64>()
        let ids = nodes.compactMap { $0.annotation?.id }.filter { seen.insert($0).inserted }
        guard !ids.isEmpty else { return }
        do {
            try AnnotationStore.shared.deleteAnnotations(ids: ids)
        } catch {
            Logger.annotations.error("Error deleting annotations \(ids): \(error.localizedDescription, privacy: .public)")
        }
    }
}

private extension AnnotationOutlineDataSource {
    func effectiveNodes(for outlineView: NSOutlineView) -> [AnnotationNode] {
        outlineView.effectiveRows().compactMap {
            outlineView.item(atRow: $0) as? AnnotationNode
        }
    }

    func prepareContextMenuSelection() -> [Int64] {
        guard let outlineView else { return [] }
        let nodes = effectiveNodes(for: outlineView)
        guard nodes.allSatisfy({ $0.annotation != nil }) else { return [] }
        return nodes.compactMap { $0.annotation?.id }
    }
}
