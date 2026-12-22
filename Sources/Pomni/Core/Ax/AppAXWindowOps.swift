// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation

@MainActor
enum AppAXContextRegistry {
    static let workerLifetime = AppAXWorkerLifetime()
    private(set) static var contexts: [pid_t: AppAXContext] = [:]
    private static var macOSHiddenPIDs: Set<pid_t> = []
    private static var windowTitleNotifications = false
    private(set) static var nativeSuppressedWindowTokens: Set<WindowToken> = []
    private static var inFlightCreations: [pid_t: (
        generation: UInt64,
        task: Task<AppAXContext?, Error>
    )] = [:]

    @inline(__always)
    static func hasOutstandingFrameWrite(for token: WindowToken) -> Bool {
        contexts[token.pid]?.frameDelivery.hasOutstandingFrameWrite(for: token.windowId) == true
    }

    static func aggregateRuntimeMailboxDepths() -> AppAXMailboxDepths {
        contexts.values.reduce(into: AppAXMailboxDepths()) { depths, context in
            depths.add(context.frameDelivery.runtimeMailboxDepths)
        }
    }

    @MainActor
    static func getOrCreate(_ nsApp: NSRunningApplication, pid: pid_t) async throws -> AppAXContext? {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        if let existing = contexts[pid] { return existing }

        try Task.checkCancellation()

        if let inFlight = inFlightCreations[pid] {
            return try await inFlight.task.value
        }

        let generation = appAXCallbackGenerationRegistry.currentGeneration
        let task = Task<AppAXContext?, Error> { @MainActor in
            defer {
                if inFlightCreations[pid]?.generation == generation {
                    inFlightCreations.removeValue(forKey: pid)
                }
            }

            let context = try await AppAXContext.createContext(nsApp, pid: pid, generation: generation)
            guard appAXCallbackGenerationRegistry.isCurrent(generation) else {
                context?.destroy()
                return nil
            }
            if let context {
                context.setMacOSAppHidden(macOSHiddenPIDs.contains(pid), for: [])
                for token in nativeSuppressedWindowTokens where token.pid == pid {
                    context.setWindowNativeSuppressed(true, for: token.windowId)
                }
                if windowTitleNotifications {
                    context.setWindowTitleNotifications(true)
                }
                contexts[pid] = context
            }
            return context
        }
        inFlightCreations[pid] = (generation: generation, task: task)

        return try await task.value
    }

    @MainActor
    static func shutdownAll(completion: (@MainActor @Sendable () -> Void)? = nil) {
        appAXCallbackGenerationRegistry.advance()
        for (_, inFlight) in inFlightCreations {
            inFlight.task.cancel()
        }
        inFlightCreations.removeAll()
        for context in Array(contexts.values) { context.destroy() }
        macOSHiddenPIDs.removeAll()
        nativeSuppressedWindowTokens.removeAll()
        if let completion { workerLifetime.whenFinished(completion) }
    }

    @MainActor
    static func setMacOSAppHidden(_ hidden: Bool, pid: pid_t, windowIds: [Int]) {
        if hidden {
            macOSHiddenPIDs.insert(pid)
        } else {
            macOSHiddenPIDs.remove(pid)
        }
        contexts[pid]?.setMacOSAppHidden(hidden, for: windowIds)
    }

    @MainActor
    static func setWindowTitleNotifications(_ enabled: Bool) {
        guard enabled != windowTitleNotifications else { return }
        windowTitleNotifications = enabled
        for context in contexts.values {
            context.setWindowTitleNotifications(enabled)
        }
    }

    @MainActor
    static func isMacOSAppHidden(pid: pid_t) -> Bool {
        macOSHiddenPIDs.contains(pid)
    }

    @discardableResult
    static func setWindowNativeSuppressed(_ suppressed: Bool, token: WindowToken) -> Bool {
        let changed = suppressed
            ? nativeSuppressedWindowTokens.insert(token).inserted
            : nativeSuppressedWindowTokens.remove(token) != nil
        guard changed else { return false }
        contexts[token.pid]?.setWindowNativeSuppressed(suppressed, for: token.windowId)
        return true
    }

    static func rekeyNativeSuppressedWindow(from oldToken: WindowToken, to newToken: WindowToken) {
        let wasSuppressed = nativeSuppressedWindowTokens.remove(oldToken) != nil
        if wasSuppressed {
            nativeSuppressedWindowTokens.insert(newToken)
        }
        if oldToken != newToken {
            contexts[oldToken.pid]?.setWindowNativeSuppressed(false, for: oldToken.windowId)
        }
        contexts[newToken.pid]?.setWindowNativeSuppressed(
            nativeSuppressedWindowTokens.contains(newToken),
            for: newToken.windowId
        )
    }

    static func clearNativeSuppressedWindows(for pid: pid_t) {
        for token in nativeSuppressedWindowTokens.filter({ $0.pid == pid }) {
            setWindowNativeSuppressed(false, token: token)
        }
    }

    static func remove(_ context: AppAXContext) {
        if contexts[context.pid] === context { contexts.removeValue(forKey: context.pid) }
    }
}

struct AppAXContextShutdown: Sendable {
    let state: AppAXWindowOperationState
    let axApp: ThreadGuardedValue<AppAXEnhancedUISession>
    let focusedWindowObserver: ThreadGuardedValue<AXObserver?>

    func perform() {
        let subscribed = state.subscribedWindows.valueIfExists ?? [:]
        if let obs = state.axObserver.valueIfExists.flatMap({ $0 }) {
            for (_, subscription) in subscribed {
                _ = AppAXContext.removeWindowNotifications(
                    observer: obs,
                    subscription: subscription
                )
            }
            try? AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: obs,
                checkCancellation: {}
            )
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        if let focusObs = focusedWindowObserver.valueIfExists.flatMap({ $0 }) {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(focusObs), .defaultMode)
        }
        AppAXEnhancedUISession.restoreIfOwed(in: axApp)
        state.subscribedWindows.destroy()
        state.pendingNotificationRemovals.destroy()
        state.axObserver.destroy()
        focusedWindowObserver.destroy()
        state.windows.destroy()
        axApp.destroy()
        CFRunLoopStop(CFRunLoopGetCurrent())
    }
}

struct AppAXWindowEnumerationOperation: Sendable {
    private struct EnumerationResult {
        var results: [AXEnumeratedWindow] = []
        var seenIds: Set<Int>
        var newWindows: [Int: AXUIElement]

        init(capacity: Int) {
            results.reserveCapacity(capacity)
            seenIds = Set(minimumCapacity: capacity)
            newWindows = Dictionary(minimumCapacity: capacity)
        }
    }

    let pid: pid_t
    let axApp: ThreadGuardedValue<AppAXEnhancedUISession>
    let state: AppAXWindowOperationState
    let retryRaiseBinding: AppAXRetryRaiseBinding
    let inspectionContext: AXWindowInspectionContext
    let includedWindowIds: Set<Int>?
    let enumerationCallbackGeneration: UInt64
    let enumerationBindingGeneration: UInt64
    let deadline: TimeInterval

    func perform(job: RunLoopJob) throws -> [AXEnumeratedWindow] {
        let observer = state.axObserver.value
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
        }
        let windowElements = try AXWindowEnumerationInspector.applicationWindowElements(
            axApp.value.element,
            deadline: deadline,
            checkCancellation: { try job.checkCancellation() }
        )
        if windowElements.isEmpty {
        }

        var enumeration = EnumerationResult(capacity: windowElements.count)
        try inspect(windowElements, result: &enumeration, job: job)
        try retainMissingWindows(result: &enumeration, job: job)
        try job.performUnlessCancelled {
            guard AppAXContext.replaceEnumeratedWindowCache(
                with: enumeration.newWindows,
                windows: state.windows,
                bindingGeneration: enumerationBindingGeneration,
                windowBindingEpoch: state.windowBindingEpoch, retryRaiseBinding: retryRaiseBinding
            ) else { throw CancellationError() }
        }
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
        }
        return enumeration.results
    }

    private func inspect(_ windowElements: [AXUIElement], result: inout EnumerationResult, job: RunLoopJob) throws {
        for element in windowElements {
            try job.checkCancellation()
            guard let windowId = try AXWindowEnumerationInspector.windowId(
                for: element,
                deadline: deadline,
                checkCancellation: { try job.checkCancellation() }
            ) else {
                continue
            }
            if let includedWindowIds, !includedWindowIds.contains(windowId) {
                if let existingElement = state.windows[windowId] {
                    result.newWindows[windowId] = existingElement
                    result.seenIds.insert(windowId)
                }
                continue
            }
            guard let enumeratedWindow = try AXWindowEnumerationInspector.inspect(
                element,
                windowId: windowId,
                deadline: deadline,
                context: inspectionContext,
                checkCancellation: { try job.checkCancellation() }
            ) else {
                continue
            }
            recordAcceptedWindow(enumeratedWindow, windowId: windowId)
            result.newWindows[windowId] = element
            let isFirstOccurrence = result.seenIds.insert(windowId).inserted
            AppAXContext.recordFinalEnumeratedWindow(
                enumeratedWindow,
                in: &result.results,
                isFirstOccurrence: isFirstOccurrence
            )
        }
    }

    private func retainMissingWindows(result: inout EnumerationResult, job: RunLoopJob) throws {
        let existingWindowIds = Array(state.windows.value.keys)
        for existingId in existingWindowIds where !result.seenIds.contains(existingId) {
            let existingElement = state.windows[existingId]
            try job.checkCancellation()
            let shouldRemove = AppAXContext.shouldRemoveMissingWindow(
                windowId: existingId
            )
            try job.checkCancellation()
            if shouldRemove {
            } else if let existingElement {
                result.newWindows[existingId] = existingElement
            }
        }
    }

    private func recordAcceptedWindow(_ enumeratedWindow: AXEnumeratedWindow, windowId: Int) {
        if let resolvedElementPid = enumeratedWindow.axPid, resolvedElementPid != pid {
        }
    }
}

struct AppAXWindowNotificationInstaller {
    private enum NotificationOutcome {
        case adopted
        case installed
        case failed([AppAXPendingNotificationRemoval])
    }

    private let element: AXUIElement
    private let windowId: Int
    private let refcon: UnsafeMutableRawPointer
    private var installed: AppAXWindowNotificationSet
    private var newlyInstalled: AppAXWindowNotificationSet = []

    private init?(element: AXUIElement, windowId: Int, ownedSubscription: AppAXWindowSubscription?) {
        guard let refcon = AppAXContext.destroyNotificationRefcon(for: windowId) else { return nil }
        let exactOwnership = ownedSubscription.flatMap { subscription in
            subscription.windowId == windowId && CFEqual(subscription.element, element)
                ? subscription
                : nil
        }
        if ownedSubscription != nil, exactOwnership == nil { return nil }
        self.element = element
        self.windowId = windowId
        self.refcon = refcon
        installed = exactOwnership?.notifications ?? []
    }

    static func install(
        element: AXUIElement,
        windowId: Int,
        ownedSubscription: AppAXWindowSubscription?,
        addNotification: (AppAXWindowNotification, UnsafeMutableRawPointer?) -> AXError,
        removeNotification: (AppAXWindowNotification) -> AXError,
        alreadyRegisteredPolicy: AppAXAlreadyRegisteredPolicy = .adopt,
        checkCancellation: () throws -> Void = {},
        recordPendingRemovals: ([AppAXPendingNotificationRemoval]) -> Void = { _ in }
    ) throws -> AppAXWindowNotificationInstallResult {
        guard var installer = Self(element: element, windowId: windowId, ownedSubscription: ownedSubscription) else {
            return .init(subscription: nil, newlyInstalled: [], pendingRemovals: [])
        }
        return try installer.installLifecycle(
            addNotification: addNotification,
            removeNotification: removeNotification,
            alreadyRegisteredPolicy: alreadyRegisteredPolicy,
            checkCancellation: checkCancellation,
            recordPendingRemovals: recordPendingRemovals
        )
    }

    private mutating func installLifecycle(
        addNotification: (AppAXWindowNotification, UnsafeMutableRawPointer?) -> AXError,
        removeNotification: (AppAXWindowNotification) -> AXError,
        alreadyRegisteredPolicy: AppAXAlreadyRegisteredPolicy,
        checkCancellation: () throws -> Void,
        recordPendingRemovals: ([AppAXPendingNotificationRemoval]) -> Void
    ) throws -> AppAXWindowNotificationInstallResult {
        do {
            for notification in AppAXWindowNotification.allCases where !installed.contains(notification.ownership) {
                try checkCancellation()
                let outcome = try installNotification(
                    notification,
                    addNotification: addNotification,
                    removeNotification: removeNotification,
                    alreadyRegisteredPolicy: alreadyRegisteredPolicy,
                    checkCancellation: checkCancellation
                )
                switch outcome {
                case .adopted:
                    installed.insert(notification.ownership)
                case .installed:
                    installed.insert(notification.ownership)
                    newlyInstalled.insert(notification.ownership)
                case var .failed(pendingRemovals):
                    pendingRemovals.append(contentsOf: rollback(removeNotification: removeNotification))
                    return .init(subscription: nil, newlyInstalled: [], pendingRemovals: pendingRemovals)
                }
            }
            try checkCancellation()
        } catch {
            recordPendingRemovals(rollback(removeNotification: removeNotification))
            throw error
        }
        return .init(
            subscription: .init(windowId: windowId, element: element, notifications: installed),
            newlyInstalled: newlyInstalled,
            pendingRemovals: []
        )
    }

    private func installNotification(
        _ notification: AppAXWindowNotification,
        addNotification: (AppAXWindowNotification, UnsafeMutableRawPointer?) -> AXError,
        removeNotification: (AppAXWindowNotification) -> AXError,
        alreadyRegisteredPolicy: AppAXAlreadyRegisteredPolicy,
        checkCancellation: () throws -> Void
    ) throws -> NotificationOutcome {
        var result = addNotification(notification, refcon)
        if result == .notificationAlreadyRegistered {
            switch alreadyRegisteredPolicy {
            case .adopt:
                return .adopted
            case .reject:
                return .failed([])
            case .replace:
                break
            }
            let removeResult = removeNotification(notification)
            if removeResult != .success, removeResult != .notificationNotRegistered {
                return .failed([.init(element: element, notification: notification)])
            }
            try checkCancellation()
            result = addNotification(notification, refcon)
        }
        guard result == .success else {
            return .failed(
                result == .notificationAlreadyRegistered
                    ? [.init(element: element, notification: notification)]
                    : []
            )
        }
        return .installed
    }

    private func rollback(
        removeNotification: (AppAXWindowNotification) -> AXError
    ) -> [AppAXPendingNotificationRemoval] {
        var pending: [AppAXPendingNotificationRemoval] = []
        for notification in AppAXWindowNotification.allCases.reversed()
            where newlyInstalled.contains(notification.ownership)
        {
            let result = removeNotification(notification)
            if result != .success, result != .notificationNotRegistered {
                pending.append(.init(element: element, notification: notification))
            }
        }
        return pending
    }
}

struct AppAXWindowOperationState: Sendable {
    let windows: ThreadGuardedValue<[Int: AXUIElement]>
    let windowBindingEpoch: LockedGenerationEpoch
    let axObserver: ThreadGuardedValue<AXObserver?>
    let subscribedWindows: ThreadGuardedValue<[Int: AppAXWindowSubscription]>
    let pendingNotificationRemovals: ThreadGuardedValue<[AppAXPendingNotificationRemoval]>
}

struct AppAXWindowRebindCommit: Sendable {
    let oldWindow: AXWindowRef
    let newWindow: AXWindowRef
    let destinationSubscription: AppAXWindowSubscription?
    let retireOldWindowState: Bool
    let binding: AppAXWindowRebindBinding
}

struct AppAXWindowRebindCommitOperation: Sendable {
    private struct Destination {
        let subscription: AppAXWindowSubscription?
    }

    let oldWindow: AXWindowRef
    let newWindow: AXWindowRef
    let binding: AppAXWindowRebindBinding
    let retireOldWindowState: Bool
    let state: AppAXWindowOperationState

    func perform(job: RunLoopJob) throws -> Bool {
        let observer = state.axObserver.value
        var additionalUnpublishedSubscriptions: [AppAXWindowSubscription] = []
        var committedCache = false
        defer {
            if !committedCache, let observer {
                AppAXContext.cleanUpUnpublishedWindowRebind(
                    binding,
                    additionalSubscriptions: additionalUnpublishedSubscriptions,
                    observer: observer,
                    subscribedWindows: state.subscribedWindows,
                    pendingNotificationRemovals: state.pendingNotificationRemovals
                )
            }
        }
        guard try validateDestination(observer: observer, job: job) else { return false }
        guard let destination = try prepareSubscription(
            observer: observer,
            additionalUnpublishedSubscriptions: &additionalUnpublishedSubscriptions,
            job: job
        ) else { return false }
        let destinationSubscription = destination.subscription

        let cleanup = try AppAXContext.commitWindowRebindCache(
            commit: AppAXWindowRebindCommit(
                oldWindow: oldWindow,
                newWindow: newWindow,
                destinationSubscription: destinationSubscription,
                retireOldWindowState: retireOldWindowState,
                binding: binding
            ),
            windows: state.windows,
            subscribedWindows: state.subscribedWindows,
            job: job
        )
        committedCache = true
        for subscription in cleanup.subscriptions {
            AppAXContext.stageSubscriptionRemoval(
                subscription,
                in: state.pendingNotificationRemovals,
                observerKey: observer.map(axCallbackObserverKey)
            )
        }
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
        }
        return true
    }

    private func validateDestination(observer: AXObserver?, job: RunLoopJob) throws -> Bool {
        if binding.hasLifecycleObserver {
            guard observer != nil else { return false }
            guard !AppAXContext.hasPendingNotificationRemoval(
                for: newWindow.element,
                in: state.pendingNotificationRemovals.value
            ) else {
                return false
            }
        }
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
        }
        if binding.hasLifecycleObserver {
            guard !AppAXContext.hasPendingNotificationRemoval(
                for: newWindow.element,
                in: state.pendingNotificationRemovals.value
            ) else {
                return false
            }
        }
        guard AppAXContext.sameElement(
            state.windows[newWindow.windowId],
            binding.destinationWindowElement
        ), AppAXContext.sameSubscription(
            state.subscribedWindows[newWindow.windowId],
            binding.destinationSubscription
        ) else {
            return false
        }
        let permittedSourceWindowId = binding.requiresRetag ? oldWindow.windowId : nil
        guard !AppAXContext.hasConflictingWindowIdentity(
            for: newWindow.element,
            destinationWindowId: newWindow.windowId,
            permittedSourceWindowId: permittedSourceWindowId,
            windows: state.windows.value,
            subscriptions: state.subscribedWindows.value
        ) else {
            return false
        }

        return true
    }

    private func prepareSubscription(
        observer: AXObserver?,
        additionalUnpublishedSubscriptions: inout [AppAXWindowSubscription],
        job: RunLoopJob
    ) throws -> Destination? {
        let destinationSubscription: AppAXWindowSubscription?
        if binding.hasLifecycleObserver {
            guard let observer else { return nil }
            guard try retagSourceIfNeeded(observer: observer, job: job) else { return nil }
            let installation = try AppAXContext.addWindowNotifications(
                observer: observer,
                window: newWindow,
                ownedSubscription: nil,
                alreadyRegisteredPolicy: .adopt,
                checkCancellation: {
                    try job.checkCancellation()
                },
                recordPendingRemovals: {
                    AppAXContext
                        .appendPendingNotificationRemovals(
                            $0,
                            to: state.pendingNotificationRemovals,
                            observerKey: axCallbackObserverKey(
                                observer
                            )
                        )
                }
            )
            AppAXContext.appendPendingNotificationRemovals(
                installation.pendingRemovals,
                to: state.pendingNotificationRemovals,
                observerKey: axCallbackObserverKey(observer)
            )
            guard let subscription = installation.subscription else { return nil }
            destinationSubscription = subscription
            if !installation.newlyInstalled.isEmpty {
                var installed = subscription
                installed.notifications = installation.newlyInstalled
                additionalUnpublishedSubscriptions.append(installed)
            }
        } else {
            destinationSubscription = nil
        }

        return Destination(subscription: destinationSubscription)
    }

    private func retagSourceIfNeeded(observer: AXObserver, job: RunLoopJob) throws -> Bool {
        if binding.requiresRetag {
            let sourceSubscription = AppAXContext.ownedSubscription(
                for: newWindow.element,
                windowId: oldWindow.windowId,
                in: state.subscribedWindows.value
            )
            guard let sourceSubscription,
                  sourceSubscription.windowId == oldWindow.windowId
            else {
                return false
            }
            AppAXContext.stageSubscriptionRemoval(
                sourceSubscription,
                in: state.pendingNotificationRemovals,
                observerKey: axCallbackObserverKey(observer)
            )
            state.subscribedWindows[sourceSubscription.windowId] = nil
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
            guard !AppAXContext.hasPendingNotificationRemoval(
                for: newWindow.element,
                in: state.pendingNotificationRemovals.value
            ) else {
                return false
            }
        }
        return true
    }
}

struct AppAXWindowRebindPreparation: Sendable {
    private struct Destination {
        let destinationWindowElement: AXUIElement?
        let destinationSubscription: AppAXWindowSubscription?
        func result(
            stagedSubscription: AppAXWindowSubscription? = nil,
            newlyInstalledNotifications: AppAXWindowNotificationSet = [],
            requiresRetag: Bool = false,
            hasLifecycleObserver: Bool
        ) -> AppAXWindowRebindBinding {
            .init(
                destinationWindowElement: destinationWindowElement,
                destinationSubscription: destinationSubscription,
                stagedSubscription: stagedSubscription,
                newlyInstalledNotifications: newlyInstalledNotifications,
                requiresRetag: requiresRetag,
                hasLifecycleObserver: hasLifecycleObserver
            )
        }
    }

    let oldWindowId: Int
    let newWindow: AXWindowRef
    let timeoutSeconds: TimeInterval
    let state: AppAXWindowOperationState

    func perform(job: RunLoopJob) throws -> AppAXWindowRebindBinding? {
        let observer = state.axObserver.value
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
        }
        let destination = Destination(
            destinationWindowElement: state.windows[newWindow.windowId],
            destinationSubscription: state.subscribedWindows[newWindow.windowId]
        )
        guard let observer else {
            try job.checkCancellation()
            return destination.result(hasLifecycleObserver: false)
        }
        guard !AppAXContext.hasPendingNotificationRemoval(
            for: newWindow.element,
            in: state.pendingNotificationRemovals.value
        ) else {
            return nil
        }
        let ownedSubscription = AppAXContext.ownedSubscription(
            for: newWindow.element,
            windowId: newWindow.windowId,
            in: state.subscribedWindows.value
        )
        switch AppAXContext.rebindSubscriptionOwnership(
            ownedSubscription,
            oldWindowId: oldWindowId,
            newWindowId: newWindow.windowId
        ) {
        case .source:
            try job.checkCancellation()
            return destination.result(requiresRetag: true, hasLifecycleObserver: true)
        case .conflict:
            return nil
        case .unowned,
             .destination:
            break
        }
        if let ownedSubscription, ownedSubscription.notifications == .lifecycle {
            try job.checkCancellation()
            return destination.result(hasLifecycleObserver: true)
        }
        return try install(observer: observer, ownedSubscription: ownedSubscription, destination: destination, job: job)
    }

    private func install(
        observer: AXObserver,
        ownedSubscription: AppAXWindowSubscription?,
        destination: Destination,
        job: RunLoopJob
    ) throws -> AppAXWindowRebindBinding? {
        AXUIElementSetMessagingTimeout(newWindow.element, Float(timeoutSeconds))
        defer { AXUIElementSetMessagingTimeout(newWindow.element, 0) }
        let installation = try AppAXContext.addWindowNotifications(
            observer: observer,
            window: newWindow,
            ownedSubscription: ownedSubscription,
            alreadyRegisteredPolicy: ownedSubscription ==
                nil ? .reject : .adopt,
            checkCancellation: {
                try job.checkCancellation()
            },
            recordPendingRemovals: {
                AppAXContext
                    .appendPendingNotificationRemovals(
                        $0,
                        to: state.pendingNotificationRemovals,
                        observerKey: axCallbackObserverKey(
                            observer
                        )
                    )
            }
        )
        AppAXContext.appendPendingNotificationRemovals(
            installation.pendingRemovals,
            to: state.pendingNotificationRemovals,
            observerKey: axCallbackObserverKey(observer)
        )
        guard let subscription = installation.subscription else { return nil }
        return destination.result(
            stagedSubscription: subscription,
            newlyInstalledNotifications: installation.newlyInstalled,
            hasLifecycleObserver: true
        )
    }
}

struct AppAXWindowNotificationSet: OptionSet, Sendable {
    let rawValue: UInt8

    static let destroyed = Self(rawValue: 1 << 0)
    static let miniaturized = Self(rawValue: 1 << 1)
    static let deminiaturized = Self(rawValue: 1 << 2)
    static let lifecycle: Self = [.destroyed, .miniaturized, .deminiaturized]
}

enum AppAXWindowNotification: CaseIterable, Hashable, Sendable {
    case destroyed
    case miniaturized
    case deminiaturized

    var ownership: AppAXWindowNotificationSet {
        switch self {
        case .destroyed: .destroyed
        case .miniaturized: .miniaturized
        case .deminiaturized: .deminiaturized
        }
    }

    var name: CFString {
        switch self {
        case .destroyed: kAXUIElementDestroyedNotification as CFString
        case .miniaturized: kAXWindowMiniaturizedNotification as CFString
        case .deminiaturized: kAXWindowDeminiaturizedNotification as CFString
        }
    }
}

enum AppAXAlreadyRegisteredPolicy: Sendable {
    case adopt
    case reject
    case replace
}

enum AppAXWindowRebindSubscriptionOwnership: Equatable, Sendable {
    case unowned
    case destination
    case source
    case conflict
}

struct AppAXWindowSubscription: @unchecked Sendable {
    let windowId: Int
    let element: AXUIElement
    var notifications: AppAXWindowNotificationSet

    func owns(_ notification: AppAXWindowNotification) -> Bool {
        notifications.contains(notification.ownership)
    }
}

struct AppAXPendingNotificationRemoval: @unchecked Sendable {
    let element: AXUIElement
    let notification: AppAXWindowNotification
    var attempts: UInt8 = 0
}

struct AppAXWindowNotificationInstallResult: @unchecked Sendable {
    let subscription: AppAXWindowSubscription?
    let newlyInstalled: AppAXWindowNotificationSet
    let pendingRemovals: [AppAXPendingNotificationRemoval]
}

struct AppAXWindowRebindBinding: @unchecked Sendable {
    let destinationWindowElement: AXUIElement?
    let destinationSubscription: AppAXWindowSubscription?
    let stagedSubscription: AppAXWindowSubscription?
    let newlyInstalledNotifications: AppAXWindowNotificationSet
    let requiresRetag: Bool
    let hasLifecycleObserver: Bool
}

struct AppAXSubscriptionCleanup: @unchecked Sendable {
    let subscriptions: [AppAXWindowSubscription]
}

struct AppAXWindowStateRemovalOutcome: Sendable {
    let removedCachedWindow: Bool
    let removedSubscription: Bool
}

enum AppAXWindowBindingResult: Equatable, Sendable {
    case bound
    case superseded
    case retryRequired
}

@MainActor
final class AppAXWorkerLifetime {
    private struct Waiter {
        var workers: Set<UInt64>
        let completion: @MainActor @Sendable () -> Void
    }

    private var workers: Set<UInt64> = []
    private var waiters: [Waiter] = []

    func started(_ generation: UInt64) {
        workers.insert(generation)
    }

    func finished(_ generation: UInt64) {
        workers.remove(generation)
        var completions: [@MainActor @Sendable () -> Void] = []
        for index in waiters.indices {
            waiters[index].workers.remove(generation)
            if waiters[index].workers.isEmpty { completions.append(waiters[index].completion) }
        }
        waiters.removeAll { $0.workers.isEmpty }
        for completion in completions { completion() }
    }

    func whenFinished(_ completion: @escaping @MainActor @Sendable () -> Void) {
        if workers.isEmpty { completion() }
        else { waiters.append(Waiter(workers: workers, completion: completion)) }
    }
}

@TaskLocal
@usableFromInline
internal var appThreadToken: AppThreadToken?

@usableFromInline
struct AppThreadToken: Sendable, Equatable {
    @usableFromInline
    let pid: pid_t

    @inlinable
    init(pid: pid_t) {
        self.pid = pid
    }

    @usableFromInline
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pid == rhs.pid
    }

    @inlinable
    func checkEquals(_ other: AppThreadToken?) {
        precondition(self == other)
    }
}
