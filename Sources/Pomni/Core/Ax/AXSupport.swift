// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Dispatch
import Foundation
import QuartzCore
import Synchronization

enum AXAttributeValue {
    static func value(at index: Int, in values: CFArray) -> CFTypeRef? {
        guard index >= 0,
              index < CFArrayGetCount(values),
              let pointer = CFArrayGetValueAtIndex(values, index)
        else {
            return nil
        }
        return unsafeBitCast(pointer, to: CFTypeRef.self)
    }

    static func stringValue(_ value: CFTypeRef?) -> String? {
        guard let value, CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        return unsafeDowncast(value, to: NSString.self) as String
    }

    static func isElement(_ value: CFTypeRef?) -> Bool {
        guard let value else { return false }
        return CFGetTypeID(value) == AXUIElementGetTypeID()
    }

    static func rectValue(_ value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgRect, &rect) else { return nil }
        return rect
    }

    static func frame(positionValue: Any?, sizeValue: Any?) -> CGRect? {
        guard let positionValue,
              let sizeValue,
              CFGetTypeID(positionValue as CFTypeRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue as CFTypeRef) == AXValueGetTypeID()
        else {
            return nil
        }
        let positionAXValue = unsafeDowncast(positionValue as AnyObject, to: AXValue.self)
        let sizeAXValue = unsafeDowncast(sizeValue as AnyObject, to: AXValue.self)
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionAXValue, .cgPoint, &position),
              AXValueGetValue(sizeAXValue, .cgSize, &size)
        else {
            return nil
        }
        return ScreenCoordinateSpace.toAppKit(rect: CGRect(origin: position, size: size))
    }
}

final class AXCallbackGenerationRegistry: Sendable {
    private struct WindowElement: @unchecked Sendable {
        let value: AXUIElement
    }

    private struct ObserverState {
        let serviceGeneration: UInt64
        let callbackGeneration: UInt64
        let windowSubscriptions: ThreadGuardedValue<[Int: AppAXWindowSubscription]>?
        var retiredWindowElements: [WindowElement] = []
        var rejectsWindowNotifications = false
    }

    private struct State {
        var serviceGeneration: UInt64 = 1
        var nextCallbackGeneration: UInt64 = 1
        var observers: [UInt: ObserverState] = [:]
    }

    private let state = Mutex(State())

    static let retiredWindowElementLimit = 512

    var currentGeneration: UInt64 {
        state.withLock { $0.serviceGeneration }
    }

    var isLocked: Bool {
        state.withLockIfAvailable { _ in } == nil
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        state.withLock { $0.serviceGeneration == generation }
    }

    func reserveCallbackGeneration(serviceGeneration: UInt64) -> UInt64? {
        state.withLock {
            guard $0.serviceGeneration == serviceGeneration else { return nil }
            let generation = $0.nextCallbackGeneration
            $0.nextCallbackGeneration &+= 1
            return generation
        }
    }

    @discardableResult
    func register(
        observerKey: UInt,
        serviceGeneration: UInt64,
        callbackGeneration: UInt64,
        windowSubscriptions: ThreadGuardedValue<[Int: AppAXWindowSubscription]>? = nil
    ) -> Bool {
        state.withLock {
            guard $0.serviceGeneration == serviceGeneration else { return false }
            $0.observers[observerKey] = ObserverState(
                serviceGeneration: serviceGeneration,
                callbackGeneration: callbackGeneration,
                windowSubscriptions: windowSubscriptions
            )
            return true
        }
    }

    func unregister(observerKey: UInt) {
        _ = state.withLock { $0.observers.removeValue(forKey: observerKey) }
    }

    func generation(observerKey: UInt) -> UInt64? {
        state.withLock { $0.observers[observerKey]?.callbackGeneration }
    }

    func retireWindowElement(observerKey: UInt, element: AXUIElement) {
        let windowElement = WindowElement(value: element)
        state.withLock {
            guard var observer = $0.observers[observerKey],
                  observer.serviceGeneration == $0.serviceGeneration,
                  !observer.rejectsWindowNotifications,
                  !observer.retiredWindowElements.contains(where: {
                      CFEqual($0.value, windowElement.value)
                  })
            else {
                return
            }
            guard observer.retiredWindowElements.count < Self.retiredWindowElementLimit else {
                observer.retiredWindowElements.removeAll(keepingCapacity: false)
                observer.rejectsWindowNotifications = true
                $0.observers[observerKey] = observer
                return
            }
            observer.retiredWindowElements.append(windowElement)
            $0.observers[observerKey] = observer
        }
    }

    func rejectWindowNotifications(observerKey: UInt) {
        state.withLock {
            guard var observer = $0.observers[observerKey],
                  observer.serviceGeneration == $0.serviceGeneration
            else {
                return
            }
            observer.retiredWindowElements.removeAll(keepingCapacity: false)
            observer.rejectsWindowNotifications = true
            $0.observers[observerKey] = observer
        }
    }

    func allowsWindowRegistration(observerKey: UInt, element: AXUIElement) -> Bool {
        let windowElement = WindowElement(value: element)
        return state.withLock {
            guard let observer = $0.observers[observerKey],
                  observer.serviceGeneration == $0.serviceGeneration,
                  !observer.rejectsWindowNotifications
            else {
                return false
            }
            return !observer.retiredWindowElements.contains {
                CFEqual($0.value, windowElement.value)
            }
        }
    }

    @discardableResult
    func advance() -> UInt64 {
        state.withLock {
            $0.serviceGeneration &+= 1
            $0.observers.removeAll(keepingCapacity: false)
            return $0.serviceGeneration
        }
    }

    @discardableResult
    func performIfCurrent(observerKey: UInt, _ operation: () -> Void) -> Bool {
        state.withLock {
            guard let observer = $0.observers[observerKey],
                  observer.serviceGeneration == $0.serviceGeneration
            else {
                return false
            }
            operation()
            return true
        }
    }

    @discardableResult
    func performIfCurrentWindowNotification(
        observerKey: UInt,
        windowId: Int,
        element: AXUIElement,
        notification: AppAXWindowNotification,
        _ operation: () -> Void
    ) -> Bool {
        let windowElement = WindowElement(value: element)
        return state.withLock {
            guard let observer = $0.observers[observerKey],
                  observer.serviceGeneration == $0.serviceGeneration,
                  !observer.rejectsWindowNotifications,
                  !observer.retiredWindowElements.contains(where: {
                      CFEqual($0.value, windowElement.value)
                  }),
                  let subscription = observer.windowSubscriptions?[windowId],
                  subscription.owns(notification),
                  CFEqual(subscription.element, windowElement.value)
            else {
                return false
            }
            operation()
            return true
        }
    }
}

let appAXCallbackGenerationRegistry = AXCallbackGenerationRegistry()

func scheduleOnMainRunLoop(_ work: @escaping @MainActor () -> Void) {
    let mainRunLoop = CFRunLoopGetMain()
    CFRunLoopPerformBlock(mainRunLoop, CFRunLoopMode.commonModes.rawValue) {
        MainActor.assumeIsolated {
            work()
        }
    }
    CFRunLoopWakeUp(mainRunLoop)
}

@MainActor
final class AXManagedWindowBindings {
    var onManagedWindowBindingFailed: ((pid_t) -> Void)?
    var managedWindowBindingRetryDelayProvider: (Int) -> Duration? = {
        AXManager.managedWindowBindingRetryDelay(afterFailure: $0)
    }

    private struct ManagedWindowBindingRetryState {
        let generation: UInt64
        var failures: Int
        var task: Task<Void, Never>?
    }

    private var nextManagedWindowBindingGeneration: UInt64 = 1
    private var managedWindowBindingRetryStateByPID: [pid_t: ManagedWindowBindingRetryState] = [:]

    func bindManagedWindows(_ entries: [WindowState]) {
        let windowsByPID = managedWindowsByPID(entries)
        for (pid, windows) in windowsByPID {
            submitManagedWindowBindings(
                pid: pid,
                windows: windows,
                authoritative: false,
                resetsRetryBudget: true
            )
        }
    }

    func reconcileManagedWindowBindings(
        _ entries: [WindowState],
        scopedPIDs: Set<pid_t>? = nil
    ) {
        let windowsByPID = managedWindowsByPID(entries, includedPIDs: scopedPIDs)
        let contextPIDs = Set(AppAXContextRegistry.contexts.keys)
        if scopedPIDs == nil {
            for pid in Set(managedWindowBindingRetryStateByPID.keys)
                where !contextPIDs.contains(pid) && windowsByPID[pid] == nil
            {
                clearManagedWindowBindingRetry(for: pid)
            }
        }
        let bindingPIDs = AXManager.managedWindowBindingPIDs(
            contextPIDs: contextPIDs,
            windowPIDs: Set(windowsByPID.keys),
            scopedPIDs: scopedPIDs
        )
        for pid in bindingPIDs {
            let windows = windowsByPID[pid] ?? [:]
            AppAXContextRegistry.contexts[pid]?.retainFrameState(only: Set(windows.keys))
            submitManagedWindowBindings(
                pid: pid,
                windows: windows,
                authoritative: true,
                resetsRetryBudget: false
            )
        }
    }

    func pendingManagedWindowBindingRetryPIDs(
        intersecting pids: Set<pid_t>
    ) -> Set<pid_t> {
        Set(managedWindowBindingRetryStateByPID.keys).intersection(pids)
    }

    private func managedWindowsByPID(
        _ entries: [WindowState],
        includedPIDs: Set<pid_t>? = nil
    ) -> [pid_t: [Int: AXWindowRef]] {
        var windowsByPID: [pid_t: [Int: AXWindowRef]] = [:]
        windowsByPID.reserveCapacity(min(entries.count, 8))
        for entry in entries where includedPIDs?.contains(entry.pid) ?? true {
            guard let axRef = entry.axRef else { continue }
            windowsByPID[entry.pid, default: [:]][entry.windowId] = axRef
        }
        return windowsByPID
    }

    private func submitManagedWindowBindings(
        pid: pid_t,
        windows: [Int: AXWindowRef],
        authoritative: Bool,
        resetsRetryBudget: Bool
    ) {
        let previousState = managedWindowBindingRetryStateByPID[pid]
        previousState?.task?.cancel()
        let generation = nextManagedWindowBindingGeneration
        nextManagedWindowBindingGeneration &+= 1
        managedWindowBindingRetryStateByPID[pid] = .init(
            generation: generation,
            failures: resetsRetryBudget ? 0 : previousState?.failures ?? 0,
            task: nil
        )
        guard let context = AppAXContextRegistry.contexts[pid] else {
            handleManagedWindowBindingResult(.retryRequired, pid: pid, generation: generation)
            return
        }
        let completion: @MainActor @Sendable (AppAXWindowBindingResult) -> Void = { [weak self] in
            self?.handleManagedWindowBindingResult($0, pid: pid, generation: generation)
        }
        if authoritative {
            context.reconcileWindowBindings(windows, timeoutSeconds: AXManager.perAppTimeout, completion: completion)
        } else {
            context.bindWindows(windows, timeoutSeconds: AXManager.perAppTimeout, completion: completion)
        }
    }

    private func handleManagedWindowBindingResult(
        _ result: AppAXWindowBindingResult,
        pid: pid_t,
        generation: UInt64
    ) {
        guard var state = managedWindowBindingRetryStateByPID[pid],
              state.generation == generation
        else { return }
        guard case .retryRequired = result else {
            clearManagedWindowBindingRetry(for: pid)
            return
        }
        state.failures += 1
        guard let delay = managedWindowBindingRetryDelayProvider(state.failures) else {
            managedWindowBindingRetryStateByPID[pid] = state
            return
        }
        state.task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self,
                  var state = self.managedWindowBindingRetryStateByPID[pid],
                  state.generation == generation
            else { return }
            state.task = nil
            self.managedWindowBindingRetryStateByPID[pid] = state
            self.onManagedWindowBindingFailed?(pid)
        }
        managedWindowBindingRetryStateByPID[pid] = state
    }

    func clearManagedWindowBindingRetry(for pid: pid_t) {
        managedWindowBindingRetryStateByPID.removeValue(forKey: pid)?.task?.cancel()
    }

    func shutdown() {
        for state in managedWindowBindingRetryStateByPID.values {
            state.task?.cancel()
        }
        managedWindowBindingRetryStateByPID.removeAll()
    }
}

let axTrustedCheckOptionPrompt: String = kAXTrustedCheckOptionPrompt.takeRetainedValue() as String

extension AXUIElement {
    static func from(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }
}

final class LockedWindowIdSet: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<Int> = []
    private var hardSuppressedIds: Set<Int> = []
    private var hardSuppressed = false

    func insert(_ id: Int) {
        lock.lock()
        ids.insert(id)
        lock.unlock()
    }

    func remove(_ id: Int) {
        lock.lock()
        ids.remove(id)
        lock.unlock()
    }

    func contains(_ id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return hardSuppressed || hardSuppressedIds.contains(id) || ids.contains(id)
    }

    func setHardSuppressed(_ hardSuppressed: Bool) {
        lock.lock()
        self.hardSuppressed = hardSuppressed
        lock.unlock()
    }

    func setHardSuppressed(_ suppressed: Bool, for id: Int) {
        lock.lock()
        if suppressed {
            hardSuppressedIds.insert(id)
        } else {
            hardSuppressedIds.remove(id)
        }
        lock.unlock()
    }

    func isHardSuppressed(for id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return hardSuppressed || hardSuppressedIds.contains(id)
    }

    func moveIfPresent(from oldId: Int, to newId: Int) {
        lock.lock()
        if oldId != newId, ids.remove(oldId) != nil {
            ids.insert(newId)
        }
        if oldId != newId, hardSuppressedIds.remove(oldId) != nil {
            hardSuppressedIds.insert(newId)
        }
        lock.unlock()
    }

    func retainOnly(_ retainedIds: Set<Int>) {
        lock.lock()
        ids.formIntersection(retainedIds)
        hardSuppressedIds.formIntersection(retainedIds)
        lock.unlock()
    }
}

final class LockedWindowGenerationMap: @unchecked Sendable {
    private let lock = NSLock()
    private var nextGeneration: UInt64 = 1
    private var generations: [Int: UInt64] = [:]

    func nextGeneration(for id: Int) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let generation = nextGeneration
        nextGeneration &+= 1
        generations[id] = generation
        return generation
    }

    func isCurrent(_ generation: UInt64, for id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generations[id] == generation
    }

    func invalidateAndRemove(_ id: Int) {
        lock.lock()
        nextGeneration &+= 1
        generations.removeValue(forKey: id)
        lock.unlock()
    }

    func invalidateAndMoveValue(from oldId: Int, to newId: Int) {
        lock.lock()
        let generation = nextGeneration
        nextGeneration &+= 1
        if oldId != newId {
            generations.removeValue(forKey: oldId)
        }
        generations[newId] = generation
        lock.unlock()
    }

    func retainOnly(_ retainedIds: Set<Int>) {
        lock.lock()
        generations = generations.filter { retainedIds.contains($0.key) }
        lock.unlock()
    }
}

final class LockedEnhancedUIStateMap: @unchecked Sendable {
    private struct State {
        var enabled: Bool?
        var expiresAt: ContinuousClock.Instant?
        var activation: UInt64 = 0
    }

    static let shared = LockedEnhancedUIStateMap()

    static let disabledStateLifetime: Duration = .seconds(1)

    private let clock: @Sendable () -> ContinuousClock.Instant
    private let lock = NSLock()
    private var statesByPid: [pid_t: State] = [:]

    init(clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.clock = clock
    }

    func state(for pid: pid_t) -> Bool? {
        observation(for: pid).enabled
    }

    func observation(for pid: pid_t) -> (enabled: Bool?, activation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard let state = statesByPid[pid] else {
            statesByPid[pid] = State()
            return (nil, 0)
        }
        if let expiresAt = state.expiresAt, clock() >= expiresAt {
            return (nil, state.activation)
        }
        return (state.enabled, state.activation)
    }

    func store(_ enabled: Bool, for pid: pid_t, observedAt activation: UInt64? = nil) {
        let expiresAt = enabled ? nil : clock().advanced(by: Self.disabledStateLifetime)
        lock.lock()
        defer { lock.unlock() }
        let state = statesByPid[pid] ?? State()
        if !enabled {
            guard state.enabled != true, activation == nil || activation == state.activation else { return }
        }
        statesByPid[pid] = State(enabled: enabled, expiresAt: expiresAt, activation: state.activation)
    }

    func invalidate(_ pid: pid_t) {
        lock.lock()
        statesByPid.removeValue(forKey: pid)
        lock.unlock()
    }

    func invalidateDisabled(_ pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        guard var state = statesByPid[pid] else { return }
        state.activation &+= 1
        if state.enabled == false {
            state.enabled = nil
            state.expiresAt = nil
        }
        statesByPid[pid] = state
    }
}

final class LockedClosingFrameGenerationMap: @unchecked Sendable {
    private let lock = NSLock()
    private var nextGeneration: UInt64 = 1
    private var generations: [UUID: (windowId: Int, generation: UInt64)] = [:]

    func nextGeneration(for animationId: UUID, windowId: Int) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let generation = nextGeneration
        nextGeneration &+= 1
        generations[animationId] = (windowId: windowId, generation: generation)
        return generation
    }

    func isCurrent(_ generation: UInt64, for animationId: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generations[animationId]?.generation == generation
    }

    func removeIfCurrent(_ generation: UInt64, for animationId: UUID) {
        lock.lock()
        if generations[animationId]?.generation == generation {
            generations.removeValue(forKey: animationId)
        }
        lock.unlock()
    }

    func invalidateAll() {
        lock.lock()
        nextGeneration &+= 1
        generations.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func invalidate(for windowId: Int) {
        lock.lock()
        generations = generations.filter { $0.value.windowId != windowId }
        lock.unlock()
    }
}

final class LockedGenerationEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    func advance() -> UInt64 {
        lock.lock()
        generation &+= 1
        let currentGeneration = generation
        lock.unlock()
        return currentGeneration
    }

    func isCurrent(_ expectedGeneration: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == expectedGeneration
    }

    func current() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func performIfCurrent<T>(
        _ expectedGeneration: UInt64,
        _ body: () throws -> T
    ) rethrows -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard generation == expectedGeneration else { return nil }
        return try body()
    }
}

@MainActor
final class AccessibilityPermissionMonitor {
    static let shared = AccessibilityPermissionMonitor()

    private var task: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    static let pollInterval: Duration = .seconds(1)
    private var continuations: [UUID: AsyncStream<Bool>.Continuation] = [:]
    private(set) var isGranted: Bool

    private init() {
        isGranted = AXIsProcessTrusted()
        task = Task {
            let notifications = DistributedNotificationCenter.default()
                .notifications(named: Notification.Name("com.apple.accessibility.api"))
            for await _ in notifications {
                try? await Task.sleep(for: .milliseconds(250))
                let status = AXIsProcessTrusted()
                yield(status)
            }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval, tolerance: Self.pollInterval)
                self?.yield(AXIsProcessTrusted())
            }
        }
    }

    deinit {
        task?.cancel()
        pollTask?.cancel()
        let currentContinuations = Array(continuations.values)
        for continuation in currentContinuations {
            continuation.finish()
        }
    }

    func stream(initial: Bool = true) -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            if initial { continuation.yield(isGranted) }
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.continuations[id] = nil }
            }
        }
    }

    private func yield(_ value: Bool) {
        guard value != isGranted else { return }
        isGranted = value
        for continuation in continuations.values {
            continuation.yield(value)
        }
    }
}

enum DefaultFloatingApps {
    static let bundleIds: Set<String> = [
        "com.apple.systempreferences",
        "com.apple.SystemPreferences",
        "com.apple.iphonesimulator",
        "com.apple.PhotoBooth",
        "com.apple.calculator",
        "com.apple.ScreenSharing",
        "com.apple.remotedesktop",
        "com.itoolab.unlockgo"
    ]
}

final class RunLoopJob: Sendable {
    private struct State: ~Copyable {
        var cancelled = false
        var scheduledBody: (@Sendable (RunLoopJob) -> Void)?
    }

    private let state = Mutex(State())

    var isCancelled: Bool {
        state.withLock { $0.cancelled }
    }

    func cancel() {
        state.withLock {
            $0.cancelled = true
            $0.scheduledBody = nil
        }
    }

    func checkCancellation() throws {
        if isCancelled {
            throw CancellationError()
        }
    }

    func performUnlessCancelled<T>(_ body: () throws -> T) throws -> T {
        try state.withLock { state in
            if state.cancelled {
                throw CancellationError()
            }
            return try body()
        }
    }

    func schedule(_ body: @escaping @Sendable (RunLoopJob) -> Void) {
        state.withLock { $0.scheduledBody = body }
    }

    func takeScheduledBody() -> (@Sendable (RunLoopJob) -> Void)? {
        state.withLock { $0.scheduledBody.take() }
    }
}

struct RunLoopTimeoutError: Error, Sendable {
    let timeout: Duration
}

// Coordinates continuation installation and exactly-once resumption across
// run-loop execution, timeout, and task cancellation.
final class RunLoopResumeState<T: Sendable>: @unchecked Sendable {
    private enum State {
        case empty
        case waiting(CheckedContinuation<T, any Error>)
        case pending(Result<T, any Error>)
        case resumed
    }

    private let lock = NSLock()
    private var state: State = .empty

    func install(_ continuation: CheckedContinuation<T, any Error>) -> Result<T, any Error>? {
        lock.lock()
        defer { lock.unlock() }

        switch state {
        case .empty:
            state = .waiting(continuation)
            return nil
        case let .pending(result):
            state = .resumed
            return result
        case .waiting,
             .resumed:
            return nil
        }
    }

    func takeContinuation(orStore result: Result<T, any Error>) -> CheckedContinuation<T, any Error>? {
        lock.lock()
        defer { lock.unlock() }

        switch state {
        case .empty:
            state = .pending(result)
            return nil
        case let .waiting(continuation):
            state = .resumed
            return continuation
        case .pending,
             .resumed:
            return nil
        }
    }
}

extension Thread {
    @discardableResult
    func runInLoopAsync(
        job: RunLoopJob = RunLoopJob(),
        autoCheckCancelled: Bool = true,
        _ body: @Sendable @escaping (RunLoopJob) -> Void
    ) -> RunLoopJob {
        job.schedule(body)
        let action = RunLoopAction(job: job, autoCheckCancelled: autoCheckCancelled)
        action.perform(#selector(action.action), on: self, with: nil, waitUntilDone: false)
        return job
    }

    nonisolated(nonsending) func runInLoop<T: Sendable>(
        timeout: Duration = .seconds(2),
        onUndeliveredSuccess: @Sendable @escaping (T) -> Void = { _ in },
        _ body: @Sendable @escaping (RunLoopJob) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let job = RunLoopJob()
        let state = RunLoopResumeState<T>()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                if let pendingResult = state.install(cont) {
                    cont.resume(with: pendingResult)
                    return
                }

                let timeoutTask = Task.detached(priority: Task.currentPriority) {
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }

                    job.cancel()
                    let timeoutError = RunLoopTimeoutError(timeout: timeout)
                    guard let continuation = state.takeContinuation(orStore: .failure(timeoutError)) else {
                        return
                    }
                    continuation.resume(throwing: timeoutError)
                }

                self.runInLoopAsync(job: job, autoCheckCancelled: false) { job in
                    do {
                        try job.checkCancellation()
                        let value = try body(job)
                        timeoutTask.cancel()
                        guard let continuation = state.takeContinuation(orStore: .success(value)) else {
                            onUndeliveredSuccess(value)
                            return
                        }
                        continuation.resume(returning: value)
                    } catch {
                        timeoutTask.cancel()
                        guard let continuation = state.takeContinuation(orStore: .failure(error)) else {
                            return
                        }
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            job.cancel()
            let cancellationError = CancellationError()
            guard let continuation = state.takeContinuation(orStore: .failure(cancellationError)) else {
                return
            }
            continuation.resume(throwing: cancellationError)
        }
    }
}

final class RunLoopAction: NSObject, Sendable {
    private let job: RunLoopJob
    private let autoCheckCancelled: Bool

    init(job: RunLoopJob, autoCheckCancelled: Bool) {
        self.job = job
        self.autoCheckCancelled = autoCheckCancelled
    }

    @objc func action() {
        guard let body = job.takeScheduledBody() else { return }
        if autoCheckCancelled, job.isCancelled { return }
        body(job)
    }
}

@usableFromInline
final class ThreadGuardedValue<Value>: Sendable {
    @usableFromInline
    nonisolated(unsafe) var _value: Value?

    @usableFromInline
    let threadToken: AppThreadToken

    init(_ value: Value) {
        guard let token = appThreadToken else {
            fatalError("appThreadToken is not initialized - must be called from within app thread context")
        }
        threadToken = token
        _value = value
    }

    @inlinable
    var value: Value {
        get {
            #if DEBUG
                threadToken.checkEquals(appThreadToken)
                guard let value = _value else {
                    fatalError("Value is already destroyed")
                }
                return value
            #else
                return _value.unsafelyUnwrapped
            #endif
        }
        set(newValue) {
            #if DEBUG
                threadToken.checkEquals(appThreadToken)
            #endif
            _value = newValue
        }
    }

    @inlinable
    var valueIfExists: Value? {
        #if DEBUG
            threadToken.checkEquals(appThreadToken)
        #endif
        return _value
    }

    func destroy() {
        #if DEBUG
            threadToken.checkEquals(appThreadToken)
        #endif
        _value = nil
    }

    deinit {
        assert(_value == nil, "The Value must be explicitly destroyed on the appropriate thread before deinit")
    }

    @inlinable
    subscript<K: Hashable, V>(key: K) -> V? where Value == [K: V] {
        get {
            #if DEBUG
                threadToken.checkEquals(appThreadToken)
            #endif
            return _value?[key]
        }
        set {
            #if DEBUG
                threadToken.checkEquals(appThreadToken)
            #endif
            _value?[key] = newValue
        }
    }
}

struct TitleBarHit: Equatable {
    enum BarPlacement: Equatable {
        case otherWindow
        case windowHasNoBar
        case outsideBar
        case insideBar(elementWithinBar: Bool)
    }

    let role: String?
    var subrole: String?
    var placement: BarPlacement = .windowHasNoBar
}

enum TitleBarHitTest {
    static let messagingTimeout: Float = 0.05
    static let budget: CFTimeInterval = 0.12

    static let backgroundRoles: Set<String> = [
        kAXWindowRole,
        kAXToolbarRole,
        kAXTabGroupRole,
        kAXGroupRole,
        kAXStaticTextRole
    ]

    static let controlRoles: Set<String> = [
        kAXButtonRole,
        kAXRadioButtonRole,
        kAXCheckBoxRole,
        kAXTextFieldRole,
        kAXTextAreaRole,
        kAXComboBoxRole,
        kAXPopUpButtonRole,
        kAXMenuButtonRole,
        kAXSliderRole,
        kAXIncrementorRole,
        kAXDisclosureTriangleRole,
        kAXColorWellRole,
        "AXLink"
    ]

    static let tabButtonSubrole = "AXTabButton"

    static func isWindowBackground(role: String?) -> Bool {
        role.map(backgroundRoles.contains) ?? false
    }

    static func isControl(role: String?, subrole: String? = nil) -> Bool {
        subrole != tabButtonSubrole && (role.map(controlRoles.contains) ?? false)
    }

    static func isTitleBar(_ hit: TitleBarHit?) -> Bool {
        guard let hit else { return false }
        switch hit.placement {
        case .windowHasNoBar:
            return isWindowBackground(role: hit.role)
        case .otherWindow,
             .outsideBar:
            return false
        case let .insideBar(elementWithinBar):
            return isWindowBackground(role: hit.role)
                || !(isControl(role: hit.role, subrole: hit.subrole) && elementWithinBar)
        }
    }

    static func hitsTabControl<Element>(
        at point: CGPoint,
        among siblings: [Element],
        role: (Element) -> String?,
        frame: (Element) -> CGRect?,
        children: (Element) -> [Element]
    ) -> Bool {
        for strip in siblings where role(strip) == kAXTabGroupRole && frame(strip)?.contains(point) == true {
            for tab in children(strip) where frame(tab)?.contains(point) == true {
                if children(tab).contains(where: { role($0) == kAXButtonRole && frame($0)?.contains(point) == true }) {
                    return true
                }
            }
        }
        return false
    }

    static func hit(pid: pid_t, at point: CGPoint, expectedWindow: AXUIElement?) -> TitleBarHit? {
        let probe = AccessibilityProbe(deadline: CACurrentMediaTime() + budget)
        let hit = probe.hit(
            pid: pid, at: ScreenCoordinateSpace.toWindowServer(point: point), expectedWindow: expectedWindow
        )
        return probe.ranOutOfTime || probe.readFailed ? nil : hit
    }

    static func isFailedRead(_ error: AXError) -> Bool {
        switch error {
        case .success,
             .noValue,
             .attributeUnsupported:
            false
        default:
            true
        }
    }
}

private final class AccessibilityProbe {
    private let deadline: CFTimeInterval
    private(set) var ranOutOfTime = false
    private(set) var readFailed = false

    init(deadline: CFTimeInterval) {
        self.deadline = deadline
    }

    func hit(pid: pid_t, at location: CGPoint, expectedWindow: AXUIElement?) -> TitleBarHit? {
        let app = AXUIElementCreateApplication(pid)
        guard limit(app) else { return nil }
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(location.x), Float(location.y), &found) == .success,
              let element = found
        else { return nil }
        let owner = window(of: element)
        if let expectedWindow, let owner, !CFEqual(owner, expectedWindow) {
            return TitleBarHit(role: nil, placement: .otherWindow)
        }
        let role = string(element, kAXRoleAttribute)
        guard let bar = owner.flatMap(barFrame(of:)) else {
            return TitleBarHit(role: role)
        }
        guard bar.contains(location) else {
            return TitleBarHit(role: role, placement: .outsideBar)
        }
        let withinBar = frame(of: element).map { $0.maxY <= bar.maxY + 1 } ?? true
        if withinBar, role == kAXGroupRole, let parent = elementAttribute(element, kAXParentAttribute),
           TitleBarHitTest.hitsTabControl(
               at: location, among: children(of: parent),
               role: { self.string($0, kAXRoleAttribute) }, frame: frame(of:), children: children(of:)
           )
        {
            return nil
        }
        return TitleBarHit(
            role: role,
            subrole: string(element, kAXSubroleAttribute),
            placement: .insideBar(elementWithinBar: withinBar)
        )
    }

    private func limit(_ element: AXUIElement) -> Bool {
        let remaining = deadline - CACurrentMediaTime()
        guard remaining > 0 else {
            ranOutOfTime = true
            return false
        }
        AXUIElementSetMessagingTimeout(element, min(TitleBarHitTest.messagingTimeout, Float(remaining)))
        return true
    }

    private func window(of element: AXUIElement) -> AXUIElement? {
        if let window = elementAttribute(element, kAXWindowAttribute) { return window }
        var current = element
        for _ in 0 ..< 16 {
            if string(current, kAXRoleAttribute) == kAXWindowRole { return current }
            guard let parent = elementAttribute(current, kAXParentAttribute) else { return nil }
            current = parent
        }
        return nil
    }

    private func barFrame(of window: AXUIElement) -> CGRect? {
        guard let windowFrame = frame(of: window) else { return nil }
        var bar: CGRect?
        if let close = elementAttribute(window, kAXCloseButtonAttribute).flatMap(frame(of:)) {
            let depth = 2 * (close.minY - windowFrame.minY) + close.height
            bar = CGRect(x: windowFrame.minX, y: windowFrame.minY, width: windowFrame.width, height: depth)
        }
        if let toolbar = toolbarFrame(of: window) {
            bar = bar.map { $0.union(toolbar) } ?? toolbar
        }
        return bar
    }

    private func toolbarFrame(of window: AXUIElement) -> CGRect? {
        guard let toolbar = children(of: window).first(where: { string($0, kAXRoleAttribute) == kAXToolbarRole })
        else { return nil }
        return frame(of: toolbar)
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard limit(element) else { return nil }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard error == .success else {
            if TitleBarHitTest.isFailedRead(error) { readFailed = true }
            return nil
        }
        return value
    }

    private func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        AXUIElement.from(attribute(element, name))
    }

    private func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        guard let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(value as AnyObject, to: AXValue.self), .cgRect, &rect) else { return nil }
        return rect
    }
}
