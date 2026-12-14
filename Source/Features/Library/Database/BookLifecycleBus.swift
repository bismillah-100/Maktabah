//
//  BookLifecycleBus.swift
//  Maktabah
//

import Foundation
import Synchronization

enum BookLifecyclePhase: Sendable {
    /// Models, ViewModels, and state managers update first.
    case domainState
    /// View controllers and SwiftUI presentation update synchronously after domain state is clean.
    case presentation
}

/// Thread-safe subscription handle that unregisters on cancel or deinit from any thread.
final class LifecycleSubscription: Sendable {
    private let cancelAction: Mutex<(@Sendable () -> Void)?>

    init(_ cancel: @escaping @Sendable () -> Void) {
        cancelAction = Mutex(cancel)
    }

    func cancel() {
        let action = cancelAction.withLock { current -> (@Sendable () -> Void)? in
            let copy = current
            current = nil
            return copy
        }
        action?()
    }

    deinit {
        cancel()
    }
}

/// Two-phase MainActor lifecycle bus guaranteeing synchronous cache invalidation ->
/// `.domainState` -> `.presentation` ordering within a single runloop turn.
@MainActor
final class BookLifecycleBus {
    static let shared = BookLifecycleBus()

    private struct Subscriber {
        let id: UUID
        let handler: @MainActor (BookLifecycleEvent) -> Void
    }

    private let cacheCoordinator: BookCacheCoordinator
    private var domainObservers: [Subscriber] = []
    private var presentationObservers: [Subscriber] = []

    nonisolated init(cacheCoordinator: BookCacheCoordinator = .shared) {
        self.cacheCoordinator = cacheCoordinator
    }

    func subscribe(
        phase: BookLifecyclePhase,
        handler: @escaping @MainActor (BookLifecycleEvent) -> Void
    ) -> LifecycleSubscription {
        let id = UUID()
        let entry = Subscriber(id: id, handler: handler)
        switch phase {
        case .domainState:
            domainObservers.append(entry)
        case .presentation:
            presentationObservers.append(entry)
        }

        return LifecycleSubscription { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { [weak self] in
                    self?.removeSubscriber(id: id, phase: phase)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.removeSubscriber(id: id, phase: phase)
                }
            }
        }
    }

    func emit(_ event: BookLifecycleEvent) {
        cacheCoordinator.invalidateMainActorCaches(for: event)

        let domainSnapshot = domainObservers
        for observer in domainSnapshot {
            observer.handler(event)
        }

        let presentationSnapshot = presentationObservers
        for observer in presentationSnapshot {
            observer.handler(event)
        }
    }

    nonisolated func emitAsync(_ event: BookLifecycleEvent) async {
        await MainActor.run {
            emit(event)
        }
    }

    private func removeSubscriber(id: UUID, phase: BookLifecyclePhase) {
        switch phase {
        case .domainState:
            domainObservers.removeAll { $0.id == id }
        case .presentation:
            presentationObservers.removeAll { $0.id == id }
        }
    }
}
