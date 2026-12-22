// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation
import QuartzCore

extension LayoutRefreshController {
    struct HideTarget {
        let entry: WindowState
        let monitor: Monitor
        let side: HideSide
    }

    private enum HideOperationResolution {
        case movable(WindowPositionPlan, hiddenState: HiddenState)
        case alreadyHidden(WindowPositionPlan, hiddenState: HiddenState)
        case unavailable
    }

    private func resolveHideOperation(
        for entry: WindowState,
        monitor: Monitor,
        side: HideSide,
        reason: HideReason,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext]? = nil,
        animationTick: Bool = false,
        trustsKnownFrames: Bool = false,
        preserveWorkspaceInactive: Bool = true,
        observedFrame: CGRect? = nil,
        observingParkBounds: ParkBoundsObservation? = nil
    ) -> HideOperationResolution {
        guard let controller else { return .unavailable }
        let preferredFrame = observedFrame
            ?? (animationTick ? controller.axManager.lastAppliedFrame(for: entry.windowId) : nil)
            ?? (trustsKnownFrames ? controller.axManager.knownFrame(for: entry.windowId) : nil)
        let liveFrame = preferredFrame == nil ? fastFrame(for: entry.token, axRef: entry.axRef) : nil
        var resolvedFrame = preferredFrame ?? liveFrame
            ?? controller.axManager.lastAppliedFrame(for: entry.windowId)
        if resolvedFrame == nil, !animationTick, let axRef = entry.axRef {
            resolvedFrame = try? AXWindowService.frame(axRef)
        }
        guard var frame = resolvedFrame else { return .unavailable }
        if animationTick, let liveOrigin = controller.axManager.skyLightLivePosition(for: entry.windowId) {
            frame.origin = liveOrigin
        }
        let hiddenState = updatedHiddenState(
            for: entry,
            frame: frame,
            monitor: monitor,
            policy: .init(side: side, reason: reason, preserveWorkspaceInactive: preserveWorkspaceInactive)
        )

        guard let origin = liveFrameHideOrigin(
            for: frame,
            monitor: monitor,
            side: side,
            reason: reason,
            hiddenPlacementMonitors: hiddenPlacementMonitors
        ) else {
            return .unavailable
        }

        let moveEpsilon: CGFloat = 0.01
        if abs(frame.origin.x - origin.x) < moveEpsilon,
           abs(frame.origin.y - origin.y) < moveEpsilon
        {
            if let observingParkBounds, let liveFrame, liveFrame.origin == origin {
                noteSettledParkBounds(
                    liveFrame,
                    for: entry,
                    observing: observingParkBounds,
                    controller: controller
                )
            }
            return .alreadyHidden(
                WindowPositionPlan(entry: entry, frame: CGRect(origin: origin, size: frame.size)),
                hiddenState: hiddenState
            )
        }
        return .movable(
            WindowPositionPlan(entry: entry, frame: CGRect(origin: origin, size: frame.size)),
            hiddenState: hiddenState
        )
    }

    private func updatedHiddenState(
        for entry: WindowState,
        frame: CGRect,
        monitor: Monitor,
        policy: HiddenStatePolicy
    ) -> HiddenState {
        guard let controller else {
            return HiddenState(
                proportionalPosition: .zero,
                referenceMonitorId: nil,
                reason: hiddenWindowReason(
                    for: policy,
                    existingState: nil
                )
            )
        }

        let existingState = controller.workspaceManager.hiddenState(for: entry.token)
        let proportionalPosition: CGPoint
        let referenceMonitorId: Monitor.ID?

        if let existingState {
            proportionalPosition = existingState.proportionalPosition
            referenceMonitorId = existingState.referenceMonitorId
        } else {
            let center = frame.center
            let referenceMonitor = center.monitorApproximation(in: controller.workspaceManager.monitors) ?? monitor
            proportionalPosition = self.proportionalPosition(topLeft: frame.topLeftCorner, in: referenceMonitor.frame)
            referenceMonitorId = referenceMonitor.id
        }

        return HiddenState(
            proportionalPosition: proportionalPosition,
            referenceMonitorId: referenceMonitorId,
            reason: hiddenWindowReason(
                for: policy,
                existingState: existingState
            )
        )
    }

    private func hiddenWindowReason(
        for policy: HiddenStatePolicy,
        existingState: HiddenState?
    ) -> HiddenReason {
        if policy.preserveWorkspaceInactive,
           existingState?.workspaceInactive == true,
           policy.reason == .layoutTransient
        {
            return .workspaceInactive
        }

        switch policy.reason {
        case .workspaceInactive:
            return .workspaceInactive
        case .layoutTransient:
            return .layoutTransient(policy.side)
        }
    }

    @discardableResult
    func hideWindow(
        _ entry: WindowState,
        monitor: Monitor,
        side: HideSide,
        reason: HideReason,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext]? = nil,
        observedFrame: CGRect? = nil
    ) -> Bool {
        guard let controller else { return false }
        if entry.target.hostedMetadata != nil {
            return hideHostedWindow(
                entry,
                monitor: monitor,
                side: side,
                reason: reason,
                preserveWorkspaceInactive: true
            )
        }
        let frameEntry = (pid: entry.pid, windowId: entry.windowId)
        switch resolveHideOperation(
            for: entry,
            monitor: monitor,
            side: side,
            reason: reason,
            hiddenPlacementMonitors: hiddenPlacementMonitors,
            observedFrame: observedFrame
        ) {
        case let .movable(plan, hiddenState):
            controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
            controller.axManager.cancelPendingFrameJobs([frameEntry], reason: "hide")
            controller.axManager.suppressFrameWrites([frameEntry])
            applyParkPositionPlans([plan], movablePlans: [plan], animationTick: false)
            return true
        case let .alreadyHidden(plan, hiddenState):
            controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
            controller.axManager.cancelPendingFrameJobs([frameEntry], reason: "hide")
            controller.axManager.suppressFrameWrites([frameEntry])
            applyParkPositionPlans([plan], movablePlans: [], animationTick: false)
            return true
        case .unavailable:
            controller.axManager.cancelPendingFrameJobs([frameEntry], reason: "hide-unavailable")
            controller.axManager.suppressFrameWrites([frameEntry])
            return false
        }
    }

    func applyLayoutTransientHides(
        _ hiddenEntries: [(entry: WindowState, side: HideSide)],
        monitor: Monitor,
        isAnimationTick: Bool,
        preserveWorkspaceInactive: Bool,
        afterFrameWritesOf awaitedWindowIds: Set<Int> = [],
        requiresNativePark: Bool = false,
        trustsKnownFrames: Bool = false,
        beforeParking: () -> Void = {}
    ) {
        guard !hiddenEntries.isEmpty, let controller else { return beforeParking() }
        applyHides(
            hiddenEntries.map { HideTarget(entry: $0.entry, monitor: monitor, side: $0.side) },
            reason: .layoutTransient,
            hiddenPlacementMonitors: controller.workspaceManager.monitors.map(HiddenPlacementMonitorContext.init),
            isAnimationTick: isAnimationTick,
            preserveWorkspaceInactive: preserveWorkspaceInactive,
            afterFrameWritesOf: awaitedWindowIds,
            requiresNativePark: requiresNativePark,
            trustsKnownFrames: trustsKnownFrames,
            beforeParking: beforeParking
        )
    }

    func applyHides(
        _ targets: [HideTarget],
        reason: HideReason,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext],
        isAnimationTick: Bool = false,
        preserveWorkspaceInactive: Bool = true,
        afterFrameWritesOf awaitedWindowIds: Set<Int> = [],
        requiresNativePark: Bool = false,
        trustsKnownFrames: Bool = false,
        beforeParking: () -> Void = {}
    ) {
        guard !targets.isEmpty, let controller else { return beforeParking() }
        let observationEpoch = isAnimationTick ? nil : primeHideFrames(
            for: targets, mayObserve: reason == .workspaceInactive, trustsKnownFrames: trustsKnownFrames,
            controller: controller
        )
        var hiddenJobs: [(pid: pid_t, windowId: Int)] = []
        hiddenJobs.reserveCapacity(targets.count)
        var parkPlans: [WindowPositionPlan] = []
        parkPlans.reserveCapacity(targets.count)
        var movableParkPlans: [WindowPositionPlan] = []
        movableParkPlans.reserveCapacity(targets.count)

        withTerminalHideBounds(for: targets, eligible: !isAnimationTick && !trustsKnownFrames) { bounds in
            for target in targets {
                let entry = target.entry
                if routeHostedHide(target, reason: reason, preserveInactive: preserveWorkspaceInactive) { continue }
                let observation = parkBoundsObservation(for: target, epoch: observationEpoch, controller: controller)
                hiddenJobs.append((entry.pid, entry.windowId))
                switch resolveHideOperation(
                    for: entry,
                    monitor: target.monitor, side: target.side,
                    reason: reason,
                    hiddenPlacementMonitors: hiddenPlacementMonitors,
                    animationTick: isAnimationTick,
                    trustsKnownFrames: trustsKnownFrames,
                    preserveWorkspaceInactive: preserveWorkspaceInactive,
                    observedFrame: parkFrame(entry.token, matching: observation, in: bounds, controller: controller),
                    observingParkBounds: observation
                ) {
                case let .movable(movePlan, hiddenState):
                    controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
                    parkPlans.append(movePlan)
                    movableParkPlans.append(movePlan)
                case let .alreadyHidden(plan, hiddenState):
                    controller.workspaceManager.setHiddenState(hiddenState, for: entry.token)
                    parkPlans.append(plan)
                case .unavailable:
                    break
                }
            }
        }

        if !hiddenJobs.isEmpty {
            controller.axManager.cancelPendingFrameJobs(hiddenJobs, reason: "hide-batch")
            controller.axManager.suppressFrameWrites(hiddenJobs)
        }
        beforeParking()
        guard !parkPlans.isEmpty else { return }
        applyParkPositionPlans(
            parkPlans, movablePlans: movableParkPlans,
            animationTick: isAnimationTick && !requiresNativePark, afterFrameWritesOf: awaitedWindowIds
        )
    }

    private func noteSettledParkBounds(
        _ frame: CGRect,
        for entry: borrowing WindowState,
        observing observation: ParkBoundsObservation,
        controller: borrowing WMController
    ) {
        guard let windowId = UInt32(exactly: entry.windowId),
              controller.axEventHandler.hasSuccessfulWindowSubscription(windowId),
              !Self.hasOutstandingFrameWrite(for: entry.token, axManager: controller.axManager)
        else { return }
        controller.axManager.parkLedger.noteObservedParkBounds(frame, entry: entry, observation: observation)
    }

    private func primeHideFrames(
        for targets: borrowing [HideTarget],
        mayObserve: Bool,
        trustsKnownFrames: Bool,
        controller: borrowing WMController
    ) -> ParkBoundsObservationEpoch? {
        let epoch = parkObservationEpoch(
            controller: controller, eligible: mayObserve && !trustsKnownFrames
        )
        primeFrames(for: targets) { target in
            if trustsKnownFrames { return controller.axManager.hasKnownFrame(for: target.entry.windowId) }
            guard let observation = parkBoundsObservation(for: target, epoch: epoch, controller: controller) else {
                return false
            }
            return parkFrame(target.entry.token, matching: observation, controller: controller) != nil
        }
        return epoch
    }

    @inline(__always)
    private func parkFrame(
        _ token: WindowToken,
        matching observation: ParkBoundsObservation?,
        in bounds: [UInt32: CGRect]? = nil,
        controller: borrowing WMController
    ) -> CGRect? {
        if let bounds, let id = UInt32(exactly: token.windowId), let frame = bounds[id] {
            return ScreenCoordinateSpace.toAppKit(rect: frame)
        }
        guard let observation else { return nil }
        let axManager = controller.axManager
        guard let frame = axManager.parkLedger.observedParkBounds(
                  for: token.windowId,
                  matching: observation
              ),
              !Self.hasOutstandingFrameWrite(for: token, axManager: axManager)
        else { return nil }
        return frame
    }

    @inline(__always)
    private static func hasOutstandingFrameWrite(for token: WindowToken, axManager: borrowing AXManager) -> Bool {
        axManager.hasLedgerFrameWrite(for: token.windowId) || hasOutstandingMailboxFrameWrite(for: token)
    }

    @inline(never)
    private static func hasOutstandingMailboxFrameWrite(for token: WindowToken) -> Bool {
        AppAXContextRegistry.hasOutstandingFrameWrite(for: token)
    }

    private func parkObservationEpoch(
        controller: borrowing WMController,
        eligible: Bool
    ) -> ParkBoundsObservationEpoch? {
        guard eligible,
              parkFrameRegistrationsAvailableForTesting ?? CGSEventObserver.shared.hasParkObservationRegistrations,
              !SkyLight.shared.isTransactionScopeActive,
              !controller.eventIntake.isDeliveringEvents,
              !controller.eventIntake.hasPendingEvents
        else { return nil }
        let handler = controller.axEventHandler
        guard let revision = handler.currentWindowSubscriptionRevision else { return nil }
        return ParkBoundsObservationEpoch(
            subscriptionRevision: revision,
            geometryRevision: handler.frameObservations.parkedWindowGeometryRevision
        )
    }

    private func parkBoundsObservation(
        for target: borrowing HideTarget,
        epoch: ParkBoundsObservationEpoch?,
        controller: borrowing WMController
    ) -> ParkBoundsObservation? {
        guard let epoch,
              target.entry.hiddenState?.workspaceInactive == true,
              target.entry.layoutReason == .standard,
              case .external = target.entry.target,
              !hasPendingRevealTransaction(for: target.entry.windowId),
              !controller.workspaceManager.isWindowSuppressedByMacOS(target.entry)
        else { return nil }
        return ParkBoundsObservation(
            admission: target.entry.admission,
            monitorId: target.monitor.id,
            side: target.side,
            epoch: epoch,
            appVisibilityGeneration: controller.workspaceManager.appVisibilityGeneration(for: target.entry.pid)
        )
    }

    private func routeHostedHide(
        _ target: HideTarget, reason: HideReason, preserveInactive: Bool
    ) -> Bool {
        guard target.entry.target.hostedMetadata != nil else { return false }
        _ = hideHostedWindow(
            target.entry,
            monitor: target.monitor,
            side: target.side,
            reason: reason,
            preserveWorkspaceInactive: preserveInactive
        )
        return true
    }

    private func hideHostedWindow(
        _ entry: WindowState, monitor: Monitor, side: HideSide, reason: HideReason,
        preserveWorkspaceInactive: Bool
    ) -> Bool {
        guard let controller, let frame = controller.hostedWindowManager.frame(for: entry.token) else { return false }
        let state = updatedHiddenState(
            for: entry, frame: frame, monitor: monitor,
            policy: .init(side: side, reason: reason, preserveWorkspaceInactive: preserveWorkspaceInactive)
        )
        controller.workspaceManager.setHiddenState(state, for: entry.token)
        return controller.hostedWindowManager.setHidden(true, for: entry.token)
    }

    func liveFrameHideOrigin(
        for frame: CGRect,
        monitor: Monitor,
        side: HideSide,
        reason: HideReason,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext]? = nil
    ) -> CGPoint? {
        guard let controller else { return nil }
        let orthogonalOrigin: CGFloat
        let requestedEdge: AxisHideEdge
        switch reason {
        case .workspaceInactive:
            orthogonalOrigin = frame.origin.y
            requestedEdge = AxisHideEdge(encodedHideSide: side)
        case .layoutTransient:
            switch controller.settings.monitors.effectiveOrientation(for: monitor) {
            case .horizontal:
                orthogonalOrigin = frame.origin.y
                requestedEdge = AxisHideEdge(encodedHideSide: side)
            case .vertical:
                orthogonalOrigin = min(
                    monitor.visibleFrame.midY - frame.height / 2,
                    monitor.visibleFrame.maxY - frame.height
                ).roundedToPhysicalPixel(scale: monitor.backingScale)
                requestedEdge = .minimum
            }
        }
        return HiddenWindowPlacementResolver(
            monitor: HiddenPlacementMonitorContext(monitor),
            monitors: hiddenPlacementMonitors
                ?? controller.workspaceManager.monitors.map(HiddenPlacementMonitorContext.init)
        ).placement(
            for: frame.size,
            requestedEdge: requestedEdge,
            orthogonalOrigin: orthogonalOrigin,
            baseReveal: Self.hiddenWindowEdgeRevealEpsilon,
            orientation: .horizontal
        ).origin
    }
}

extension LayoutRefreshController {
    private struct HiddenStatePolicy {
        let side: HideSide
        let reason: HideReason
        let preserveWorkspaceInactive: Bool
    }
}

@MainActor
extension LayoutRefreshController {
    func restoreNativeFullscreenAfterStructuralReplacement(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        appFullscreen: Bool
    ) {
        guard !appFullscreen,
              let workspaceManager = controller?.workspaceManager
        else {
            return
        }
        let trackedToken = workspaceManager.entry(for: newToken) == nil
            ? oldToken
            : newToken
        guard workspaceManager.nativeFullscreenRecord(for: trackedToken) != nil
            || workspaceManager.layoutReason(for: trackedToken) == .nativeFullscreen
        else {
            return
        }
        _ = workspaceManager.restoreNativeFullscreenRecord(for: trackedToken)
        markNativeFullscreenRestoredForFrameApply(trackedToken)
    }

    func exactNativeFullscreenRetirementKeys(
        scope: RescanScope,
        trackedEntries: [WindowState]
    ) -> Set<WindowToken> {
        guard case let .targeted(_, _, nativeSpaceWindowIdsByPID, _) = scope,
              let workspaceManager = controller?.workspaceManager
        else { return [] }
        return Set(
            trackedEntries.lazy
                .filter {
                    $0.layoutReason == .nativeFullscreen
                        && nativeSpaceWindowIdsByPID[$0.pid]?.contains($0.windowId) == true
                        && workspaceManager.spaceTopology.spaceForWindow($0.windowId) == nil
                }
                .map(\.token)
        )
    }

    func yieldToDeferredCreate(
        _ assessment: DeferredCreateAssessment,
        scope: RescanScope,
        capturedInventory: CapturedWindowServerInventory,
        seenKeys: inout Set<WindowToken>
    ) -> Bool {
        guard let controller,
              assessment.entry == nil,
              let windowId = UInt32(exactly: assessment.token.windowId),
              controller.axEventHandler.isCreatedWindowDeferred(windowId)
        else {
            return false
        }
        guard let mode = assessment.mode else {
            if !assessment.factsAreDeferred {
                controller.axEventHandler.recordDeferredReplacementAssessment(
                    windowId: windowId,
                    scope: scope
                )
            }
            return true
        }
        if let match = controller.axEventHandler.structuralReplacementMatch(
            token: assessment.token,
            candidate: .init(bundleId: assessment.bundleId, mode: mode, facts: assessment.facts),
            capturedInventory: capturedInventory
        ) {
            seenKeys.insert(match.token)
            controller.axEventHandler.protectDeferredReplacement(
                windowId: windowId,
                token: match.token,
                scope: scope
            )
        }
        controller.axEventHandler.recordDeferredReplacementAssessment(
            windowId: windowId,
            scope: scope
        )
        return true
    }

    func preserveHiddenWindowsDuringTargetedFullRescan(
        _ entries: [WindowState],
        eligibleKeys: Set<WindowToken>,
        windowServerInfoByWindowId: [Int: WindowServerInfo],
        seenKeys: inout Set<WindowToken>
    ) {
        guard let controller else { return }
        for entry in entries
            where eligibleKeys.contains(entry.token)
            && controller.workspaceManager.hiddenState(for: entry.token) != nil
            && !entry.observedState.isNativeWithdrawn
            && windowServerInfoByWindowId[entry.windowId]?.pid == entry.pid
        {
            seenKeys.insert(entry.token)
        }
    }

    func confirmedMissingEntriesDuringFullRescan(
        seenKeys: Set<WindowToken>,
        eligibleKeys: Set<WindowToken>?,
        nativeFullscreenRetirementKeys: Set<WindowToken> = [],
        permitsMissingRetirement: Bool
    ) -> [WindowState] {
        if permitsMissingRetirement {
            return confirmedMissingEntries(
                keys: seenKeys,
                eligibleKeys: eligibleKeys,
                nativeFullscreenRetirementKeys: nativeFullscreenRetirementKeys,
                requiredConsecutiveMisses: 2
            )
        }
        _ = confirmedMissingEntries(
            keys: seenKeys,
            eligibleKeys: [],
            nativeFullscreenRetirementKeys: [],
            requiredConsecutiveMisses: 2
        )
        return []
    }

    func confirmedMissingEntries(
        keys activeKeys: Set<WindowToken>,
        eligibleKeys: Set<WindowToken>? = nil,
        nativeFullscreenRetirementKeys: Set<WindowToken> = [],
        requiredConsecutiveMisses: Int = 1
    ) -> [WindowState] {
        guard let workspaceManager = controller?.workspaceManager else { return [] }
        let threshold = max(1, requiredConsecutiveMisses)
        let scopedEntries = if let eligibleKeys {
            eligibleKeys.compactMap { workspaceManager.entry(for: $0) }
        } else {
            workspaceManager.allEntries()
        }
        let knownEntries = scopedEntries.filter {
            $0.lifetimeAuthority == .axTopLevelInventory
                || nativeFullscreenRetirementKeys.contains($0.token)
        }

        for token in activeKeys {
            guard let handle = workspaceManager.handle(for: token) else { continue }
            layoutState.consecutiveMissCountByHandle.removeValue(forKey: handle)
        }

        var confirmedMissing: [WindowState] = []
        confirmedMissing.reserveCapacity(knownEntries.count)
        for entry in knownEntries where !activeKeys.contains(entry.token) {
            guard let handle = workspaceManager.handle(for: entry.token) else { continue }
            if (
                entry.layoutReason == .nativeFullscreen
                    && !nativeFullscreenRetirementKeys.contains(entry.token)
            )
                || workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId)
            {
                layoutState.consecutiveMissCountByHandle.removeValue(forKey: handle)
                continue
            }
            let misses = (layoutState.consecutiveMissCountByHandle[handle] ?? 0) + 1
            if misses >= threshold {
                confirmedMissing.append(entry)
                layoutState.consecutiveMissCountByHandle.removeValue(forKey: handle)
            } else {
                layoutState.consecutiveMissCountByHandle[handle] = misses
            }
        }

        let staleHandles = layoutState.consecutiveMissCountByHandle.keys.filter {
            workspaceManager.handle(for: $0.id) !== $0
        }
        for handle in staleHandles {
            layoutState.consecutiveMissCountByHandle.removeValue(forKey: handle)
        }

        return confirmedMissing.sorted {
            if $0.pid == $1.pid {
                return $0.windowId < $1.windowId
            }
            return $0.pid < $1.pid
        }
    }

    func resetMissingDetectionCounts() {
        layoutState.consecutiveMissCountByHandle.removeAll(keepingCapacity: true)
    }

    func recordWindowPresence(_ handle: WindowHandle) {
        layoutState.consecutiveMissCountByHandle.removeValue(forKey: handle)
    }

    func makeNiriRemovalSeeds(
        from payloads: [WindowRemovalPayload]
    ) -> [WorkspaceDescriptor.ID: NiriWindowRemovalSeed] {
        var seeds: [WorkspaceDescriptor.ID: NiriWindowRemovalSeed] = [:]
        for payload in payloads {
            do {
                let existing = seeds[payload.workspaceId]
                var removedNodeIds = existing?.removedNodeIds ?? []
                if let removedNodeId = payload.removedNodeId {
                    removedNodeIds.append(removedNodeId)
                }
                let mergedOldFrames = (existing?.oldFrames ?? [:])
                    .merging(payload.niriOldFrames) { current, _ in current }
                seeds[payload.workspaceId] = NiriWindowRemovalSeed(
                    removedNodeIds: removedNodeIds,
                    oldFrames: mergedOldFrames,
                    removedColumn: existing?.removedColumn == true || payload.removedNiriColumn
                )
            }
        }
        return seeds
    }

    static func shouldReadmitTrackedWindow(
        entry: WindowState,
        target: WindowReadmissionTarget,
        shouldPreservePreFullscreenState: Bool,
        appFullscreen: Bool
    ) -> Bool {
        shouldPreservePreFullscreenState
            || appFullscreen
            || entry.workspaceId != target.workspaceId
            || entry.mode != target.mode
            || entry.ruleEffects != target.ruleEffects
    }

    func observedWindowFrame(_ entry: WindowState) -> CGRect? {
        fastFrame(for: entry.token, axRef: entry.axRef)
    }

    func markNativeFullscreenRestoredForFrameApply(_ token: WindowToken) {
        nativeFullscreenRestoredFrameApplyTokens.insert(token)
    }

    func rekeyNativeFullscreenRestoredFrameApply(
        from oldToken: WindowToken,
        to newToken: WindowToken
    ) {
        guard nativeFullscreenRestoredFrameApplyTokens.remove(oldToken) != nil else { return }
        nativeFullscreenRestoredFrameApplyTokens.insert(newToken)
    }

    func consumeNativeFullscreenRestoredFrameApply(for token: WindowToken) -> Bool {
        nativeFullscreenRestoredFrameApplyTokens.remove(token) != nil
    }
}

@MainActor
extension LayoutRefreshController {
    struct WindowPositionPlan {
        let entry: WindowState
        let frame: CGRect
    }

    func repairWorkspaceInactivePark(for entry: WindowState, observedFrame: CGRect) {
        guard let controller,
              entry.layoutReason == .standard,
              let verifiedFrame = controller.axManager.verifiedParkFrame(for: entry.windowId),
              !observedFrame.approximatelyEqual(to: verifiedFrame, tolerance: FrameTolerance.frameWrite),
              let monitor = controller.workspaceManager.monitor(for: entry.workspaceId),
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id != entry.workspaceId
        else { return }

        controller.axManager.markParkPending(for: entry.windowId, pid: entry.pid)

        guard !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              !controller.axManager.macOSHiddenAppPIDs.contains(entry.pid),
              !controller.workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId)
        else { return }

        hideWindow(
            entry,
            monitor: monitor,
            side: preferredHideSide(for: monitor),
            reason: .workspaceInactive,
            observedFrame: observedFrame
        )
    }

    func repairLayoutTransientPark(after result: AXFrameApplyResult) {
        switch result.writeResult.failureReason {
        case nil,
             .verificationMismatch,
             .positionWriteFailed:
            break
        default:
            return
        }
        guard let controller,
              let observedFrame = result.writeResult.observedFrame,
              !observedFrame.size.isWithinFrameTolerance(of: result.targetFrame.size),
              let entry = controller.workspaceManager.entry(for: WindowToken(
                  pid: result.pid,
                  windowId: result.windowId
              )),
              let axRef = entry.axRef,
              sameAXWindowIdentity(axRef, result.expectedWindow),
              let side = entry.hiddenState?.offscreenSide
        else { return }
        repairLayoutTransientPark(for: entry, side: side, observedFrame: observedFrame)
    }

    func repairLayoutTransientPark(
        for entry: WindowState,
        side: HideSide,
        observedFrame: CGRect
    ) {
        guard let controller,
              entry.layoutReason == .standard,
              let parkFrame = controller.axManager.parkTargetFrame(for: entry.windowId),
              let monitor = controller.workspaceManager.monitor(for: entry.workspaceId),
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == entry.workspaceId,
              let parkOrigin = liveFrameHideOrigin(
                  for: observedFrame,
                  monitor: monitor,
                  side: side,
                  reason: .layoutTransient
              ),
              !observedFrame.size.isWithinFrameTolerance(of: parkFrame.size) || !observedFrame.approximatelyEqual(
                  to: CGRect(origin: parkOrigin, size: observedFrame.size),
                  tolerance: FrameTolerance.frameWrite
              ),
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              !controller.axManager.macOSHiddenAppPIDs.contains(entry.pid),
              !controller.workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId)
        else { return }

        hideWindow(
            entry,
            monitor: monitor,
            side: side,
            reason: .layoutTransient,
            observedFrame: observedFrame
        )
    }

    private func externalPositionPlans(_ plans: [WindowPositionPlan], hidingNative: Bool) -> [WindowPositionPlan] {
        guard let controller else { return [] }
        return plans.filter { plan in
            guard plan.entry.axRef != nil else {
                if !hidingNative { controller.hostedWindowManager.setFrame(plan.frame, for: plan.entry.token) }
                controller.hostedWindowManager.setHidden(hidingNative, for: plan.entry.token)
                return false
            }
            return !controller.workspaceManager.isWindowSuppressedByMacOS(plan.entry.token)
        }
    }

    @discardableResult
    func applyPositionPlans(
        _ plans: [WindowPositionPlan],
        deferringVisibleAXFor deferredTokens: Set<WindowToken> = []
    ) -> Set<WindowToken> {
        guard let controller, !plans.isEmpty else { return [] }
        let plans = externalPositionPlans(plans, hidingNative: false)
        guard !plans.isEmpty else { return [] }

        var requiresVisibleAXTokens = controller.axManager.cancelParkFrameJobs(
            plans.map { (pid: $0.entry.pid, windowId: $0.entry.windowId) },
            reason: "revealed"
        )
        controller.axManager.applyPositionsViaSkyLight(
            plans.map { SkyLightPositionTarget(token: $0.entry.token, frame: $0.frame) },
            allowInactive: true
        )
        let visibleFrames = plans.compactMap { plan -> AXFrameApplicationTarget? in
            guard let axRef = plan.entry.axRef, requiresVisibleAXTokens.contains(plan.entry.token) else { return nil }
            if deferredTokens.contains(plan.entry.token) {
                return nil
            }
            controller.axManager.markWindowActive(plan.entry.windowId)
            controller.axManager.forceApplyNextFrame(for: plan.entry.windowId)
            return .init(pid: plan.entry.pid, window: axRef, frame: plan.frame)
        }
        if !visibleFrames.isEmpty {
            controller.axManager.unsuppressFrameWrites(
                visibleFrames.map { (pid: $0.pid, windowId: $0.windowId) }
            )
            controller.axManager.applyFramesParallel(visibleFrames)
        }
        requiresVisibleAXTokens.formIntersection(deferredTokens)
        return requiresVisibleAXTokens
    }

    private func externalFrameTarget(for plan: borrowing WindowPositionPlan) -> AXFrameApplicationTarget? {
        guard let axRef = plan.entry.axRef else { return nil }
        return AXFrameApplicationTarget(pid: plan.entry.pid, window: axRef, frame: plan.frame)
    }

    private static func movableWindowIds(in targets: [SkyLightPositionTarget]) -> Set<Int> {
        var ids: Set<Int> = []
        ids.reserveCapacity(targets.count)
        for target in targets {
            ids.insert(target.token.windowId)
        }
        return ids
    }

    func applyParkPositionPlans(
        _ plans: [WindowPositionPlan],
        movablePlans: [WindowPositionPlan],
        animationTick: Bool,
        afterFrameWritesOf awaitedWindowIds: Set<Int> = []
    ) {
        guard let controller, !plans.isEmpty else { return }
        let plans = externalPositionPlans(plans, hidingNative: true)
        guard !plans.isEmpty else { return }
        let movableTargets = movablePlans.indices.compactMap { index -> SkyLightPositionTarget? in
            let token = movablePlans[index].entry.token
            guard !controller.workspaceManager.isWindowSuppressedByMacOS(token),
                  movablePlans[index].entry.axRef != nil else { return nil }
            return SkyLightPositionTarget(token: token, frame: movablePlans[index].frame)
        }

        if animationTick {
            for index in plans.indices {
                guard let axRef = plans[index].entry.axRef else { continue }
                controller.axManager.markParkPending(.init(
                    pid: plans[index].entry.pid,
                    window: axRef,
                    frame: plans[index].frame
                ))
            }
        } else {
            for target in movableTargets
                where controller.axManager.verifiedParkFrame(for: target.token.windowId) != nil
            {
                controller.axManager.markParkPending(for: target.token.windowId, pid: target.token.pid)
            }
        }

        let waitsForFrameWrites = awaitedWindowIds.contains(where: controller.axManager.isAwaitingFrameWrite)
        if !movableTargets.isEmpty, !waitsForFrameWrites {
            controller.axManager.applyPositionsViaSkyLight(movableTargets, allowInactive: true, tracingPark: true)
        }

        Self.recordParkIntents(plans, animationTick: animationTick, axManager: controller.axManager)
        if animationTick { return }

        controller.axManager.applyParkFramesParallel(
            plans.indices.compactMap { externalFrameTarget(for: plans[$0]) },
            afterFrameWritesOf: awaitedWindowIds,
            movingViaSkyLight: waitsForFrameWrites ? Self.movableWindowIds(in: movableTargets) : nil
        )
    }

    private static func recordParkIntents(_ plans: [WindowPositionPlan], animationTick: Bool, axManager: AXManager) {
        guard animationTick else { return }
        for index in plans.indices {
            let token = plans[index].entry.token
            let frame = plans[index].frame
            axManager.recordSkyLightMove(windowId: token.windowId, origin: frame.origin)
        }
    }
}
