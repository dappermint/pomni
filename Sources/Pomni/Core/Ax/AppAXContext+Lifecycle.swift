// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation
import Synchronization

struct AppAXWindowBindingSuperseded: Error {}

extension AppAXContext {
    nonisolated static func performWindowBinding(
        _ boundWindows: [Int: AXWindowRef],
        options: AppAXWindowBindingOptions,
        state: AppAXWindowOperationState,
        job: RunLoopJob
    ) throws -> AppAXWindowBindingResult {
        try AppAXWindowBindingOperation(boundWindows: boundWindows, options: options, state: state).perform(job: job)
    }
}

struct AppAXWindowBindingOptions: Sendable {
    let generation: UInt64
    let pruningUnboundState: Bool
    let timeoutSeconds: TimeInterval
}

private struct AppAXWindowBindingOperation {
    private struct StagedBindings {
        var subscriptions: [Int: (subscription: AppAXWindowSubscription, newlyInstalled: AppAXWindowNotificationSet)] =
            [:]
        var readyCount = 0
        var retryRequired = false
    }

    let boundWindows: [Int: AXWindowRef]
    let options: AppAXWindowBindingOptions
    let state: AppAXWindowOperationState

    func perform(job: RunLoopJob) throws -> AppAXWindowBindingResult {
        guard state.windowBindingEpoch.isCurrent(options.generation) else {
            return .superseded
        }
        let observer = state.axObserver.value
        let observerKey = observer.map(axCallbackObserverKey)
        var retryRequired = false
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
            retryRequired = retryRequired || !state.pendingNotificationRemovals.value.isEmpty
        }
        if options.pruningUnboundState {
            retryRequired = try pruneUnboundState(observer: observer, job: job)
        }

        var staged = StagedBindings()
        var committedSubscriptions = false
        defer {
            if !committedSubscriptions, let observer {
                rollbackBindings(staged, observer: observer, observerKey: observerKey)
            }
        }
        if let observer {
            try stageBindings(observer: observer, staged: &staged, job: job)
            retryRequired = retryRequired || staged.retryRequired
        }
        try commitBindings(staged, observerKey: observerKey, job: job)
        committedSubscriptions = true
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
            retryRequired = retryRequired || !state.pendingNotificationRemovals.value.isEmpty
        }
        return AppAXContext.resolvedWindowBindingResult(
            hasObserver: observer != nil,
            readyCount: staged.readyCount,
            targetCount: boundWindows.count,
            retryRequired: retryRequired
        )
    }

    private func pruneUnboundState(observer: AXObserver?, job: RunLoopJob) throws -> Bool {
        let observerKey = observer.map(axCallbackObserverKey)
        try job.performUnlessCancelled {
            guard state.windowBindingEpoch.performIfCurrent(options.generation, {
                for (windowId, subscription) in state.subscribedWindows.value where boundWindows[windowId].map({
                    CFEqual($0.element, subscription.element)
                }) != true {
                    if observer != nil {
                        AppAXContext.stageSubscriptionRemoval(
                            subscription,
                            in: state.pendingNotificationRemovals,
                            observerKey: observerKey
                        )
                    }
                    state.subscribedWindows[windowId] = nil
                }
                for (windowId, element) in state.windows.value where boundWindows[windowId].map({
                    CFEqual($0.element, element)
                }) != true {
                    state.windows[windowId] = nil
                }
                return true
            }) == true else {
                throw AppAXWindowBindingSuperseded()
            }
        }
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
            return !state.pendingNotificationRemovals.value.isEmpty
        }

        return false
    }

    private func stageBindings(observer: AXObserver, staged: inout StagedBindings, job: RunLoopJob) throws {
        for window in boundWindows.values {
            try job.checkCancellation()
            guard state.windowBindingEpoch.isCurrent(options.generation) else {
                throw AppAXWindowBindingSuperseded()
            }
            guard !AppAXContext.hasPendingNotificationRemoval(
                for: window.element,
                in: state.pendingNotificationRemovals.value
            ) else {
                staged.retryRequired = true
                continue
            }
            let ownedSubscription = AppAXContext.ownedSubscription(
                for: window.element,
                windowId: window.windowId,
                in: state.subscribedWindows.value
            )
            if AppAXContext.preservesCrossIdentitySubscription(ownedSubscription, for: window) {
                continue
            }
            if ownedSubscription?.notifications == .lifecycle {
                staged.readyCount += 1
                continue
            }
            AXUIElementSetMessagingTimeout(window.element, Float(options.timeoutSeconds))
            defer { AXUIElementSetMessagingTimeout(window.element, 0) }
            let installation = try installBinding(
                window,
                observer: observer,
                ownedSubscription: ownedSubscription,
                job: job
            )
            guard let subscription = installation.subscription else {
                staged.retryRequired = true
                continue
            }
            staged.subscriptions[window.windowId] = (
                subscription,
                installation.newlyInstalled
            )
            staged.readyCount += 1
            try job.checkCancellation()
        }
    }

    private func installBinding(
        _ window: AXWindowRef,
        observer: AXObserver,
        ownedSubscription: AppAXWindowSubscription?,
        job: RunLoopJob
    ) throws -> AppAXWindowNotificationInstallResult {
        let observerKey = axCallbackObserverKey(observer)
        let installation = try AppAXContext.addWindowNotifications(
            observer: observer,
            window: window,
            ownedSubscription: ownedSubscription,
            alreadyRegisteredPolicy: ownedSubscription == nil ?
                .replace : .adopt,
            checkCancellation: { try job.checkCancellation() },
            recordPendingRemovals: {
                AppAXContext.appendPendingNotificationRemovals(
                    $0,
                    to: state.pendingNotificationRemovals,
                    observerKey: observerKey
                )
            }
        )
        AppAXContext.appendPendingNotificationRemovals(
            installation.pendingRemovals,
            to: state.pendingNotificationRemovals,
            observerKey: observerKey
        )
        return installation
    }

    private func commitBindings(_ staged: StagedBindings, observerKey: UInt?, job: RunLoopJob) throws {
        try job.performUnlessCancelled {
            guard state.windowBindingEpoch.performIfCurrent(options.generation, {
                for window in boundWindows.values {
                    if let previous = state.subscribedWindows[window.windowId],
                       !CFEqual(previous.element, window.element)
                    {
                        AppAXContext.stageSubscriptionRemoval(
                            previous,
                            in: state.pendingNotificationRemovals,
                            observerKey: observerKey
                        )
                        state.subscribedWindows[window.windowId] = nil
                    }
                    if let staged = staged.subscriptions[window.windowId] {
                        state.subscribedWindows[window.windowId] = staged.subscription
                    }
                    state.windows[window.windowId] = window.element
                }
                return true
            }) == true else {
                throw AppAXWindowBindingSuperseded()
            }
        }
    }

    private func rollbackBindings(_ staged: StagedBindings, observer: AXObserver, observerKey: UInt?) {
        for staged in staged.subscriptions.values where !staged.newlyInstalled.isEmpty {
            var rollback = staged.subscription
            rollback.notifications = staged.newlyInstalled
            AppAXContext.appendPendingNotificationRemovals(
                AppAXContext.removeWindowNotifications(observer: observer, subscription: rollback),
                to: state.pendingNotificationRemovals,
                observerKey: observerKey
            )
        }
    }
}

func axCallbackObserverKey(_ observer: AXObserver) -> UInt {
    UInt(bitPattern: Unmanaged.passUnretained(observer).toOpaque())
}

extension AppAXContext {
    nonisolated static func destroyNotificationRefcon(for windowId: Int) -> UnsafeMutableRawPointer? {
        guard windowId > 0 else { return nil }
        return UnsafeMutableRawPointer(bitPattern: windowId)
    }

    nonisolated static func destroyNotificationWindowId(
        from refcon: UnsafeMutableRawPointer?
    ) -> Int? {
        guard let refcon else { return nil }
        let windowId = Int(bitPattern: refcon)
        guard windowId > 0 else { return nil }
        return windowId
    }

    nonisolated static func handleWindowDestroyedCallback(
        pid: pid_t,
        element: AXUIElement,
        observerKey: UInt,
        callbackGeneration: UInt64?,
        refcon: UnsafeMutableRawPointer?,
        registry: AXCallbackGenerationRegistry = appAXCallbackGenerationRegistry,
        postEvent: (IntakeEvent) -> Void = { EventIntake.post($0) }
    ) {
        guard let windowId = destroyNotificationWindowId(from: refcon) else {
            assertionFailure("Received AX destroy callback without a valid windowId refcon")
            return
        }
        registry.performIfCurrentWindowNotification(
            observerKey: observerKey,
            windowId: windowId,
            element: element,
            notification: .destroyed
        ) {
            postEvent(
                .axWindow(.windowDestroyed(
                    pid: pid,
                    axRef: AXWindowRef(element: element, windowId: windowId),
                    callbackGeneration: callbackGeneration
                ))
            )
        }
    }

    nonisolated static func handleWindowMinimizedCallback(
        pid: pid_t,
        axRef: AXWindowRef,
        minimized: Bool,
        observerKey: UInt,
        callbackGeneration: UInt64?,
        registry: AXCallbackGenerationRegistry = appAXCallbackGenerationRegistry,
        postEvent: (IntakeEvent) -> Void = { EventIntake.post($0) }
    ) {
        registry.performIfCurrentWindowNotification(
            observerKey: observerKey,
            windowId: axRef.windowId,
            element: axRef.element,
            notification: minimized ? .miniaturized : .deminiaturized
        ) {
            let event: AXWindowIntakeEvent = minimized
                ? .windowMiniaturized(pid: pid, axRef: axRef, callbackGeneration: callbackGeneration)
                : .windowDeminiaturized(pid: pid, axRef: axRef, callbackGeneration: callbackGeneration)
            postEvent(.axWindow(event))
        }
    }
}

func axWindowNotificationCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    let notificationName = notification as String
    let observerKey = axCallbackObserverKey(observer)
    let callbackGeneration = appAXCallbackGenerationRegistry.generation(observerKey: observerKey)

    var pid: pid_t = 0
    let pidStatus = AXUIElementGetPid(element, &pid)

    let isDestroyed = notificationName == (kAXUIElementDestroyedNotification as String)
    let isMiniaturized = notificationName == (kAXWindowMiniaturizedNotification as String)
    let isDeminiaturized = notificationName == (kAXWindowDeminiaturizedNotification as String)
    guard isDestroyed || isMiniaturized || isDeminiaturized else { return }
    guard pidStatus == .success else { return }

    if isDestroyed {
        AppAXContext.handleWindowDestroyedCallback(
            pid: pid,
            element: element,
            observerKey: observerKey,
            callbackGeneration: callbackGeneration,
            refcon: refcon
        )
    } else {
        guard let windowId = AppAXContext.destroyNotificationWindowId(from: refcon) else {
            assertionFailure("Received AX minimization callback without a valid windowId refcon")
            return
        }
        AppAXContext.handleWindowMinimizedCallback(
            pid: pid,
            axRef: AXWindowRef(element: element, windowId: windowId),
            minimized: isMiniaturized,
            observerKey: observerKey,
            callbackGeneration: callbackGeneration
        )
    }
}

func axApplicationNotificationCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _: UnsafeMutableRawPointer?
) {
    let name = notification as String
    if name == (kAXTitleChangedNotification as String) {
        axTitleChangedCallback(observer, element)
        return
    }
    guard name == (kAXFocusedWindowChangedNotification as String) else { return }

    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success else { return }

    let observerKey = axCallbackObserverKey(observer)
    let callbackGeneration = appAXCallbackGenerationRegistry.generation(observerKey: observerKey)

    appAXCallbackGenerationRegistry.performIfCurrent(observerKey: observerKey) {
        EventIntake.post(
            .axWindow(.focusedWindowChanged(
                pid: pid,
                callbackGeneration: callbackGeneration
            ))
        )
    }
}

private func axTitleChangedCallback(_ observer: AXObserver, _ element: AXUIElement) {
    var pid: pid_t = 0
    var windowId: CGWindowID = 0
    guard AXUIElementGetPid(element, &pid) == .success,
          _AXUIElementGetWindow(element, &windowId) == .success,
          windowId != 0
    else {
        return
    }
    let observerKey = axCallbackObserverKey(observer)
    let callbackGeneration = appAXCallbackGenerationRegistry.generation(observerKey: observerKey)
    appAXCallbackGenerationRegistry.performIfCurrent(observerKey: observerKey) {
        EventIntake.post(
            .axWindow(.titleChanged(pid: pid, windowId: windowId, callbackGeneration: callbackGeneration))
        )
    }
}

private final class AppAXContextCreationState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AppAXContext?, Error>?

    init(_ continuation: CheckedContinuation<AppAXContext?, Error>) {
        self.continuation = continuation
    }

    func takeContinuation() -> CheckedContinuation<AppAXContext?, Error>? {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        return continuation
    }

    @MainActor
    func scheduleDeadline() -> Task<Void, Never> {
        Task {
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            self.takeContinuation()?.resume(returning: nil)
        }
    }
}

extension AppAXContext {
    @MainActor
    static func createContext(
        _ nsApp: NSRunningApplication,
        pid: pid_t,
        generation: UInt64
    ) async throws -> AppAXContext? {
        let callbackGeneration = appAXCallbackGenerationRegistry
            .reserveCallbackGeneration(serviceGeneration: generation)
        guard let callbackGeneration else { return nil }

        return try await withCheckedThrowingContinuation { continuation in
            let state = AppAXContextCreationState(continuation)
            let timeoutTask = state.scheduleDeadline()
            AppAXContextRegistry.workerLifetime.started(callbackGeneration)

            let thread = Thread {
                $appThreadToken.withValue(AppThreadToken(pid: pid)) {
                    let axApp = AXUIElementCreateApplication(pid)

                    let (observer, focusObserver) = installContextObservers(pid: pid, axApp: axApp)

                    let restore = AppAXEnhancedUIRestore()
                    let guardedAxApp = ThreadGuardedValue(AppAXEnhancedUISession(axApp, restore: restore))
                    let guardedWindows = ThreadGuardedValue([Int: AXUIElement]())
                    let guardedObserver = ThreadGuardedValue(observer)
                    let guardedFocusedWindowObserver = ThreadGuardedValue(focusObserver)
                    let guardedSubscribedWindows = ThreadGuardedValue([Int: AppAXWindowSubscription]())
                    let guardedRemovals = ThreadGuardedValue([AppAXPendingNotificationRemoval]())
                    let observerCallbackKey = observer.map(axCallbackObserverKey)
                    let focusedWindowObserverCallbackKey = focusObserver.map(axCallbackObserverKey)
                    let currentThread = Thread.current

                    scheduleOnMainRunLoop {
                        timeoutTask.cancel()

                        let context = AppAXContext(
                            nsApp,
                            pid: pid,
                            guardedAxApp,
                            enhancedUIRestore: restore,
                            guardedWindows,
                            guardedObserver,
                            guardedFocusedWindowObserver,
                            guardedSubscribedWindows,
                            guardedRemovals,
                            observerCallbackKey,
                            focusedWindowObserverCallbackKey,
                            callbackGeneration,
                            currentThread
                        )
                        completeContextCreation(context, state: state, generation: generation)
                    }

                    let port = NSMachPort()
                    RunLoop.current.add(port, forMode: .default)

                    CFRunLoopRun()
                }
                scheduleOnMainRunLoop { AppAXContextRegistry.workerLifetime.finished(callbackGeneration) }
            }
            thread.name = "Pomni-AX-\(nsApp.bundleIdentifier ?? "pid:\(pid)")"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private nonisolated static func installContextObservers(
        pid: pid_t,
        axApp: AXUIElement
    ) -> (AXObserver?, AXObserver?) {
        var observer: AXObserver?
        if AXObserverCreate(pid, axWindowNotificationCallback, &observer) != .success {
        }

        if let obs = observer {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
        } else {
        }

        var focusObserver: AXObserver?
        if AXObserverCreate(pid, axApplicationNotificationCallback, &focusObserver) != .success {
        }

        if let focusObs = focusObserver {
            if AXObserverAddNotification(
                focusObs,
                axApp,
                kAXFocusedWindowChangedNotification as CFString,
                nil
            ) != .success {
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(focusObs), .defaultMode)
        } else {
        }

        return (observer, focusObserver)
    }

    nonisolated static func setTitleNotifications(
        _ enabled: Bool,
        app: ThreadGuardedValue<AppAXEnhancedUISession>,
        observer: ThreadGuardedValue<AXObserver?>
    ) {
        guard let observer = observer.valueIfExists.flatMap({ $0 }),
              let app = app.valueIfExists?.element else { return }
        let notification = kAXTitleChangedNotification as CFString
        guard enabled else {
            _ = AXObserverRemoveNotification(observer, app, notification)
            return
        }
        let result = AXObserverAddNotification(observer, app, notification, nil)
        if result != .success, result != .notificationUnsupported {
        }
    }

    private static func completeContextCreation(
        _ context: AppAXContext,
        state: AppAXContextCreationState,
        generation: UInt64
    ) {
        guard let continuation = state.takeContinuation() else {
            context.destroy()
            return
        }

        guard context.registerCallbacks(serviceGeneration: generation) else {
            context.destroy()
            continuation.resume(returning: nil)
            return
        }
        continuation.resume(returning: context)
    }
}

extension AppAXContext {
    nonisolated static func shouldRemoveMissingWindow(windowId: Int) -> Bool {
        if let uintWindowId = UInt32(exactly: windowId),
           AXWindowService.hasPinnedAXElement(for: uintWindowId)
        {
            return false
        }
        return true
    }

    nonisolated static func replaceEnumeratedWindowCache(
        with newWindows: [Int: AXUIElement],
        windows: ThreadGuardedValue<[Int: AXUIElement]>,
        bindingGeneration: UInt64,
        windowBindingEpoch: LockedGenerationEpoch,
        retryRaiseBinding: AppAXRetryRaiseBinding
    ) -> Bool {
        windowBindingEpoch.performIfCurrent(bindingGeneration) {
            retryRaiseBinding.invalidateChangedBinding(in: newWindows)
            windows.value = newWindows
            return true
        } ?? false
    }

    nonisolated static func recordFinalEnumeratedWindow(
        _ window: AXEnumeratedWindow,
        in windows: inout [AXEnumeratedWindow],
        isFirstOccurrence: Bool
    ) {
        let windowId = window.axRef.windowId
        if isFirstOccurrence {
            windows.append(window)
        } else if let index = windows.firstIndex(where: { $0.axRef.windowId == windowId }) {
            windows[index] = window
        }
    }
}

extension AppAXContext {
    func makeFrameDrainExecution(drainId: UInt64, lane: AppAXFrameLane) -> AppAXFrameDrainExecution {
        _ = drainId
        return AppAXFrameDrainExecution(
            writer: frameDelivery.writer(pid: pid, lane: lane),
            axApp: axApp,
            holdEnhancedUI: lane == .ordinary && frameDelivery.animationDisplay != nil
        )
    }

    func endAnimation(on display: CGDirectDisplayID) {
        guard frameDelivery.endAnimation(on: display), let appThread = axThread else { return }
        scheduleEnhancedUIRestore(on: appThread)
    }

    @discardableResult
    func restoreEnhancedUIIfIdle() -> Bool {
        guard frameDelivery.animationDisplay == nil, enhancedUIRestore.isOwed,
              let appThread = axThread else { return false }
        scheduleEnhancedUIRestore(on: appThread)
        return true
    }

    private func scheduleEnhancedUIRestore(on appThread: Thread) {
        let restore = appThread.runInLoopAsync { [axApp] _ in
            AppAXEnhancedUISession.restoreIfOwed(in: axApp)
        }
        frameDelivery.replaceEnhancedUIRestore(with: restore)
    }

    func unsuppressFrameWrites(for windowIds: [Int]) {
        guard !windowIds.isEmpty else { return }
        for windowId in windowIds {
            frameDelivery.unsuppressFrameWrite(for: windowId)
        }
    }

    func setClosingFramesBatch(_ frames: [AXClosingFrameTarget]) {
        guard let thread = axThread, !frames.isEmpty else { return }
        if let drain = frameDelivery.enqueueClosingFrames(frames) {
            scheduleClosingFrameDrain(drain, on: thread)
        }
    }

    func setFramesBatch(
        _ frames: [AXFrameApplicationRequest],
        animationDisplay: CGDirectDisplayID? = nil,
        completion: @escaping @MainActor ([AXFrameApplyResult]) -> Void
    ) {
        guard let thread = axThread else {
            completion(unavailableFrameApplyResults(for: frames))
            return
        }
        let outcome = frameDelivery.enqueueFrames(
            frames,
            animationDisplay: animationDisplay,
            callbackGeneration: callbackGeneration,
            completion: completion
        )
        for delivery in outcome.deliveries {
            delivery.deliver()
        }
        if let drain = outcome.drain {
            scheduleFrameDrain(drain, on: thread)
        }
    }

    func setParkFramesBatch(
        _ frames: [AXFrameApplicationRequest],
        completion: @escaping @MainActor ([AXFrameApplyResult]) -> Void
    ) {
        guard let thread = axThread else {
            completion(unavailableFrameApplyResults(for: frames))
            return
        }
        let outcome = frameDelivery.enqueueParkFrames(
            frames,
            callbackGeneration: callbackGeneration,
            completion: completion
        )
        for delivery in outcome.deliveries {
            delivery.deliver()
        }
        if let drain = outcome.drain {
            scheduleParkFrameDrain(drain, on: thread)
        }
    }

    private func unavailableFrameApplyResults(
        for frames: [AXFrameApplicationRequest]
    ) -> [AXFrameApplyResult] {
        frames.map {
            AXFrameApplyResult(
                requestId: $0.requestId,
                pid: $0.pid,
                windowId: $0.windowId,
                expectedWindow: $0.expectedWindow,
                targetFrame: $0.frame,
                currentFrameHint: $0.currentFrameHint,
                writeResult: .skipped(
                    targetFrame: $0.frame,
                    currentFrameHint: $0.currentFrameHint,
                    failureReason: .contextUnavailable,
                    components: $0.components
                ),
                traceRequestId: $0.traceRequestId
            )
        }
    }

    private func scheduleFrameDrain(
        _ drain: AppAXFrameMailbox.Drain,
        on thread: Thread
    ) {
        nonisolated(unsafe) let appThread = thread
        let batchId = UUID()
        let execution = makeFrameDrainExecution(drainId: drain.id, lane: .ordinary)

        let batchJob = appThread.runInLoopAsync(autoCheckCancelled: false) { [self, execution] job in
            let results = execution.execute(drain, job: job)
            scheduleOnMainRunLoop { [weak self] in
                guard let self else { return }
                let outcome = frameDelivery.finishFrames(batchId: batchId, drainId: drain.id, results: results)
                for delivery in outcome.deliveries {
                    delivery.deliver()
                }
                if let nextDrain = outcome.drain, let nextThread = self.axThread {
                    scheduleFrameDrain(nextDrain, on: nextThread)
                }
            }
        }
        frameDelivery.trackFrameJob(batchJob, batchId: batchId)
    }

    private func scheduleParkFrameDrain(
        _ drain: AppAXFrameMailbox.Drain,
        on thread: Thread
    ) {
        nonisolated(unsafe) let appThread = thread
        let execution = makeFrameDrainExecution(drainId: drain.id, lane: .park)

        let batchJob = appThread.runInLoopAsync(autoCheckCancelled: false) { [self, execution] job in
            let results = execution.execute(drain, job: job)
            scheduleOnMainRunLoop { [weak self] in
                guard let self else { return }
                let outcome = frameDelivery.finishParkFrames(drainId: drain.id, results: results)
                for delivery in outcome.deliveries {
                    delivery.deliver()
                }
                if let nextDrain = outcome.drain, let nextThread = self.axThread {
                    scheduleParkFrameDrain(nextDrain, on: nextThread)
                }
            }
        }
        frameDelivery.trackParkFrameJob(batchJob)
    }

    private func scheduleClosingFrameDrain(
        _ drain: AppAXClosingFrameMailbox.Drain,
        on thread: Thread
    ) {
        nonisolated(unsafe) let appThread = thread
        let batchId = UUID()
        let execution = frameDelivery.closingExecution()
        let batchJob = appThread.runInLoopAsync(autoCheckCancelled: false) { [self] job in
            let cancelledCount = execution.execute(drain, job: job)
            scheduleOnMainRunLoop { [weak self] in
                guard let self else { return }
                if let nextDrain = frameDelivery.finishClosingFrames(
                       batchId: batchId, drainId: drain.id,
                       cancelledCount: cancelledCount
                   ),
                   let nextThread = self.axThread
                {
                    scheduleClosingFrameDrain(nextDrain, on: nextThread)
                }
            }
        }
        frameDelivery.trackClosingFrameJob(batchJob, batchId: batchId)
    }
}

extension AppAXContext {
    func cancelFrameJob(for windowId: Int) {
        frameDelivery.cancelFrameJob(for: windowId)
    }

    func cancelParkFrameJob(for windowId: Int) {
        frameDelivery.cancelParkFrameJob(for: windowId)
    }

    nonisolated static func performRetryRaise(
        _ window: AXWindowRef,
        binding: AppAXRetryRaiseBinding,
        job: RunLoopJob,
        isSuppressed: () -> Bool,
        raiseWindow: (AXUIElement) -> Bool
    ) -> Bool {
        let canRaise = !job.isCancelled && !isSuppressed()
        guard let boundWindow = binding.claim(matching: window, for: job, canRaise: canRaise) else { return false }
        return raiseWindow(boundWindow.element)
    }

    nonisolated static func acceptsRefreshedFrameElement(
        cachedElement: AXUIElement,
        refreshedElement: AXUIElement,
        windowId: Int,
        requestGeneration: UInt64,
        generations: LockedWindowGenerationMap
    ) -> Bool {
        guard generations.isCurrent(requestGeneration, for: windowId) else { return false }
        guard CFEqual(cachedElement, refreshedElement) else {
            _ = generations.nextGeneration(for: windowId)
            return false
        }
        return generations.isCurrent(requestGeneration, for: windowId)
    }
}

extension LockedWindowIdSet {
    func retryRaiseCheck(for windowId: Int, allowHidden: Bool = false) -> @Sendable () -> Bool {
        { allowHidden ? self.isHardSuppressed(for: windowId) : self.contains(windowId) }
    }
}

final class AppAXRetryRaiseBinding: Sendable {
    private struct Pending: Sendable {
        let window: AXWindowRef
        let job: RunLoopJob
    }

    private let pending = Mutex<Pending?>(nil)

    func record(_ window: AXWindowRef?, for job: RunLoopJob) {
        pending.withLock { $0 = window.map { Pending(window: $0, job: job) } }
    }

    func claim(matching window: AXWindowRef, for job: RunLoopJob, canRaise: Bool) -> AXWindowRef? {
        pending.withLock { state in
            guard let binding = state, binding.job === job else { return nil }
            defer { state = nil }
            guard canRaise, sameAXWindowIdentity(window, binding.window), !job.isCancelled else { return nil }
            return binding.window
        }
    }

    func invalidateChangedBinding(in windows: [Int: AXUIElement]) {
        pending.withLock { state in
            guard let binding = state,
                  !AppAXContext.sameElement(binding.window.element, windows[binding.window.windowId])
            else { return }
            binding.job.cancel()
            state = nil
        }
    }
}

struct AppAXRetryRaiseOperation: Sendable {
    let window: AXWindowRef
    let pid: pid_t
    let job: RunLoopJob
    let binding: AppAXRetryRaiseBinding
    let isSuppressed: @Sendable () -> Bool
    let awaitingSubmittedFocus: @Sendable () -> Void
    let raiseWindow: @Sendable (AXUIElement) -> Bool

    func enqueue(
        on queue: DispatchQueue,
        appThread: Thread,
        windows: ThreadGuardedValue<[Int: AXUIElement]>,
        completion: @escaping @Sendable () -> Void
    ) {
        nonisolated(unsafe) let appThread = appThread
        queue.async {
            guard !job.isCancelled else {
                completion()
                return
            }
            awaitingSubmittedFocus()
            appThread.runInLoopAsync { _ in
                guard !job.isCancelled else {
                    completion()
                    return
                }
                let boundWindow = windows[window.windowId].map {
                    AXWindowRef(element: $0, windowId: window.windowId)
                }
                binding.record(boundWindow, for: job)
                queue.async {
                    _ = AppAXContext.performRetryRaise(
                        window, binding: binding, job: job, isSuppressed: isSuppressed, raiseWindow: raiseWindow
                    )
                    completion()
                }
            }
        }
    }
}

struct WindowMinimizationObservation: Sendable {
    let isMinimized: Bool
    let sequence: UInt64
}

extension AppAXContext {
    nonisolated static let minimizationReadDeadline: Duration = .milliseconds(50)
    nonisolated static let minimizationMessagingTimeout = Float(minimizationReadDeadline / .seconds(1))

    func windowMinimizationAsync(
        _ window: AXWindowRef,
        read: @escaping @Sendable (AXWindowRef) -> Bool? = {
            AXWindowService.isMinimized($0, messagingTimeout: AppAXContext.minimizationMessagingTimeout)
        }
    ) async -> WindowMinimizationObservation? {
        guard let thread = axThread else { return nil }
        return try? await thread
            .runInLoop(timeout: Self.minimizationReadDeadline) { _ -> WindowMinimizationObservation? in
                guard let isMinimized = read(window) else { return nil }
                return WindowMinimizationObservation(isMinimized: isMinimized, sequence: EventIntake.currentSeq())
            }
    }

    func windowRefAsync(windowId: UInt32) async throws -> AXWindowRef? {
        try Task.checkCancellation()
        guard let thread = axThread else { throw AXWindowEnumerationError.contextUnavailable }
        let pid = pid
        let deadline = ProcessInfo.processInfo.systemUptime + AXManager.perAppTimeout
        let timeout = Duration.milliseconds(Int64(AXManager.perAppTimeout * 1_000))
        return try await thread.runInLoop(timeout: timeout) { job in
            try AXWindowService.uncachedWindowRef(
                windowId: windowId,
                pid: pid,
                deadline: deadline,
                checkCancellation: { try job.checkCancellation() }
            )
        }
    }

    func getWindowsAsync(
        timeoutSeconds: TimeInterval = 0.5,
        includeTitle: Bool = false,
        includedWindowIds: Set<Int>? = nil
    ) async throws -> [AXEnumeratedWindow] {
        guard let thread = axThread else {
            throw AXWindowEnumerationError.contextUnavailable
        }
        nonisolated(unsafe) let appThread = thread

        let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
        let timeout = Duration.milliseconds(Int64(timeoutSeconds * 1_000))
        let inspectionContext = AXWindowInspectionContext(
            appPolicy: nsApp.activationPolicy,
            bundleId: nsApp.bundleIdentifier,
            includeTitle: includeTitle
        )
        let operation = makeWindowEnumerationOperation(
            inspectionContext: inspectionContext,
            includedWindowIds: includedWindowIds,
            deadline: deadline
        )
        return try await appThread.runInLoop(timeout: timeout) { job in
            try operation.perform(job: job)
        }
    }

    func bindWindows(
        _ boundWindows: [Int: AXWindowRef],
        timeoutSeconds: TimeInterval = 0.5,
        completion: @escaping @MainActor @Sendable (AppAXWindowBindingResult) -> Void
    ) {
        updateWindowBindings(
            boundWindows,
            pruningUnboundState: false,
            timeoutSeconds: timeoutSeconds,
            completion: completion
        )
    }

    func reconcileWindowBindings(
        _ boundWindows: [Int: AXWindowRef],
        timeoutSeconds: TimeInterval = 0.5,
        completion: @escaping @MainActor @Sendable (AppAXWindowBindingResult) -> Void
    ) {
        updateWindowBindings(
            boundWindows,
            pruningUnboundState: true,
            timeoutSeconds: timeoutSeconds,
            completion: completion
        )
    }
}

extension AppAXContext {
    nonisolated static func ownedSubscription(
        for element: AXUIElement,
        windowId: Int,
        in subscriptions: [Int: AppAXWindowSubscription]
    ) -> AppAXWindowSubscription? {
        if let direct = subscriptions[windowId], CFEqual(direct.element, element) {
            return direct
        }
        return subscriptions.values.first {
            CFEqual($0.element, element)
        }
    }

    nonisolated static func rebindSubscriptionOwnership(
        _ subscription: AppAXWindowSubscription?,
        oldWindowId: Int,
        newWindowId: Int
    ) -> AppAXWindowRebindSubscriptionOwnership {
        guard let subscription else { return .unowned }
        if subscription.windowId == newWindowId { return .destination }
        if subscription.windowId == oldWindowId { return .source }
        return .conflict
    }

    nonisolated static func sameSubscription(
        _ lhs: AppAXWindowSubscription?,
        _ rhs: AppAXWindowSubscription?
    ) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            true
        case let (lhs?, rhs?):
            lhs.windowId == rhs.windowId
                && lhs.notifications == rhs.notifications
                && CFEqual(lhs.element, rhs.element)
        default:
            false
        }
    }

    nonisolated static func sameElement(_ lhs: AXUIElement?, _ rhs: AXUIElement?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            true
        case let (lhs?, rhs?):
            CFEqual(lhs, rhs)
        default:
            false
        }
    }

    nonisolated static func removeExactWindowState(
        expectedWindow: AXWindowRef,
        windows: ThreadGuardedValue<[Int: AXUIElement]>,
        subscribedWindows: ThreadGuardedValue<[Int: AppAXWindowSubscription]>,
        pendingNotificationRemovals: ThreadGuardedValue<[AppAXPendingNotificationRemoval]>,
        observerKey: UInt?
    ) -> AppAXWindowStateRemovalOutcome {
        let windowId = expectedWindow.windowId
        let cachedElement = windows[windowId]
        let subscription = subscribedWindows[windowId]
        let removesCachedWindow = cachedElement.map {
            CFEqual($0, expectedWindow.element)
        } == true
        let removesSubscription = subscription.map {
            CFEqual($0.element, expectedWindow.element)
        } == true
        if removesSubscription, let subscription {
            stageSubscriptionRemoval(
                subscription,
                in: pendingNotificationRemovals,
                observerKey: observerKey
            )
            subscribedWindows[windowId] = nil
        }
        if removesCachedWindow {
            windows[windowId] = nil
        }
        return .init(
            removedCachedWindow: removesCachedWindow,
            removedSubscription: removesSubscription
        )
    }

    nonisolated static func hasConflictingWindowIdentity(
        for element: AXUIElement,
        destinationWindowId: Int,
        permittedSourceWindowId: Int?,
        windows: [Int: AXUIElement],
        subscriptions: [Int: AppAXWindowSubscription]
    ) -> Bool {
        windows.contains { windowId, candidate in
            windowId != destinationWindowId
                && windowId != permittedSourceWindowId
                && CFEqual(candidate, element)
        } || subscriptions.contains { windowId, subscription in
            (windowId != destinationWindowId && windowId != permittedSourceWindowId)
                && CFEqual(subscription.element, element)
        }
    }

    nonisolated static func cleanUpUnpublishedWindowRebind(
        _ binding: AppAXWindowRebindBinding,
        additionalSubscriptions: [AppAXWindowSubscription] = [],
        observer: AXObserver,
        subscribedWindows: ThreadGuardedValue<[Int: AppAXWindowSubscription]>,
        pendingNotificationRemovals: ThreadGuardedValue<[AppAXPendingNotificationRemoval]>
    ) {
        func removeIfUnadopted(_ unpublished: AppAXWindowSubscription) {
            var removable = unpublished
            if let current = ownedSubscription(
                for: unpublished.element,
                windowId: unpublished.windowId,
                in: subscribedWindows.value
            ) {
                removable.notifications.subtract(current.notifications)
            }
            guard !removable.notifications.isEmpty else { return }
            appendPendingNotificationRemovals(
                removeWindowNotifications(observer: observer, subscription: removable),
                to: pendingNotificationRemovals,
                observerKey: axCallbackObserverKey(observer)
            )
        }

        if !binding.newlyInstalledNotifications.isEmpty,
           var stagedSubscription = binding.stagedSubscription
        {
            stagedSubscription.notifications = binding.newlyInstalledNotifications
            removeIfUnadopted(stagedSubscription)
        }
        for subscription in additionalSubscriptions {
            removeIfUnadopted(subscription)
        }
    }

    nonisolated static func preservesCrossIdentitySubscription(
        _ subscription: AppAXWindowSubscription?,
        for window: AXWindowRef
    ) -> Bool {
        subscription.map {
            $0.windowId != window.windowId && CFEqual($0.element, window.element)
        } == true
    }

    nonisolated static func resolvedWindowBindingResult(
        hasObserver: Bool,
        readyCount: Int,
        targetCount: Int,
        retryRequired: Bool
    ) -> AppAXWindowBindingResult {
        if retryRequired { return .retryRequired }
        if !hasObserver || readyCount == targetCount { return .bound }
        return .superseded
    }

    nonisolated static func commitWindowRebindCache(
        commit: AppAXWindowRebindCommit,
        windows: ThreadGuardedValue<[Int: AXUIElement]>,
        subscribedWindows: ThreadGuardedValue<[Int: AppAXWindowSubscription]>,
        job: RunLoopJob
    ) throws -> AppAXSubscriptionCleanup {
        try job.performUnlessCancelled {
            guard sameElement(windows[commit.newWindow.windowId], commit.binding.destinationWindowElement),
                  sameSubscription(
                      subscribedWindows[commit.newWindow.windowId],
                      commit.binding.destinationSubscription
                  )
            else {
                throw AXWindowEnumerationError.subscriptionFailed
            }
            let oldWindowId = commit.oldWindow.windowId
            let newWindowId = commit.newWindow.windowId
            let previousDestinationSubscription = subscribedWindows[newWindowId]
            var retiredSubscriptions: [AppAXWindowSubscription] = []
            if let previousDestinationSubscription,
               !CFEqual(previousDestinationSubscription.element, commit.newWindow.element)
            {
                retiredSubscriptions.append(previousDestinationSubscription)
            }
            if commit.retireOldWindowState,
               oldWindowId != newWindowId,
               let oldSubscription = subscribedWindows[oldWindowId],
               CFEqual(oldSubscription.element, commit.oldWindow.element),
               !CFEqual(oldSubscription.element, commit.newWindow.element),
               !retiredSubscriptions.contains(where: {
                   CFEqual($0.element, oldSubscription.element)
               })
            {
                retiredSubscriptions.append(oldSubscription)
            }

            windows[newWindowId] = commit.newWindow.element
            subscribedWindows[newWindowId] = commit.destinationSubscription
            if commit.retireOldWindowState, oldWindowId != newWindowId {
                if subscribedWindows[oldWindowId].map({
                    CFEqual($0.element, commit.oldWindow.element)
                }) == true {
                    subscribedWindows[oldWindowId] = nil
                }
                if windows[oldWindowId].map({
                    CFEqual($0, commit.oldWindow.element)
                        || (commit.binding.requiresRetag && CFEqual($0, commit.newWindow.element))
                }) == true {
                    windows[oldWindowId] = nil
                }
            }
            return AppAXSubscriptionCleanup(subscriptions: retiredSubscriptions)
        }
    }
}
