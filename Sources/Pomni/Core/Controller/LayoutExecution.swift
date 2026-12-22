// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

struct MonitorLayoutCacheEntry {
    struct Key: Equatable {
        let monitor: Monitor
        let scale: CGFloat
        let revision: UInt64
    }

    let key: Key
    let monitorRevision: UInt64
    let value: MonitorLayoutFrames
}

struct InnerGapCacheEntry {
    struct Key: Equatable {
        let monitor: Monitor
        let scale: CGFloat
        let revision: UInt64
        let runtimeGap: Double
    }

    let key: Key
    let monitorRevision: UInt64
    let value: CGFloat
}

@MainActor
final class LayoutDiffExecutor {
    struct FrameOnlyPreparation {
        let frameUpdates: [AXFrameApplicationTarget]
        let terminalRecoveryFrameUpdates: [AXFrameApplicationTarget]
        let onlyForwardNavigationSamples: Bool
    }

    private unowned let refreshController: LayoutRefreshController

    init(refreshController: LayoutRefreshController) {
        self.refreshController = refreshController
    }

    static func frameBackedLayoutTransientRestoreFrame(
        hiddenState: HiddenState,
        frameChange: CGRect?
    ) -> CGRect? {
        guard hiddenState.offscreenSide != nil else { return nil }
        return frameChange
    }

    func execute(_ plan: WorkspaceLayoutPlan, controller: WMController) {
        guard let monitor = resolveMonitor(from: plan.monitor, controller: controller) else { return }
        if Self.isFrameOnly(plan.diff) {
            executeFrameOnly(plan.diff, plan: plan, monitor: monitor, controller: controller)
            return
        }
        var application = LayoutVisibilityApplication(
            plan: plan, monitor: monitor, controller: controller, refreshController: refreshController
        )
        application.execute()
    }

    nonisolated static func isFrameOnly(_ diff: WorkspaceLayoutDiff) -> Bool {
        diff.visibilityChanges.isEmpty &&
            diff.restoreChanges.isEmpty &&
            diff.deferredHides.isEmpty
    }

    func prepareFrameOnlyUpdates(
        _ changes: [LayoutFrameChange],
        controller: WMController
    ) -> FrameOnlyPreparation {
        var frameUpdates: [AXFrameApplicationTarget] = []
        frameUpdates.reserveCapacity(changes.count)
        var terminalRecoveryFrameUpdates: [AXFrameApplicationTarget] = []
        var onlyForwardNavigationSamples = !changes.isEmpty

        for change in changes {
            if !change.isForwardNavigationSample { onlyForwardNavigationSamples = false }
            guard let (axRef, isNativeFullscreen) = controller.workspaceManager.withEntry(change.token, {
                      ($0.axRef, $0.layoutReason == .nativeFullscreen)
                  }),
                  !isNativeFullscreen
            else {
                continue
            }
            guard let axRef else {
                controller.hostedWindowManager.setFrame(
                    change.applicationFrame,
                    for: change.token,
                    components: change.components
                )
                continue
            }
            let forceNativeFullscreenRestoreApply = refreshController
                .consumeNativeFullscreenRestoredFrameApply(for: change.token)
            if change.forceApply || forceNativeFullscreenRestoreApply {
                onlyForwardNavigationSamples = false
                controller.axManager.forceApplyNextFrame(for: change.token.windowId)
            }
            let frameUpdate = AXFrameApplicationTarget(
                pid: change.token.pid,
                window: axRef,
                frame: change.applicationFrame,
                components: change.components,
                restoresNativeFullscreen: forceNativeFullscreenRestoreApply,
                allowsPostConfirmationReversion: change.allowsPostConfirmationReversion,
                widthPresetGeneration: change.widthPresetGeneration
            )
            if change.allowsTerminalRecovery {
                terminalRecoveryFrameUpdates.append(frameUpdate)
            } else {
                frameUpdates.append(frameUpdate)
            }
        }

        return FrameOnlyPreparation(
            frameUpdates: frameUpdates,
            terminalRecoveryFrameUpdates: terminalRecoveryFrameUpdates,
            onlyForwardNavigationSamples: onlyForwardNavigationSamples
        )
    }

    private func executeFrameOnly(
        _ diff: WorkspaceLayoutDiff,
        plan: WorkspaceLayoutPlan,
        monitor: Monitor,
        controller: WMController
    ) {
        let preparation = prepareFrameOnlyUpdates(diff.frameChanges, controller: controller)
        let refreshController = refreshController
        Self.applyFrameUpdates(
            preparation.frameUpdates,
            isAnimationTick: plan.isAnimationTick,
            onlyForwardNavigationSamples: preparation.onlyForwardNavigationSamples,
            isInteractiveResize: plan.isInteractiveResize,
            displayId: monitor.displayId,
            workspaceId: plan.workspaceId,
            refreshController: refreshController,
            controller: controller
        )
        refreshController.applyWorkspaceMonitorRelocationFrameUpdates(
            preparation.terminalRecoveryFrameUpdates,
            workspaceId: plan.workspaceId,
            monitorId: monitor.id,
            controller: controller
        )
    }

    static func applyFrameUpdates(
        _ frameUpdates: [AXFrameApplicationTarget],
        isAnimationTick: Bool,
        onlyForwardNavigationSamples: Bool = false,
        isInteractiveResize: Bool = false,
        displayId: CGDirectDisplayID? = nil,
        workspaceId: WorkspaceDescriptor.ID? = nil,
        refreshController: LayoutRefreshController? = nil,
        controller: WMController
    ) {
        guard !frameUpdates.isEmpty else { return }
        let axManager = controller.axManager
        var canSkipReadback = onlyForwardNavigationSamples
        if !isAnimationTick {
            for update in frameUpdates where axManager.skyLightLivePosition(for: update.windowId) != nil {
                axManager.forceApplyNextFrame(for: update.windowId)
                canSkipReadback = false
            }
        }
        guard isInteractiveResize else {
            let animationDisplay: CGDirectDisplayID?
            if let displayId, let refreshController {
                animationDisplay = refreshController.frameAnimationDisplay(
                    on: displayId, in: workspaceId, isAnimationTick: isAnimationTick
                )
            } else {
                animationDisplay = nil
            }
            let skipReadback = canSkipReadback && animationDisplay != nil && axManager.workspaceFrameSettlements.isEmpty
            axManager.applyFramesParallel(
                frameUpdates, verify: !isAnimationTick && !skipReadback, animationDisplay: animationDisplay
            )
            return
        }
        let moves = frameUpdates.filter { $0.components == .position }
        axManager.applyFramesParallel(moves, verify: false)
        axManager.applyFramesParallel(frameUpdates.filter { $0.components != .position })
    }

    private func resolveMonitor(
        from snapshot: LayoutMonitorSnapshot,
        controller: WMController
    ) -> Monitor? {
        if let monitor = controller.workspaceManager.monitor(byId: snapshot.monitorId) {
            return monitor
        }

        return controller.workspaceManager.monitors.first(where: { $0.displayId == snapshot.displayId })
    }
}

@MainActor
final class LayoutRefreshFrameContext {
    private var cache: [WindowToken: CGRect?] = [:]

    func fastFrame(for token: WindowToken, axRef: AXWindowRef) -> CGRect? {
        if let cached = cache[token] {
            return cached
        }
        let frame = AXWindowService.framePreferFast(axRef)
        cache[token] = .some(frame)
        return frame
    }

    func prime(
        _ targets: [LayoutRefreshController.HideTarget],
        skipping isKnown: (LayoutRefreshController.HideTarget) -> Bool,
        using readBounds: ([UInt32]) -> [UInt32: CGRect]
    ) {
        let windows = targets.compactMap { target -> (token: WindowToken, id: UInt32)? in
            guard target.entry.axRef != nil, cache[target.entry.token] == nil, !isKnown(target),
                  let id = UInt32(exactly: target.entry.windowId)
            else { return nil }
            return (target.entry.token, id)
        }
        guard windows.count > 1 else { return }
        let bounds = readBounds(windows.map(\.id))
        for window in windows {
            guard let frame = bounds[window.id] else { continue }
            cache[window.token] = .some(ScreenCoordinateSpace.toAppKit(rect: frame))
        }
    }
}

struct LayoutRefreshState {
    struct ClosingAnimation {
        let pid: pid_t
        let windowId: Int
        let axRef: AXWindowRef
        let fromFrame: CGRect
        let displacement: CGPoint
        let animation: SpringAnimation

        func progress(at time: TimeInterval) -> Double {
            animation.value(at: time)
        }

        func isComplete(at time: TimeInterval) -> Bool {
            animation.isComplete(at: time)
        }

        func currentFrame(at time: TimeInterval) -> CGRect {
            let clamped = min(max(progress(at: time), 0), 1)
            let offset = CGPoint(
                x: displacement.x * CGFloat(clamped),
                y: displacement.y * CGFloat(clamped)
            )
            return fromFrame.offsetBy(dx: offset.x, dy: offset.y)
        }
    }

    var activeRefreshTask: Task<Void, Never>?
    var activeRefresh: LayoutRefreshController.ScheduledRefresh?
    var pendingRefresh: LayoutRefreshController.ScheduledRefresh?
    var isRefreshSuspendedForLockScreen = false
    var isAwaitingPostUnlockTopologySample = false
    var isImmediateLayoutInProgress: Bool = false
    var isIncrementalRefreshInProgress: Bool = false
    var activeFullEnumerationCount: Int = 0
    var displayLinksByDisplay: [CGDirectDisplayID: CADisplayLink] = [:]
    var modifierResizeDisplayId: CGDirectDisplayID?
    var lastTickTimestampByDisplay: [CGDirectDisplayID: CFTimeInterval] = [:]
    var lastParkAuditTime: CFTimeInterval = 0
    var trailingAuditTask: Task<Void, Never>?
    var refreshRateByDisplay: [CGDirectDisplayID: Double] = [:]
    var backingScaleByDisplay: [CGDirectDisplayID: CGFloat]?
    var closingAnimationsByDisplay: [CGDirectDisplayID: [Int: ClosingAnimation]] = [:]
    var screenChangeObserver: NSObjectProtocol?
    var hasCompletedInitialRefresh: Bool = false
    var didExecuteEffectPlan: Bool = false
    var refreshGeneration: UInt64 = 0
    var pendingDebounceTask: Task<Void, Never>?
    var missingConfirmationTask: Task<Void, Never>?
    var pendingMissingConfirmationScope: RescanScope?
    var consecutiveMissCountByHandle: [WindowHandle: Int] = [:]
    var inventoryStabilityBarrierActive = false
    var inventoryStabilityHoldFullRescans = false
    var inventoryStabilityHeldFullRescan: LayoutRefreshController.ScheduledRefresh?
}

@MainActor
struct LayoutVisibilityApplication {
    private let plan: WorkspaceLayoutPlan
    private let monitor: Monitor
    private let controller: WMController
    private let refreshController: LayoutRefreshController
    private let diff: WorkspaceLayoutDiff

    private var resolvedEntries: [WindowToken: WindowState] = [:]
    private var hiddenEntries: [(entry: WindowState, side: HideSide)] = []
    private var hiddenTokens: Set<WindowToken> = []
    private var shownEntries: [(entry: WindowState, hiddenState: HiddenState?)] = []
    private var restoreEntries: [(entry: WindowState, hiddenState: HiddenState)] = []
    private var restoreTokens: Set<WindowToken> = []
    private var frameChangeByToken: [WindowToken: CGRect] = [:]
    private var pendingRevealTransactionIdsByToken: [WindowToken: UInt64] = [:]
    private var blockedRevealTokens: Set<WindowToken> = []

    private var deferredVisibleAXTokens: Set<WindowToken> = []
    private var frameUpdates: [AXFrameApplicationTarget] = []
    private var terminalRecoveryFrameUpdates: [AXFrameApplicationTarget] = []
    private var revealFrameUpdates: [(target: AXFrameApplicationTarget, transactionId: UInt64)] = []
    private var deferredRevealFrameUpdates: [DeferredRevealFrameUpdate] = []
    private struct DeferredRevealFrameUpdate {
        let pid: pid_t
        let windowId: Int
        let frame: CGRect
        let token: WindowToken
    }

    init(
        plan: WorkspaceLayoutPlan,
        monitor: Monitor,
        controller: WMController,
        refreshController: LayoutRefreshController
    ) {
        self.plan = plan
        diff = plan.diff
        self.monitor = monitor
        self.controller = controller
        self.refreshController = refreshController
    }

    mutating func execute() {
        prepareVisibility()
        prepareRestores()
        beginReveals()
        guard let incoming = incomingColumnWindowIds() else {
            applyHiddenEntries()
            applyVisibleEntries()
            return
        }
        refreshController.applyLayoutTransientHides(
            hiddenEntries, monitor: monitor, isAnimationTick: false, preserveWorkspaceInactive: false,
            afterFrameWritesOf: incoming
        ) {
            applyVisibleEntries()
        }
    }

    private mutating func applyVisibleEntries() {
        restoreHiddenEntries()
        clearShownHiddenStates()
        unsuppressVisibleWindows()
        prepareFrames()
        applyFrames()
    }

    private func incomingColumnWindowIds() -> Set<Int>? {
        guard !hiddenEntries.isEmpty, plan.isActiveWorkspace,
              !plan.isAnimationTick, !plan.isSlideInFlight, !plan.isInteractiveResize, !plan.isInteractiveMove,
              diff.parksFullWidthNeighbors || !restoreEntries.isEmpty || !controller.axManager.deferredParkRequests
                  .isEmpty,
              controller.isNiriStrip(plan.workspaceId) else { return nil }
        var incoming = controller.axManager.deferredParkDependencies(for: hiddenTokens)
        if diff.parksFullWidthNeighbors {
            for (token, frame) in frameChangeByToken
                where !hiddenTokens.contains(token) && frame.intersects(plan.monitor.workingFrame)
            {
                incoming.insert(token.windowId)
            }
        }
        for (entry, hidden) in restoreEntries
            where hidden.offscreenSide != nil && entry.axRef != nil && frameChangeByToken[entry.token] != nil
        {
            incoming.insert(entry.windowId)
        }
        return incoming.isEmpty ? nil : incoming
    }

    private func applyHiddenEntries() {
        refreshController.applyLayoutTransientHides(
            hiddenEntries, monitor: monitor, isAnimationTick: plan.isAnimationTick,
            preserveWorkspaceInactive: !plan.isActiveWorkspace,
            trustsKnownFrames: plan.isSlideInFlight
        )
    }

    private mutating func prepareVisibility() {
        for change in diff.frameChanges {
            frameChangeByToken[change.token] = change.applicationFrame
        }

        for change in diff.visibilityChanges {
            switch change {
            case let .show(token):
                guard let entry = resolveEntry(for: token) else { continue }
                guard entry.layoutReason != .nativeFullscreen else { continue }
                shownEntries.append((entry, controller.workspaceManager.hiddenState(for: token)))
            case let .hide(token, side):
                hiddenTokens.insert(token)
                guard let entry = resolveEntry(for: token) else { continue }
                guard entry.layoutReason != .nativeFullscreen else { continue }
                hiddenEntries.append((entry, side))
            }
        }

        for change in diff.deferredHides {
            hiddenTokens.insert(change.token)
        }
    }

    private mutating func prepareRestores() {
        for restoreChange in diff.restoreChanges where !hiddenTokens.contains(restoreChange.token) {
            guard restoreTokens.insert(restoreChange.token).inserted,
                  let entry = resolveEntry(for: restoreChange.token)
            else {
                continue
            }
            guard entry.layoutReason != .nativeFullscreen else { continue }
            restoreEntries.append((entry, restoreChange.hiddenState))
        }

        for (entry, hiddenState) in shownEntries
            where !hiddenTokens.contains(entry.token) && !isDeferredReveal(entry.token)
        {
            guard let hiddenState, restoreTokens.insert(entry.token).inserted else { continue }
            restoreEntries.append((entry, hiddenState))
        }
    }

    private mutating func beginReveals() {
        for (entry, hiddenState) in restoreEntries {
            beginReveal(entry, hiddenState: hiddenState)
        }
        for (entry, hiddenState) in shownEntries where !restoreTokens.contains(entry.token) {
            guard let hiddenState else { continue }
            beginReveal(entry, hiddenState: hiddenState)
        }
    }

    private mutating func beginReveal(_ entry: WindowState, hiddenState: HiddenState) {
        guard refreshController.shouldUsePendingRevealTransaction(
            for: entry,
            hiddenState: hiddenState
        ) else {
            return
        }
        if let targetFrame = frameChangeByToken[entry.token] {
            if let transactionId = refreshController.beginPendingRevealTransaction(
                for: entry,
                hiddenState: hiddenState,
                targetFrame: targetFrame,
                monitor: monitor
            ) {
                pendingRevealTransactionIdsByToken[entry.token] = transactionId
            } else {
                blockedRevealTokens.insert(entry.token)
            }
        } else if refreshController.hasPendingRevealTransaction(for: entry.windowId) {
            blockedRevealTokens.insert(entry.token)
        }
    }

    private mutating func restoreHiddenEntries() {
        if !restoreEntries.isEmpty {
            var frameBackedLayoutTransientTokens: Set<WindowToken> = []
            frameBackedLayoutTransientTokens.reserveCapacity(restoreEntries.count)
            let restorePlans: [LayoutRefreshController.WindowPositionPlan] = restoreEntries
                .compactMap { entry, hiddenState in
                    guard !blockedRevealTokens.contains(entry.token),
                          pendingRevealTransactionIdsByToken[entry.token] == nil
                    else { return nil }
                    if let plannedFrame = LayoutDiffExecutor.frameBackedLayoutTransientRestoreFrame(
                        hiddenState: hiddenState,
                        frameChange: frameChangeByToken[entry.token]
                    ) {
                        frameBackedLayoutTransientTokens.insert(entry.token)
                        return LayoutRefreshController.WindowPositionPlan(
                            entry: entry,
                            frame: plannedFrame
                        )
                    }
                    return refreshController.makeRestorePositionPlan(
                        for: entry,
                        monitor: monitor,
                        hiddenState: hiddenState
                    )
                }
            deferredVisibleAXTokens = refreshController.applyPositionPlans(
                restorePlans,
                deferringVisibleAXFor: frameBackedLayoutTransientTokens
            )

            for (entry, _) in restoreEntries
                where pendingRevealTransactionIdsByToken[entry.token] == nil
                && !blockedRevealTokens.contains(entry.token)
            {
                controller.workspaceManager.setHiddenState(nil, for: entry.token)
            }
        }
    }

    private func clearShownHiddenStates() {
        if !shownEntries.isEmpty {
            for (entry, _) in shownEntries
                where !restoreTokens.contains(entry.token)
                && pendingRevealTransactionIdsByToken[entry.token] == nil
                && !blockedRevealTokens.contains(entry.token)
                && !isDeferredReveal(entry.token)
            {
                controller.workspaceManager.setHiddenState(nil, for: entry.token)
            }
        }
    }

    private func unsuppressVisibleWindows() {
        if !restoreEntries.isEmpty || !shownEntries.isEmpty {
            var visibleJobs: [(pid: pid_t, windowId: Int)] = []
            visibleJobs.reserveCapacity(restoreEntries.count + shownEntries.count)
            var seenTokens: Set<WindowToken> = []

            for (entry, _) in restoreEntries
                where !blockedRevealTokens.contains(entry.token)
                && seenTokens.insert(entry.token).inserted
            {
                if entry.axRef != nil { visibleJobs.append((entry.pid, entry.windowId)) }
            }

            for (entry, _) in shownEntries
                where !blockedRevealTokens.contains(entry.token)
                && seenTokens.insert(entry.token).inserted
            {
                if entry.axRef != nil { visibleJobs.append((entry.pid, entry.windowId)) }
            }

            if !visibleJobs.isEmpty {
                controller.axManager.unsuppressFrameWrites(visibleJobs)
            }
        }
    }

    private mutating func resolveEntry(for token: WindowToken) -> WindowState? {
        if let cached = resolvedEntries[token] {
            return cached
        }
        guard let entry = controller.workspaceManager.entry(for: token) else {
            return nil
        }
        resolvedEntries[token] = entry
        return entry
    }

    private func isDeferredReveal(_ token: WindowToken) -> Bool {
        diff.deferredHides.contains { $0.revealToken == token }
    }
}

extension LayoutVisibilityApplication {
    private mutating func prepareFrames() {
        frameUpdates.reserveCapacity(diff.frameChanges.count)
        revealFrameUpdates.reserveCapacity(pendingRevealTransactionIdsByToken.count)
        deferredRevealFrameUpdates.reserveCapacity(diff.deferredHides.count)

        for change in diff.frameChanges {
            guard !hiddenTokens.contains(change.token),
                  let entry = resolveEntry(for: change.token),
                  !blockedRevealTokens.contains(change.token)
            else {
                continue
            }
            guard entry.layoutReason != .nativeFullscreen else { continue }
            guard let axRef = entry.axRef else {
                applyHostedFrame(change, entry: entry)
                continue
            }
            if deferredVisibleAXTokens.contains(change.token) {
                controller.axManager.markWindowActive(entry.windowId)
                controller.axManager.forceApplyNextFrame(for: entry.windowId)
            }
            if pendingRevealTransactionIdsByToken[change.token] != nil {
                controller.axManager.forceApplyNextFrame(for: entry.windowId)
            }
            if let transactionId = pendingRevealTransactionIdsByToken[change.token] {
                revealFrameUpdates.append((
                    target: AXFrameApplicationTarget(
                        pid: entry.pid, window: axRef, frame: change.applicationFrame,
                        widthPresetGeneration: change.widthPresetGeneration
                    ),
                    transactionId: transactionId
                ))
            } else {
                if isDeferredReveal(change.token) {
                    controller.axManager.forceApplyNextFrame(for: entry.windowId)
                    deferredRevealFrameUpdates.append(
                        DeferredRevealFrameUpdate(
                            pid: entry.pid,
                            windowId: entry.windowId,
                            frame: change.applicationFrame,
                            token: change.token
                        )
                    )
                    continue
                }
                prepareOrdinaryFrame(change, entry: entry)
            }
        }
    }

    private func applyHostedFrame(_ change: LayoutFrameChange, entry: WindowState) {
        guard controller.hostedWindowManager.setFrame(
            change.applicationFrame,
            for: entry.token,
            components: change.components
        )
        else { return }
        controller.hostedWindowManager.setHidden(false, for: entry.token)
        guard isDeferredReveal(entry.token) else { return }
        let hides = diff.deferredHides.filter { $0.revealToken == entry.token }.compactMap { hide in
            controller.workspaceManager.entry(for: hide.token).map { ($0, hide.side) }
        }
        refreshController.applyLayoutTransientHides(
            hides, monitor: monitor, isAnimationTick: plan.isAnimationTick,
            preserveWorkspaceInactive: !plan.isActiveWorkspace
        )
    }

    private mutating func prepareOrdinaryFrame(_ change: LayoutFrameChange, entry: WindowState) {
        guard let axRef = entry.axRef else { return }
        let forceNativeFullscreenRestoreApply = refreshController
            .consumeNativeFullscreenRestoredFrameApply(for: change.token)
        if change.forceApply || forceNativeFullscreenRestoreApply {
            controller.axManager.forceApplyNextFrame(for: entry.windowId)
        }
        let frameUpdate = AXFrameApplicationTarget(
            pid: entry.pid,
            window: axRef,
            frame: change.applicationFrame,
            components: change.components,
            restoresNativeFullscreen: forceNativeFullscreenRestoreApply,
            allowsPostConfirmationReversion: change.allowsPostConfirmationReversion,
            widthPresetGeneration: change.widthPresetGeneration
        )
        if change.allowsTerminalRecovery {
            terminalRecoveryFrameUpdates.append(frameUpdate)
        } else {
            frameUpdates.append(frameUpdate)
        }
    }

    private func applyFrames() {
        LayoutDiffExecutor.applyFrameUpdates(
            frameUpdates,
            isAnimationTick: plan.isAnimationTick,
            isInteractiveResize: plan.isInteractiveResize,
            displayId: monitor.displayId,
            workspaceId: plan.workspaceId,
            refreshController: refreshController,
            controller: controller
        )
        refreshController.applyWorkspaceMonitorRelocationFrameUpdates(
            terminalRecoveryFrameUpdates,
            workspaceId: plan.workspaceId,
            monitorId: monitor.id,
            controller: controller
        )

        applyDeferredRevealFrames()
        applyRevealFrames()
    }

    private func applyRevealFrames() {
        if !revealFrameUpdates.isEmpty {
            var revealTransactionIdsByWindowId: [Int: UInt64] = [:]
            revealTransactionIdsByWindowId.reserveCapacity(revealFrameUpdates.count)
            for update in revealFrameUpdates {
                refreshController.refreshPendingRevealTransactionPlannedSeq(
                    forWindowId: update.target.windowId,
                    transactionId: update.transactionId
                )
                revealTransactionIdsByWindowId[update.target.windowId] = update.transactionId
            }
            controller.axManager.applyFramesParallel(
                revealFrameUpdates.map(\.target),
                terminalObserver: { [weak refreshController, revealTransactionIdsByWindowId] result in
                    guard let refreshController,
                          let transactionId = revealTransactionIdsByWindowId[result.windowId]
                          ?? refreshController.pendingRevealTransactionId(forWindowId: result.windowId)
                    else {
                        return
                    }
                    refreshController.completePendingRevealTransaction(
                        with: result,
                        transactionId: transactionId
                    )
                },
                animationDisplay: plan.isInteractiveResize ? nil : refreshController.frameAnimationDisplay(
                    on: monitor.displayId, in: plan.workspaceId, isAnimationTick: plan.isAnimationTick
                )
            )
        }
    }

    private func applyDeferredRevealFrames() {}
}

enum RelayoutSchedulingPolicy: Equatable, Sendable {
    case plain
    case debounced(nanoseconds: UInt64, dropWhileBusy: Bool)

    var debounceInterval: UInt64 {
        switch self {
        case .plain:
            0
        case let .debounced(nanoseconds, _):
            nanoseconds
        }
    }

    var shouldDropWhileBusy: Bool {
        switch self {
        case .plain:
            false
        case let .debounced(_, dropWhileBusy):
            dropWhileBusy
        }
    }
}

enum RefreshRequestRoute: Equatable, Sendable {
    case fullRescan
    case relayout
    case immediateRelayout
    case visibilityRefresh
    case windowRemoval
}

enum RescanScope: Equatable, Sendable {
    case all
    case targeted(
        appPIDs: Set<pid_t>,
        nativeSpaceIds: Set<UInt64>,
        nativeSpaceWindowIdsByPID: [pid_t: Set<Int>] = [:],
        createdWindowIds: Set<Int> = []
    )

    var appPIDs: Set<pid_t> {
        guard case let .targeted(appPIDs, _, _, _) = self else { return [] }
        return appPIDs
    }

    var nativeSpaceIds: Set<UInt64> {
        guard case let .targeted(_, nativeSpaceIds, _, _) = self else { return [] }
        return nativeSpaceIds
    }

    var nativeSpaceWindowIdsByPID: [pid_t: Set<Int>] {
        guard case let .targeted(_, _, windowIdsByPID, _) = self else { return [:] }
        return windowIdsByPID
    }

    var targetedPIDs: Set<pid_t> {
        appPIDs.union(nativeSpaceWindowIdsByPID.keys)
    }

    var nativeSpaceWindowIds: Set<Int> {
        Set(nativeSpaceWindowIdsByPID.values.joined())
    }

    var isEmpty: Bool {
        guard case let .targeted(appPIDs, nativeSpaceIds, windowIdsByPID, _) = self else { return false }
        return appPIDs.isEmpty && nativeSpaceIds.isEmpty && windowIdsByPID.isEmpty
    }

    func merged(with other: RescanScope) -> RescanScope {
        switch (self, other) {
        case (.all, _),
             (_, .all):
            .all
        case let (
            .targeted(existingPIDs, existingSpaceIds, existingWindowIdsByPID, existingCreatedIds),
            .targeted(incomingPIDs, incomingSpaceIds, incomingWindowIdsByPID, incomingCreatedIds)
        ):
            .targeted(
                appPIDs: existingPIDs.union(incomingPIDs),
                nativeSpaceIds: incomingSpaceIds.isEmpty ? existingSpaceIds : incomingSpaceIds,
                nativeSpaceWindowIdsByPID: incomingSpaceIds.isEmpty
                    ? existingWindowIdsByPID
                    : incomingWindowIdsByPID,
                createdWindowIds: existingCreatedIds.union(incomingCreatedIds)
            )
        }
    }
}

enum RefreshReason: String, Sendable {
    case startup
    case appLaunched
    case unlock
    case activeSpaceChanged
    case monitorConfigurationChanged
    case appRulesChanged
    case workspaceConfigChanged
    case layoutConfigChanged
    case monitorSettingsChanged
    case gapsChanged
    case workspaceTransition
    case appActivationTransition
    case workspaceLayoutToggled
    case appTerminated
    case windowRuleReevaluation
    case observedConstraintsChanged
    case layoutCommand
    case interactiveGesture
    case axWindowCreated
    case axWindowChanged
    case staleLayoutPlan
    case staleFullRescan
    case windowDestroyed
    case appHidden
    case windowMinimized
    case windowDeminiaturized
    case windowWithdrawn
    case windowReopened
    case appUnhidden
    case overviewMutation

    var requestRoute: RefreshRequestRoute {
        switch self {
        case .startup,
             .appLaunched,
             .unlock,
             .activeSpaceChanged,
             .monitorConfigurationChanged,
             .appRulesChanged,
             .staleFullRescan:
            .fullRescan
        case .layoutConfigChanged,
             .monitorSettingsChanged,
             .gapsChanged,
             .workspaceConfigChanged,
             .workspaceLayoutToggled,
             .appTerminated,
             .windowRuleReevaluation,
             .observedConstraintsChanged,
             .axWindowCreated,
             .axWindowChanged,
             .staleLayoutPlan:
            .relayout
        case .workspaceTransition,
             .appActivationTransition,
             .layoutCommand,
             .interactiveGesture,
             .overviewMutation:
            .immediateRelayout
        case .windowMinimized,
             .windowDeminiaturized,
             .windowWithdrawn,
             .windowReopened,
             .appHidden,
             .appUnhidden:
            .visibilityRefresh
        case .windowDestroyed:
            .windowRemoval
        }
    }

    var relayoutSchedulingPolicy: RelayoutSchedulingPolicy {
        switch self {
        case .startup,
             .appLaunched,
             .unlock,
             .activeSpaceChanged,
             .monitorConfigurationChanged,
             .appRulesChanged,
             .workspaceConfigChanged,
             .layoutConfigChanged,
             .monitorSettingsChanged,
             .gapsChanged,
             .workspaceTransition,
             .appActivationTransition,
             .workspaceLayoutToggled,
             .appTerminated,
             .staleFullRescan,
             .windowRuleReevaluation,
             .observedConstraintsChanged,
             .layoutCommand,
             .interactiveGesture,
             .windowMinimized,
             .windowDeminiaturized,
             .windowWithdrawn,
             .windowReopened,
             .appHidden,
             .appUnhidden,
             .overviewMutation,
             .axWindowCreated:
            .plain
        case .axWindowChanged:
            .debounced(nanoseconds: 8_000_000, dropWhileBusy: true)
        case .staleLayoutPlan:
            .plain
        case .windowDestroyed:
            .plain
        }
    }

    var recoversFocusAfterVisibilityChange: Bool {
        self == .appHidden || self == .windowMinimized || self == .windowWithdrawn
    }
}
