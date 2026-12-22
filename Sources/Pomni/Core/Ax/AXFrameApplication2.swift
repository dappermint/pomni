// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

@MainActor
final class AXFrameObserverRegistry {
    private struct AXPendingFrameObserver {
        var windowId: Int
        let pid: pid_t
        var expectedWindow: AXWindowRef
        var targetFrame: CGRect
        let currentFrameHint: CGRect?
        var components: AXFrameComponents
        var observers: [AXFrameApplicationTerminalObserver]
        var traceRequestId: UInt64
    }

    private var pendingFrameObserversByRequestId: [AXFrameRequestId: AXPendingFrameObserver] = [:]
    private var observerRequestIdByWindowId: [Int: AXFrameRequestId] = [:]

    func requestId(for windowId: Int) -> AXFrameRequestId? {
        observerRequestIdByWindowId[windowId]
    }

    func needsReplacement(
        for windowId: Int,
        expectedWindow: AXWindowRef,
        targetFrame: CGRect,
        components: AXFrameComponents
    ) -> Bool {
        guard let requestId = observerRequestIdByWindowId[windowId],
              let pendingObserver = pendingFrameObserversByRequestId[requestId] else { return false }
        return !pendingObserver.targetFrame.approximatelyEqual(to: targetFrame, tolerance: FrameTolerance.frameWrite)
            || pendingObserver.components != components
            || !sameAXWindowIdentity(pendingObserver.expectedWindow, expectedWindow)
    }

    func rekey(oldWindowId: Int, newWindowId: Int) {
        if let requestId = observerRequestIdByWindowId.removeValue(forKey: oldWindowId) {
            observerRequestIdByWindowId[newWindowId] = requestId
            if var pendingObserver = pendingFrameObserversByRequestId[requestId] {
                pendingObserver.windowId = newWindowId
                pendingObserver.expectedWindow = AXWindowRef(
                    element: pendingObserver.expectedWindow.element,
                    windowId: newWindowId
                )
                pendingFrameObserversByRequestId[requestId] = pendingObserver
            }
        }
    }

    func cancelAll(currentFrameHint: (Int) -> CGRect?) -> [AXFrameTerminalDelivery] {
        let deliveries = pendingFrameObserversByRequestId.map { requestId, pendingObserver in
            let currentFrameHint = currentFrameHint(pendingObserver.windowId)
                ?? pendingObserver.currentFrameHint
            return AXFrameTerminalDelivery(
                result: AXFrameApplyResult(
                    requestId: requestId,
                    pid: pendingObserver.pid,
                    windowId: pendingObserver.windowId,
                    expectedWindow: pendingObserver.expectedWindow,
                    targetFrame: pendingObserver.targetFrame,
                    currentFrameHint: pendingObserver.currentFrameHint,
                    writeResult: .skipped(
                        targetFrame: pendingObserver.targetFrame,
                        currentFrameHint: currentFrameHint,
                        failureReason: .cancelled,
                        observedFrame: currentFrameHint,
                        components: pendingObserver.components
                    ),
                    traceRequestId: pendingObserver.traceRequestId
                ),
                observers: pendingObserver.observers
            )
        }

        pendingFrameObserversByRequestId.removeAll()
        observerRequestIdByWindowId.removeAll()
        return deliveries
    }

    func register(
        for request: AXFrameApplicationRequest,
        replacing existingObserverRequestId: AXFrameRequestId?,
        terminalObserver: AXFrameApplicationTerminalObserver?
    ) {
        if let existingObserverRequestId,
           var pendingObserver = pendingFrameObserversByRequestId[existingObserverRequestId],
           sameAXWindowIdentity(pendingObserver.expectedWindow, request.expectedWindow),
           pendingObserver.targetFrame.approximatelyEqual(
               to: request.frame,
               tolerance: FrameTolerance.frameWrite
           ) && pendingObserver.components == request.components
        {
            pendingFrameObserversByRequestId.removeValue(forKey: existingObserverRequestId)
            pendingObserver.windowId = request.windowId
            pendingObserver.targetFrame = request.frame
            pendingObserver.components = request.components
            pendingObserver.traceRequestId = request.traceRequestId
            if let terminalObserver {
                pendingObserver.observers.append(terminalObserver)
            }
            pendingFrameObserversByRequestId[request.requestId] = pendingObserver
            observerRequestIdByWindowId[request.windowId] = request.requestId
        } else if let terminalObserver {
            pendingFrameObserversByRequestId[request.requestId] = AXPendingFrameObserver(
                windowId: request.windowId,
                pid: request.pid,
                expectedWindow: request.expectedWindow,
                targetFrame: request.frame,
                currentFrameHint: request.currentFrameHint,
                components: request.components,
                observers: [terminalObserver],
                traceRequestId: request.traceRequestId
            )
            observerRequestIdByWindowId[request.windowId] = request.requestId
        }
    }

    func append(
        _ observer: @escaping AXFrameApplicationTerminalObserver,
        for windowId: Int,
        expectedWindow: AXWindowRef,
        targetFrame: CGRect,
        components: AXFrameComponents
    ) -> Bool {
        guard let requestId = observerRequestIdByWindowId[windowId],
              var pendingObserver = pendingFrameObserversByRequestId[requestId],
              sameAXWindowIdentity(pendingObserver.expectedWindow, expectedWindow),
              pendingObserver.components == components,
              pendingObserver.targetFrame.approximatelyEqual(to: targetFrame, tolerance: FrameTolerance.frameWrite)
        else {
            return false
        }

        pendingObserver.observers.append(observer)
        pendingFrameObserversByRequestId[requestId] = pendingObserver
        return true
    }

    func complete(with result: AXFrameApplyResult) -> [AXFrameTerminalDelivery] {
        guard let pendingObserver = pendingFrameObserversByRequestId.removeValue(forKey: result.requestId) else {
            return []
        }
        if observerRequestIdByWindowId[pendingObserver.windowId] == result.requestId {
            observerRequestIdByWindowId.removeValue(forKey: pendingObserver.windowId)
        }
        let deliveredResult = pendingObserver.windowId == result.windowId
            ? result
            : result.rekeyed(to: pendingObserver.windowId)
        return [
            AXFrameTerminalDelivery(
                result: deliveredResult,
                observers: pendingObserver.observers
            )
        ]
    }

    func cancel(for windowId: Int, currentFrameHint: CGRect?) -> [AXFrameTerminalDelivery] {
        guard let requestId = observerRequestIdByWindowId.removeValue(forKey: windowId),
              let pendingObserver = pendingFrameObserversByRequestId.removeValue(forKey: requestId)
        else {
            return []
        }
        return [
            AXFrameTerminalDelivery(
                result: AXFrameApplyResult(
                    requestId: requestId,
                    pid: pendingObserver.pid,
                    windowId: pendingObserver.windowId,
                    expectedWindow: pendingObserver.expectedWindow,
                    targetFrame: pendingObserver.targetFrame,
                    currentFrameHint: pendingObserver.currentFrameHint,
                    writeResult: .skipped(
                        targetFrame: pendingObserver.targetFrame,
                        currentFrameHint: currentFrameHint,
                        failureReason: .cancelled,
                        observedFrame: currentFrameHint,
                        components: pendingObserver.components
                    ),
                    traceRequestId: pendingObserver.traceRequestId
                ),
                observers: pendingObserver.observers
            )
        ]
    }
}

@MainActor
struct AXFramePreparation {
    struct Options {
        let isRetry: Bool
        let verify: Bool
        let terminalObserver: AXFrameApplicationTerminalObserver?
    }

    let target: AXFrameApplicationTarget
    let options: Options
    let cachedState: AXAppliedFrameState?
    let pendingWrite: AXPendingFrameWrite?
    let components: AXFrameComponents
    let verify: Bool
    let traceRequestId: UInt64 = 0

    init(
        target: AXFrameApplicationTarget,
        options: Options,
        cachedState: AXAppliedFrameState?,
        pendingWrite: AXPendingFrameWrite?
    ) {
        self.target = target
        self.options = options
        self.cachedState = cachedState
        self.pendingWrite = pendingWrite
        var components = target.components
        if let pendingWrite, sameAXWindowIdentity(pendingWrite.expectedWindow, target.expectedWindow) {
            components.formUnion(pendingWrite.components)
        }
        self.components = components
        verify = options.verify
            ||
            (pendingWrite
                .map { sameAXWindowIdentity($0.expectedWindow, target.expectedWindow) && $0.verify } == true)
    }

    var matchesPendingWrite: Bool {
        pendingWrite?.matches(target: target, components: components, verify: verify) == true
    }

    var matchesVerifiedFrame: Bool {
        guard let cachedState else { return false }
        return cachedState.matches(target: target.frame, components: components)
            && (!verify || cachedState.verifiedComponents.contains(components))
    }

    func matchesTerminalRefusal(_ failure: AXRecentFrameWriteFailure) -> Bool {
        failure.matchesTerminalRefusal(
            expectedWindow: target.expectedWindow,
            frame: target.frame,
            components: components
        )
    }

    func coalescedDecision(observers: AXFrameObserverRegistry) -> AXFrameEnqueueDecision? {
        if let terminalObserver = options.terminalObserver, !options.isRetry,
           !observers.append(
               terminalObserver,
               for: target.windowId,
               expectedWindow: target.expectedWindow,
               targetFrame: target.frame,
               components: components
           )
        {
            return nil
        }
        return AXFrameEnqueueDecision()
    }

    func coalescedRetryDecision(
        _ retry: AXFrameRetryRequest,
        observers: AXFrameObserverRegistry
    ) -> AXFrameEnqueueDecision? {
        guard pendingWrite == nil, retry.pid == target.pid,
              sameAXWindowIdentity(retry.expectedWindow, target.expectedWindow),
              retry.components == components, retry.widthPresetGeneration == target.widthPresetGeneration,
              retry.frame.approximatelyEqual(to: target.frame, tolerance: FrameTolerance.frameWrite)
        else { return nil }
        if let observer = options.terminalObserver {
            observers.register(
                for: request(id: retry.requestId),
                replacing: observers.requestId(for: target.windowId),
                terminalObserver: observer
            )
        }
        return AXFrameEnqueueDecision()
    }

    func refusedDecision(_ failure: AXRecentFrameWriteFailure, requestId: AXFrameRequestId) -> AXFrameEnqueueDecision {
        guard let terminalObserver = options.terminalObserver else { return AXFrameEnqueueDecision() }
        return AXFrameEnqueueDecision(deliveries: [AXFrameTerminalDelivery(
            result: AXFrameApplyResult.refusedFrameApplyResult(
                requestId: requestId, target: target, currentFrameHint: cachedState?.frame,
                refusal: failure, traceRequestId: traceRequestId
            ),
            observers: [terminalObserver]
        )])
    }

    func noOpDecision(requestId: AXFrameRequestId) -> AXFrameEnqueueDecision {
        guard let terminalObserver = options.terminalObserver, let cachedState else { return AXFrameEnqueueDecision() }
        return AXFrameEnqueueDecision(deliveries: [AXFrameTerminalDelivery(
            result: AXFrameApplyResult.successfulNoOpFrameApplyResult(
                requestId: requestId, target: target, observedFrame: cachedState.frame,
                components: components, traceRequestId: traceRequestId
            ),
            observers: [terminalObserver]
        )])
    }

    func request(id: AXFrameRequestId, canVerifyFirst: Bool = false) -> AXFrameApplicationRequest {
        AXFrameApplicationRequest(
            requestId: id,
            pid: target.pid,
            windowId: target.windowId,
            expectedWindow: target.expectedWindow,
            frame: target.frame,
            currentFrameHint: cachedState?.frame,
            components: components,
            verify: verify,
            verifyBeforeWrite: canVerifyFirst && pendingWrite == nil && components == .all
                && !target.restoresNativeFullscreen && target.widthPresetGeneration == .none
                && cachedState?.verifiedComponents == .size && cachedState?.frame == target.frame,
            traceRequestId: traceRequestId
        )
    }

    func recordPrepared(requestId: AXFrameRequestId) {}
}

struct AXFrameRekeyMap {
    private var rekeyedWindowIdsByPreviousId: [Int: Int] = [:]

    mutating func record(oldWindowId: Int, newWindowId: Int) {
        rekeyedWindowIdsByPreviousId[oldWindowId] = newWindowId
        let remappedWindowIds = rekeyedWindowIdsByPreviousId.compactMap { previousWindowId, mappedWindowId in
            mappedWindowId == oldWindowId ? previousWindowId : nil
        }
        for previousWindowId in remappedWindowIds {
            rekeyedWindowIdsByPreviousId[previousWindowId] = newWindowId
        }
    }

    mutating func removeAll() {
        rekeyedWindowIdsByPreviousId.removeAll()
    }

    func resolve(for windowId: Int) -> Int {
        var resolvedWindowId = windowId
        var visitedWindowIds: Set<Int> = []
        while let rekeyedWindowId = rekeyedWindowIdsByPreviousId[resolvedWindowId],
              visitedWindowIds.insert(resolvedWindowId).inserted
        {
            resolvedWindowId = rekeyedWindowId
        }
        return resolvedWindowId
    }

    mutating func clearSettled(to windowId: Int, hasUnsettledFrameState: (Int) -> Bool) {
        guard !rekeyedWindowIdsByPreviousId.isEmpty,
              !hasUnsettledFrameState(windowId),
              rekeyedWindowIdsByPreviousId.values.contains(windowId)
        else { return }
        rekeyedWindowIdsByPreviousId = rekeyedWindowIdsByPreviousId.filter { _, mappedWindowId in
            mappedWindowId != windowId
        }
    }

    mutating func pruneRemovedWindow(_ windowId: Int, hasUnsettledFrameState: (Int) -> Bool) {
        rekeyedWindowIdsByPreviousId = rekeyedWindowIdsByPreviousId.filter { previousWindowId, mappedWindowId in
            if mappedWindowId == windowId {
                return false
            }
            if previousWindowId == windowId {
                return hasUnsettledFrameState(mappedWindowId)
            }
            return true
        }
    }
}

@MainActor
final class AXFrameSettlement {
    let tokens: Set<WindowToken>
    var onChange: (() -> Void)?
    private var nextSubmission: UInt64 = 0
    private var pending: Set<UInt64> = []
    private(set) var failed = false
    private(set) var sealed = false

    var isSettled: Bool {
        sealed && pending.isEmpty
    }

    init(tokens: Set<WindowToken>) {
        self.tokens = tokens
    }

    func observe(_ target: AXFrameApplicationTarget) -> AXFrameApplicationTerminalObserver? {
        guard tokens.contains(WindowToken(pid: target.pid, windowId: target.windowId)) else { return nil }
        nextSubmission &+= 1
        let submission = nextSubmission
        pending.insert(submission)
        return { [weak self] result in
            guard let self, pending.remove(submission) != nil else { return }
            if !result.writeResult.isVerifiedSuccess { failed = true }
            onChange?()
        }
    }

    func reject(_ target: AXFrameApplicationTarget) {
        guard tokens.contains(WindowToken(pid: target.pid, windowId: target.windowId)) else { return }
        failed = true
        onChange?()
    }

    func seal() {
        sealed = true
        onChange?()
    }
}
