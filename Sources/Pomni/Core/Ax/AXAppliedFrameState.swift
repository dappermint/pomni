// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct AXAppliedFrameState {
    enum Target {
        case confirmedWrite(CGRect)
        case converged(CGRect)
        case repeatedReversion(CGRect)
    }

    let frame: CGRect
    let verifiedComponents: AXFrameComponents
    let target: Target?

    var convergedTargetFrame: CGRect? {
        switch target {
        case let .converged(frame),
             let .repeatedReversion(frame): frame
        case .confirmedWrite,
             nil: nil
        }
    }

    var didConvergeAfterWriteFailure: Bool {
        if case .converged = target { return true }
        return false
    }

    func clearingPostConfirmationReversion() -> Self {
        switch target {
        case .confirmedWrite,
             .repeatedReversion:
            Self(frame: frame, verifiedComponents: verifiedComponents, target: nil)
        case .converged,
             nil:
            self
        }
    }

    static func accepting(
        _ confirmedFrame: CGRect,
        writeResult: AXFrameWriteResult,
        priorState: Self?,
        target: Target?
    ) -> Self {
        let verifiedComponents: AXFrameComponents
        let appliedFrame: CGRect
        if writeResult.observedFrame != nil {
            verifiedComponents = .all
            appliedFrame = confirmedFrame
        } else {
            var retained = priorState?.verifiedComponents ?? []
            retained.subtract(writeResult.components)
            if writeResult.writeOrder == .positionWithMatchingSize {
                retained.insert(.size)
            }
            verifiedComponents = retained
            var composedFrame = confirmedFrame
            if !writeResult.components.contains(.position), let priorState {
                composedFrame.origin = priorState.frame.origin
            }
            if !writeResult.components.contains(.size), let priorState {
                composedFrame.size = priorState.frame.size
            }
            appliedFrame = composedFrame
        }
        return Self(
            frame: appliedFrame,
            verifiedComponents: verifiedComponents,
            target: target
        )
    }

    var verifiedSize: CGSize? {
        verifiedComponents.contains(.size) ? frame.size : nil
    }

    func matches(target: CGRect, components: AXFrameComponents) -> Bool {
        if axFrameMatches(frame, target: target, components: components) { return true }
        guard components == .all else { return false }
        switch self.target {
        case let .converged(frame):
            return frame.approximatelyEqual(to: target, tolerance: FrameTolerance.frameWrite)
        case let .repeatedReversion(frame):
            return frame == target
        case .confirmedWrite,
             nil:
            return false
        }
    }

    func appendStateDescription(to parts: inout [String]) {
        parts.append("lastApplied=\(frame)")
        parts.append("verifiedComponents=\(verifiedComponents.rawValue)")
        if let target = convergedTargetFrame {
            parts.append("convergedTarget=\(target)")
        }
    }
}

struct AXAppliedFrameHistory: ~Copyable {
    private struct Reversion {
        let target: CGRect
        let observed: CGRect
        let count: Int
    }

    static let requiredReversionCount = 3

    private var frames: [Int: AXAppliedFrameState] = [:]
    private var reversions: [Int: Reversion] = [:]

    var keys: Dictionary<Int, AXAppliedFrameState>.Keys {
        frames.keys
    }

    subscript(windowId: Int) -> AXAppliedFrameState? {
        get { frames[windowId] }
        set { frames[windowId] = newValue }
    }

    mutating func removeValue(forKey windowId: Int) {
        frames.removeValue(forKey: windowId)
        reversions.removeValue(forKey: windowId)
    }

    mutating func removeAll(keepingCapacity: Bool) {
        frames.removeAll(keepingCapacity: keepingCapacity)
        reversions.removeAll(keepingCapacity: keepingCapacity)
    }

    mutating func rekey(from oldWindowId: Int, to newWindowId: Int) {
        reversions.removeValue(forKey: oldWindowId)
        clearReversion(for: newWindowId)
        if let state = frames.removeValue(forKey: oldWindowId) {
            frames[newWindowId] = state.clearingPostConfirmationReversion()
        }
    }

    mutating func adopt(_ frame: CGRect, for windowId: Int) {
        reversions.removeValue(forKey: windowId)
        frames[windowId] = AXAppliedFrameState(frame: frame, verifiedComponents: .all, target: nil)
    }

    mutating func prepareTarget(_ target: borrowing AXFrameApplicationTarget) -> AXAppliedFrameState? {
        let windowId = target.windowId
        let allowsReversion = target.allowsPostConfirmationReversion
        let targetFrame = target.frame
        if let reversion = reversions[windowId],
           !allowsReversion || !Self.matchesReversionTarget(targetFrame, first: reversion.target)
        {
            reversions.removeValue(forKey: windowId)
        }
        guard let state = frames[windowId] else { return nil }
        if case let .repeatedReversion(settledTarget) = state.target,
           !allowsReversion || settledTarget != targetFrame
        {
            let cleared = state.clearingPostConfirmationReversion()
            frames[windowId] = cleared
            return cleared
        }
        return state
    }

    mutating func confirm(_ result: borrowing AXFrameApplyResult, frame: CGRect, allowsReversion: Bool) {
        let id = result.windowId
        let target: AXAppliedFrameState.Target? = if allowsReversion,
                                                     result.didAttemptWrite,
                                                     result.writeResult.components == .all,
                                                     result.writeResult.observedFrame != nil,
                                                     result.writeResult.isVerifiedSuccess,
                                                     axFrameMatches(frame, target: result.targetFrame, components: .all)
        {
            .confirmedWrite(result.targetFrame)
        } else {
            nil
        }
        if target == nil { reversions.removeValue(forKey: id) }
        frames[id] = AXAppliedFrameState.accepting(
            frame, writeResult: result.writeResult, priorState: frames[id], target: target
        )
    }

    @inline(__always)
    borrowing func disposition(for windowId: Int, observedFrame: CGRect) -> AXFrameObservationDisposition {
        guard let applied = frames[windowId] else { return .external }
        return AXFrameObservationDisposition
            .matches(observedFrame, applied.frame) ? .matchesOwnFrame : .invalidatesAppliedFrame
    }

    mutating func shouldSuppressRelayout(
        for windowId: Int, observedFrame: CGRect?
    ) -> Bool {
        guard let applied = frames[windowId] else {
            discardReversionOnExternalChange(for: windowId, observedFrame: observedFrame)
            return false
        }
        guard let observedFrame else {
            if applied.didConvergeAfterWriteFailure { frames.removeValue(forKey: windowId) }
            return false
        }
        if AXFrameObservationDisposition.matches(observedFrame, applied.frame) { return true }
        if case let .confirmedWrite(target) = applied.target,
           Self.matchesReversionShape(confirmed: applied.frame, observed: observedFrame)
        {
            return recordReversion(for: windowId, target: target, observed: observedFrame)
        }
        removeValue(forKey: windowId)
        return false
    }

    mutating func clearReversion(for windowId: Int) {
        reversions.removeValue(forKey: windowId)
        guard let applied = frames[windowId] else { return }
        switch applied.target {
        case .confirmedWrite,
             .repeatedReversion:
            frames[windowId] = applied.clearingPostConfirmationReversion()
        case .converged,
             nil:
            break
        }
    }

    mutating func clearAllReversions() {
        reversions.removeAll(keepingCapacity: true)
        var index = frames.startIndex
        while index != frames.endIndex {
            frames.values[index] = frames.values[index].clearingPostConfirmationReversion()
            frames.formIndex(after: &index)
        }
    }

    private mutating func recordReversion(for windowId: Int, target: CGRect, observed: CGRect) -> Bool {
        let reversion: Reversion = if let prior = reversions[windowId],
                                      Self.matchesReversionTarget(target, first: prior.target),
                                      Self.matchesRevertedFrame(observed, first: prior.observed)
        {
            .init(target: prior.target, observed: prior.observed, count: prior.count + 1)
        } else {
            .init(target: target, observed: observed, count: 1)
        }
        if reversion.count == Self.requiredReversionCount {
            reversions.removeValue(forKey: windowId)
            frames[windowId] = AXAppliedFrameState(
                frame: observed, verifiedComponents: .all, target: .repeatedReversion(target)
            )
            return true
        }
        reversions[windowId] = reversion
        frames.removeValue(forKey: windowId)
        return false
    }

    private mutating func discardReversionOnExternalChange(for windowId: Int, observedFrame: CGRect?) {
        guard let observedFrame, let prior = reversions[windowId],
              !Self.matchesRevertedFrame(observedFrame, first: prior.observed)
        else { return }
        reversions.removeValue(forKey: windowId)
    }

    private static func matchesReversionTarget(_ target: CGRect, first: CGRect) -> Bool {
        target.origin.x == first.origin.x && target.size == first.size
            && abs(target.origin.y - first.origin.y) <= FrameTolerance.frameWrite
    }

    private static func matchesRevertedFrame(_ observed: CGRect, first: CGRect) -> Bool {
        let tolerance = FrameTolerance.frameWrite
        return abs(observed.minX - first.minX) < tolerance
            && abs(observed.minY - first.minY) <= tolerance
            && abs(observed.width - first.width) < tolerance
            && abs(observed.height - first.height) < tolerance
    }

    private static func matchesReversionShape(confirmed: CGRect, observed: CGRect) -> Bool {
        let tolerance = FrameTolerance.frameWrite
        return observed.size.hasFinitePositiveDimensions()
            && confirmed.height - observed.height >= tolerance
            && abs(observed.minX - confirmed.minX) < tolerance
            && abs(observed.minY - confirmed.minY) < tolerance
    }
}

struct ParkBoundsObservation: Equatable {
    let admission: UInt64
    let monitorId: Monitor.ID
    let side: HideSide
    let epoch: ParkBoundsObservationEpoch
    let appVisibilityGeneration: UInt64
}

struct ParkBoundsObservationEpoch: Equatable {
    let subscriptionRevision: UInt64
    let geometryRevision: UInt64
}

@MainActor
final class AXParkFrameLedger {
    private struct ParkFrameTargetState {
        let target: AXFrameApplicationTarget
        var isVerified: Bool
        var observation: ParkBoundsObservation?
    }

    private(set) var pendingParkWindowIds: Set<Int> = []
    private var pendingParkFrameRequestsByWindowId: [Int: AXPendingParkFrameRequest] = [:]
    private var parkFrameTargetStatesByWindowId: [Int: ParkFrameTargetState] = [:]
    private var parkPIDByWindowId: [Int: pid_t] = [:]
    private var nextParkFrameRequestId: AXFrameRequestId = 1

    func markParkPending(_ target: AXFrameApplicationTarget) {
        markParkPending(
            for: target.windowId,
            pid: target.pid,
            target: target,
            cancellationReason: "animation"
        )
    }

    func markParkPending(for windowId: Int, pid: pid_t) {
        markParkPending(
            for: windowId,
            pid: pid,
            target: nil,
            cancellationReason: nil
        )
    }

    func markParkPending(
        for windowId: Int,
        pid: pid_t,
        target: AXFrameApplicationTarget?,
        cancellationReason: String?
    ) {
        let pending = pendingParkFrameRequestsByWindowId.removeValue(forKey: windowId)
        let targetState = parkFrameTargetStatesByWindowId[windowId]
        if let pending {
            AppAXContextRegistry.contexts[pending.request.pid]?.cancelParkFrameJob(for: windowId)
        }
        let retainedTarget = target
            ?? pending.map {
                AXFrameApplicationTarget(
                    pid: $0.request.pid,
                    window: $0.request.expectedWindow,
                    frame: $0.request.frame
                )
            }
            ?? targetState?.target
        if let retainedTarget {
            parkFrameTargetStatesByWindowId[windowId] = ParkFrameTargetState(
                target: retainedTarget,
                isVerified: false
            )
        } else {
            parkFrameTargetStatesByWindowId.removeValue(forKey: windowId)
        }
        pendingParkWindowIds.insert(windowId)
        parkPIDByWindowId[windowId] = pid
        _ = cancellationReason
    }

    func clearParkPending(for windowId: Int, pid: pid_t, reason: String = "revealed") {
        cancelParkFrameJobs([(pid: pid, windowId: windowId)], reason: reason)
    }

    func pendingParkFrameRequest(for windowId: Int) -> AXFrameApplicationRequest? {
        pendingParkFrameRequestsByWindowId[windowId]?.request
    }

    func verifiedParkFrame(for windowId: Int) -> CGRect? {
        guard let state = parkFrameTargetStatesByWindowId[windowId],
              state.isVerified
        else {
            return nil
        }
        return state.target.frame
    }

    @inline(__always)
    func observedParkBounds(for windowId: Int, matching observation: ParkBoundsObservation) -> CGRect? {
        guard let state = parkFrameTargetStatesByWindowId[windowId], state.observation == observation else {
            return nil
        }
        return state.target.frame
    }

    func noteObservedParkBounds(
        _ frame: CGRect,
        entry: borrowing WindowState,
        observation: ParkBoundsObservation
    ) {
        guard let state = parkFrameTargetStatesByWindowId[entry.windowId],
              state.isVerified, state.target.pid == entry.pid, state.target.frame == frame,
              let axRef = entry.axRef
        else { return }
        let expected = state.target.expectedWindow
        guard expected.windowId == axRef.windowId,
              expected.element === axRef.element || CFEqual(expected.element, axRef.element)
        else { return }
        parkFrameTargetStatesByWindowId[entry.windowId]?.observation = observation
    }

    func hasParkTarget(for windowId: Int) -> Bool {
        parkFrameTargetStatesByWindowId.index(forKey: windowId) != nil
    }

    func parkTargetFrame(for windowId: Int) -> CGRect? {
        parkFrameTargetStatesByWindowId[windowId]?.target.frame
    }

    func parkTarget(matching result: AXFrameApplyResult) -> AXFrameApplicationTarget? {
        guard let target = parkFrameTargetStatesByWindowId[result.windowId]?.target,
              target.pid == result.pid,
              sameAXWindowIdentity(target.expectedWindow, result.expectedWindow)
        else { return nil }
        return target
    }

    private func parkFrameFailureReason(for result: AXFrameApplyResult) -> AXFrameWriteFailureReason? {
        if let failureReason = result.writeResult.failureReason {
            return failureReason
        }
        guard let observedFrame = result.writeResult.observedFrame else {
            return .readbackFailed
        }
        guard observedFrame.approximatelyEqual(
            to: result.targetFrame,
            tolerance: FrameTolerance.frameWrite
        ) else {
            return .verificationMismatch
        }
        return nil
    }

    private func makeNextParkFrameRequestId() -> AXFrameRequestId {
        let requestId = nextParkFrameRequestId
        nextParkFrameRequestId &+= 1
        return requestId
    }

    func clearParkFrameState(for pid: pid_t, reason: String) {
        var windowIds = Set(
            parkPIDByWindowId.compactMap { windowId, statePID in
                statePID == pid ? windowId : nil
            }
        )
        for (windowId, pending) in pendingParkFrameRequestsByWindowId
            where pending.request.pid == pid
        {
            windowIds.insert(windowId)
        }
        for (windowId, targetState) in parkFrameTargetStatesByWindowId
            where targetState.target.pid == pid
        {
            windowIds.insert(windowId)
        }
        cancelParkFrameJobs(
            windowIds.map { (pid: pid, windowId: $0) },
            reason: reason
        )
    }

    func resetIncarnationAuxiliaryState(oldWindowId: Int, newWindowId: Int) {
        pendingParkWindowIds.remove(oldWindowId)
        pendingParkWindowIds.remove(newWindowId)
        pendingParkFrameRequestsByWindowId.removeValue(forKey: oldWindowId)
        pendingParkFrameRequestsByWindowId.removeValue(forKey: newWindowId)
        parkFrameTargetStatesByWindowId.removeValue(forKey: oldWindowId)
        parkFrameTargetStatesByWindowId.removeValue(forKey: newWindowId)
        parkPIDByWindowId.removeValue(forKey: oldWindowId)
        parkPIDByWindowId.removeValue(forKey: newWindowId)
    }

    @discardableResult
    func cancelParkFrameJobs(
        _ entries: [(pid: pid_t, windowId: Int)],
        reason: String = "shown"
    ) -> Set<WindowToken> {
        var requiresVisibleAXTokens: Set<WindowToken> = []
        for (pid, windowId) in AXFrameEntryGrouping.unique(entries) {
            let pending = pendingParkFrameRequestsByWindowId.removeValue(forKey: windowId)
            let targetState = parkFrameTargetStatesByWindowId.removeValue(forKey: windowId)
            let statePID = pending?.request.pid ?? targetState?.target.pid ?? parkPIDByWindowId[windowId] ?? pid
            let hadState = pendingParkWindowIds.remove(windowId) != nil
                || pending != nil
                || targetState != nil
                || parkPIDByWindowId[windowId] != nil
            parkPIDByWindowId.removeValue(forKey: windowId)
            if let pending {
                requiresVisibleAXTokens.insert(
                    WindowToken(pid: pending.request.pid, windowId: windowId)
                )
            }
            if let targetState {
                requiresVisibleAXTokens.insert(
                    WindowToken(pid: targetState.target.pid, windowId: windowId)
                )
            }
            AppAXContextRegistry.contexts[pid]?.cancelParkFrameJob(for: windowId)
            if statePID != pid {
                AppAXContextRegistry.contexts[statePID]?.cancelParkFrameJob(for: windowId)
            }
            if hadState {
            }
        }
        return requiresVisibleAXTokens
    }

    func rebindState(oldWindowId: Int, newWindowId: Int) -> (frame: CGRect?, isPending: Bool) {
        let parkFrame = pendingParkFrameRequestsByWindowId[oldWindowId]?.request.frame
            ?? parkFrameTargetStatesByWindowId[oldWindowId]?.target.frame
            ?? pendingParkFrameRequestsByWindowId[newWindowId]?.request.frame
            ?? parkFrameTargetStatesByWindowId[newWindowId]?.target.frame
        let shouldReissuePark = pendingParkWindowIds.contains(oldWindowId)
            || pendingParkWindowIds.contains(newWindowId)
            || pendingParkFrameRequestsByWindowId[oldWindowId] != nil
            || pendingParkFrameRequestsByWindowId[newWindowId] != nil
            || parkFrameTargetStatesByWindowId[oldWindowId] != nil
            || parkFrameTargetStatesByWindowId[newWindowId] != nil

        return (parkFrame, shouldReissuePark)
    }

    func shutdown() {
        let parkEntries = parkPIDByWindowId.map { (pid: $0.value, windowId: $0.key) }
        cancelParkFrameJobs(parkEntries, reason: "shutdown")
        pendingParkWindowIds.removeAll()
        pendingParkFrameRequestsByWindowId.removeAll()
        parkFrameTargetStatesByWindowId.removeAll()
        parkPIDByWindowId.removeAll()
    }
}

extension AXParkFrameLedger {
    func prepareParkFrameApplications(
        _ frames: [AXFrameApplicationTarget],
        currentFrame: (Int) -> CGRect?
    ) -> [AXFrameApplicationRequest] {
        var requests: [AXFrameApplicationRequest] = []
        requests.reserveCapacity(frames.count)

        for target in frames {
            let windowId = target.windowId
            let traceRequestId: UInt64 = 0
            parkPIDByWindowId[windowId] = target.pid

            if let state = parkFrameTargetStatesByWindowId[windowId],
               state.isVerified,
               state.target.pid == target.pid,
               sameAXWindowIdentity(state.target.expectedWindow, target.expectedWindow),
               state.target.frame == target.frame
            {
                pendingParkWindowIds.remove(windowId)
                continue
            }
            pendingParkWindowIds.insert(windowId)

            if let pending = pendingParkFrameRequestsByWindowId[windowId] {
                if pending.request.pid == target.pid,
                   sameAXWindowIdentity(pending.request.expectedWindow, target.expectedWindow),
                   pending.request.frame == target.frame
                {
                    continue
                }
                AppAXContextRegistry.contexts[pending.request.pid]?.cancelParkFrameJob(for: windowId)
                pendingParkFrameRequestsByWindowId.removeValue(forKey: windowId)
            }

            let request = registerParkFrameRequest(target, traceRequestId: traceRequestId, currentFrame: currentFrame)
            requests.append(request)
        }

        return requests.filter {
            pendingParkFrameRequestsByWindowId[$0.windowId]?.request.requestId == $0.requestId
        }
    }

    func processParkFrameApplyResults(
        _ results: [AXFrameApplyResult],
        onFailure: (AXFrameApplyResult) -> Void = { _ in }
    ) -> [AXFrameApplicationRequest] {
        var retries: [AXFrameApplicationRequest] = []
        retries.reserveCapacity(results.count)

        for result in results {
            let windowId = result.windowId
            guard let pending = pendingParkFrameRequestsByWindowId[windowId],
                  pending.request.requestId == result.requestId,
                  pending.request.pid == result.pid,
                  sameAXWindowIdentity(pending.request.expectedWindow, result.expectedWindow),
                  pending.request.frame == result.targetFrame
            else {
                continue
            }

            pendingParkFrameRequestsByWindowId.removeValue(forKey: windowId)
            let failureReason = parkFrameFailureReason(for: result)
            guard let failureReason else {
                parkFrameTargetStatesByWindowId[windowId] = ParkFrameTargetState(
                    target: AXFrameApplicationTarget(
                        pid: result.pid,
                        window: result.expectedWindow,
                        frame: result.targetFrame
                    ),
                    isVerified: true
                )
                parkPIDByWindowId[windowId] = result.pid
                pendingParkWindowIds.remove(windowId)
                continue
            }

            if failureReason == .cancelled {
                continue
            }

            onFailure(result)
            if parkRequestWasSuperseded(result) { continue }
            guard pending.retriesRemaining > 0,
                  pendingParkWindowIds.contains(windowId)
            else {
                continue
            }

            let retry = pending.retry(requestId: makeNextParkFrameRequestId())
            pendingParkFrameRequestsByWindowId[windowId] = AXPendingParkFrameRequest(
                request: retry,
                retriesRemaining: pending.retriesRemaining - 1
            )
            retries.append(retry)
        }

        return retries
    }

    private func parkRequestWasSuperseded(_ result: AXFrameApplyResult) -> Bool {
        pendingParkFrameRequestsByWindowId[result.windowId] != nil
            || parkFrameTargetStatesByWindowId[result.windowId]?.target.frame != result.targetFrame
    }

    private func registerParkFrameRequest(
        _ target: AXFrameApplicationTarget,
        traceRequestId: UInt64,
        currentFrame: (Int) -> CGRect?
    ) -> AXFrameApplicationRequest {
        parkFrameTargetStatesByWindowId[target.windowId] = ParkFrameTargetState(
            target: target,
            isVerified: false
        )
        let request = AXFrameApplicationRequest(
            requestId: makeNextParkFrameRequestId(),
            pid: target.pid,
            windowId: target.windowId,
            expectedWindow: target.expectedWindow,
            frame: target.frame,
            currentFrameHint: currentFrame(target.windowId),
            components: .position,
            verify: true,
            traceRequestId: traceRequestId
        )
        pendingParkFrameRequestsByWindowId[target.windowId] = AXPendingParkFrameRequest(
            request: request,
            retriesRemaining: 1
        )
        return request
    }
}

struct AXPendingFrameWrite {
    var frame: CGRect
    var components: AXFrameComponents
    var verify: Bool
    let allowsPostConfirmationReversion: Bool
    let widthPresetGeneration: WidthPresetGeneration
    var expectedWindow: AXWindowRef
    var requestId: AXFrameRequestId
    var traceRequestId: UInt64

    func matches(
        target: AXFrameApplicationTarget,
        components: AXFrameComponents,
        verify: Bool
    ) -> Bool {
        allowsPostConfirmationReversion == target.allowsPostConfirmationReversion
            && sameAXWindowIdentity(expectedWindow, target.expectedWindow)
            && self.components == components
            && self.verify == verify
            && widthPresetGeneration == target.widthPresetGeneration
            && frame.approximatelyEqual(to: target.frame, tolerance: FrameTolerance.frameWrite)
    }

    func cancelledResult(pid: pid_t, windowId: Int, currentFrameHint: CGRect?) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: requestId, pid: pid, windowId: windowId, expectedWindow: expectedWindow,
            targetFrame: frame, currentFrameHint: currentFrameHint,
            writeResult: .skipped(
                targetFrame: frame,
                currentFrameHint: currentFrameHint,
                failureReason: .cancelled,
                observedFrame: currentFrameHint,
                components: components
            ),
            traceRequestId: traceRequestId,
            widthPresetGeneration: widthPresetGeneration
        )
    }

    func appendStateDescription(to parts: inout [String]) {
        parts.append("pending=\(frame)")
    }

    func matchesResult(_ result: AXFrameApplyResult) -> Bool {
        requestId == result.requestId
            && sameAXWindowIdentity(expectedWindow, result.expectedWindow)
            && components == result.writeResult.components
            && frame.approximatelyEqual(to: result.targetFrame, tolerance: FrameTolerance.frameWrite)
    }
}

struct AXPendingParkFrameRequest {
    let request: AXFrameApplicationRequest
    let retriesRemaining: Int

    @MainActor
    func retry(requestId: AXFrameRequestId) -> AXFrameApplicationRequest {
        return AXFrameApplicationRequest(
            requestId: requestId,
            pid: request.pid,
            windowId: request.windowId,
            expectedWindow: request.expectedWindow,
            frame: request.frame,
            currentFrameHint: request.currentFrameHint,
            components: request.components,
            verify: true,
            traceRequestId: 0
        )
    }
}

struct AXRecentFrameWriteFailure {
    let pid: pid_t
    var expectedWindow: AXWindowRef
    let reason: AXFrameWriteFailureReason
    let targetFrame: CGRect
    let observedFrame: CGRect?
    let settersSucceeded: Bool
    let components: AXFrameComponents
    var isTerminalRefusal = false
    static let maxAcceptedSizeSnap: CGFloat = 16

    private static func isAXTopLeftAnchoredSizeClamp(target: CGRect, observed: CGRect) -> Bool {
        guard !target.isNull,
              !observed.isNull,
              target.origin.x.isFinite,
              target.origin.y.isFinite,
              target.width.isFinite,
              target.height.isFinite,
              observed.origin.x.isFinite,
              observed.origin.y.isFinite,
              observed.width.isFinite,
              observed.height.isFinite,
              target.width > 1,
              target.height > 1,
              observed.width > 1,
              observed.height > 1,
              abs(observed.minX - target.minX) < FrameTolerance.frameWrite,
              abs(observed.maxY - target.maxY) < FrameTolerance.frameWrite
        else {
            return false
        }
        return abs(observed.width - target.width) >= FrameTolerance.frameWrite
            || abs(observed.height - target.height) >= FrameTolerance.frameWrite
    }

    private static func isBoundedAXTopLeftSizeConvergence(target: CGRect, observed: CGRect) -> Bool {
        isAXTopLeftAnchoredSizeClamp(target: target, observed: observed)
            && abs(observed.width - target.width) <= Self.maxAcceptedSizeSnap
            && abs(observed.height - target.height) <= Self.maxAcceptedSizeSnap
    }

    func isStableSizeClamp(
        result: AXFrameApplyResult,
        observedFrame: CGRect
    ) -> Bool {
        guard pid == result.pid,
              sameAXWindowIdentity(self.expectedWindow, result.expectedWindow),
              self.components == .all,
              result.writeResult.components == .all,
              self.reason == .verificationMismatch,
              result.writeResult.failureReason == .verificationMismatch,
              self.settersSucceeded,
              result.writeResult.sizeError == .success,
              result.writeResult.positionError == .success,
              self.targetFrame.approximatelyEqual(
                  to: result.targetFrame,
                  tolerance: FrameTolerance.frameWrite
              ),
              let priorObservedFrame = self.observedFrame,
              priorObservedFrame.approximatelyEqual(
                  to: observedFrame,
                  tolerance: FrameTolerance.frameWrite
              ),
              Self.isAXTopLeftAnchoredSizeClamp(
                  target: self.targetFrame,
                  observed: priorObservedFrame
              )
        else {
            return false
        }
        return Self.isAXTopLeftAnchoredSizeClamp(
            target: result.targetFrame,
            observed: observedFrame
        )
    }

    func isWithinSizeConvergence(target: CGRect, observedFrame: CGRect) -> Bool {
        guard let priorObservedFrame = self.observedFrame else { return false }
        return Self.isBoundedAXTopLeftSizeConvergence(target: targetFrame, observed: priorObservedFrame)
            && Self.isBoundedAXTopLeftSizeConvergence(target: target, observed: observedFrame)
    }

    func enforcedSizeClamp(for targetFrame: CGRect) -> CGRect? {
        guard isTerminalRefusal,
              self.components.contains(.size),
              let observedFrame = self.observedFrame,
              Self.isAXTopLeftAnchoredSizeClamp(target: self.targetFrame, observed: observedFrame),
              axFrameMatches(targetFrame, target: self.targetFrame, components: .size)
        else {
            return nil
        }
        return observedFrame
    }

    mutating func recheckDisplayClamp(_ pid: pid_t, _ window: AXWindowRef, _ minimum: CGSize, _ display: CGSize) {
        guard self.pid == pid, reason == .verificationMismatch, settersSucceeded, components == .all,
              let observed = enforcedSizeClamp(for: targetFrame),
              sameAXWindowIdentity(expectedWindow, window)
        else { return }
        func refusedAxis(_ actual: CGFloat, _ target: CGFloat, _ learned: CGFloat, _ available: CGFloat) -> Bool {
            actual > target + FrameTolerance.frameWrite &&
                abs(actual - learned) < FrameTolerance.frameWrite &&
                abs(learned - available) < FrameTolerance.frameWrite
        }
        if refusedAxis(observed.width, targetFrame.width, minimum.width, display.width)
            || refusedAxis(observed.height, targetFrame.height, minimum.height, display.height)
        {
            isTerminalRefusal = false
        }
    }

    func retainsTerminalSizeRefusal(
        components: AXFrameComponents,
        enforcedSizeTarget: CGRect? = nil
    ) -> Bool {
        guard isTerminalRefusal else {
            return false
        }
        guard components.contains(.size) else { return true }
        guard let enforcedSizeTarget else { return false }
        return enforcedSizeClamp(for: enforcedSizeTarget) != nil
    }

    func observedFrameShowsRefusedSize(_ result: AXFrameApplyResult) -> Bool {
        guard isTerminalRefusal,
              let observedFrame = result.writeResult.observedFrame,
              sameAXWindowIdentity(self.expectedWindow, result.expectedWindow)
        else {
            return false
        }
        return axFrameMatches(observedFrame, target: self.targetFrame, components: .size)
    }

    func repeatsRefusedOutcome(_ result: AXFrameApplyResult) -> Bool {
        guard self.reason == result.writeResult.failureReason,
              self.components == result.writeResult.components,
              sameAXWindowIdentity(self.expectedWindow, result.expectedWindow),
              axFrameMatches(result.targetFrame, target: self.targetFrame, components: .size),
              let priorObservedFrame = self.observedFrame,
              let observedFrame = result.writeResult.observedFrame
        else {
            return false
        }
        return axFrameMatches(observedFrame, target: priorObservedFrame, components: .size)
            && Self.isAXTopLeftAnchoredSizeClamp(target: result.targetFrame, observed: observedFrame)
    }

    func matchesTerminalRefusal(
        expectedWindow: AXWindowRef,
        frame: CGRect,
        components: AXFrameComponents
    ) -> Bool {
        guard isTerminalRefusal,
              self.components == components,
              sameAXWindowIdentity(self.expectedWindow, expectedWindow),
              self.targetFrame.approximatelyEqual(to: frame, tolerance: FrameTolerance.frameWrite)
        else {
            return false
        }
        return true
    }

    static func recording(_ result: AXFrameApplyResult, priorFailure: Self?) -> Self? {
        if let failureReason = result.writeResult.failureReason {
            return AXRecentFrameWriteFailure(
                pid: result.pid,
                expectedWindow: result.expectedWindow,
                reason: failureReason,
                targetFrame: result.targetFrame,
                observedFrame: result.writeResult.observedFrame,
                settersSucceeded: result.writeResult.sizeError == .success
                    && result.writeResult.positionError == .success,
                components: result.writeResult.components,
                isTerminalRefusal: priorFailure.map {
                    $0.isTerminalRefusal && $0.repeatsRefusedOutcome(result)
                } ?? false
            )
        }
        return nil
    }

    func appendStateDescription(to parts: inout [String]) {
        parts.append("failure=\(reason.traceDescription)")
        if isTerminalRefusal {
            parts.append("refusedTarget=\(targetFrame)")
        }
    }
}

struct StopWindowTarget: Sendable {
    let token: WindowToken
    let window: AXWindowRef
    let visibleFrame: CGRect?
    let placement: StopWindowGeometry.Placement?

    func destination(for currentFrame: CGRect) -> CGRect? {
        StopWindowGeometry.destination(for: currentFrame, in: visibleFrame, placement: placement)
    }
}

struct StopWindowOutcome: Sendable {
    let target: StopWindowTarget
    var confirmedMinimized: Bool?
    var frame: CGRect?
    var failure: String?
}

enum StopRestorationError: String, Error {
    case deadlineExceeded = "restoration deadline exceeded"
    case geometryUnavailable = "window geometry unavailable"
    case monitorUnavailable = "no connected monitor"
    case minimizedStateUnavailable = "native minimized state unavailable"
    case unminimizeRefused = "native unminimize refused"
    case positionRefused = "position restoration refused or unverified"
    case timeoutConfigurationFailed = "AX timeout configuration failed"
}

struct StopWindowOperations {
    var setTimeout: (Float) -> Bool
    var readMinimized: () -> Bool?
    var unminimize: () -> Bool
    var readFrame: () -> CGRect?
    var writePosition: (CGRect, CGRect) -> AXFrameWriteResult

    static func native(_ window: AXWindowRef) -> Self {
        Self(
            setTimeout: { AXUIElementSetMessagingTimeout(window.element, $0) == .success },
            readMinimized: { AXWindowService.isMinimized(window) },
            unminimize: { AXWindowService.unminimize(window) },
            readFrame: { try? AXWindowService.frame(window) },
            writePosition: { frame, current in
                AXWindowService.setFrame(
                    window,
                    frame: frame,
                    currentFrameHint: current,
                    components: .position,
                    verify: true
                )
            }
        )
    }
}

enum AXStopWindowRestoration {
    static func perform(
        _ target: StopWindowTarget,
        deadline: TimeInterval,
        operations: StopWindowOperations,
        checkCancellation: () throws -> Void,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) -> StopWindowOutcome {
        var outcome = StopWindowOutcome(target: target)
        defer { _ = operations.setTimeout(0) }
        func prepare(calls: Double = 1) throws {
            try checkCancellation()
            let remaining = deadline - now()
            guard remaining > 0 else { throw StopRestorationError.deadlineExceeded }
            guard operations.setTimeout(Float(min(0.5, remaining / calls))) else {
                throw StopRestorationError.timeoutConfigurationFailed
            }
        }
        do {
            try prepare()
            guard let minimized = operations.readMinimized()
            else { throw StopRestorationError.minimizedStateUnavailable }
            outcome.confirmedMinimized = minimized
            if minimized {
                try prepare()
                guard operations.unminimize() else { throw StopRestorationError.unminimizeRefused }
                try prepare()
                outcome.confirmedMinimized = operations.readMinimized()
                guard outcome.confirmedMinimized == false else { throw StopRestorationError.unminimizeRefused }
            }
            try prepare()
            guard let current = operations.readFrame(), current.size.hasFinitePositiveDimensions(),
                  current.origin.x.isFinite, current.origin.y.isFinite
            else { throw StopRestorationError.geometryUnavailable }
            guard let destination = target.destination(for: current)
            else { throw StopRestorationError.monitorUnavailable }
            try prepare(calls: 2)
            let result = operations.writePosition(destination, current)
            try checkCancellation()
            guard now() < deadline else { throw StopRestorationError.deadlineExceeded }
            guard result.isVerifiedSuccess, let observed = result.observedFrame,
                  observed.size.isWithinFrameTolerance(of: current.size)
            else { throw StopRestorationError.positionRefused }
            outcome.frame = observed
        } catch {
            outcome.failure = (error as? StopRestorationError)?.rawValue ?? "restoration cancelled"
        }
        return outcome
    }
}

extension AppAXContext {
    func restoreForStop(
        _ target: StopWindowTarget,
        deadline: TimeInterval,
        operations: @escaping @Sendable (AXWindowRef) -> StopWindowOperations = StopWindowOperations.native
    ) async -> StopWindowOutcome {
        guard let worker = axThread else {
            return StopWindowOutcome(target: target, failure: "AX worker unavailable")
        }
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else {
            return StopWindowOutcome(target: target, failure: StopRestorationError.deadlineExceeded.rawValue)
        }
        do {
            return try await worker.runInLoop(timeout: .seconds(remaining)) { job in
                AXStopWindowRestoration.perform(
                    target, deadline: deadline, operations: operations(target.window),
                    checkCancellation: job.checkCancellation
                )
            }
        } catch {
            return StopWindowOutcome(target: target, failure: "AX worker cancelled or restoration deadline exceeded")
        }
    }
}
