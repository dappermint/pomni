// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

extension AXManager {
    func applyFramesParallel(
        _ frames: [AXFrameApplicationTarget],
        terminalObserver: FrameApplicationTerminalObserver? = nil,
        verify: Bool = true,
        animationDisplay: CGDirectDisplayID? = nil
    ) {
        let writable = framesAllowedToWrite(frames)
        guard !writable.isEmpty else { return }
        applyWritableFramesParallel(
            writable,
            terminalObserver: terminalObserver,
            verify: verify,
            animationDisplay: animationDisplay
        )
    }

    func applyWritableFramesParallel(
        _ writable: [AXFrameApplicationTarget],
        terminalObserver: FrameApplicationTerminalObserver? = nil,
        verify: Bool,
        animationDisplay: CGDirectDisplayID? = nil
    ) {
        enqueueFrameApplications(
            writable,
            isRetry: false,
            verify: verify,
            terminalObserver: terminalObserver,
            animationDisplay: animationDisplay
        )
    }

    func applyClosingFrames(_ frames: [AXClosingFrameTarget]) {
        guard !frames.isEmpty else { return }
        var framesByPID: [pid_t: [AXClosingFrameTarget]] = [:]
        framesByPID.reserveCapacity(min(frames.count, 8))

        for frame in frames where !macOSHiddenAppPIDs.contains(frame.pid)
            && !isWindowNativeSuppressed(WindowToken(pid: frame.pid, windowId: frame.windowId))
        {
            framesByPID[frame.pid, default: []].append(frame)
        }

        for (pid, appFrames) in framesByPID {
            AppAXContextRegistry.contexts[pid]?.setClosingFramesBatch(appFrames)
        }
    }

    func applyParkFramesParallel(
        _ frames: [AXFrameApplicationTarget],
        afterFrameWritesOf windowIds: Set<Int> = [],
        movingViaSkyLight movableIds: Set<Int>? = nil
    ) {
        let writable = framesAllowedToWrite(frames)
        guard !writable.isEmpty else { return }
        let requests = parkLedger.prepareParkFrameApplications(
            writable,
            currentFrame: frameLedger.lastAppliedFrame
        )
        var waiting = false
        for id in windowIds where isAwaitingFrameWrite(id) {
            deferredParkAwaitedWindowIds.insert(id)
            waiting = true
        }
        guard waiting else {
            dispatchParkFrameApplications(requests)
            return
        }
        Self.appendDeferredParks(requests, movingViaSkyLight: movableIds, to: &deferredParkRequests)
        if deferredParkTimeout == nil {
            deferredParkTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                self?.releaseDeferredParkFrames(force: true)
            }
        }
    }

    private static func appendDeferredParks(
        _ requests: [AXFrameApplicationRequest],
        movingViaSkyLight movableIds: Set<Int>?,
        to pending: inout [(request: AXFrameApplicationRequest, moveViaSkyLight: Bool)]
    ) {
        pending.reserveCapacity(pending.count + requests.count)
        for request in requests {
            pending.append((request, movableIds?.contains(request.windowId) == true))
        }
    }

    func deferredParkDependencies(for tokens: Set<WindowToken>) -> Set<Int> {
        guard deferredParkRequests.contains(where: { item in
            let request = item.request
            return tokens.contains(WindowToken(pid: request.pid, windowId: request.windowId))
                && isCurrentPark(request)
        }) else { return [] }
        return deferredParkAwaitedWindowIds
    }

    private func isCurrentPark(_ request: borrowing AXFrameApplicationRequest) -> Bool {
        parkLedger.pendingParkFrameRequest(for: request.windowId)?.requestId == request.requestId
    }

    func hasDeferredPark(for windowId: Int) -> Bool {
        deferredParkRequests.contains { $0.request.windowId == windowId && isCurrentPark($0.request) }
    }

    func releaseDeferredParkFrames(force: Bool = false) {
        deferredParkAwaitedWindowIds = deferredParkAwaitedWindowIds.filter(isAwaitingFrameWrite)
        guard force || deferredParkAwaitedWindowIds.isEmpty else { return }
        var requests: [AXFrameApplicationRequest] = []
        var moves: [SkyLightPositionTarget] = []
        requests.reserveCapacity(deferredParkRequests.count)
        for (request, moveViaSkyLight) in deferredParkRequests where isCurrentPark(request) {
            requests.append(request)
            if moveViaSkyLight {
                moves.append(SkyLightPositionTarget(
                    token: WindowToken(pid: request.pid, windowId: request.windowId), frame: request.frame
                ))
            }
        }
        deferredParkRequests = []
        deferredParkAwaitedWindowIds = []
        deferredParkTimeout?.cancel()
        deferredParkTimeout = nil
        if !moves.isEmpty { applyPositionsViaSkyLight(moves, allowInactive: true, tracingPark: true) }
        dispatchParkFrameApplications(requests)
    }

    private func framesAllowedToWrite(
        _ frames: [AXFrameApplicationTarget]
    ) -> [AXFrameApplicationTarget] {
        guard needsFrameWriteFiltering
        else { return frames }
        return frames.filter {
            let allowed = isFrameAllowedToWrite($0)
            if !allowed { rejectInWorkspaceFrameSettlements($0) }
            return allowed
        }
    }

    private func isFrameAllowedToWrite(_ target: AXFrameApplicationTarget) -> Bool {
        !macOSHiddenAppPIDs.contains(target.pid)
            && !isWindowNativeSuppressed(WindowToken(pid: target.pid, windowId: target.windowId))
            && !excludeFrameWriteForNativeTitleBarDrag(
                pid: target.pid,
                windowId: target.windowId
            )
    }

    func handleParkFrameApplyResults(_ results: [AXFrameApplyResult]) {
        dispatchParkFrameApplications(parkLedger.processParkFrameApplyResults(results) { [weak self] result in
            self?.onParkFrameApplyFailed?(result)
        })
    }

    private func dispatchParkFrameApplications(_ requests: [AXFrameApplicationRequest]) {
        guard !requests.isEmpty else { return }
        var requestsByPID: [pid_t: [AXFrameApplicationRequest]] = [:]
        requestsByPID.reserveCapacity(min(requests.count, 8))
        for request in requests {
            requestsByPID[request.pid, default: []].append(request)
        }

        for (pid, appFrames) in requestsByPID {
            guard let context = AppAXContextRegistry.contexts[pid] else {
                handleParkFrameApplyResults(
                    appFrames.map {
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
                                failureReason: .contextUnavailable
                            ),
                            traceRequestId: $0.traceRequestId
                        )
                    }
                )
                continue
            }
            context.setParkFramesBatch(appFrames) { [weak self] results in
                self?.handleParkFrameApplyResults(results)
            }
        }
    }
}

struct AXFrameBatchOptions {
    let isRetry: Bool
    let verify: Bool
    let terminalObserver: AXFrameApplicationTerminalObserver?
    var animationDisplay: CGDirectDisplayID?
}

extension AXManager {
    func beginPIDBufferRuntimeCapture() {
        frameBatchBuffer.beginPIDBufferRuntimeCapture()
    }

    func endPIDBufferRuntimeCapture() {
        frameBatchBuffer.endPIDBufferRuntimeCapture()
    }

    func pidBufferRuntimeSnapshot() -> AXManagerPIDBufferRuntimeSnapshot {
        frameBatchBuffer.pidBufferRuntimeSnapshot()
    }

    func enqueueFrameApplications(
        _ frames: [AXFrameApplicationTarget],
        isRetry: Bool,
        verify: Bool = true,
        terminalObserver: FrameApplicationTerminalObserver? = nil,
        animationDisplay: CGDirectDisplayID? = nil
    ) {
        frameBatchBuffer.withBuffer(targetCount: frames.count) { framesByPid in
            enqueueFrameApplicationsUsingBuffer(
                frames,
                options: AXFrameBatchOptions(
                    isRetry: isRetry,
                    verify: verify,
                    terminalObserver: terminalObserver,
                    animationDisplay: animationDisplay
                ),
                framesByPid: &framesByPid
            )
        }
    }

    func rejectInWorkspaceFrameSettlements(_ target: AXFrameApplicationTarget) {
        for settlement in workspaceFrameSettlements {
            settlement.reject(target)
        }
    }

    private func workspaceFrameSettlementObserver(
        for target: AXFrameApplicationTarget,
        after observer: FrameApplicationTerminalObserver?
    ) -> FrameApplicationTerminalObserver? {
        let settlementObservers = workspaceFrameSettlements.compactMap { $0.observe(target) }
        guard !settlementObservers.isEmpty else { return observer }
        return { result in
            observer?(result)
            for settlementObserver in settlementObservers {
                settlementObserver(result)
            }
        }
    }

    private func enqueueFrameApplicationsUsingBuffer(
        _ frames: [AXFrameApplicationTarget],
        options: AXFrameBatchOptions,
        framesByPid: inout [pid_t: [AXFrameApplicationRequest]]
    ) {
        framesByPid.reserveCapacity(min(frames.count, 8))
        var deferredDeliveries: [AXFrameTerminalDelivery] = []

        for target in frames {
            let pid = target.pid
            let windowId = target.windowId
            if inactiveWorkspaceWindowIds.contains(windowId) {
                rejectInWorkspaceFrameSettlements(target)
                continue
            }
            let terminalObserver = options.isRetry
                ? options.terminalObserver
                : workspaceFrameSettlementObserver(for: target, after: options.terminalObserver)
            let decision = frameLedger.prepareFrameApplication(
                target,
                isRetry: options.isRetry,
                verify: options.verify,
                terminalObserver: terminalObserver,
                pendingRetry: pendingFrameRetry(for: windowId)
            )
            if decision.shouldCancelPendingRetry {
                cancelPendingFrameRetry(for: windowId)
            }
            if !decision.deliveries.isEmpty {
                deferredDeliveries.append(contentsOf: decision.deliveries)
            }
            guard let request = decision.request else { continue }
            if framesByPid[pid] == nil {
                framesByPid[pid] = []
                framesByPid[pid]?.reserveCapacity(8)
            }
            framesByPid[pid, default: []].append(request)
        }

        dispatchFrameApplications(framesByPid, animationDisplay: options.animationDisplay)

        for delivery in deferredDeliveries {
            delivery.deliver()
        }
    }

    private func dispatchFrameApplications(
        _ framesByPid: [pid_t: [AXFrameApplicationRequest]],
        animationDisplay: CGDirectDisplayID?
    ) {
        for (pid, appFrames) in framesByPid where !appFrames.isEmpty {
            guard let context = AppAXContextRegistry.contexts[pid] else {
                handleFrameApplyResults(
                    appFrames.map {
                        AXFrameApplyResult(
                            requestId: $0.requestId,
                            pid: pid,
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
                )
                continue
            }
            context.setFramesBatch(appFrames, animationDisplay: animationDisplay) { [weak self] results in
                self?.handleFrameApplyResults(results)
            }
        }
    }
}

extension AXManager {
    func handleFrameApplyResults(
        _ results: [AXFrameApplyResult],
        applyParkPosition: (SkyLightPositionTarget) -> SkyLight.TransactionSubmissionResult = {
            SkyLight.shared.batchMoveWindows(AXManager.windowServerPositions([$0]))
        }
    ) {
        let outcome = frameLedger.handleFrameApplyResults(results, onAcceptedSuccess: { [weak self] result in
            self?.handleAcceptedFrameApplySuccess(result)
        }, onDiscardedResult: { [weak self] result in
            self?.restoreParkAfterDiscardedWrite(result, applyPosition: applyParkPosition)
        })
        for retry in outcome.retries {
            scheduleFrameRetry(retry)
        }
        for delivery in outcome.deliveries {
            delivery.deliver()
        }
        for refusal in outcome.terminalRefusals {
            onTerminalFrameRefusal?(refusal)
        }
        for terminalFailure in outcome.terminalFailures {
            handleTerminalFrameApplyFailure(terminalFailure)
        }
        for result in outcome.stableSizeClamps {
            onStableSizeClamp?(result)
        }
        if !deferredParkRequests.isEmpty {
            releaseDeferredParkFrames()
        }
    }

    private func restoreParkAfterDiscardedWrite(
        _ result: AXFrameApplyResult,
        applyPosition: (SkyLightPositionTarget) -> SkyLight.TransactionSubmissionResult
    ) {
        guard result.didAttemptWrite,
              isWindowParked?(result.windowId) == true,
              !hasDeferredPark(for: result.windowId),
              let target = parkLedger.parkTarget(matching: result)
        else { return }
        let position = SkyLightPositionTarget(
            token: WindowToken(pid: target.pid, windowId: target.windowId),
            frame: target.frame
        )
        guard !positionsAllowedToWrite([position], allowInactive: true).isEmpty else { return }
        clearSkyLightLivePosition(for: target.windowId)
        parkLedger.markParkPending(target)
        let submission = applyPosition(position)
        if submission == .submitted {
            recordSkyLightMove(windowId: target.windowId, origin: target.frame.origin)
        }
        applyParkFramesParallel([target])
    }

    func handleAcceptedFrameApplySuccess(_ result: AXFrameApplyResult) {
        clearSkyLightLivePosition(for: result.windowId)
        if isWindowParked?(result.windowId) == true {
            parkLedger.markParkPending(
                for: result.windowId,
                pid: result.pid,
                target: nil,
                cancellationReason: "ordinary-write"
            )
        }
        onFrameApplySucceeded?(result)
    }

    func handleTerminalFrameApplyFailure(_ result: AXFrameApplyResult) {
        onFrameApplyTerminated?(result)
    }
}

enum AXFrameObservationDisposition {
    case pendingWrite
    case matchesOwnFrame
    case invalidatesAppliedFrame
    case external

    static func matches(_ observed: CGRect, _ expected: CGRect) -> Bool {
        observed.approximatelyEqual(to: expected, tolerance: FrameTolerance.frameWrite)
    }
}

extension AXManager {
    func forceApplyNextFrame(for windowId: Int) {
        frameLedger.forceApplyNextFrame(for: windowId)
    }

    func invalidateAppliedFrame(for windowId: Int) {
        frameLedger.invalidateAppliedFrame(for: windowId)
        clearSkyLightLivePosition(for: windowId)
    }

    func lastAppliedFrame(for windowId: Int) -> CGRect? {
        frameLedger.lastAppliedFrame(for: windowId)
    }

    func animationFrameComponents(for windowId: Int, targetFrame: CGRect) -> FrameMutationComponents {
        guard let trustedSize = frameLedger.trustedVerifiedSize(for: windowId),
              Self.frameSizesMatch(trustedSize, targetFrame.size)
        else {
            return .all
        }
        return .position
    }

    func animationFrameChange(_ change: LayoutFrameChange) -> LayoutFrameChange {
        let components = animationFrameComponents(for: change.token.windowId, targetFrame: change.frame)
        if components != .all {
            return change.writing(change.frame, components: components)
        }
        return enforcedSizeFrameChange(change)
    }

    func enforcedSizeFrameChange(_ change: LayoutFrameChange) -> LayoutFrameChange {
        guard !change.forceApply,
              let placement = frameLedger.enforcedSizePlacement(
                  for: change.token.windowId,
                  targetFrame: change.frame
              )
        else {
            return change
        }
        return change.writing(placement, components: .position)
    }

    private static func frameSizesMatch(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) < FrameTolerance.frameWrite
            && abs(lhs.height - rhs.height) < FrameTolerance.frameWrite
    }

    func recentFrameWriteFailure(for windowId: Int) -> AXFrameWriteFailureReason? {
        frameLedger.recentFrameWriteFailure(for: windowId)
    }

    func recentFrameWriteFailureComponents(for windowId: Int) -> AXFrameComponents? {
        frameLedger.recentFrameWriteFailureComponents(for: windowId)
    }

    func hasPendingFrameWrite(for windowId: Int) -> Bool {
        frameLedger.hasPendingFrameWrite(for: windowId)
    }

    func hasOutstandingFrameWrite(for token: WindowToken) -> Bool {
        hasLedgerFrameWrite(for: token.windowId) || AppAXContextRegistry.hasOutstandingFrameWrite(for: token)
    }

    @inline(__always)
    func hasLedgerFrameWrite(for windowId: Int) -> Bool {
        isAwaitingFrameWrite(windowId) || parkLedger.pendingParkWindowIds.contains(windowId)
    }

    func hasInFlightFrameWrite(for token: WindowToken) -> Bool {
        inFlightFrameWrite(for: token) != nil
    }

    func inFlightFrameWrite(for token: WindowToken) -> AppAXFrameWriteRequest? {
        AppAXContextRegistry.contexts[token.pid]?.frameDelivery.inFlightFrameWrite(for: token.windowId)
    }

    func pendingFrameWrite(for windowId: Int) -> CGRect? {
        frameLedger.pendingFrameWrite(for: windowId)
    }

    func stageFrameWrite(for target: AXFrameApplicationTarget) -> AXFrameApplicationRequest? {
        let request = frameLedger.prepareFrameApplication(
            target,
            isRetry: false,
            verify: true,
            terminalObserver: nil
        ).request
        return request
    }

    func shouldSuppressFrameChangeRelayout(for windowId: Int, observedFrame: CGRect?) -> Bool {
        frameLedger.shouldSuppressFrameChangeRelayout(for: windowId, observedFrame: observedFrame)
    }

    func frameObservationDisposition(for windowId: Int, observedFrame: CGRect) -> AXFrameObservationDisposition {
        frameLedger.frameObservationDisposition(for: windowId, observedFrame: observedFrame)
    }

    func confirmFrameWrite(for windowId: Int, frame: CGRect) {
        frameLedger.confirmFrameWrite(for: windowId, frame: frame)
        clearSkyLightLivePosition(for: windowId)
    }
}

extension AXManager {
    func isWindowNativeSuppressed(_ token: WindowToken) -> Bool {
        AppAXContextRegistry.nativeSuppressedWindowTokens.contains(token)
    }

    func setWindowNativeSuppressed(_ suppressed: Bool, token: WindowToken) {
        guard AppAXContextRegistry.setWindowNativeSuppressed(suppressed, token: token) else { return }
        clearSkyLightLivePosition(for: token.windowId)
        if suppressed {
            let deliveries = frameLedger.suppressFrameWrite(windowId: token.windowId)
            cancelPendingFrameRetry(for: token.windowId)
            parkLedger.cancelParkFrameJobs(
                [(pid: token.pid, windowId: token.windowId)],
                reason: "native-window-suppressed"
            )
            for delivery in deliveries {
                delivery.deliver()
            }
        } else {
            frameLedger.forceApplyNextFrame(for: token.windowId)
        }
    }

    func cancelPendingFrameJobs(_ entries: [(pid: pid_t, windowId: Int)], reason: String) {
        var deliveries: [AXFrameTerminalDelivery] = []
        var terminalFailures: [AXFrameApplyResult] = []
        for (pid, windowId) in AXFrameEntryGrouping.unique(entries) {
            AppAXContextRegistry.contexts[pid]?.cancelFrameJob(for: windowId)
            let cancellation = frameLedger.cancelFrameJob(pid: pid, windowId: windowId)
            let retryCancellation = cancelPendingFrameRetry(for: windowId)
            deliveries.append(contentsOf: cancellation.deliveries)
            if let terminalFailure = cancellation.terminalFailure ?? retryCancellation {
                terminalFailures.append(terminalFailure)
            }
        }
        for delivery in deliveries {
            delivery.deliver()
        }
        for terminalFailure in terminalFailures {
            handleTerminalFrameApplyFailure(terminalFailure)
        }
    }

    func suppressFrameWrites(_ entries: [(pid: pid_t, windowId: Int)]) {
        var deliveries: [AXFrameTerminalDelivery] = []
        let entries = AXFrameEntryGrouping.unique(entries)
        for (pid, windowIds) in groupedWindowIdsByPid(entries) {
            AppAXContextRegistry.contexts[pid]?.suppressFrameWrites(for: windowIds)
        }
        for (_, windowId) in entries {
            deliveries.append(contentsOf: frameLedger.suppressFrameWrite(windowId: windowId))
            cancelPendingFrameRetry(for: windowId)
            clearSkyLightLivePosition(for: windowId)
        }
        for delivery in deliveries {
            delivery.deliver()
        }
    }

    func unsuppressFrameWrites(_ entries: [(pid: pid_t, windowId: Int)]) {
        let entries = AXFrameEntryGrouping.unique(entries)
        parkLedger.cancelParkFrameJobs(entries, reason: "shown")
        for (pid, windowIds) in groupedWindowIdsByPid(entries) {
            AppAXContextRegistry.contexts[pid]?.unsuppressFrameWrites(for: windowIds)
        }
        for (_, windowId) in entries {
            clearSkyLightLivePosition(for: windowId)
        }
    }

    func setMacOSAppHidden(
        _ hidden: Bool,
        pid: pid_t,
        entries: [(pid: pid_t, windowId: Int)]
    ) {
        let entries = AXFrameEntryGrouping.unique(entries)
        let windowIds = entries.lazy.filter { $0.pid == pid }.map(\.windowId)
        if hidden {
            markAppHidden(pid)
            AppAXContextRegistry.setMacOSAppHidden(true, pid: pid, windowIds: Array(windowIds))
            var deliveries: [AXFrameTerminalDelivery] = []
            for (_, windowId) in entries {
                deliveries.append(contentsOf: frameLedger.suppressFrameWrite(windowId: windowId))
                cancelPendingFrameRetry(for: windowId)
                clearSkyLightLivePosition(for: windowId)
            }
            parkLedger.cancelParkFrameJobs(entries, reason: "app-hidden")
            for delivery in deliveries {
                delivery.deliver()
            }
        } else {
            markAppShown(pid)
            AppAXContextRegistry.setMacOSAppHidden(false, pid: pid, windowIds: Array(windowIds))
            for (_, windowId) in entries {
                clearSkyLightLivePosition(for: windowId)
            }
        }
    }

    private func groupedWindowIdsByPid(
        _ entries: [(pid: pid_t, windowId: Int)]
    ) -> [pid_t: [Int]] {
        var grouped: [pid_t: [Int]] = [:]
        for (pid, windowId) in entries {
            grouped[pid, default: []].append(windowId)
        }
        return grouped
    }

    @discardableResult
    func applyPositionsViaSkyLight(
        _ positions: [SkyLightPositionTarget],
        allowInactive: Bool = false,
        tracingPark: Bool = false
    ) -> SkyLight.TransactionSubmissionResult {
        let filtered = positionsAllowedToWrite(positions, allowInactive: allowInactive)
        let result: SkyLight.TransactionSubmissionResult = filtered.isEmpty
            ? .submitted : SkyLight.shared.batchMoveWindows(Self.windowServerPositions(filtered))
        return result
    }

    func positionsAllowedToWrite(
        _ positions: [SkyLightPositionTarget],
        allowInactive: Bool
    ) -> [SkyLightPositionTarget] {
        positions.filter {
            (allowInactive || !inactiveWorkspaceWindowIds.contains($0.token.windowId))
                && !macOSHiddenAppPIDs.contains($0.token.pid)
                && !isWindowNativeSuppressed($0.token)
                && !excludeFrameWriteForNativeTitleBarDrag(pid: $0.token.pid, windowId: $0.token.windowId)
        }
    }

    static func windowServerPositions(
        _ positions: [SkyLightPositionTarget]
    ) -> [(windowId: UInt32, origin: CGPoint)] {
        positions.map {
            (
                windowId: UInt32($0.token.windowId),
                origin: ScreenCoordinateSpace.toWindowServer(rect: $0.frame).origin
            )
        }
    }
}

extension AXManager {
    private static let systemUIBundleIds: Set<String> = [
        "com.apple.notificationcenterui",
        "com.apple.controlcenter",
        "com.apple.Spotlight"
    ]

    func windowsForApp(_ app: NSRunningApplication) async -> [AXWindowRef] {
        let pid = app.processIdentifier
        guard Self.shouldTrack(app, pid: pid) else { return [] }
        do {
            guard let context = try await AppAXContextRegistry.getOrCreate(app, pid: pid) else {
                return []
            }
            let windows = try await context.getWindowsAsync(timeoutSeconds: Self.perAppTimeout)
            return windows.map(\.axRef)
        } catch {
        }
        return []
    }

    func ensureContext(for app: NSRunningApplication, pid: pid_t) async -> Bool {
        guard Self.shouldTrack(app, pid: pid) else { return false }
        return (try? await AppAXContextRegistry.getOrCreate(app, pid: pid)) != nil
    }

    func requestPermission() -> Bool {
        if AccessibilityPermissionMonitor.shared.isGranted { return true }

        let options: NSDictionary = [axTrustedCheckOptionPrompt as NSString: true]
        _ = AXIsProcessTrustedWithOptions(options)

        return AccessibilityPermissionMonitor.shared.isGranted
    }

    static func shouldTrack(_ app: NSRunningApplication, pid: pid_t) -> Bool {
        guard !app.isTerminated, app.activationPolicy != .prohibited else { return false }
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return false }

        if let bundleId = app.bundleIdentifier, Self.systemUIBundleIds.contains(bundleId) {
            return false
        }

        return true
    }

    func hasContext(for pid: pid_t) -> Bool {
        AppAXContextRegistry.contexts[pid] != nil
    }
}

extension AXManager {
    func markParkPending(_ target: AXFrameApplicationTarget) {
        parkLedger.markParkPending(target)
    }

    func markParkPending(for windowId: Int, pid: pid_t) {
        parkLedger.markParkPending(for: windowId, pid: pid)
    }

    func clearParkPending(for windowId: Int, pid: pid_t, reason: String = "revealed") {
        parkLedger.clearParkPending(
            for: windowId,
            pid: pid,
            reason: reason
        )
    }

    func pendingParkFrameRequest(for windowId: Int) -> AXFrameApplicationRequest? {
        parkLedger
            .pendingParkFrameRequest(for: windowId)
    }

    func verifiedParkFrame(for windowId: Int) -> CGRect? {
        parkLedger.verifiedParkFrame(for: windowId)
    }

    func parkTargetFrame(for windowId: Int) -> CGRect? {
        parkLedger.parkTargetFrame(for: windowId)
    }

    func knownFrame(for windowId: Int) -> CGRect? {
        lastAppliedFrame(for: windowId) ?? parkTargetFrame(for: windowId)
    }

    func hasKnownFrame(for windowId: Int) -> Bool {
        lastAppliedFrame(for: windowId) != nil || parkLedger.hasParkTarget(for: windowId)
    }

    func processParkFrameApplyResults(_ results: [AXFrameApplyResult]) -> [AXFrameApplicationRequest] {
        parkLedger
            .processParkFrameApplyResults(results)
    }

    @discardableResult
    func cancelParkFrameJobs(
        _ entries: [(pid: pid_t, windowId: Int)],
        reason: String = "shown"
    ) -> Set<WindowToken> {
        parkLedger.cancelParkFrameJobs(
            entries,
            reason: reason
        )
    }
}

extension AXManager {
    func bindManagedWindows(_ entries: [WindowState]) {
        managedWindowBindings.bindManagedWindows(entries)
    }

    func reconcileManagedWindowBindings(_ entries: [WindowState], scopedPIDs: Set<pid_t>? = nil) {
        managedWindowBindings.reconcileManagedWindowBindings(entries, scopedPIDs: scopedPIDs)
    }

    func pendingManagedWindowBindingRetryPIDs(intersecting pids: Set<pid_t>) -> Set<pid_t> {
        managedWindowBindings.pendingManagedWindowBindingRetryPIDs(intersecting: pids)
    }

    nonisolated static func managedWindowBindingRetryDelay(afterFailure failure: Int) -> Duration? {
        switch failure {
        case 1: .milliseconds(100)
        case 2: .milliseconds(250)
        case 3: .milliseconds(500)
        default: nil
        }
    }

    static func managedWindowBindingPIDs(
        contextPIDs: Set<pid_t>,
        windowPIDs: Set<pid_t>,
        scopedPIDs: Set<pid_t>?
    ) -> Set<pid_t> {
        scopedPIDs ?? contextPIDs.union(windowPIDs)
    }
}

extension AXManager {
    func rebindWindowAsync(
        from oldWindow: AXManagedWindowIdentity,
        to newWindow: AXManagedWindowIdentity,
        timeoutSeconds: TimeInterval = 0.5
    ) async -> AXManagedWindowRebindAcknowledgement? {
        let destinationContext: AppAXContext
        if let existing = AppAXContextRegistry.contexts[newWindow.token.pid] {
            destinationContext = existing
        } else {
            guard let app = NSRunningApplication(processIdentifier: newWindow.token.pid),
                  !app.isTerminated,
                  let created = try? await AppAXContextRegistry.getOrCreate(app, pid: newWindow.token.pid)
            else {
                return nil
            }
            destinationContext = created
        }

        guard AppAXContextRegistry.contexts[newWindow.token.pid] === destinationContext else {
            return nil
        }
        let oldContext = AppAXContextRegistry.contexts[oldWindow.token.pid]
        let oldCallbackGeneration = oldContext?.callbackGeneration
        let binding: AppAXWindowRebindBinding?
        do {
            binding = try await destinationContext.rebindWindowAsync(
                oldWindowId: oldWindow.token.windowId,
                newWindow: newWindow.axRef,
                timeoutSeconds: timeoutSeconds
            )
        } catch {
            return nil
        }
        guard let binding else { return nil }
        return AXManagedWindowRebindAcknowledgement(
            oldPID: oldWindow.token.pid,
            oldContext: oldContext,
            oldCallbackGeneration: oldCallbackGeneration,
            destinationContext: destinationContext,
            destinationCallbackGeneration: destinationContext.callbackGeneration,
            destinationBinding: binding
        )
    }

    func rollbackWindowRebind(
        _ acknowledgement: AXManagedWindowRebindAcknowledgement,
        newWindow: AXManagedWindowIdentity
    ) {
        acknowledgement.destinationContext.rollbackWindowRebind(
            acknowledgement.destinationBinding,
            newWindow: newWindow.axRef
        )
    }

    func isCurrentWindowRebindAcknowledgement(
        _ acknowledgement: AXManagedWindowRebindAcknowledgement,
        from oldWindow: AXManagedWindowIdentity,
        to newWindow: AXManagedWindowIdentity
    ) -> Bool {
        guard acknowledgement.oldPID == oldWindow.token.pid,
              acknowledgement.destinationContext.pid == newWindow.token.pid,
              AppAXContextRegistry.contexts[newWindow.token.pid] === acknowledgement.destinationContext,
              acknowledgement.destinationContext.callbackGeneration
              == acknowledgement.destinationCallbackGeneration
        else {
            return false
        }
        guard oldWindow.token.pid != newWindow.token.pid else {
            return true
        }
        guard let oldContext = acknowledgement.oldContext else {
            return AppAXContextRegistry.contexts[oldWindow.token.pid] == nil
        }
        return AppAXContextRegistry.contexts[oldWindow.token.pid] === oldContext
            && oldContext.callbackGeneration == acknowledgement.oldCallbackGeneration
    }

    func finalizeWindowRebindContextState(
        from oldWindow: AXManagedWindowIdentity,
        to newWindow: AXManagedWindowIdentity,
        acknowledgement: AXManagedWindowRebindAcknowledgement?
    ) async -> Bool {
        if let acknowledgement {
            guard isCurrentWindowRebindAcknowledgement(
                acknowledgement,
                from: oldWindow,
                to: newWindow
            ) else {
                return false
            }
            guard (try? await acknowledgement.destinationContext.commitWindowRebindAsync(
                oldWindow: oldWindow.axRef,
                newWindow: newWindow.axRef,
                binding: acknowledgement.destinationBinding,
                retireOldWindowState: acknowledgement.oldContext === acknowledgement.destinationContext
            )) == true else {
                return false
            }
            guard isCurrentWindowRebindAcknowledgement(
                acknowledgement,
                from: oldWindow,
                to: newWindow
            ) else {
                return false
            }
            if acknowledgement.oldContext !== acknowledgement.destinationContext {
                if let oldContext = acknowledgement.oldContext,
                   (try? await oldContext.removeWindowStateAsync(
                       expectedWindow: oldWindow.axRef
                   )) == nil
                {
                    return false
                }
            }
            guard isCurrentWindowRebindAcknowledgement(
                acknowledgement,
                from: oldWindow,
                to: newWindow
            ) else {
                return false
            }
        }
        return true
    }

    @discardableResult
    func commitFrameApplicationStateForRebind(
        from oldWindow: AXManagedWindowIdentity,
        to newWindow: AXManagedWindowIdentity,
        acknowledgement: AXManagedWindowRebindAcknowledgement? = nil
    ) -> AXFrameApplicationTarget? {
        let oldWindowId = oldWindow.token.windowId
        let newWindowId = newWindow.token.windowId
        let parkState = parkLedger.rebindState(oldWindowId: oldWindowId, newWindowId: newWindowId)
        let parkFrame = parkState.frame
        let shouldReissuePark = parkState.isPending
            || isWindowParked?(oldWindowId) == true
            || isWindowParked?(newWindowId) == true
        parkLedger.cancelParkFrameJobs(
            [
                (pid: oldWindow.token.pid, windowId: oldWindowId),
                (pid: newWindow.token.pid, windowId: newWindowId)
            ],
            reason: "rekey"
        )
        prepareFrameContextsForRebind(from: oldWindowId, to: newWindowId, acknowledgement: acknowledgement)
        AppAXContextRegistry.rekeyNativeSuppressedWindow(from: oldWindow.token, to: newWindow.token)
        let isIncarnationReplacement = oldWindow.token.pid != newWindow.token.pid
            || oldWindowId == newWindowId
        let deliveries = resetFrameApplicationStateForRebind(
            oldWindowId: oldWindowId,
            newWindowId: newWindowId,
            isIncarnationReplacement: isIncarnationReplacement
        )
        for delivery in deliveries {
            delivery.deliver()
        }
        var retainedParkTarget: AXFrameApplicationTarget?
        if shouldReissuePark {
            parkLedger.markParkPending(for: newWindowId, pid: newWindow.token.pid)
            if let parkFrame {
                retainedParkTarget = AXFrameApplicationTarget(
                    pid: newWindow.token.pid,
                    window: newWindow.axRef,
                    frame: parkFrame
                )
            }
        }
        return retainedParkTarget
    }

    private func prepareFrameContextsForRebind(
        from oldWindowId: Int,
        to newWindowId: Int,
        acknowledgement: AXManagedWindowRebindAcknowledgement?
    ) {
        if let acknowledgement {
            if acknowledgement.oldContext === acknowledgement.destinationContext {
                acknowledgement.destinationContext.prepareWindowRebind(
                    from: oldWindowId,
                    to: newWindowId
                )
            } else {
                acknowledgement.oldContext?.prepareWindowRemoval(for: oldWindowId)
                acknowledgement.oldContext?.invalidateWindowIdentity()
                acknowledgement.destinationContext.prepareWindowRemoval(for: newWindowId)
                acknowledgement.destinationContext.invalidateWindowIdentity()
            }
        }
    }
}
