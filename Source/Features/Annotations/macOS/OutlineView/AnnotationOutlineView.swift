//
//  AnnotationOutlineView.swift
//  Maktabah
//
//  Created by Ays on 17/12/26.
//

import Cocoa

final class AnnotationOutlineView: NSOutlineView {
    override func beginDraggingSession(
        with items: [NSDraggingItem],
        event: NSEvent,
        source: any NSDraggingSource
    ) -> NSDraggingSession {
        if let dataSource = dataSource as? AnnotationOutlineDataSource {
            dataSource.applyCompactDragPreview(to: items, event: event, in: self)
        }
        return super.beginDraggingSession(with: items, event: event, source: source)
    }
}
