// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension LayoutRefreshController {
    func hiddenRevealTerminalOutcome(
        for result: AXFrameApplyResult,
        transaction: PendingRevealTransaction
    ) -> HiddenRevealTerminalOutcome {
        if result.confirmedFrame != nil {
            guard let failureReason = result.writeResult.failureReason else {
                return .success
            }
            if isConfirmedRevealFailureTerminal(failureReason) {
                return .failure
            }
            return .success
        }

        guard let failureReason = result.writeResult.failureReason else {
            return .failure
        }

        return isDelayedRevealRecoverable(failureReason) ? .delayedVerification : .failure
    }

    func finalizePendingRevealTransactionSuccess(
        forWindowId windowId: Int,
        confirmedFrame: CGRect?,
        transactionId: UInt64? = nil
    ) {
        defer { workspaceSwipe.checkSettlement() }
        guard let controller,
              let pendingTransaction = takePendingRevealTransaction(for: windowId, matching: transactionId)
        else {
            return
        }
        cancelPendingRevealVerification(for: windowId)
        guard !controller.workspaceManager.isAppHidden(pid: pendingTransaction.pid) else {
            controller.axManager.cancelPendingFrameJobs(
                [(pendingTransaction.pid, pendingTransaction.windowId)],
                reason: "reveal-app-hidden"
            )
            return
        }

        guard pendingRevealTransactionIsCurrent(pendingTransaction, using: controller.workspaceManager) else {
            restoreStalePendingRevealSideEffects(pendingTransaction, using: controller)
            requestRelayout(
                reason: .staleLayoutPlan,
                affectedWorkspaceIds: stalePendingRevealWorkspaceIds(pendingTransaction, using: controller)
            )
            return
        }
        applySuccessfulPendingReveal(pendingTransaction, confirmedFrame: confirmedFrame, controller: controller)
    }

    func finalizePendingRevealTransactionFailure(
        forWindowId windowId: Int,
        transactionId: UInt64? = nil
    ) {
        defer { workspaceSwipe.checkSettlement() }
        guard let controller,
              let pendingTransaction = takePendingRevealTransaction(for: windowId, matching: transactionId)
        else {
            return
        }
        cancelPendingRevealVerification(for: windowId)
        let frameEntry = [(pendingTransaction.pid, pendingTransaction.windowId)]

        guard pendingRevealTransactionIsCurrent(pendingTransaction, using: controller.workspaceManager) else {
            restoreStalePendingRevealSideEffects(pendingTransaction, using: controller)
            requestRelayout(
                reason: .staleLayoutPlan,
                affectedWorkspaceIds: stalePendingRevealWorkspaceIds(pendingTransaction, using: controller)
            )
            return
        }

        restoreFailedRevealVisibility(pendingTransaction, frameEntry: frameEntry, controller: controller)
    }

    func restoreStalePendingRevealSideEffects(
        _ transaction: PendingRevealTransaction,
        using controller: WMController
    ) {
        let pendingFrameEntry = (pid: transaction.pid, windowId: transaction.windowId)
        guard let entry = controller.workspaceManager.entry(for: transaction.token) else {
            controller.axManager.suppressFrameWrites([pendingFrameEntry])
            return
        }

        let liveFrameEntry = (pid: entry.pid, windowId: entry.windowId)
        let frameEntries = liveFrameEntry.windowId == pendingFrameEntry.windowId
            ? [liveFrameEntry]
            : [pendingFrameEntry, liveFrameEntry]

        guard let hiddenState = controller.workspaceManager.hiddenState(for: transaction.token) else {
            controller.axManager.unsuppressFrameWrites(frameEntries)
            return
        }

        controller.axManager.cancelPendingFrameJobs(frameEntries, reason: "scratchpad-reveal-stale")
        controller.axManager.suppressFrameWrites(frameEntries)

        let monitor = stalePendingRevealMonitor(
            for: entry,
            hiddenState: hiddenState,
            transaction: transaction,
            using: controller
        )
        hideWindow(
            entry,
            monitor: monitor,
            side: hiddenState.offscreenSide ?? preferredHideSide(for: monitor),
            reason: hideReason(for: hiddenState)
        )
    }

    func stalePendingRevealWorkspaceIds(
        _ transaction: PendingRevealTransaction,
        using controller: WMController
    ) -> Set<WorkspaceDescriptor.ID> {
        var workspaceIds: Set<WorkspaceDescriptor.ID> = [transaction.workspaceId]
        if let currentWorkspaceId = controller.workspaceManager.entry(for: transaction.token)?.workspaceId {
            workspaceIds.insert(currentWorkspaceId)
        }
        return workspaceIds
    }

    func stalePendingRevealMonitor(
        for entry: WindowState,
        hiddenState: HiddenState,
        transaction: PendingRevealTransaction,
        using controller: WMController
    ) -> Monitor {
        hiddenState.referenceMonitorId.flatMap { controller.workspaceManager.monitor(byId: $0) }
            ?? controller.workspaceManager.monitor(byId: transaction.targetMonitorId)
            ?? controller.workspaceManager.monitor(for: entry.workspaceId)
            ?? Monitor.fallback()
    }

    func hideReason(for hiddenState: HiddenState) -> HideReason {
        switch hiddenState.reason {
        case .workspaceInactive:
            .workspaceInactive
        case .layoutTransient:
            .layoutTransient
        }
    }

    func delayedVerifiedRevealFrame(
        forWindowId windowId: Int,
        transactionId: UInt64
    ) -> CGRect? {
        guard let controller,
              let pendingTransaction = pendingRevealTransaction(for: windowId),
              pendingTransaction.id == transactionId,
              let entry = controller.workspaceManager.entry(for: pendingTransaction.token),
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              let observedFrame = observedWindowFrame(entry)
        else {
            return nil
        }

        let monitor = controller.workspaceManager.monitor(byId: pendingTransaction.targetMonitorId)
            ?? controller.workspaceManager.monitor(for: entry.workspaceId)
        guard let monitor else { return nil }
        guard observedFrame.intersects(monitor.visibleFrame),
              monitor.visibleFrame.contains(CGPoint(x: observedFrame.midX, y: observedFrame.midY))
        else {
            return nil
        }

        return observedFrame
    }
}

extension LayoutRefreshController {
    private func isDelayedRevealRecoverable(_ failureReason: AXFrameWriteFailureReason) -> Bool {
        switch failureReason {
        case .verificationMismatch,
             .readbackFailed,
             .sizeWriteFailed,
             .positionWriteFailed:
            return true
        default:
            return false
        }
    }

    private func isConfirmedRevealFailureTerminal(_ failureReason: AXFrameWriteFailureReason) -> Bool {
        switch failureReason {
        case .cancelled,
             .suppressed:
            return true
        default:
            return false
        }
    }
}

extension LayoutRefreshController {
    private func applySuccessfulPendingReveal(
        _ pendingTransaction: PendingRevealTransaction,
        confirmedFrame: CGRect?,
        controller: WMController
    ) {
        let actionWorkspacesCurrentAtEntry = pendingTransaction.postSuccessActions.map {
            $0.currentWorkspaces(using: controller.workspaceManager)
        }
        controller.withRuntimeFrameJobCancellationSuppressed {
            controller.workspaceManager.setHiddenState(nil, for: pendingTransaction.token)
        }
        controller.axManager.clearParkPending(for: pendingTransaction.windowId, pid: pendingTransaction.pid)
        if let confirmedFrame {
            controller.axManager.confirmFrameWrite(for: pendingTransaction.windowId, frame: confirmedFrame)
        }
        let acceptedSeqs: [WorkspaceDescriptor.ID: AcceptedSeq] = [
            pendingTransaction.workspaceId: AcceptedSeq(
                after: controller.workspaceManager.worldSeq,
                domains: .layoutCommit
            )
        ]
        for (action, currentAtEntry) in zip(pendingTransaction.postSuccessActions, actionWorkspacesCurrentAtEntry) {
            action
                .forwarded(by: acceptedSeqs, currentAtEntry: currentAtEntry)
                .runIfCurrent(using: controller.workspaceManager)
        }
    }

    private func restoreFailedRevealVisibility(
        _ pendingTransaction: PendingRevealTransaction,
        frameEntry: [(pid: pid_t, windowId: Int)],
        controller: WMController
    ) {
        if pendingTransaction.hiddenState.workspaceInactive {
            controller.withRuntimeFrameJobCancellationSuppressed {
                controller.workspaceManager.setHiddenState(nil, for: pendingTransaction.token)
            }
            controller.axManager.unsuppressFrameWrites(frameEntry)
            return
        }

        if controller.workspaceManager.hiddenState(for: pendingTransaction.token) == nil {
            controller.withRuntimeFrameJobCancellationSuppressed {
                controller.workspaceManager.setHiddenState(
                    pendingTransaction.hiddenState,
                    for: pendingTransaction.token
                )
            }
        }
        if controller.workspaceManager.hiddenState(for: pendingTransaction.token) != nil {
            controller.axManager.suppressFrameWrites(frameEntry)
        }
    }
}

extension LayoutRefreshController {
    @discardableResult
    func unhideWindow(
        _ entry: WindowState,
        monitor: Monitor,
        onSuccess: PostLayoutAction? = nil,
        revealGroupId: UInt64? = nil
    ) -> Bool {
        guard let controller else { return false }
        guard let hiddenState = controller.workspaceManager.hiddenState(for: entry.token) else {
            if entry.target.hostedMetadata != nil {
                return controller.hostedWindowManager.setHidden(false, for: entry.token)
            }
            if controller.axManager.pendingParkWindowIds.contains(entry.windowId),
               let frame = fastFrame(for: entry.token, axRef: entry.axRef)
               ?? controller.axManager.lastAppliedFrame(for: entry.windowId)
            {
                applyPositionPlans([WindowPositionPlan(entry: entry, frame: frame)])
            } else {
                controller.axManager.unsuppressFrameWrites([(entry.pid, entry.windowId)])
            }
            return true
        }
        guard hiddenState.workspaceInactive else { return false }

        return executeHiddenReveal(
            entry,
            monitor: monitor,
            hiddenState: hiddenState,
            onSuccess: onSuccess,
            revealGroupId: revealGroupId
        )
    }

    func executeHiddenReveal(
        _ entry: WindowState,
        monitor: Monitor,
        hiddenState: HiddenState,
        onSuccess: PostLayoutAction? = nil,
        revealGroupId: UInt64? = nil
    ) -> Bool {
        guard let controller else { return false }
        let entry = controller.workspaceManager.entry(for: entry.token) ?? entry
        let reveal = HiddenRevealContext(
            entry: entry, monitor: monitor, hiddenState: hiddenState,
            onSuccess: onSuccess, revealGroupId: revealGroupId,
            frameEntry: [(entry.pid, entry.windowId)]
        )
        switch restoreWindowFromHiddenState(entry, monitor: monitor, hiddenState: hiddenState) {
        case .none:
            guard hiddenState.workspaceInactive else {
                if entry.axRef != nil { controller.axManager.suppressFrameWrites(reveal.frameEntry) }
                return false
            }
            prepareImmediateReveal(reveal, controller: controller)
            completeImmediateReveal(reveal, controller: controller)
            return true
        case let .positionPlan(plan):
            applyPositionPlans([plan])
            prepareImmediateReveal(reveal, controller: controller)
            completeImmediateReveal(reveal, controller: controller)
            return true
        case let .asyncFrame(frame):
            return applyHiddenRevealFrame(frame, reveal: reveal, controller: controller)
        }
    }

    private func prepareImmediateReveal(_ reveal: HiddenRevealContext, controller: WMController) {
        controller.withRuntimeFrameJobCancellationSuppressed {
            controller.workspaceManager.setHiddenState(nil, for: reveal.entry.token)
        }
        if reveal.entry.axRef != nil { controller.axManager.unsuppressFrameWrites(reveal.frameEntry) }
    }

    private func completeImmediateReveal(_ reveal: HiddenRevealContext, controller: WMController) {
        acceptedPostLayoutAction(
            reveal.onSuccess,
            workspaceIds: [
                controller.workspaceManager.workspace(for: reveal.entry.token) ?? reveal.entry
                    .workspaceId
            ]
        )?.runIfCurrent(using: controller.workspaceManager)
    }

    private func applyHiddenRevealFrame(
        _ frame: CGRect,
        reveal: HiddenRevealContext,
        controller: WMController
    ) -> Bool {
        guard let axRef = reveal.entry.axRef else {
            guard controller.hostedWindowManager.setFrame(frame, for: reveal.entry.token),
                  controller.hostedWindowManager.setHidden(false, for: reveal.entry.token)
            else { return false }
            prepareImmediateReveal(reveal, controller: controller)
            completeImmediateReveal(reveal, controller: controller)
            return true
        }
        if !shouldUsePendingRevealTransaction(for: reveal.entry, hiddenState: reveal.hiddenState) {
            prepareImmediateReveal(reveal, controller: controller)
            controller.axManager.forceApplyNextFrame(for: reveal.entry.windowId)
            controller.axManager.applyFramesParallel([
                .init(pid: reveal.entry.pid, window: axRef, frame: frame)
            ])
            completeImmediateReveal(reveal, controller: controller)
            return true
        }
        guard let transactionId = beginPendingRevealTransaction(
            for: reveal.entry,
            hiddenState: reveal.hiddenState,
            targetFrame: frame,
            monitor: reveal.monitor,
            onSuccess: reveal.onSuccess,
            revealGroupId: reveal.revealGroupId
        ) else {
            return true
        }
        if reveal.entry.axRef != nil { controller.axManager.unsuppressFrameWrites(reveal.frameEntry) }
        controller.axManager.forceApplyNextFrame(for: reveal.entry.windowId)
        controller.axManager.applyFramesParallel(
            [.init(pid: reveal.entry.pid, window: axRef, frame: frame)],
            terminalObserver: { [weak self] result in
                self?.completePendingRevealTransaction(
                    with: result,
                    transactionId: transactionId
                )
            }
        )
        return true
    }

    private struct HiddenRevealContext {
        let entry: WindowState
        let monitor: Monitor
        let hiddenState: HiddenState
        let onSuccess: PostLayoutAction?
        let revealGroupId: UInt64?
        let frameEntry: [(pid: pid_t, windowId: Int)]
    }
}

extension LayoutRefreshController {
    func enqueueRefresh(_ refresh: ScheduledRefresh) {
        performanceCounters?.refreshesEnqueued &+= 1
        if layoutState.inventoryStabilityHoldFullRescans,
           refresh.kind == .fullRescan
        {
            holdInventoryStabilityFullRescan(refresh, isNewerThanHeld: true)
            return
        }
        if let activeRefresh = layoutState.activeRefresh {
            if refresh.kind == .immediateRelayout,
               activeRefresh.kind == .relayout || activeRefresh.kind == .visibilityRefresh
            {
                performanceCounters?.immediateRefreshRestarts &+= 1
            }
            handleRefresh(refresh, whileActive: activeRefresh)
            return
        }

        mergePendingRefresh(refresh)
        startNextRefreshIfNeeded()
    }

    func mergePendingRefresh(_ refresh: ScheduledRefresh) {
        guard let pendingRefresh = layoutState.pendingRefresh else {
            layoutState.pendingRefresh = refresh
            return
        }
        performanceCounters?.refreshesMerged &+= 1
        var merge = RefreshMerge(existing: pendingRefresh, incoming: refresh, controller: self)
        layoutState.pendingRefresh = merge.execute()
    }

    func startNextRefreshIfNeeded() {
        guard layoutState.activeRefreshTask == nil, let refresh = layoutState.pendingRefresh else { return }
        if layoutState.isRefreshSuspendedForLockScreen
            || controller?.isFrontmostAppLockScreen() == true
            || controller?.isLockScreenActive == true
        {
            performanceCounters?.lockedRefreshDeferrals &+= 1
            return
        }
        guard !layoutState.inventoryStabilityHoldFullRescans || refresh.kind != .fullRescan else { return }

        layoutState.pendingRefresh = nil
        layoutState.activeRefresh = refresh
        performanceCounters?.refreshesStarted &+= 1
        layoutState.didExecuteEffectPlan = false
        let refreshGeneration = layoutState.refreshGeneration
        layoutState.activeRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let didComplete = await self.execute(refresh, generation: refreshGeneration)
            self.finishRefresh(refresh, didComplete: didComplete, generation: refreshGeneration)
        }
    }

    func suspendForLockScreen() {
        layoutState.isAwaitingPostUnlockTopologySample = false
        guard !layoutState.isRefreshSuspendedForLockScreen else { return }
        layoutState.isRefreshSuspendedForLockScreen = true
        layoutState.activeRefreshTask?.cancel()
    }

    func awaitPostUnlockTopologySample() {
        guard layoutState.isRefreshSuspendedForLockScreen else { return }
        layoutState.isAwaitingPostUnlockTopologySample = true
    }

    func resumeAfterPostUnlockTopologySample() {
        guard layoutState.isAwaitingPostUnlockTopologySample else { return }
        layoutState.isAwaitingPostUnlockTopologySample = false
        layoutState.isRefreshSuspendedForLockScreen = false
        startNextRefreshIfNeeded()
    }

    func finishRefresh(_ refresh: ScheduledRefresh, didComplete: Bool, generation: UInt64) {
        guard generation == layoutState.refreshGeneration else {
            return
        }
        let completedRefresh = layoutState.activeRefresh ?? refresh
        let didExecuteEffectPlan = layoutState.didExecuteEffectPlan

        if !didComplete {
            if var counters = performanceCounters {
                counters.refreshesIncomplete &+= 1
                counters.consecutiveRequeues &+= 1
                counters.maximumConsecutiveRequeues = max(
                    counters.maximumConsecutiveRequeues,
                    counters.consecutiveRequeues
                )
                performanceCounters = counters
            }
            preserveCancelledRefreshState(completedRefresh)
        } else {
            performanceCounters?.refreshesCompleted &+= 1
            performanceCounters?.consecutiveRequeues = 0
        }

        layoutState.activeRefreshTask = nil
        layoutState.activeRefresh = nil
        layoutState.didExecuteEffectPlan = false

        if didComplete {
            recordCompletedLayoutCycle()
            completeRefreshActions(completedRefresh, didExecuteEffectPlan: didExecuteEffectPlan)
            collectUnusedWorkspacesIfIdle()
        }

        controller?.niriLayoutHandler.scheduleOverflowCheck()
        startNextRefreshIfNeeded()
    }

    func collectUnusedWorkspacesIfIdle() {
        guard let controller,
              layoutState.activeRefresh == nil,
              !controller.isOverviewOpen(),
              workspaceSwipe.preparation == nil,
              !workspaceSwipe.hasPresentation
        else { return }
        controller.workspaceManager.garbageCollectUnusedWorkspaces(
            focusedWorkspaceId: controller.activeWorkspace()?.id
        )
    }

    func completeRefreshActions(_ completedRefresh: ScheduledRefresh, didExecuteEffectPlan: Bool) {
        if !didExecuteEffectPlan, let controller {
            let shouldRequestWorkspaceBarRefresh =
                completedRefresh.kind != .visibilityRefresh && completedRefresh.needsVisibilityReconciliation

            for postLayoutAction in completedRefresh.postLayoutActions {
                postLayoutAction.runIfCurrent(using: controller.workspaceManager, keyboardFocusController: controller)
            }
            if shouldRequestWorkspaceBarRefresh {
                controller.requestWorkspaceBarRefresh()
            }
        }
        if let followUpRefresh = completedRefresh.followUpRefresh {
            let affectedWorkspaceIds = resolvedFollowUpWorkspaceIds(
                followUpRefresh
            )
            let refresh = ScheduledRefresh(
                kind: followUpRefresh.kind,
                reason: followUpRefresh.reason,
                affectedWorkspaceIds: affectedWorkspaceIds,
                workspaceMonitorRelocations: Array(
                    followUpRefresh.workspaceMonitorRelocations.values
                ),
                reconcilesWorkspaceMonitorState: followUpRefresh.reconcilesWorkspaceMonitorState,
                suppressesWindowActivation: completedRefresh.suppressesWindowActivation
                    || followUpRefresh.suppressesWindowActivation
            )
            let newerPendingRefresh = layoutState.pendingRefresh
            layoutState.pendingRefresh = refresh
            if let newerPendingRefresh {
                mergePendingRefresh(newerPendingRefresh)
            }
        }
    }
}

extension LayoutRefreshController {
    enum ScheduledRefreshKind: Int {
        case relayout
        case immediateRelayout
        case visibilityRefresh
        case windowRemoval
        case fullRescan
    }

    struct WindowRemovalPayload {
        var workspaceId: WorkspaceDescriptor.ID
        let removedNodeId: NodeId?
        let removedNiriColumn: Bool
        let niriOldFrames: [WindowToken: CGRect]
        let shouldRecoverFocus: Bool
        let allowsPreferredRecoveryToken: Bool
    }

    struct FollowUpRefresh {
        var kind: ScheduledRefreshKind
        var reason: RefreshReason
        var affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        var additionalAffectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        var workspaceMonitorRelocations: [WindowToken: ScheduledWorkspaceMonitorRelocation] = [:]
        var reconcilesWorkspaceMonitorState = false
        var suppressesWindowActivation = false
    }

    struct WorkspaceRefreshScope {
        var affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
        var additionalAffectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
    }

    struct ScheduledRefresh {
        var kind: ScheduledRefreshKind
        var reason: RefreshReason
        var rescanScope: RescanScope
        var affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        var additionalAffectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        var postLayoutActions: [RefreshPostLayoutAction] = []
        var windowRemovalPayloads: [WindowRemovalPayload] = []
        var workspaceMonitorRelocations: [WindowToken: ScheduledWorkspaceMonitorRelocation] = [:]
        var followUpRefresh: FollowUpRefresh?
        var subsumesRelayout = false
        var reconcilesWorkspaceMonitorState: Bool
        var suppressesWindowActivation: Bool
        var needsVisibilityReconciliation: Bool = false
        var visibilityReason: RefreshReason?

        init(
            kind: ScheduledRefreshKind,
            reason: RefreshReason,
            rescanScope: RescanScope = .all,
            affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = [],
            postLayout: RefreshPostLayoutAction? = nil,
            windowRemovalPayload: WindowRemovalPayload? = nil,
            workspaceMonitorRelocations: [ScheduledWorkspaceMonitorRelocation] = [],
            reconcilesWorkspaceMonitorState: Bool? = nil,
            suppressesWindowActivation: Bool = false
        ) {
            self.kind = kind
            self.reason = reason
            self.rescanScope = rescanScope
            self.affectedWorkspaceIds = affectedWorkspaceIds
            self.workspaceMonitorRelocations = Dictionary(
                workspaceMonitorRelocations.map { ($0.token, $0) },
                uniquingKeysWith: { _, incoming in incoming }
            )
            self.reconcilesWorkspaceMonitorState = reconcilesWorkspaceMonitorState
                ?? (
                    reason == .workspaceConfigChanged
                        || reason == .monitorConfigurationChanged
                )
            self.suppressesWindowActivation = suppressesWindowActivation || reason == .overviewMutation
            if let postLayout {
                postLayoutActions = [postLayout]
            }
            if let windowRemovalPayload {
                windowRemovalPayloads = [windowRemovalPayload]
            }
        }
    }

    struct NativeSpaceRescanEvidence {
        var resolvedPIDs: Set<pid_t> = []
        var windowIds: Set<Int> = []
        var windowServerInfoByWindowId: [Int: WindowServerInfo] = [:]
    }
}

extension LayoutRefreshController {
    func applyResolvedConstraints(_ fact: WindowConstraintsFact) {
        guard let controller,
              let workspaceId = controller.workspaceManager.workspace(for: fact.token)
        else { return }
        let previous = controller.workspaceManager.cachedConstraints(
            for: fact.token,
            maxAge: .greatestFiniteMagnitude
        )
        controller.workspaceManager.setCachedConstraints(fact.constraints, for: fact.token)
        if previous != fact.constraints {
            controller.workspaceManager.invalidateLayout(for: [workspaceId])
            requestRelayout(reason: .observedConstraintsChanged, affectedWorkspaceIds: [workspaceId])
        }
    }

    private func buildWindowSnapshot(
        for entry: borrowing WindowState,
        isExcluded: Bool,
        resolveConstraints: Bool,
        bounds: (workArea: CGSize, cappedAxes: MonitorNeighborAxes),
        controller: WMController
    ) -> LayoutWindowSnapshot {
        let layoutReason = entry.layoutReason
        let constraints: WindowSizeConstraints
        if let metadata = entry.target.hostedMetadata {
            constraints = WindowSizeConstraints(minSize: metadata.minimumSize, maxSize: .zero, isFixed: false)
        } else if isExcluded || !resolveConstraints || layoutReason == .nativeFullscreen {
            constraints = controller.workspaceManager.cachedConstraints(for: entry.token) ?? .unconstrained
        } else if let cached = controller.workspaceManager.cachedConstraints(for: entry.token) {
            constraints = cached
        } else if let axRef = entry.axRef {
            controller.factResolver.resolveWindowConstraints(token: entry.token, axRef: axRef)
            constraints = controller.workspaceManager.cachedConstraints(
                for: entry.token,
                maxAge: .greatestFiniteMagnitude
            ) ?? .unconstrained
        } else {
            constraints = .unconstrained
        }

        var mergedConstraints = constraints
        var packingHints = ObservedPackingHints.none
        if resolveConstraints {
            packingHints = mergeObservedAndRuleConstraints(&mergedConstraints, entry: entry, controller: controller)
        }

        let hiddenState = entry.hiddenState
        let nativeFullscreenOriginalToken: WindowToken? = if layoutReason == .nativeFullscreen,
                                                             let record = controller.workspaceManager
                                                                 .nativeFullscreenRecord(for: entry.token),
                                                             record.currentToken == entry.token
        {
            record.originalToken
        } else {
            nil
        }

        return LayoutWindowSnapshot(
            token: entry.token,
            constraints: Self.overflowCappedConstraints(
                mergedConstraints,
                layoutReason: layoutReason,
                workArea: bounds.workArea,
                cappedAxes: bounds.cappedAxes
            ),
            packingHints: packingHints,
            hiddenState: hiddenState,
            layoutReason: layoutReason,
            nativeFullscreenOriginalToken: nativeFullscreenOriginalToken
        )
    }

    nonisolated static func overflowCappedConstraints(
        _ constraints: WindowSizeConstraints,
        layoutReason: LayoutReason,
        workArea: CGSize,
        cappedAxes: MonitorNeighborAxes
    ) -> WindowSizeConstraints {
        var effective = constraints.normalized()
        if effective.isFixed || layoutReason == .nativeFullscreen {
            return effective
        }
        if cappedAxes.horizontal {
            effective.minSize.width = min(effective.minSize.width, workArea.width)
        }
        if cappedAxes.vertical {
            effective.minSize.height = min(effective.minSize.height, workArea.height)
        }
        return effective
    }

    func buildMonitorSnapshot(
        for monitor: Monitor,
        orientation: Monitor.Orientation? = nil
    ) -> LayoutMonitorSnapshot {
        let scale = backingScale(for: monitor)
        let layoutFrames = controller?.layoutFrames(for: monitor, scale: scale)
        return LayoutMonitorSnapshot(
            monitorId: monitor.id,
            displayId: monitor.displayId,
            frame: monitor.frame,
            visibleFrame: monitor.visibleFrame,
            workingFrame: layoutFrames?.workingFrame ?? monitor.visibleFrame,
            fullscreenLayoutFrame: layoutFrames?.fullscreenLayoutFrame ?? monitor.visibleFrame,
            scale: scale,
            orientation: .horizontal
        )
    }

    func buildRefreshInput(
        workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        resolveConstraints: Bool,
        orientation: Monitor.Orientation? = nil,
        isActiveWorkspace: Bool,
        geometry: LayoutMonitorSnapshot? = nil
    ) -> WorkspaceRefreshInput? {
        guard let controller else { return nil }

        let monitorSnapshot = geometry ?? buildMonitorSnapshot(for: monitor, orientation: orientation)
        let neighborAxes = monitor.neighborAxes(among: controller.workspaceManager.monitors)
        var excludedTokens: Set<WindowToken> = []
        var windows: [LayoutWindowSnapshot] = []
        windows.reserveCapacity(controller.workspaceManager.windowCount(in: workspaceId))
        controller.workspaceManager.windowQueries
            .forEachWindowForLayoutSnapshot(in: workspaceId, mode: .tiling) { entry in
                let isExcluded = controller.workspaceManager.isWindowSuppressedByMacOS(entry)
                if isExcluded { excludedTokens.insert(entry.token) }
                windows.append(buildWindowSnapshot(
                    for: entry,
                    isExcluded: isExcluded,
                    resolveConstraints: resolveConstraints,
                    bounds: (monitorSnapshot.workingFrame.size, neighborAxes),
                    controller: controller
                ))
            }

        return WorkspaceRefreshInput(
            workspaceId: workspaceId,
            monitor: monitorSnapshot,
            windows: windows,
            excludedTokens: excludedTokens,
            plannedSeq: controller.workspaceManager.worldSeq,
            isActiveWorkspace: isActiveWorkspace
        )
    }

    func backingScale(for monitor: Monitor) -> CGFloat {
        if let scales = layoutState.backingScaleByDisplay { return scales[monitor.displayId] ?? 2.0 }
        return NSScreen.screens.first(where: { $0.displayId == monitor.displayId })?.backingScaleFactor ?? 2.0
    }
}

extension LayoutRefreshController {
    func destinationConstraints(for token: WindowToken, on monitor: Monitor) -> WindowSizeConstraints {
        guard let controller, let entry = controller.workspaceManager.entry(for: token) else { return .unconstrained }
        var constraints = controller.workspaceManager.cachedConstraints(
            for: token,
            maxAge: .greatestFiniteMagnitude
        ) ?? .unconstrained
        _ = mergeObservedAndRuleConstraints(&constraints, entry: entry, controller: controller)
        return Self.overflowCappedConstraints(
            constraints,
            layoutReason: entry.layoutReason,
            workArea: buildMonitorSnapshot(for: monitor).workingFrame.size,
            cappedAxes: monitor.neighborAxes(among: controller.workspaceManager.monitors)
        )
    }

    func cachedLayoutConstraints(
        for token: WindowToken,
        bounds: (workArea: CGSize, cappedAxes: MonitorNeighborAxes),
        includesObservedMinimumWidth: Bool = true
    ) -> WindowSizeConstraints {
        guard let controller, let entry = controller.workspaceManager.entry(for: token) else { return .unconstrained }
        var constraints = if let metadata = entry.target.hostedMetadata {
            WindowSizeConstraints(minSize: metadata.minimumSize, maxSize: .zero, isFixed: false)
        } else {
            controller.workspaceManager.cachedConstraints(for: token, maxAge: .greatestFiniteMagnitude)
                ?? .unconstrained
        }
        _ = mergeObservedAndRuleConstraints(
            &constraints, entry: entry, controller: controller,
            includesObservedMinimumWidth: includesObservedMinimumWidth
        )
        return Self.overflowCappedConstraints(
            constraints,
            layoutReason: entry.layoutReason,
            workArea: bounds.workArea,
            cappedAxes: bounds.cappedAxes
        )
    }

    private func mergeObservedAndRuleConstraints(
        _ mergedConstraints: inout WindowSizeConstraints,
        entry: borrowing WindowState,
        controller: WMController,
        includesObservedMinimumWidth: Bool = true
    ) -> ObservedPackingHints {
        if let minW = entry.ruleEffects.minWidth {
            mergedConstraints.minSize.width = max(mergedConstraints.minSize.width, minW)
        }
        if let minH = entry.ruleEffects.minHeight {
            mergedConstraints.minSize.height = max(mergedConstraints.minSize.height, minH)
        }
        let evidence = controller.workspaceManager.observedSizeEvidence(for: entry.token)
        if let observedMin = evidence?.minSize {
            if includesObservedMinimumWidth {
                mergedConstraints.minSize.width = max(mergedConstraints.minSize.width, observedMin.width)
            }
            mergedConstraints.minSize.height = max(mergedConstraints.minSize.height, observedMin.height)
        }
        mergedConstraints = mergedConstraints.normalized()
        return evidence?.hints ?? .none
    }
}
