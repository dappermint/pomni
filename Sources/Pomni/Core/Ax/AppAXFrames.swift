// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation
import Synchronization

@MainActor
final class AppAXClosingFrameMailbox {
    struct Drain: Sendable {
        let id: UInt64
        let requests: [AppAXClosingFrameWriteRequest]
    }

    private var nextDrainId: UInt64 = 1
    private var pendingByAnimationId: [UUID: AppAXClosingFrameWriteRequest] = [:]
    private var activeDrainId: UInt64?
    private var activeDrainCount = 0

    var pendingCount: Int {
        pendingByAnimationId.count
    }

    var inFlightCount: Int {
        activeDrainCount
    }

    var runtimeDepths: AppAXMailboxDepths {
        AppAXMailboxDepths(
            closingPending: pendingCount,
            closingInFlight: inFlightCount
        )
    }

    func enqueue(_ requests: [AppAXClosingFrameWriteRequest]) -> Drain? {
        for request in requests {
            pendingByAnimationId[request.target.animationId] = request
        }
        return startDrainIfIdle()
    }

    func finish(drainId: UInt64, cancelledCount: Int) -> Drain? {
        _ = cancelledCount
        guard activeDrainId == drainId else { return nil }
        activeDrainId = nil
        activeDrainCount = 0
        return startDrainIfIdle()
    }

    func cancelAll() {
        activeDrainId = nil
        activeDrainCount = 0
        pendingByAnimationId.removeAll(keepingCapacity: false)
    }

    private func startDrainIfIdle() -> Drain? {
        guard activeDrainId == nil, !pendingByAnimationId.isEmpty else { return nil }
        let drain = Drain(id: nextDrainId, requests: Array(pendingByAnimationId.values))
        nextDrainId &+= 1
        pendingByAnimationId.removeAll(keepingCapacity: true)
        activeDrainId = drain.id
        activeDrainCount = drain.requests.count
        return drain
    }
}

struct AppAXEnhancedUITiming {
    let probeNs: UInt64
    var disableNs: UInt64
    var restoreNs: UInt64
}

struct AppAXEnhancedUIOperations: Sendable {
    static var enhancedUIKey: CFString {
        "AXEnhancedUserInterface" as CFString
    }

    let read: @Sendable (AXUIElement, CFString) -> Bool?
    let write: @Sendable (AXUIElement, CFString, Bool) -> AXError

    static let live = Self(
        read: { axApp, key in
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, key, &value) == .success else {
                return nil
            }
            return value as? Bool
        },
        write: { axApp, key, enabled in
            AXUIElementSetAttributeValue(
                axApp,
                key,
                enabled ? kCFBooleanTrue : kCFBooleanFalse
            )
        }
    )
}

final class AppAXEnhancedUIRestore: Sendable {
    private let owed = Atomic(false)

    var isOwed: Bool {
        owed.load(ordering: .relaxed)
    }

    fileprivate func setOwed(_ value: Bool) {
        owed.store(value, ordering: .relaxed)
    }
}

final class AppAXEnhancedUISession {
    struct Acquisition {
        let wasEnabled: Bool
        var timing: AppAXEnhancedUITiming
    }

    let element: AXUIElement
    private let cache: LockedEnhancedUIStateMap
    private let operations: AppAXEnhancedUIOperations
    private var disabledAtActivation: UInt64?
    let restore: AppAXEnhancedUIRestore

    init(
        _ element: AXUIElement,
        restore: AppAXEnhancedUIRestore = AppAXEnhancedUIRestore(),
        cache: LockedEnhancedUIStateMap = .shared,
        operations: AppAXEnhancedUIOperations = .live
    ) {
        self.element = element
        self.restore = restore
        self.cache = cache
        self.operations = operations
    }

    func acquire(pid: pid_t, tracing: Bool, confirming: Bool = true) -> Acquisition {
        _ = tracing
        let observation = cache.observation(for: pid)
        let enabled: Bool
        if restore.isOwed {
            enabled = true
        } else if let cached = observation.enabled {
            enabled = cached
        } else if let value = read() {
            cache.store(value, for: pid, observedAt: observation.activation)
            enabled = value
        } else {
            enabled = false
        }
        let timing = AppAXEnhancedUITiming(probeNs: 0, disableNs: 0, restoreNs: 0)
        if enabled, disabledAtActivation != observation.activation {
            restore.setOwed(true)
            disabledAtActivation = write(false, confirming: confirming) ? observation.activation : nil
        }
        return Acquisition(wasEnabled: enabled, timing: timing)
    }

    static func restoreIfOwed(in app: ThreadGuardedValue<AppAXEnhancedUISession>) {
        guard app.valueIfExists?.restore.isOwed == true else { return }
        _ = app.valueIfExists?.restoreEnabledState(confirming: true)
    }

    @discardableResult
    func restoreNow(confirming: Bool = true) -> Bool {
        guard restore.isOwed else { return false }
        return restoreEnabledState(confirming: confirming)
    }

    private func restoreEnabledState(confirming: Bool) -> Bool {
        disabledAtActivation = nil
        guard write(true, confirming: confirming) else { return false }
        restore.setOwed(false)
        return true
    }

    private func read() -> Bool? {
        return operations.read(element, AppAXEnhancedUIOperations.enhancedUIKey)
    }

    private func write(_ enabled: Bool, confirming: Bool) -> Bool {
        switch operations.write(element, AppAXEnhancedUIOperations.enhancedUIKey, enabled) {
        case .success:
            return true
        case .cannotComplete:
            return false
        default:
            return confirming && read() == enabled
        }
    }
}

struct AppAXFrameBatchWriter {
    private let pid: pid_t
    private let generations: LockedWindowGenerationMap
    private let suppression: LockedWindowIdSet?
    private let hardSuppression: LockedWindowIdSet?

    init(
        pid: pid_t,
        generations: LockedWindowGenerationMap,
        suppression: LockedWindowIdSet?,
        hardSuppression: LockedWindowIdSet?
    ) {
        self.pid = pid
        self.generations = generations
        self.suppression = suppression
        self.hardSuppression = hardSuppression
    }

    func execute(
        _ items: Span<AppAXFrameMailbox.Item>,
        axApp: borrowing AppAXEnhancedUISession,
        holdEnhancedUI: Bool = false,
        isCancelled: () -> Bool
    ) -> [AXFrameApplyResult] {
        guard hasEligibleRequest(in: items, isCancelled: isCancelled) else {
            if !holdEnhancedUI { axApp.restoreNow() }
            return skippedResults(for: items, isCancelled: isCancelled)
        }
        let enhancedUI = axApp.acquire(pid: pid, tracing: false, confirming: holdEnhancedUI)
        let results = applyRequests(items, isCancelled: isCancelled)
        if !holdEnhancedUI, enhancedUI.wasEnabled {
            axApp.restoreNow(confirming: false)
        }
        return results
    }

    private func hasEligibleRequest(
        in items: Span<AppAXFrameMailbox.Item>,
        isCancelled: () -> Bool
    ) -> Bool {
        for index in items.indices where skipReason(for: items[index].request, isCancelled: isCancelled) == nil {
            return true
        }
        return false
    }

    private func skippedResults(
        for items: Span<AppAXFrameMailbox.Item>,
        isCancelled: () -> Bool
    ) -> [AXFrameApplyResult] {
        var results: [AXFrameApplyResult] = []
        results.reserveCapacity(items.count)
        for index in items.indices {
            let request = items[index].request
            results.append(skippedFrameApplyResult(
                for: request,
                reason: skipReason(for: request, isCancelled: isCancelled) ?? .cancelled
            ))
        }
        return results
    }

    private func applyRequests(
        _ items: Span<AppAXFrameMailbox.Item>,
        isCancelled: () -> Bool
    ) -> [AXFrameApplyResult] {
        var results: [AXFrameApplyResult] = []
        results.reserveCapacity(items.count)
        for index in items.indices {
            let request = items[index].request
            if let reason = skipReason(for: request, isCancelled: isCancelled) {
                results.append(skippedFrameApplyResult(for: request, reason: reason))
                continue
            }
            results.append(applyFrameWriteRequest(
                request,
                pid: pid,
                generations: generations
            ))
        }
        return results
    }

    private func skipReason(
        for request: AppAXFrameWriteRequest,
        isCancelled: () -> Bool
    ) -> AXFrameWriteFailureReason? {
        if isCancelled() || !generations.isCurrent(request.generation, for: request.windowId) {
            return .cancelled
        }
        if hardSuppression?.isHardSuppressed(for: request.windowId) == true
            || suppression?.contains(request.windowId) == true
        {
            return .suppressed
        }
        return nil
    }
}

struct AppAXMailboxDepths: Equatable, Sendable {
    var ordinaryPending = 0
    var ordinaryInFlight = 0
    var parkPending = 0
    var parkInFlight = 0
    var closingPending = 0
    var closingInFlight = 0

    mutating func add(_ other: AppAXMailboxDepths) {
        ordinaryPending += other.ordinaryPending
        ordinaryInFlight += other.ordinaryInFlight
        parkPending += other.parkPending
        parkInFlight += other.parkInFlight
        closingPending += other.closingPending
        closingInFlight += other.closingInFlight
    }
}

@MainActor
final class AppAXFrameDelivery {
    private(set) var animationDisplay: CGDirectDisplayID?

    func endAnimation(on display: CGDirectDisplayID) -> Bool {
        guard animationDisplay == display else { return false }
        animationDisplay = nil
        return true
    }

    private var activeFrameBatchJobs: [UUID: RunLoopJob] = [:]
    private var pendingEnhancedUIRestore: RunLoopJob?
    private var activeParkFrameBatchJob: RunLoopJob?
    private var activeClosingFrameBatchJobs: [UUID: RunLoopJob] = [:]
    private let frameMailbox = AppAXFrameMailbox()
    private let parkFrameMailbox = AppAXFrameMailbox(lane: .park)
    private let closingFrameMailbox = AppAXClosingFrameMailbox()
    private let frameWriteGenerations = LockedWindowGenerationMap()
    private let parkFrameWriteGenerations = LockedWindowGenerationMap()
    private let closingFrameWriteGenerations = LockedClosingFrameGenerationMap()
    private let frameWriteSuppression = LockedWindowIdSet()

    nonisolated init() {}

    var runtimeMailboxDepths: AppAXMailboxDepths {
        var depths = frameMailbox.runtimeDepths
        depths.add(parkFrameMailbox.runtimeDepths)
        depths.add(closingFrameMailbox.runtimeDepths)
        return depths
    }

    var retryRaiseSuppression: LockedWindowIdSet {
        frameWriteSuppression
    }

    func inFlightFrameWrite(for windowId: Int) -> AppAXFrameWriteRequest? {
        frameMailbox.inFlightFrameWrite(for: windowId)
    }

    func hasOutstandingFrameWrite(for windowId: Int) -> Bool {
        frameMailbox.hasOutstandingFrameWrite(for: windowId)
            || parkFrameMailbox.hasOutstandingFrameWrite(for: windowId)
    }

    func cancelFrameJob(for windowId: Int) {
        _ = frameWriteGenerations.nextGeneration(for: windowId)
    }

    func cancelParkFrameJob(for windowId: Int) {
        _ = parkFrameWriteGenerations.nextGeneration(for: windowId)
    }

    func suppressFrameWrite(for windowId: Int) {
        frameWriteSuppression.insert(windowId)
    }

    func unsuppressFrameWrite(for windowId: Int) {
        frameWriteSuppression.remove(windowId)
    }

    func setHardSuppressed(_ hidden: Bool) {
        frameWriteSuppression.setHardSuppressed(hidden)
    }

    func setWindowNativeSuppressed(_ suppressed: Bool, for windowId: Int) {
        cancelFrameJob(for: windowId)
        cancelParkFrameJob(for: windowId)
        closingFrameWriteGenerations.invalidate(for: windowId)
        frameWriteSuppression.setHardSuppressed(suppressed, for: windowId)
    }

    func invalidateClosingFrames() {
        closingFrameWriteGenerations.invalidateAll()
    }

    func prepareWindowRebind(from oldWindowId: Int, to newWindowId: Int) {
        frameWriteGenerations.invalidateAndMoveValue(from: oldWindowId, to: newWindowId)
        parkFrameWriteGenerations.invalidateAndMoveValue(from: oldWindowId, to: newWindowId)
        frameWriteSuppression.moveIfPresent(from: oldWindowId, to: newWindowId)
    }

    func prepareWindowRemoval(for windowId: Int) {
        frameWriteGenerations.invalidateAndRemove(windowId)
        parkFrameWriteGenerations.invalidateAndRemove(windowId)
        frameWriteSuppression.remove(windowId)
        frameWriteSuppression.setHardSuppressed(false, for: windowId)
    }

    func retainFrameState(only windowIds: Set<Int>) {
        frameWriteGenerations.retainOnly(windowIds)
        parkFrameWriteGenerations.retainOnly(windowIds)
        frameWriteSuppression.retainOnly(windowIds)
    }

    func enqueueClosingFrames(_ frames: [AXClosingFrameTarget]) -> AppAXClosingFrameMailbox.Drain? {
        let requests = frames.map {
            AppAXClosingFrameWriteRequest(
                target: $0,
                generation: closingFrameWriteGenerations.nextGeneration(for: $0.animationId, windowId: $0.windowId)
            )
        }
        return closingFrameMailbox.enqueue(requests)
    }

    func enqueueFrames(
        _ frames: [AXFrameApplicationRequest],
        animationDisplay: CGDirectDisplayID? = nil,
        callbackGeneration: UInt64,
        completion: @escaping AppAXFrameMailbox.Completion
    ) -> AppAXFrameMailbox.Outcome {
        if animationDisplay != nil {
            replaceEnhancedUIRestore(with: nil)
        }
        self.animationDisplay = animationDisplay
        return frameMailbox.enqueue(
            makeFrameWriteRequests(frames, generations: frameWriteGenerations, forceVerification: false),
            callbackGeneration: callbackGeneration,
            completion: completion
        )
    }

    func enqueueParkFrames(
        _ frames: [AXFrameApplicationRequest],
        callbackGeneration: UInt64,
        completion: @escaping AppAXFrameMailbox.Completion
    ) -> AppAXFrameMailbox.Outcome {
        animationDisplay = nil
        return parkFrameMailbox.enqueue(
            makeFrameWriteRequests(frames, generations: parkFrameWriteGenerations, forceVerification: true),
            callbackGeneration: callbackGeneration,
            completion: completion
        )
    }

    func replaceEnhancedUIRestore(with job: RunLoopJob?) {
        pendingEnhancedUIRestore?.cancel()
        pendingEnhancedUIRestore = job
    }

    func trackFrameJob(_ job: RunLoopJob, batchId: UUID) {
        activeFrameBatchJobs[batchId] = job
    }

    func trackParkFrameJob(_ job: RunLoopJob) {
        activeParkFrameBatchJob = job
    }

    func trackClosingFrameJob(_ job: RunLoopJob, batchId: UUID) {
        activeClosingFrameBatchJobs[batchId] = job
    }

    func finishFrames(batchId: UUID, drainId: UInt64, results: [AXFrameApplyResult]) -> AppAXFrameMailbox.Outcome {
        activeFrameBatchJobs.removeValue(forKey: batchId)
        return frameMailbox.finish(drainId: drainId, results: results)
    }

    func finishParkFrames(drainId: UInt64, results: [AXFrameApplyResult]) -> AppAXFrameMailbox.Outcome {
        activeParkFrameBatchJob = nil
        return parkFrameMailbox.finish(drainId: drainId, results: results)
    }

    func finishClosingFrames(batchId: UUID, drainId: UInt64, cancelledCount: Int) -> AppAXClosingFrameMailbox.Drain? {
        activeClosingFrameBatchJobs.removeValue(forKey: batchId)
        return closingFrameMailbox.finish(drainId: drainId, cancelledCount: cancelledCount)
    }

    func writer(pid: pid_t, lane: AppAXFrameLane) -> AppAXFrameBatchWriter {
        AppAXFrameBatchWriter(
            pid: pid,
            generations: lane == .park ? parkFrameWriteGenerations : frameWriteGenerations,
            suppression: lane == .park ? nil : frameWriteSuppression,
            hardSuppression: lane == .park ? frameWriteSuppression : nil
        )
    }

    func closingExecution() -> AppAXClosingFrameExecution {
        AppAXClosingFrameExecution(
            generations: closingFrameWriteGenerations,
            suppression: frameWriteSuppression
        )
    }

    func shutdown() {
        animationDisplay = nil
        for (_, job) in activeFrameBatchJobs {
            job.cancel()
        }
        activeFrameBatchJobs = [:]
        for delivery in frameMailbox.beginShutdown() {
            delivery.deliver()
        }
        activeParkFrameBatchJob?.cancel()
        activeParkFrameBatchJob = nil
        for delivery in parkFrameMailbox.beginShutdown() {
            delivery.deliver()
        }
        for (_, job) in activeClosingFrameBatchJobs {
            job.cancel()
        }
        activeClosingFrameBatchJobs = [:]
        closingFrameMailbox.cancelAll()
        closingFrameWriteGenerations.invalidateAll()
    }

    private func makeFrameWriteRequests(
        _ frames: [AXFrameApplicationRequest],
        generations: LockedWindowGenerationMap,
        forceVerification: Bool
    ) -> [AppAXFrameWriteRequest] {
        frames.map {
            AppAXFrameWriteRequest(
                requestId: $0.requestId,
                pid: $0.pid,
                windowId: $0.windowId,
                expectedWindow: $0.expectedWindow,
                frame: $0.frame,
                currentFrameHint: $0.currentFrameHint,
                components: $0.components,
                generation: generations.nextGeneration(for: $0.windowId),
                verify: forceVerification || $0.verify,
                verifyBeforeWrite: $0.verifyBeforeWrite,
                traceRequestId: $0.traceRequestId
            )
        }
    }
}

struct AppAXFrameDrainExecution: Sendable {
    let writer: AppAXFrameBatchWriter
    let axApp: ThreadGuardedValue<AppAXEnhancedUISession>

    var holdEnhancedUI = false

    func execute(_ drain: AppAXFrameMailbox.Drain, job: RunLoopJob) -> [AXFrameApplyResult] {
        writer.execute(
            drain.items.span,
            axApp: axApp.value,
            holdEnhancedUI: holdEnhancedUI,
            isCancelled: { job.isCancelled }
        )
    }
}

struct AppAXClosingFrameExecution: Sendable {
    let generations: LockedClosingFrameGenerationMap
    let suppression: LockedWindowIdSet

    func execute(_ drain: AppAXClosingFrameMailbox.Drain, job: RunLoopJob) -> Int {
        var cancelledCount = 0
        for request in drain.requests {
            let outcome = applyClosingFrameWriteRequest(
                request,
                generations: generations,
                isCancelled: {
                    job.isCancelled || suppression.isHardSuppressed(for: request.target.windowId)
                }
            )
            generations.removeIfCurrent(
                request.generation,
                for: request.target.animationId
            )
            switch outcome {
            case .ineligible:
                cancelledCount += 1
            case .attempted:
                break
            }
        }
        return cancelledCount
    }
}

enum AppAXFrameLane: Hashable, Sendable {
    case ordinary
    case park
    case closing
}

func skippedFrameApplyResult(
    for request: AppAXFrameWriteRequest,
    reason: AXFrameWriteFailureReason
) -> AXFrameApplyResult {
    AXFrameApplyResult(
        requestId: request.requestId,
        pid: request.pid,
        windowId: request.windowId,
        expectedWindow: request.expectedWindow,
        targetFrame: request.frame,
        currentFrameHint: request.currentFrameHint,
        writeResult: .skipped(
            targetFrame: request.frame,
            currentFrameHint: request.currentFrameHint,
            failureReason: reason,
            components: request.components
        ),
        traceRequestId: request.traceRequestId
    )
}

@MainActor
final class AppAXFrameMailbox {
    typealias Completion = @MainActor ([AXFrameApplyResult]) -> Void

    struct Item: Sendable {
        let submissionId: UInt64
        let index: Int
        let request: AppAXFrameWriteRequest
        let enqueuedAt: UInt64?
    }

    struct Drain: Sendable {
        let id: UInt64
        let items: [Item]
    }

    struct Delivery {
        let results: [AXFrameApplyResult]
        let completion: Completion

        @MainActor func deliver() {
            completion(results)
        }
    }

    struct Outcome {
        let drain: Drain?
        let deliveries: [Delivery]
    }

    private struct Submission {
        private var slots = InlineArray<2, AXFrameApplyResult?>(repeating: nil)
        private var overflow: [AXFrameApplyResult?]
        private let count: Int
        private var remaining: Int
        let completion: Completion

        init(count: Int, completion: @escaping Completion) {
            self.count = count
            remaining = count
            self.completion = completion
            overflow = count > 2 ? Array(repeating: nil, count: count) : []
        }

        mutating func record(_ result: AXFrameApplyResult, at index: Int) -> Bool? {
            guard index >= 0, index < count else { return nil }
            if count <= slots.count {
                guard slots[index] == nil else { return nil }
                slots[index] = result
            } else {
                guard overflow[index] == nil else { return nil }
                overflow[index] = result
            }
            remaining -= 1
            return remaining == 0
        }

        mutating func takeResults() -> [AXFrameApplyResult] {
            var completed: [AXFrameApplyResult] = []
            completed.reserveCapacity(count)
            if count <= slots.count {
                for index in 0 ..< count {
                    completed.append(slots[index].take()!)
                }
            } else {
                for index in overflow.indices {
                    completed.append(overflow[index].take()!)
                }
            }
            return completed
        }
    }

    private var nextSubmissionId: UInt64 = 1
    private var nextDrainId: UInt64 = 1
    private var submissions: [UInt64: Submission] = [:]
    private var pendingByWindowId: [Int: Int] = [:]
    private var queuedItems = ContiguousArray<Item?>(repeating: nil, count: 2)
    private var activeDrain: Drain?
    private var isStopped = false
    private let lane: AppAXFrameLane

    nonisolated init(lane: AppAXFrameLane = .ordinary) {
        self.lane = lane
    }

    var pendingCount: Int {
        pendingByWindowId.count
    }

    var inFlightCount: Int {
        activeDrain?.items.count ?? 0
    }

    func inFlightFrameWrite(for windowId: Int) -> AppAXFrameWriteRequest? {
        activeDrain?.items.first { $0.request.windowId == windowId }?.request
    }

    func hasOutstandingFrameWrite(for windowId: Int) -> Bool {
        if pendingByWindowId.index(forKey: windowId) != nil { return true }
        guard let activeDrain else { return false }
        let items = activeDrain.items.span
        for index in items.indices where items[index].request.windowId == windowId {
            return true
        }
        return false
    }

    var runtimeDepths: AppAXMailboxDepths {
        switch lane {
        case .ordinary:
            AppAXMailboxDepths(
                ordinaryPending: pendingCount,
                ordinaryInFlight: inFlightCount
            )
        case .park:
            AppAXMailboxDepths(
                parkPending: pendingCount,
                parkInFlight: inFlightCount
            )
        case .closing:
            AppAXMailboxDepths(
                closingPending: pendingCount,
                closingInFlight: inFlightCount
            )
        }
    }

    func enqueue(
        _ requests: [AppAXFrameWriteRequest],
        callbackGeneration: UInt64 = 0,
        completion: @escaping Completion
    ) -> Outcome {
        guard !requests.isEmpty else {
            return Outcome(drain: nil, deliveries: [Delivery(results: [], completion: completion)])
        }
        guard !isStopped else {
            return stoppedOutcome(requests, completion: completion)
        }

        let deliveries = enqueuePendingRequests(
            requests,
            callbackGeneration: callbackGeneration,
            frameTraceActive: false,
            completion: completion
        )

        let drain = startDrainIfIdle()
        return Outcome(drain: drain, deliveries: deliveries)
    }

    private func replacePending(_ item: consuming Item) -> Item? {
        let windowId = item.request.windowId
        if let index = pendingByWindowId[windowId] {
            let prior = queuedItems[index].take()
            queuedItems[index] = item
            return prior
        }
        let index = pendingByWindowId.count
        pendingByWindowId[windowId] = index
        if index == queuedItems.count {
            queuedItems.append(item)
        } else {
            queuedItems[index] = item
        }
        return nil
    }

    private func enqueuePendingRequests(
        _ requests: [AppAXFrameWriteRequest],
        callbackGeneration: UInt64,
        frameTraceActive: Bool,
        completion: @escaping Completion
    ) -> [Delivery] {
        let submissionId = nextSubmissionId
        nextSubmissionId &+= 1
        submissions[submissionId] = Submission(
            count: requests.count,
            completion: completion
        )
        var deliveries: [Delivery] = []
        for (index, request) in requests.enumerated() {
            let enqueuedAt: UInt64? = nil
            if let superseded = replacePending(
                Item(
                    submissionId: submissionId,
                    index: index,
                    request: request,
                    enqueuedAt: enqueuedAt
                )
            ) {
                if frameTraceActive {
                    recordTerminalTrace(
                        superseded.request,
                        outcome: "mailbox/superseded/terminal",
                        callbackGeneration: callbackGeneration,
                        relatedTraceId: request.traceRequestId,
                        submissionId: superseded.submissionId
                    )
                }
                resolve(
                    superseded,
                    result: skippedFrameApplyResult(for: superseded.request, reason: .cancelled),
                    deliveries: &deliveries
                )
            }
        }

        return deliveries
    }

    private func recordTerminalTrace(
        _ request: AppAXFrameWriteRequest,
        outcome: String,
        callbackGeneration: UInt64,
        relatedTraceId: UInt64 = 0,
        submissionId: UInt64 = 0
    ) {
    }

    private func stoppedOutcome(
        _ requests: [AppAXFrameWriteRequest],
        completion: @escaping Completion
    ) -> Outcome {
        return Outcome(
            drain: nil,
            deliveries: [
                Delivery(
                    results: requests.map {
                        skippedFrameApplyResult(for: $0, reason: .cancelled)
                    },
                    completion: completion
                )
            ]
        )
    }
}

extension AppAXFrameMailbox {
    func finish(drainId: UInt64, results: [AXFrameApplyResult]) -> Outcome {
        guard let drain = activeDrain, drain.id == drainId else {
            return Outcome(drain: nil, deliveries: [])
        }
        let previousPendingCount = pendingCount
        activeDrain = nil
        var deliveries: [Delivery] = []
        let items = drain.items
        for index in items.indices {
            let result = index < results.count
                ? results[index]
                : skippedFrameApplyResult(for: items[index].request, reason: .cancelled)
            resolve(items[index], result: result, deliveries: &deliveries)
        }
        let rotates = lane == .ordinary && previousPendingCount > 1 && items.count > 1
        let nextDrain = startDrainIfIdle(startingWith: rotates ? nextLeader(after: results) : nil)
        return Outcome(drain: nextDrain, deliveries: deliveries)
    }

    func cancelAll() -> [Delivery] {
        var deliveries: [Delivery] = []
        if let activeDrain {
            for item in activeDrain.items {
                resolve(
                    item,
                    result: skippedFrameApplyResult(for: item.request, reason: .cancelled),
                    deliveries: &deliveries
                )
            }
        }
        for index in pendingByWindowId.values {
            let item = queuedItems[index].take()!
            resolve(
                item,
                result: skippedFrameApplyResult(for: item.request, reason: .cancelled),
                deliveries: &deliveries
            )
        }
        activeDrain = nil
        pendingByWindowId.removeAll(keepingCapacity: false)
        submissions.removeAll(keepingCapacity: false)
        return deliveries
    }

    func beginShutdown() -> [Delivery] {
        isStopped = true
        return cancelAll()
    }

    func nextLeader(after results: [AXFrameApplyResult]) -> Int? {
        var writer: Int?
        for index in results.indices where results[index].didAttemptWrite {
            writer = results[index].windowId
            break
        }
        guard let writer else { return nil }
        var successor: Int?
        var first: Int?
        for index in results.indices {
            guard !results[index].didAttemptWrite, results[index].writeResult.failureReason == .cancelled else {
                continue
            }
            let id = results[index].windowId
            guard pendingByWindowId.index(forKey: id) != nil else { continue }
            if id > writer {
                successor = min(successor ?? id, id)
            } else {
                first = min(first ?? id, id)
            }
        }
        return successor ?? first
    }

    private func startDrainIfIdle(startingWith windowId: Int? = nil) -> Drain? {
        guard !isStopped, activeDrain == nil, !pendingByWindowId.isEmpty else { return nil }
        var items: [Item] = []
        items.reserveCapacity(pendingByWindowId.count)
        for index in pendingByWindowId.values {
            items.append(queuedItems[index].take()!)
        }
        if let windowId {
            for index in items.indices where items[index].request.windowId == windowId {
                items.swapAt(0, index)
                break
            }
        }
        let drain = Drain(id: nextDrainId, items: items)
        nextDrainId &+= 1
        pendingByWindowId.removeAll(keepingCapacity: true)
        activeDrain = drain
        return drain
    }

    private func resolve(
        _ item: Item,
        result: AXFrameApplyResult,
        deliveries: inout [Delivery]
    ) {
        guard let slot = submissions.index(forKey: item.submissionId),
              let isComplete = submissions.values[slot].record(result, at: item.index)
        else {
            return
        }
        guard isComplete else { return }
        var submission = submissions.remove(at: slot).value
        deliveries.append(Delivery(results: submission.takeResults(), completion: submission.completion))
    }
}

struct AppAXFrameWriteRequest: Sendable {
    let requestId: AXFrameRequestId
    let pid: pid_t
    let windowId: Int
    let expectedWindow: AXWindowRef
    let frame: CGRect
    let currentFrameHint: CGRect?
    let components: AXFrameComponents
    let generation: UInt64
    let verify: Bool
    let verifyBeforeWrite: Bool
    let traceRequestId: UInt64

    init(
        requestId: AXFrameRequestId,
        pid: pid_t,
        windowId: Int,
        expectedWindow: AXWindowRef,
        frame: CGRect,
        currentFrameHint: CGRect?,
        components: AXFrameComponents = .all,
        generation: UInt64,
        verify: Bool,
        verifyBeforeWrite: Bool = false,
        traceRequestId: UInt64 = 0
    ) {
        self.requestId = requestId
        self.pid = pid
        self.windowId = windowId
        self.expectedWindow = expectedWindow
        self.frame = frame
        self.currentFrameHint = currentFrameHint
        self.components = components
        self.generation = generation
        self.verify = verify
        self.verifyBeforeWrite = verifyBeforeWrite
        self.traceRequestId = traceRequestId
    }
}

struct AppAXClosingFrameWriteRequest: Sendable {
    let target: AXClosingFrameTarget
    let generation: UInt64
}

enum AXClosingFrameWriteOutcome: Equatable {
    case ineligible
    case attempted(AXFrameWriteResult, nanoseconds: UInt64)
}

func applyClosingFrameWriteRequest(
    _ request: AppAXClosingFrameWriteRequest,
    generations: LockedClosingFrameGenerationMap,
    isCancelled: () -> Bool = { false },
    writeFrame: (AXWindowRef, CGRect, CGRect?, Bool) -> AXFrameWriteResult = {
        AXWindowService.setFrame($0, frame: $1, currentFrameHint: $2, verify: $3)
    }
) -> AXClosingFrameWriteOutcome {
    guard !isCancelled(),
          generations.isCurrent(request.generation, for: request.target.animationId)
    else {
        return .ineligible
    }
    let startedNs = DispatchTime.now().uptimeNanoseconds
    let result = writeFrame(
        request.target.expectedWindow,
        request.target.frame,
        request.target.currentFrameHint,
        false
    )
    return .attempted(result, nanoseconds: DispatchTime.now().uptimeNanoseconds &- startedNs)
}

func applyFrameWriteRequest(
    _ request: AppAXFrameWriteRequest,
    pid: pid_t,
    generations: LockedWindowGenerationMap,
    writeFrame: (AXWindowRef, CGRect, CGRect?, AXFrameComponents, Bool) -> AXFrameWriteResult = {
        AXWindowService.setFrame($0, frame: $1, currentFrameHint: $2, components: $3, verify: $4)
    },
    readFrame: (AXWindowRef) -> CGRect? = { try? AXWindowService.frame($0) },
    refreshWindow: (UInt32, pid_t) -> AXWindowRef? = {
        AXWindowService.axWindowRef(for: $0, pid: $1)
    }
) -> AXFrameApplyResult {
    let windowId = request.windowId
    var didAttemptWrite = false

    func performWrite(_ window: AXWindowRef) -> AXFrameWriteResult {
        let result = writeFrame(window, request.frame, request.currentFrameHint, request.components, request.verify)
        didAttemptWrite = didAttemptWrite || result.failureReason != .valueCreationFailed
        return result
    }

    let expectedWindow = request.expectedWindow
    if let result = request.resultBeforeWrite(generations: generations, readFrame: readFrame) {
        return result
    }
    let initialResult = performWrite(expectedWindow)
    guard generations.isCurrent(request.generation, for: windowId) else {
        return cancelledFrameApplyResult(for: request, didAttemptWrite: didAttemptWrite)
    }
    if initialResult.shouldRetryAfterRefresh,
       generations.isCurrent(request.generation, for: windowId),
       let refreshedAXRef = refreshWindow(UInt32(windowId), pid)
    {
        guard AppAXContext.acceptsRefreshedFrameElement(
            cachedElement: expectedWindow.element,
            refreshedElement: refreshedAXRef.element,
            windowId: windowId,
            requestGeneration: request.generation,
            generations: generations
        ) else {
            return cancelledFrameApplyResult(for: request, didAttemptWrite: didAttemptWrite)
        }
        guard generations.isCurrent(request.generation, for: windowId) else {
            return cancelledFrameApplyResult(for: request, didAttemptWrite: didAttemptWrite)
        }
        let retryResult = performWrite(refreshedAXRef)
        guard generations.isCurrent(request.generation, for: windowId) else {
            return cancelledFrameApplyResult(for: request, didAttemptWrite: didAttemptWrite)
        }
        return request.applyResult(pid: pid, writeResult: retryResult, didAttemptWrite: didAttemptWrite)
    }

    return request.applyResult(pid: pid, writeResult: initialResult, didAttemptWrite: didAttemptWrite)
}

private func cancelledFrameApplyResult(
    for request: AppAXFrameWriteRequest,
    didAttemptWrite: Bool = false
) -> AXFrameApplyResult {
    AXFrameApplyResult(
        requestId: request.requestId,
        pid: request.pid,
        windowId: request.windowId,
        expectedWindow: request.expectedWindow,
        targetFrame: request.frame,
        currentFrameHint: request.currentFrameHint,
        writeResult: .skipped(
            targetFrame: request.frame,
            currentFrameHint: request.currentFrameHint,
            failureReason: .cancelled,
            components: request.components
        ),
        didAttemptWrite: didAttemptWrite,
        traceRequestId: request.traceRequestId
    )
}

extension AppAXFrameWriteRequest {
    fileprivate borrowing func resultBeforeWrite(
        generations: LockedWindowGenerationMap,
        readFrame: (AXWindowRef) -> CGRect?
    ) -> AXFrameApplyResult? {
        guard generations.isCurrent(generation, for: windowId) else { return cancelledFrameApplyResult(for: self) }
        guard verifyBeforeWrite else { return nil }
        let observed = readFrame(expectedWindow)
        guard generations.isCurrent(generation, for: windowId) else { return cancelledFrameApplyResult(for: self) }
        guard let observed, observed == frame else { return nil }
        return AXFrameApplyResult.successfulNoOpFrameApplyResult(
            requestId: requestId,
            target: .init(pid: pid, window: expectedWindow, frame: frame),
            observedFrame: observed,
            components: components,
            traceRequestId: traceRequestId
        )
    }

    fileprivate func applyResult(
        pid: pid_t,
        writeResult: AXFrameWriteResult,
        didAttemptWrite: Bool
    ) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: requestId,
            pid: pid,
            windowId: windowId,
            expectedWindow: expectedWindow,
            targetFrame: frame,
            currentFrameHint: currentFrameHint,
            writeResult: writeResult,
            didAttemptWrite: didAttemptWrite,
            traceRequestId: traceRequestId
        )
    }
}
