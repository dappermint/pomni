// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Dispatch
import Foundation

typealias AXFrameRequestId = UInt64

typealias AXFrameComponents = FrameMutationComponents

func axFrameMatches(
    _ observed: CGRect,
    target: CGRect,
    components: AXFrameComponents,
    tolerance: CGFloat = FrameTolerance.frameWrite
) -> Bool {
    (!components.contains(.position)
        || (abs(observed.minX - target.minX) < tolerance
            && abs(observed.maxY - target.maxY) < tolerance))
        && (!components.contains(.size)
            || (abs(observed.width - target.width) < tolerance
                && abs(observed.height - target.height) < tolerance))
}

enum AXFrameWriteOrder {
    case positionWithMatchingSize
    case sizeThenPosition
    case positionThenSize
}

enum AXFrameWriteFailureReason: Equatable, Sendable {
    case valueCreationFailed
    case sizeWriteFailed(AXError)
    case positionWriteFailed(AXError)
    case staleElement
    case contextUnavailable
    case readbackFailed
    case verificationMismatch
    case cancelled
    case suppressed

    var traceDescription: String {
        switch self {
        case .valueCreationFailed:
            "valueCreationFailed"
        case let .sizeWriteFailed(error):
            "sizeWriteFailed(raw=\(error.rawValue))"
        case let .positionWriteFailed(error):
            "positionWriteFailed(raw=\(error.rawValue))"
        case .staleElement:
            "staleElement"
        case .contextUnavailable:
            "contextUnavailable"
        case .readbackFailed:
            "readbackFailed"
        case .verificationMismatch:
            "verificationMismatch"
        case .cancelled:
            "cancelled"
        case .suppressed:
            "suppressed"
        }
    }
}

struct AXFrameWriteResult: Equatable, Sendable {
    let observedFrame: CGRect?
    let writeOrder: AXFrameWriteOrder
    let sizeError: AXError
    let positionError: AXError
    let failureReason: AXFrameWriteFailureReason?
    let components: AXFrameComponents

    init(
        observedFrame: CGRect?,
        writeOrder: AXFrameWriteOrder,
        sizeError: AXError,
        positionError: AXError,
        failureReason: AXFrameWriteFailureReason?,
        components: AXFrameComponents = .all
    ) {
        self.observedFrame = observedFrame
        self.writeOrder = writeOrder
        self.sizeError = sizeError
        self.positionError = positionError
        self.failureReason = failureReason
        self.components = components
    }

    var isVerifiedSuccess: Bool {
        failureReason == nil
    }

    var shouldRetryAfterRefresh: Bool {
        failureReason == .staleElement
    }

    static func skipped(
        targetFrame: CGRect,
        currentFrameHint: CGRect?,
        failureReason: AXFrameWriteFailureReason,
        observedFrame: CGRect? = nil,
        components: AXFrameComponents = .all
    ) -> Self {
        Self(
            observedFrame: observedFrame,
            writeOrder: AXWindowService.frameWriteOrder(currentFrame: currentFrameHint, targetFrame: targetFrame),
            sizeError: .success,
            positionError: .success,
            failureReason: failureReason,
            components: components
        )
    }
}

struct AXFrameApplicationRequest: Equatable, Sendable {
    let requestId: AXFrameRequestId
    let pid: pid_t
    let windowId: Int
    let expectedWindow: AXWindowRef
    let frame: CGRect
    let currentFrameHint: CGRect?
    let components: AXFrameComponents
    var verify = true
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
        verify: Bool = true,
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
        self.verify = verify
        self.verifyBeforeWrite = verifyBeforeWrite
        self.traceRequestId = traceRequestId
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.requestId == rhs.requestId
            && lhs.pid == rhs.pid
            && lhs.windowId == rhs.windowId
            && sameAXWindowIdentity(lhs.expectedWindow, rhs.expectedWindow)
            && lhs.frame == rhs.frame
            && lhs.currentFrameHint == rhs.currentFrameHint
            && lhs.components == rhs.components
            && lhs.verify == rhs.verify
            && lhs.verifyBeforeWrite == rhs.verifyBeforeWrite
    }
}

struct AXFrameApplyResult: Equatable, Sendable {
    let requestId: AXFrameRequestId
    let pid: pid_t
    let windowId: Int
    let expectedWindow: AXWindowRef
    let targetFrame: CGRect
    let currentFrameHint: CGRect?
    let writeResult: AXFrameWriteResult
    let didAttemptWrite: Bool
    let traceRequestId: UInt64
    var widthPresetGeneration: WidthPresetGeneration

    init(
        requestId: AXFrameRequestId = 0,
        pid: pid_t,
        windowId: Int,
        expectedWindow: AXWindowRef,
        targetFrame: CGRect,
        currentFrameHint: CGRect?,
        writeResult: AXFrameWriteResult,
        didAttemptWrite: Bool = false,
        traceRequestId: UInt64 = 0,
        widthPresetGeneration: WidthPresetGeneration = .none
    ) {
        self.requestId = requestId
        self.pid = pid
        self.windowId = windowId
        self.expectedWindow = expectedWindow
        self.targetFrame = targetFrame
        self.currentFrameHint = currentFrameHint
        self.writeResult = writeResult
        self.didAttemptWrite = didAttemptWrite
        self.traceRequestId = traceRequestId
        self.widthPresetGeneration = widthPresetGeneration
    }

    var confirmedFrame: CGRect? {
        if let observedFrame = writeResult.observedFrame,
           axFrameMatches(observedFrame, target: targetFrame, components: writeResult.components)
        {
            return observedFrame
        }
        guard writeResult.isVerifiedSuccess else { return nil }
        return writeResult.observedFrame ?? targetFrame
    }

    func rekeyed(to windowId: Int) -> Self {
        Self(
            requestId: requestId,
            pid: pid,
            windowId: windowId,
            expectedWindow: AXWindowRef(
                element: expectedWindow.element,
                windowId: windowId
            ),
            targetFrame: targetFrame,
            currentFrameHint: currentFrameHint,
            writeResult: writeResult,
            didAttemptWrite: didAttemptWrite,
            traceRequestId: traceRequestId,
            widthPresetGeneration: widthPresetGeneration
        )
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.requestId == rhs.requestId
            && lhs.pid == rhs.pid
            && lhs.windowId == rhs.windowId
            && sameAXWindowIdentity(lhs.expectedWindow, rhs.expectedWindow)
            && lhs.targetFrame == rhs.targetFrame
            && lhs.currentFrameHint == rhs.currentFrameHint
            && lhs.writeResult == rhs.writeResult
            && lhs.didAttemptWrite == rhs.didAttemptWrite
            && lhs.widthPresetGeneration == rhs.widthPresetGeneration
    }
}

@MainActor
final class AXFrameApplicationLedger {
    private var appliedFrameStates = AXAppliedFrameHistory()
    private var pendingFrameWrites: [Int: AXPendingFrameWrite] = [:]
    private var recentFrameWriteFailures: [Int: AXRecentFrameWriteFailure] = [:]
    private var retryBudgetByWindowId: [Int: AXFrameRetryBudget] = [:]
    private(set) var forceApplyWindowIds: Set<Int> = []
    private var rekeyedWindowIds = AXFrameRekeyMap()
    private let observers = AXFrameObserverRegistry()
    private var nextFrameApplicationRequestId: AXFrameRequestId = 1

    func forceApplyNextFrame(for windowId: Int) {
        appliedFrameStates.clearReversion(for: windowId)
        forceApplyWindowIds.insert(windowId)
    }

    func invalidateAppliedFrame(for windowId: Int) {
        appliedFrameStates.removeValue(forKey: windowId)
        recentFrameWriteFailures[windowId]?.isTerminalRefusal = false
    }

    func invalidateAllAppliedFrames() {
        appliedFrameStates.removeAll(keepingCapacity: true)
    }

    func lastAppliedFrame(for windowId: Int) -> CGRect? {
        appliedFrameStates[windowId]?.frame
    }

    func trustedVerifiedSize(for windowId: Int) -> CGSize? {
        appliedFrameStates[windowId]?.verifiedSize
    }

    func enforcedSizePlacement(for windowId: Int, targetFrame: CGRect) -> CGRect? {
        guard let clamp = recentFrameWriteFailures[windowId]?.enforcedSizeClamp(for: targetFrame) else {
            return nil
        }
        return CGRect(
            x: targetFrame.minX,
            y: targetFrame.maxY - clamp.height,
            width: clamp.width,
            height: clamp.height
        )
    }

    func recentFrameWriteFailure(for windowId: Int) -> AXFrameWriteFailureReason? {
        recentFrameWriteFailures[windowId]?.reason
    }

    func hasTerminalRefusal(for windowId: Int) -> Bool {
        recentFrameWriteFailures[windowId]?.isTerminalRefusal == true
    }

    func recheckDisplayClamp(for token: WindowToken, window: AXWindowRef, minimum: CGSize, display: CGSize) {
        recentFrameWriteFailures[token.windowId]?.recheckDisplayClamp(token.pid, window, minimum, display)
    }

    func recentFrameWriteFailureComponents(for windowId: Int) -> AXFrameComponents? {
        recentFrameWriteFailures[windowId]?.components
    }

    func hasPendingFrameWrite(for windowId: Int) -> Bool {
        pendingFrameWrites.index(forKey: windowId) != nil
    }

    func hasPendingWidthRecheck(for windowId: Int, generation: WidthPresetGeneration) -> Bool {
        pendingFrameWrites[windowId]?.widthPresetGeneration == generation
    }

    func pendingFrameWrite(for windowId: Int) -> CGRect? {
        pendingFrameWrites[windowId]?.frame
    }

    func stateDump() -> String {
        let windowIds = Set(appliedFrameStates.keys)
            .union(pendingFrameWrites.keys)
            .union(recentFrameWriteFailures.keys)
            .union(retryBudgetByWindowId.keys)
        guard !windowIds.isEmpty else { return "none" }
        return windowIds.sorted()
            .map { windowId in
                var parts = ["win=\(windowId)"]
                appliedFrameStates[windowId]?.appendStateDescription(to: &parts)
                pendingFrameWrites[windowId]?.appendStateDescription(to: &parts)
                recentFrameWriteFailures[windowId]?.appendStateDescription(to: &parts)
                if let retry = retryBudgetByWindowId[windowId] { parts.append("retryBudget=\(retry.remaining)") }
                return parts.joined(separator: " ")
            }
            .joined(separator: "\n")
    }

    func shouldSuppressFrameChangeRelayout(for windowId: Int, observedFrame: CGRect?) -> Bool {
        if hasPendingFrameWrite(for: windowId) { return true }
        return appliedFrameStates.shouldSuppressRelayout(for: windowId, observedFrame: observedFrame)
    }

    func frameObservationDisposition(for windowId: Int, observedFrame: CGRect) -> AXFrameObservationDisposition {
        if let pending = pendingFrameWrites[windowId]?.frame {
            return AXFrameObservationDisposition.matches(observedFrame, pending) ? .matchesOwnFrame : .pendingWrite
        }
        return appliedFrameStates.disposition(for: windowId, observedFrame: observedFrame)
    }

    func rekeyWindowState(oldWindowId: Int, newWindowId: Int) {
        guard oldWindowId != newWindowId else { return }
        rekeyedWindowIds.record(oldWindowId: oldWindowId, newWindowId: newWindowId)

        appliedFrameStates.rekey(from: oldWindowId, to: newWindowId)

        if var pending = pendingFrameWrites.removeValue(forKey: oldWindowId) {
            pending.expectedWindow = AXWindowRef(
                element: pending.expectedWindow.element,
                windowId: newWindowId
            )
            pendingFrameWrites[newWindowId] = pending
        }

        if var failure = recentFrameWriteFailures.removeValue(forKey: oldWindowId) {
            failure.expectedWindow = AXWindowRef(
                element: failure.expectedWindow.element,
                windowId: newWindowId
            )
            recentFrameWriteFailures[newWindowId] = failure
        }

        if let retryBudget = retryBudgetByWindowId.removeValue(forKey: oldWindowId) {
            retryBudgetByWindowId[newWindowId] = retryBudget
        }

        if forceApplyWindowIds.remove(oldWindowId) != nil {
            forceApplyWindowIds.insert(newWindowId)
        }

        observers.rekey(oldWindowId: oldWindowId, newWindowId: newWindowId)
        clearSettledRekeyMappings(to: newWindowId)
    }

    func confirmFrameWrite(for windowId: Int, frame: CGRect) {
        appliedFrameStates.adopt(frame, for: windowId)
        recentFrameWriteFailures.removeValue(forKey: windowId)
        retryBudgetByWindowId.removeValue(forKey: windowId)
        clearSettledRekeyMappings(to: windowId)
    }

    func removeWindowState(windowId: Int) -> [AXFrameTerminalDelivery] {
        let deliveries = cancelObserver(for: windowId)
        appliedFrameStates.removeValue(forKey: windowId)
        pendingFrameWrites.removeValue(forKey: windowId)
        recentFrameWriteFailures.removeValue(forKey: windowId)
        retryBudgetByWindowId.removeValue(forKey: windowId)
        forceApplyWindowIds.remove(windowId)
        rekeyedWindowIds.pruneRemovedWindow(windowId, hasUnsettledFrameState: hasUnsettledFrameState)
        return deliveries
    }

    func cancelFrameJob(windowId: Int) -> [AXFrameTerminalDelivery] {
        cancelFrameJob(pid: nil, windowId: windowId).deliveries
    }

    func cancelFrameJob(pid: pid_t, windowId: Int) -> AXFrameJobCancellationOutcome {
        cancelFrameJob(pid: Optional(pid), windowId: windowId)
    }

    private func cancelFrameJob(pid: pid_t?, windowId: Int) -> AXFrameJobCancellationOutcome {
        appliedFrameStates.clearReversion(for: windowId)
        let pending = pendingFrameWrites[windowId]
        let currentFrameHint = appliedFrameStates[windowId]?.frame
        let deliveries = cancelObserver(for: windowId)
        let terminalFailure = pid.flatMap { pid in
            pending?.cancelledResult(pid: pid, windowId: windowId, currentFrameHint: currentFrameHint)
        }
        pendingFrameWrites.removeValue(forKey: windowId)
        recentFrameWriteFailures.removeValue(forKey: windowId)
        retryBudgetByWindowId.removeValue(forKey: windowId)
        forceApplyWindowIds.remove(windowId)
        clearSettledRekeyMappings(to: windowId)
        return AXFrameJobCancellationOutcome(
            deliveries: deliveries,
            terminalFailure: terminalFailure
        )
    }

    func suppressFrameWrite(windowId: Int) -> [AXFrameTerminalDelivery] {
        let deliveries = cancelObserver(for: windowId)
        appliedFrameStates.removeValue(forKey: windowId)
        pendingFrameWrites.removeValue(forKey: windowId)
        recentFrameWriteFailures.removeValue(forKey: windowId)
        retryBudgetByWindowId.removeValue(forKey: windowId)
        forceApplyWindowIds.remove(windowId)
        clearSettledRekeyMappings(to: windowId)
        return deliveries
    }

    func resolvedWindowId(for windowId: Int) -> Int {
        rekeyedWindowIds.resolve(for: windowId)
    }

    func cancelAllPendingFrameState() -> [AXFrameTerminalDelivery] {
        appliedFrameStates.clearAllReversions()
        let deliveries = observers.cancelAll { windowId in
            pendingFrameWrites[windowId]?.frame ?? appliedFrameStates[windowId]?.frame
        }
        pendingFrameWrites.removeAll()
        recentFrameWriteFailures.removeAll()
        retryBudgetByWindowId.removeAll()
        forceApplyWindowIds.removeAll()
        rekeyedWindowIds.removeAll()

        return deliveries
    }

    private func makeNextFrameApplicationRequestId() -> AXFrameRequestId {
        defer { nextFrameApplicationRequestId += 1 }
        return nextFrameApplicationRequestId
    }

    private func cancelObserver(for windowId: Int) -> [AXFrameTerminalDelivery] {
        observers.cancel(
            for: windowId,
            currentFrameHint: pendingFrameWrites[windowId]?.frame ?? appliedFrameStates[windowId]?.frame
        )
    }

    private func clearSettledRekeyMappings(to windowId: Int) {
        rekeyedWindowIds.clearSettled(to: windowId, hasUnsettledFrameState: hasUnsettledFrameState)
    }

    private func hasUnsettledFrameState(for windowId: Int) -> Bool {
        pendingFrameWrites[windowId] != nil
            || retryBudgetByWindowId[windowId] != nil
            || observers.requestId(for: windowId) != nil
    }
}

extension AXFrameApplicationLedger {
    func prepareFrameApplication(
        _ target: AXFrameApplicationTarget,
        isRetry: Bool,
        verify: Bool = true,
        terminalObserver: AXFrameApplicationTerminalObserver?,
        pendingRetry: AXFrameRetryRequest? = nil
    ) -> AXFrameEnqueueDecision {
        let preparation = AXFramePreparation(
            target: target,
            options: .init(
                isRetry: isRetry,
                verify: verify,
                terminalObserver: terminalObserver
            ),
            cachedState: appliedFrameStates.prepareTarget(target),
            pendingWrite: pendingFrameWrites[target.windowId]
        )
        if !isRetry, let pendingRetry,
           pendingRetry.delay > .zero || retryBudgetByWindowId[target.windowId]?.afterNativeFullscreen == true,
           let decision = preparation.coalescedRetryDecision(pendingRetry, observers: observers)
        {
            return decision
        }
        let shouldForceApply = forceApplyWindowIds.remove(target.windowId) != nil
        if !shouldForceApply, let decision = cachedEnqueueDecision(preparation) {
            return decision
        }
        let deliveries = !isRetry && observers.needsReplacement(
            for: target.windowId, expectedWindow: target.expectedWindow,
            targetFrame: target.frame, components: preparation.components
        ) ? cancelObserver(for: target.windowId) : []
        let existingObserverRequestId = observers.requestId(for: target.windowId)
        let canCheck = verify && !isRetry && !shouldForceApply && recentFrameWriteFailures[target.windowId] == nil
        let request = preparation.request(id: makeNextFrameApplicationRequestId(), canVerifyFirst: canCheck)
        publishPendingFrameWrite(request, preparation: preparation, shouldForceApply: shouldForceApply)
        observers.register(for: request, replacing: existingObserverRequestId, terminalObserver: terminalObserver)
        if !isRetry {
            retryBudgetByWindowId[target.windowId] = .init(afterNativeFullscreen: target.restoresNativeFullscreen)
        }
        preparation.recordPrepared(requestId: request.requestId)
        return AXFrameEnqueueDecision(request: request, deliveries: deliveries, shouldCancelPendingRetry: !isRetry)
    }

    private func cachedEnqueueDecision(_ preparation: AXFramePreparation) -> AXFrameEnqueueDecision? {
        if preparation.matchesPendingWrite {
            return preparation.coalescedDecision(observers: observers)
        }
        guard preparation.pendingWrite == nil else { return nil }
        let failure = recentFrameWriteFailures[preparation.target.windowId]
        if let failure, preparation.matchesTerminalRefusal(failure) {
            let requestId = preparation.options.terminalObserver == nil ? 0 : makeNextFrameApplicationRequestId()
            return preparation.refusedDecision(failure, requestId: requestId)
        }
        guard failure == nil, preparation.matchesVerifiedFrame else { return nil }
        let requestId = preparation.options.terminalObserver == nil ? 0 : makeNextFrameApplicationRequestId()
        return preparation.noOpDecision(requestId: requestId)
    }

    private func publishPendingFrameWrite(
        _ request: AXFrameApplicationRequest,
        preparation: borrowing AXFramePreparation,
        shouldForceApply: Bool
    ) {
        if let cachedState = preparation.cachedState, cachedState.convergedTargetFrame != nil {
            appliedFrameStates[request.windowId] = AXAppliedFrameState(
                frame: cachedState.frame,
                verifiedComponents: cachedState.verifiedComponents,
                target: nil
            )
        }
        pendingFrameWrites[request.windowId] = AXPendingFrameWrite(
            frame: request.frame,
            components: request.components,
            verify: request.verify,
            allowsPostConfirmationReversion: preparation.target.allowsPostConfirmationReversion,
            widthPresetGeneration: preparation.target.widthPresetGeneration,
            expectedWindow: request.expectedWindow,
            requestId: request.requestId,
            traceRequestId: request.traceRequestId
        )
        if !preparation.options.isRetry,
           recentFrameWriteFailures[request.windowId]?.retainsTerminalSizeRefusal(
               components: request.components,
               enforcedSizeTarget: shouldForceApply ? nil : request.frame
           ) != true
        {
            recentFrameWriteFailures.removeValue(forKey: request.windowId)
        }
    }

    func handleFrameApplyResults(
        _ results: [AXFrameApplyResult],
        onAcceptedSuccess: (AXFrameApplyResult) -> Void = { _ in },
        onDiscardedResult: (AXFrameApplyResult) -> Void = { _ in }
    ) -> AXFrameApplyOutcome {
        var outcome = AXFrameApplyOutcome()
        for result in results {
            let resolvedWindowId = rekeyedWindowIds.resolve(for: result.windowId)
            let resultResolvedThroughRekey = resolvedWindowId != result.windowId
            var resolvedResult = resultResolvedThroughRekey ? result.rekeyed(to: resolvedWindowId) : result
            guard let pending = pendingFrameWrites[resolvedWindowId], pending.matchesResult(resolvedResult) else {
                onDiscardedResult(result)
                continue
            }

            let allowsReversion =
                pendingFrameWrites.removeValue(forKey: resolvedWindowId)?.allowsPostConfirmationReversion == true
            resolvedResult.widthPresetGeneration = pending.widthPresetGeneration

            if let confirmedFrame = resolvedResult.confirmedFrame {
                settleConfirmedFrame(
                    resolvedResult,
                    confirmedFrame: confirmedFrame,
                    allowsReversion: allowsReversion && !resultResolvedThroughRekey,
                    outcome: &outcome,
                    onAcceptedSuccess: onAcceptedSuccess
                )
                continue
            }

            appliedFrameStates.clearReversion(for: resolvedWindowId)
            let priorFailure = recordFrameWriteFailure(resolvedResult)
            if prepareFrameRetry(
                after: resolvedResult,
                resultResolvedThroughRekey: resolvedWindowId != result.windowId,
                outcome: &outcome
            ) {
                continue
            }
            settleTerminalFrameResult(
                resolvedResult,
                priorFailure: priorFailure,
                outcome: &outcome,
                onAcceptedSuccess: onAcceptedSuccess
            )
        }
        return outcome
    }

    private func settleConfirmedFrame(
        _ result: AXFrameApplyResult,
        confirmedFrame: CGRect,
        allowsReversion: Bool,
        outcome: inout AXFrameApplyOutcome,
        onAcceptedSuccess: (AXFrameApplyResult) -> Void
    ) {
        let windowId = result.windowId
        appliedFrameStates.confirm(result, frame: confirmedFrame, allowsReversion: allowsReversion)
        let observedRefusedSize = recentFrameWriteFailures[windowId]?
            .observedFrameShowsRefusedSize(result) == true
        if observedRefusedSize || recentFrameWriteFailures[windowId]?.retainsTerminalSizeRefusal(
            components: result.writeResult.components
        ) != true {
            recentFrameWriteFailures.removeValue(forKey: windowId)
        }
        retryBudgetByWindowId.removeValue(forKey: windowId)
        onAcceptedSuccess(result)
        outcome.deliveries.append(contentsOf: observers.complete(with: result))
        clearSettledRekeyMappings(to: windowId)
    }

    private func recordFrameWriteFailure(_ result: AXFrameApplyResult) -> AXRecentFrameWriteFailure? {
        let windowId = result.windowId
        let priorFailure = recentFrameWriteFailures[windowId]
        if let failure = AXRecentFrameWriteFailure.recording(result, priorFailure: priorFailure) {
            recentFrameWriteFailures[windowId] = failure
        }
        return priorFailure
    }

    private func prepareFrameRetry(
        after result: AXFrameApplyResult,
        resultResolvedThroughRekey: Bool,
        outcome: inout AXFrameApplyOutcome
    ) -> Bool {
        let windowId = result.windowId
        guard result.shouldRetryFrameWrite(resultResolvedThroughRekey: resultResolvedThroughRekey),
              let delay = retryBudgetByWindowId[windowId]?.nextDelay(for: result.writeResult.failureReason)
        else { return false }
        forceApplyWindowIds.insert(windowId)

        outcome.retries.append(
            AXFrameRetryRequest(
                requestId: result.requestId,
                pid: result.pid,
                windowId: windowId,
                expectedWindow: result.expectedWindow,
                frame: result.targetFrame,
                currentFrameHint: result.currentFrameHint,
                components: result.writeResult.components,
                traceRequestId: result.traceRequestId,
                widthPresetGeneration: result.widthPresetGeneration,
                delay: delay
            )
        )
        return true
    }

    private func settleTerminalFrameResult(
        _ result: AXFrameApplyResult,
        priorFailure: AXRecentFrameWriteFailure?,
        outcome: inout AXFrameApplyOutcome,
        onAcceptedSuccess: (AXFrameApplyResult) -> Void
    ) {
        let windowId = result.windowId
        retryBudgetByWindowId.removeValue(forKey: windowId)
        let assessment = AXFrameFailureAssessment(result: result, priorFailure: priorFailure)
        if assessment.stableSizeClamp {
            outcome.stableSizeClamps.append(result)
        }
        if let observedFrame = assessment.convergedFrame {
            settleSizeConvergence(
                result,
                observedFrame: observedFrame,
                outcome: &outcome,
                onAcceptedSuccess: onAcceptedSuccess
            )
            return
        }
        if let refusal = assessment.terminalRefusal {
            recentFrameWriteFailures[windowId]?.isTerminalRefusal = true
            outcome.terminalRefusals.append(refusal)
        }
        let deliveries = observers.complete(with: result)
        outcome.deliveries.append(contentsOf: deliveries)
        outcome.terminalFailures.append(result)
        clearSettledRekeyMappings(to: windowId)
    }

    private func settleSizeConvergence(
        _ result: AXFrameApplyResult,
        observedFrame: CGRect,
        outcome: inout AXFrameApplyOutcome,
        onAcceptedSuccess: (AXFrameApplyResult) -> Void
    ) {
        let windowId = result.windowId
        appliedFrameStates[windowId] = AXAppliedFrameState(
            frame: observedFrame,
            verifiedComponents: .all,
            target: .converged(result.targetFrame)
        )
        let acceptedResult = AXFrameApplyResult.acceptedSizeConvergenceResult(
            result,
            observedFrame: observedFrame
        )
        recentFrameWriteFailures.removeValue(forKey: windowId)
        onAcceptedSuccess(acceptedResult)
        outcome.deliveries.append(
            contentsOf: observers.complete(with: acceptedResult)
        )
        clearSettledRekeyMappings(to: windowId)
    }
}

typealias AXFrameApplicationTerminalObserver = @MainActor (AXFrameApplyResult) -> Void

struct AXFrameTerminalDelivery {
    let result: AXFrameApplyResult
    let observers: [AXFrameApplicationTerminalObserver]

    @MainActor
    func deliver() {
        for observer in observers {
            observer(result)
        }
    }
}

struct AXFrameRetryBudget {
    var immediate = true
    var afterNativeFullscreen: Bool

    var remaining: Int {
        (immediate ? 1 : 0) + (afterNativeFullscreen ? 1 : 0)
    }

    mutating func nextDelay(for failure: AXFrameWriteFailureReason?) -> Duration? {
        if immediate {
            immediate = false
            return .zero
        }
        guard afterNativeFullscreen, case .sizeWriteFailed = failure else { return nil }
        afterNativeFullscreen = false
        return .milliseconds(500)
    }
}

struct AXFrameRetryRequest: Equatable, Sendable {
    let requestId: AXFrameRequestId
    let pid: pid_t
    let windowId: Int
    let expectedWindow: AXWindowRef
    let frame: CGRect
    let currentFrameHint: CGRect?
    let components: AXFrameComponents
    let traceRequestId: UInt64
    let widthPresetGeneration: WidthPresetGeneration
    let delay: Duration

    init(
        requestId: AXFrameRequestId,
        pid: pid_t,
        windowId: Int,
        expectedWindow: AXWindowRef,
        frame: CGRect,
        currentFrameHint: CGRect?,
        components: AXFrameComponents = .all,
        traceRequestId: UInt64 = 0,
        widthPresetGeneration: WidthPresetGeneration = .none,
        delay: Duration = .zero
    ) {
        self.requestId = requestId
        self.pid = pid
        self.windowId = windowId
        self.expectedWindow = expectedWindow
        self.frame = frame
        self.currentFrameHint = currentFrameHint
        self.components = components
        self.traceRequestId = traceRequestId
        self.widthPresetGeneration = widthPresetGeneration
        self.delay = delay
    }

    func applicationTarget(windowId: Int) -> AXFrameApplicationTarget {
        AXFrameApplicationTarget(
            pid: pid,
            window: AXWindowRef(element: expectedWindow.element, windowId: windowId),
            frame: frame,
            components: components,
            widthPresetGeneration: widthPresetGeneration
        )
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.requestId == rhs.requestId
            && lhs.pid == rhs.pid
            && lhs.windowId == rhs.windowId
            && sameAXWindowIdentity(lhs.expectedWindow, rhs.expectedWindow)
            && lhs.frame == rhs.frame
            && lhs.currentFrameHint == rhs.currentFrameHint
            && lhs.components == rhs.components
            && lhs.widthPresetGeneration == rhs.widthPresetGeneration
            && lhs.delay == rhs.delay
    }
}

struct AXFrameTerminalRefusal: Equatable {
    let pid: pid_t
    let windowId: Int
    let targetFrame: CGRect
    let observedFrame: CGRect
    let failureReason: AXFrameWriteFailureReason
    let requestId: AXFrameRequestId
    let traceRequestId: UInt64
    let rechecksObservedWidth: Bool

    init(
        pid: pid_t,
        windowId: Int,
        targetFrame: CGRect,
        observedFrame: CGRect,
        failureReason: AXFrameWriteFailureReason,
        requestId: AXFrameRequestId = 0,
        traceRequestId: UInt64 = 0,
        rechecksObservedWidth: Bool = false
    ) {
        self.pid = pid
        self.windowId = windowId
        self.targetFrame = targetFrame
        self.observedFrame = observedFrame
        self.failureReason = failureReason
        self.requestId = requestId
        self.traceRequestId = traceRequestId
        self.rechecksObservedWidth = rechecksObservedWidth
    }
}

struct AXFrameEnqueueDecision {
    var request: AXFrameApplicationRequest?
    var deliveries: [AXFrameTerminalDelivery] = []
    var shouldCancelPendingRetry = false
}

struct AXFrameApplyOutcome {
    var deliveries: [AXFrameTerminalDelivery] = []
    var retries: [AXFrameRetryRequest] = []
    var terminalRefusals: [AXFrameTerminalRefusal] = []
    var terminalFailures: [AXFrameApplyResult] = []
    var stableSizeClamps: [AXFrameApplyResult] = []
}

struct AXFrameJobCancellationOutcome {
    var deliveries: [AXFrameTerminalDelivery] = []
    var terminalFailure: AXFrameApplyResult?
}

struct AXFrameApplicationTarget: Sendable {
    let pid: pid_t
    let expectedWindow: AXWindowRef
    let frame: CGRect
    let components: AXFrameComponents
    let restoresNativeFullscreen: Bool
    let allowsPostConfirmationReversion: Bool
    let widthPresetGeneration: WidthPresetGeneration

    var windowId: Int {
        expectedWindow.windowId
    }

    init(
        pid: pid_t,
        window: AXWindowRef,
        frame: CGRect,
        components: AXFrameComponents = .all,
        restoresNativeFullscreen: Bool = false,
        allowsPostConfirmationReversion: Bool = false,
        widthPresetGeneration: WidthPresetGeneration = .none
    ) {
        self.pid = pid
        expectedWindow = window
        self.frame = frame
        self.components = components
        self.restoresNativeFullscreen = restoresNativeFullscreen
        self.allowsPostConfirmationReversion = allowsPostConfirmationReversion
        self.widthPresetGeneration = widthPresetGeneration
    }
}

struct AXClosingFrameTarget: Sendable {
    let animationId: UUID
    let pid: pid_t
    let expectedWindow: AXWindowRef
    let frame: CGRect
    let currentFrameHint: CGRect?

    var windowId: Int {
        expectedWindow.windowId
    }
}

struct SkyLightPositionTarget {
    let token: WindowToken
    let frame: CGRect
}

struct AXManagerPIDBufferRuntimeSnapshot: Equatable, Sendable {
    var currentSize = 0
    var highWater = 0
    var retainedCapacity = 0
}

extension AXFrameApplyResult {
    static func successfulNoOpFrameApplyResult(
        requestId: AXFrameRequestId,
        target: AXFrameApplicationTarget,
        observedFrame: CGRect,
        components: AXFrameComponents,
        traceRequestId: UInt64
    ) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: requestId,
            pid: target.pid,
            windowId: target.windowId,
            expectedWindow: target.expectedWindow,
            targetFrame: target.frame,
            currentFrameHint: observedFrame,
            writeResult: AXFrameWriteResult(
                observedFrame: observedFrame,
                writeOrder: AXWindowService.frameWriteOrder(
                    currentFrame: observedFrame,
                    targetFrame: target.frame
                ),
                sizeError: .success,
                positionError: .success,
                failureReason: nil,
                components: components
            ),
            traceRequestId: traceRequestId,
            widthPresetGeneration: target.widthPresetGeneration
        )
    }

    static func refusedFrameApplyResult(
        requestId: AXFrameRequestId,
        target: AXFrameApplicationTarget,
        currentFrameHint: CGRect?,
        refusal: AXRecentFrameWriteFailure,
        traceRequestId: UInt64
    ) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: requestId,
            pid: target.pid,
            windowId: target.windowId,
            expectedWindow: target.expectedWindow,
            targetFrame: target.frame,
            currentFrameHint: currentFrameHint,
            writeResult: .skipped(
                targetFrame: target.frame,
                currentFrameHint: currentFrameHint,
                failureReason: refusal.reason,
                observedFrame: refusal.observedFrame,
                components: refusal.components
            ),
            traceRequestId: traceRequestId,
            widthPresetGeneration: target.widthPresetGeneration
        )
    }

    static func acceptedSizeConvergenceResult(
        _ result: AXFrameApplyResult,
        observedFrame: CGRect
    ) -> AXFrameApplyResult {
        AXFrameApplyResult(
            requestId: result.requestId,
            pid: result.pid,
            windowId: result.windowId,
            expectedWindow: result.expectedWindow,
            targetFrame: result.targetFrame,
            currentFrameHint: result.currentFrameHint,
            writeResult: AXFrameWriteResult(
                observedFrame: observedFrame,
                writeOrder: result.writeResult.writeOrder,
                sizeError: result.writeResult.sizeError,
                positionError: result.writeResult.positionError,
                failureReason: nil,
                components: result.writeResult.components
            ),
            traceRequestId: result.traceRequestId,
            widthPresetGeneration: result.widthPresetGeneration
        )
    }

    func shouldRetryFrameWrite(
        resultResolvedThroughRekey: Bool
    ) -> Bool {
        guard let failureReason = writeResult.failureReason else { return false }
        switch failureReason {
        case .cancelled:
            return resultResolvedThroughRekey
        case .suppressed:
            return false
        default:
            return true
        }
    }
}

@MainActor
final class AXFrameBatchBuffer {
    private var framesByPidBuffer: [pid_t: [AXFrameApplicationRequest]] = [:]
    private var frameApplicationBufferInUse = false
    private var pidBufferMetricsActive = false
    private var pidBufferMetrics = AXManagerPIDBufferRuntimeSnapshot()

    func withBuffer(targetCount: Int, _ apply: (inout [pid_t: [AXFrameApplicationRequest]]) -> Void) {
        if frameApplicationBufferInUse {
            var framesByPid: [pid_t: [AXFrameApplicationRequest]] = [:]
            framesByPid.reserveCapacity(min(targetCount, 8))
            apply(&framesByPid)
            return
        }
        frameApplicationBufferInUse = true
        defer {
            recordPIDBufferRuntimeState()
            if framesByPidBuffer.count > 8 {
                framesByPidBuffer.removeAll(keepingCapacity: true)
            } else {
                var index = framesByPidBuffer.startIndex
                while index != framesByPidBuffer.endIndex {
                    framesByPidBuffer.values[index].removeAll(keepingCapacity: true)
                    framesByPidBuffer.formIndex(after: &index)
                }
            }
            recordPIDBufferRuntimeState()
            frameApplicationBufferInUse = false
        }
        apply(&framesByPidBuffer)
    }

    func clear() {
        framesByPidBuffer.removeAll(keepingCapacity: false)
        recordPIDBufferRuntimeState()
    }

    func beginPIDBufferRuntimeCapture() {
        pidBufferMetrics = AXManagerPIDBufferRuntimeSnapshot(
            currentSize: framesByPidBuffer.count,
            highWater: framesByPidBuffer.count,
            retainedCapacity: framesByPidBuffer.capacity
        )
        pidBufferMetricsActive = true
    }

    func endPIDBufferRuntimeCapture() {
        recordPIDBufferRuntimeState()
        pidBufferMetricsActive = false
    }

    func pidBufferRuntimeSnapshot() -> AXManagerPIDBufferRuntimeSnapshot {
        var snapshot = pidBufferMetrics
        snapshot.currentSize = framesByPidBuffer.count
        snapshot.highWater = max(snapshot.highWater, snapshot.currentSize)
        snapshot.retainedCapacity = framesByPidBuffer.capacity
        return snapshot
    }

    private func recordPIDBufferRuntimeState() {
        guard pidBufferMetricsActive else { return }
        pidBufferMetrics.currentSize = framesByPidBuffer.count
        pidBufferMetrics.highWater = max(pidBufferMetrics.highWater, framesByPidBuffer.count)
        pidBufferMetrics.retainedCapacity = framesByPidBuffer.capacity
    }
}

enum AXFrameEntryGrouping {
    static func unique(_ entries: [(pid: pid_t, windowId: Int)]) -> [(pid: pid_t, windowId: Int)] {
        var uniqueEntries: [(pid: pid_t, windowId: Int)] = []
        uniqueEntries.reserveCapacity(entries.count)
        var seen: Set<WindowToken> = []
        for entry in entries {
            let token = WindowToken(pid: entry.pid, windowId: entry.windowId)
            guard seen.insert(token).inserted else { continue }
            uniqueEntries.append(entry)
        }
        return uniqueEntries
    }
}

struct AXFrameFailureAssessment {
    var stableSizeClamp = false
    var convergedFrame: CGRect?
    var terminalRefusal: AXFrameTerminalRefusal?

    init(result: AXFrameApplyResult, priorFailure: AXRecentFrameWriteFailure?) {
        if let failureReason = result.writeResult.failureReason,
           priorFailure?.reason == failureReason,
           let observedFrame = result.writeResult.observedFrame
        {
            let stableSizeClamp = priorFailure?.isStableSizeClamp(
                result: result,
                observedFrame: observedFrame
            ) == true
            if stableSizeClamp,
               observedFrame.width >= result.targetFrame.width - FrameTolerance.frameWrite,
               observedFrame.height >= result.targetFrame.height - FrameTolerance.frameWrite,
               observedFrame.width > result.targetFrame.width + FrameTolerance.frameWrite
               || observedFrame.height > result.targetFrame.height + FrameTolerance.frameWrite
            {
                self.stableSizeClamp = true
            }
            if stableSizeClamp,
               priorFailure?.isWithinSizeConvergence(
                   target: result.targetFrame,
                   observedFrame: observedFrame
               ) == true
            {
                convergedFrame = observedFrame
                return
            }
            terminalRefusal = AXFrameTerminalRefusal(
                pid: result.pid,
                windowId: result.windowId,
                targetFrame: result.targetFrame,
                observedFrame: observedFrame,
                failureReason: failureReason,
                requestId: result.requestId,
                traceRequestId: result.traceRequestId,
                rechecksObservedWidth: result.widthPresetGeneration != .none
            )
        }
    }
}
