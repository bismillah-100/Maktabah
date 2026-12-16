//
//  AnnotationDragPromiseHandle.swift
//  Maktabah
//
//  Created by Ays on 17/12/26.
//

import Cocoa

final class AnnotationDragPromiseHandle {
    let provider: AnnotationFilePromiseProvider
    let delegate: AnnotationExportPromiseDelegate
    var cleanupTask: Task<Void, Never>?

    init(provider: AnnotationFilePromiseProvider, delegate: AnnotationExportPromiseDelegate) {
        self.provider = provider
        self.delegate = delegate
    }
}

final class AnnotationFilePromiseProvider: NSFilePromiseProvider {
    // NSFilePromiseProvider.delegate is weak. Retain it here so pasteboard
    // property lists never become nil while AppKit still holds the provider.
    private var strongDelegate: AnnotationExportPromiseDelegate?

    convenience init(fileType: String, delegate: AnnotationExportPromiseDelegate) {
        // NSFilePromiseProvider's fileType:delegate: is a convenience initializer
        // that calls self.init(), so subclasses must delegate through init() too.
        self.init()
        self.fileType = fileType
        strongDelegate = delegate
        self.delegate = delegate
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types: [NSPasteboard.PasteboardType] = []
        if strongDelegate?.rtfDataForPasteboard() != nil {
            types.append(.rtf)
        }
        if let markdown = strongDelegate?.markdownForPasteboard(), !markdown.isEmpty {
            types.append(.string)
        }
        for type in super.writableTypes(for: pasteboard) where !types.contains(type) {
            types.append(type)
        }
        return types
    }

    override func writingOptions(
        forType type: NSPasteboard.PasteboardType,
        pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        if type == .rtf || type == .string {
            return []
        }
        return super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        switch type {
        case .rtf:
            return strongDelegate?.rtfDataForPasteboard()
        case .string:
            return strongDelegate?.markdownForPasteboard()
        default:
            return super.pasteboardPropertyList(forType: type)
        }
    }
}

final class AnnotationExportPromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Maktabah.AnnotationExportPromiseQueue"
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private let rtfData: Data?
    private let markdown: String
    private let fileName: String
    private let onWriteStarted: @Sendable () -> Void
    private let onWriteFinished: @Sendable () -> Void

    init(
        rtfData: Data?,
        markdown: String,
        fileName: String,
        onWriteStarted: @escaping @Sendable () -> Void,
        onWriteFinished: @escaping @Sendable () -> Void
    ) {
        self.rtfData = rtfData
        self.markdown = markdown
        self.fileName = fileName
        self.onWriteStarted = onWriteStarted
        self.onWriteFinished = onWriteFinished
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        fileName
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        Self.promiseQueue
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        onWriteStarted()
        defer { onWriteFinished() }

        guard let rtfData else {
            completionHandler(CocoaError(.fileWriteUnknown))
            return
        }

        do {
            try rtfData.write(to: url, options: .atomic)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    nonisolated func rtfDataForPasteboard() -> Data? {
        rtfData
    }

    nonisolated func markdownForPasteboard() -> String {
        markdown
    }
}

// MARK: - Pasteboard Provider Snapshot

extension AnnotationNode {
    func snapshot() -> AnnotationNode {
        var visited = Set<ObjectIdentifier>()
        return snapshot(visited: &visited)
    }

    private func snapshot(visited: inout Set<ObjectIdentifier>) -> AnnotationNode {
        let copy = AnnotationNode(
            title: title,
            kind: kind,
            annotation: annotation,
            bookId: bookId,
            bookTitle: bookTitle,
            normalizedBookTitle: normalizedBookTitle
        )
        let id = ObjectIdentifier(self)
        guard visited.insert(id).inserted else {
            return copy
        }
        copy.children = children.map { $0.snapshot(visited: &visited) }
        visited.remove(id)
        return copy
    }
}
