// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension LayoutRefreshController {
    func currentPendingPostLayoutActions() -> [RefreshPostLayoutAction] {
        guard let controller else { return [] }
        return layoutState.pendingRefresh?.postLayoutActions.filter {
            $0.isCurrent(using: controller.workspaceManager)
        } ?? []
    }

    func forwardPendingPostLayoutActions(
        _ currentAtEntry: [RefreshPostLayoutAction],
        by acceptedSeqs: [WorkspaceDescriptor.ID: AcceptedSeq]
    ) {
        guard !currentAtEntry.isEmpty, !acceptedSeqs.isEmpty, let pending = layoutState.pendingRefresh else { return }
        layoutState.pendingRefresh?.postLayoutActions = pending.postLayoutActions.map { action in
            guard currentAtEntry.contains(where: {
                $0.workspaceSeqs == action.workspaceSeqs && $0.domains == action.domains
            }) else { return action }
            return action.forwarded(by: acceptedSeqs, currentAtEntry: Set(action.workspaceSeqs.keys))
        }
    }
}

extension LayoutRefreshController {
    struct PerformanceSnapshot: Equatable, Sendable {
        let refreshesEnqueued: UInt64
        let refreshesMerged: UInt64
        let refreshesStarted: UInt64
        let refreshesCompleted: UInt64
        let refreshesIncomplete: UInt64
        let lockedRefreshDeferrals: UInt64
        let immediateRefreshRestarts: UInt64
        let maximumConsecutiveRequeues: UInt64
        let displayLinksCreated: UInt64
        let displayLinksInvalidated: UInt64
        let displayLinkCallbacks: UInt64
        let meaningfulDisplayLinkCallbacks: UInt64
        let noWorkDisplayLinkCallbacks: UInt64
        let activeDisplayLinks: Int
        let activeDisplayLinkHighWater: Int
        let displayLinkIdleStops: UInt64
        let displayLinkNoWorkStops: UInt64
        let displayLinkMonitorDisconnectStops: UInt64
        let displayLinkResetStops: UInt64
    }

    struct PerformanceCounters {
        var refreshesEnqueued: UInt64 = 0
        var refreshesMerged: UInt64 = 0
        var refreshesStarted: UInt64 = 0
        var refreshesCompleted: UInt64 = 0
        var refreshesIncomplete: UInt64 = 0
        var lockedRefreshDeferrals: UInt64 = 0
        var immediateRefreshRestarts: UInt64 = 0
        var consecutiveRequeues: UInt64 = 0
        var maximumConsecutiveRequeues: UInt64 = 0
        var displayLinksCreated: UInt64 = 0
        var displayLinksInvalidated: UInt64 = 0
        var displayLinkCallbacks: UInt64 = 0
        var meaningfulDisplayLinkCallbacks: UInt64 = 0
        var noWorkDisplayLinkCallbacks: UInt64 = 0
        var activeDisplayLinks: Int = 0
        var activeDisplayLinkHighWater: Int = 0
        var displayLinkIdleStops: UInt64 = 0
        var displayLinkNoWorkStops: UInt64 = 0
        var displayLinkMonitorDisconnectStops: UInt64 = 0
        var displayLinkResetStops: UInt64 = 0

        var snapshot: PerformanceSnapshot {
            PerformanceSnapshot(
                refreshesEnqueued: refreshesEnqueued,
                refreshesMerged: refreshesMerged,
                refreshesStarted: refreshesStarted,
                refreshesCompleted: refreshesCompleted,
                refreshesIncomplete: refreshesIncomplete,
                lockedRefreshDeferrals: lockedRefreshDeferrals,
                immediateRefreshRestarts: immediateRefreshRestarts,
                maximumConsecutiveRequeues: maximumConsecutiveRequeues,
                displayLinksCreated: displayLinksCreated,
                displayLinksInvalidated: displayLinksInvalidated,
                displayLinkCallbacks: displayLinkCallbacks,
                meaningfulDisplayLinkCallbacks: meaningfulDisplayLinkCallbacks,
                noWorkDisplayLinkCallbacks: noWorkDisplayLinkCallbacks,
                activeDisplayLinks: activeDisplayLinks,
                activeDisplayLinkHighWater: activeDisplayLinkHighWater,
                displayLinkIdleStops: displayLinkIdleStops,
                displayLinkNoWorkStops: displayLinkNoWorkStops,
                displayLinkMonitorDisconnectStops: displayLinkMonitorDisconnectStops,
                displayLinkResetStops: displayLinkResetStops
            )
        }
    }

    func beginPerformanceCapture() {
        let activeDisplayLinks = activeDisplayLinkCountForTests?()
            ?? layoutState.displayLinksByDisplay.count
        performanceCounters = PerformanceCounters(
            activeDisplayLinks: activeDisplayLinks,
            activeDisplayLinkHighWater: activeDisplayLinks
        )
    }

    func performanceSnapshot() -> PerformanceSnapshot? {
        performanceCounters?.snapshot
    }

    func endPerformanceCapture() -> PerformanceSnapshot? {
        let snapshot = performanceCounters?.snapshot
        performanceCounters = nil
        return snapshot
    }
}

extension LayoutRefreshController {
    func preserveCancelledRefreshState(_ refresh: ScheduledRefresh) {
        if refresh.kind == .fullRescan,
           layoutState.inventoryStabilityHoldFullRescans
        {
            holdInventoryStabilityFullRescan(refresh, isNewerThanHeld: false)
            return
        }
        guard var pendingRefresh = layoutState.pendingRefresh else {
            layoutState.pendingRefresh = refresh
            return
        }

        let existingPendingRefresh = pendingRefresh
        let relayoutWorkspaceScope = mergedRelayoutWorkspaceScope(
            scheduledRelayoutWorkspaceScope(refresh),
            scheduledRelayoutWorkspaceScope(existingPendingRefresh)
        )
        mergeCancelledRefreshPriority(refresh, into: &pendingRefresh)

        mergeCancelledRefreshScope(refresh, relayoutScope: relayoutWorkspaceScope, into: &pendingRefresh)

        mergeCancelledRefreshFollowUp(refresh, existingPendingRefresh: existingPendingRefresh, into: &pendingRefresh)

        layoutState.pendingRefresh = pendingRefresh
    }

    private func mergeCancelledRefreshPriority(
        _ refresh: ScheduledRefresh,
        into pendingRefresh: inout ScheduledRefresh
    ) {
        pendingRefresh.suppressesWindowActivation = pendingRefresh.suppressesWindowActivation
            || refresh.suppressesWindowActivation
        pendingRefresh.workspaceMonitorRelocations = mergedWorkspaceMonitorRelocations(
            refresh.workspaceMonitorRelocations,
            pendingRefresh.workspaceMonitorRelocations
        )
        pendingRefresh.reconcilesWorkspaceMonitorState = refresh.reconcilesWorkspaceMonitorState
            || pendingRefresh.reconcilesWorkspaceMonitorState

        if refresh.kind == .fullRescan {
            if pendingRefresh.kind == .fullRescan {
                pendingRefresh.rescanScope = refresh.rescanScope.merged(with: pendingRefresh.rescanScope)
            } else {
                pendingRefresh.rescanScope = refresh.rescanScope
                pendingRefresh.reason = refresh.reason
            }
            pendingRefresh.kind = .fullRescan
        }

        if refresh.kind == .immediateRelayout,
           pendingRefresh.kind != .fullRescan,
           pendingRefresh.kind != .windowRemoval
        {
            pendingRefresh.kind = .immediateRelayout
            pendingRefresh.reason = refresh.reason
        }

        if !refresh.windowRemovalPayloads.isEmpty {
            pendingRefresh.windowRemovalPayloads = mergeWindowRemovalPayloads(
                refresh.windowRemovalPayloads,
                with: pendingRefresh.windowRemovalPayloads
            )
            if refresh.kind == .windowRemoval,
               pendingRefresh.kind != .fullRescan,
               pendingRefresh.kind != .windowRemoval
            {
                pendingRefresh.kind = .windowRemoval
                pendingRefresh.reason = refresh.reason
            }
        }
    }

    private func mergeCancelledRefreshScope(
        _ refresh: ScheduledRefresh,
        relayoutScope relayoutWorkspaceScope: WorkspaceRefreshScope?,
        into pendingRefresh: inout ScheduledRefresh
    ) {
        if pendingRefresh.kind == .fullRescan, let relayoutWorkspaceScope {
            pendingRefresh.subsumesRelayout = true
            pendingRefresh.affectedWorkspaceIds =
                relayoutWorkspaceScope.affectedWorkspaceIds
            pendingRefresh.additionalAffectedWorkspaceIds =
                relayoutWorkspaceScope.additionalAffectedWorkspaceIds
        } else {
            let mergedScope = mergedWorkspaceRefreshScope(
                WorkspaceRefreshScope(
                    affectedWorkspaceIds: pendingRefresh.affectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: pendingRefresh.additionalAffectedWorkspaceIds
                ),
                WorkspaceRefreshScope(
                    affectedWorkspaceIds: refresh.affectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds
                )
            )
            pendingRefresh.affectedWorkspaceIds = mergedScope.affectedWorkspaceIds
            pendingRefresh.additionalAffectedWorkspaceIds =
                mergedScope.additionalAffectedWorkspaceIds
        }
    }

    private func mergeCancelledRefreshFollowUp(
        _ refresh: ScheduledRefresh,
        existingPendingRefresh: ScheduledRefresh,
        into pendingRefresh: inout ScheduledRefresh
    ) {
        let refreshIsLayout =
            refresh.kind == .immediateRelayout
                || refresh.kind == .relayout
        pendingRefresh.postLayoutActions.insert(
            contentsOf: refresh.postLayoutActions,
            at: 0
        )

        mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        if refresh.kind == .fullRescan {
            restoreCancelledFullRescanFollowUp(
                refresh,
                existingPendingRefresh: existingPendingRefresh,
                into: &pendingRefresh
            )
        } else if pendingRefresh.kind == .fullRescan {
            mergeFullRescanFollowUp(
                into: &pendingRefresh,
                from: refresh,
                absorbedPrecedesExistingFollowUp: true
            )
            if refreshIsLayout {
                removeSupersededCancelledRelayoutMetadata(
                    refresh,
                    newerFullRescan: existingPendingRefresh,
                    from: &pendingRefresh
                )
            }
        } else if pendingRefresh.kind == .windowRemoval, refreshIsLayout {
            restoreCancelledRelayoutFollowUp(
                refresh,
                existingPendingRefresh: existingPendingRefresh,
                into: &pendingRefresh
            )
        } else {
            pendingRefresh.followUpRefresh = mergeFollowUpRefresh(
                refresh.followUpRefresh,
                with: pendingRefresh.followUpRefresh
            )
        }
    }

    private func restoreCancelledFullRescanFollowUp(
        _ refresh: ScheduledRefresh,
        existingPendingRefresh: ScheduledRefresh,
        into pendingRefresh: inout ScheduledRefresh
    ) {
        pendingRefresh.followUpRefresh = refresh.followUpRefresh
        if existingPendingRefresh.kind == .immediateRelayout
            || existingPendingRefresh.kind == .relayout
        {
            let routedRelayoutMetadataToFollowUp = mergeRelayoutIntoFullRescan(
                existingPendingRefresh,
                fullRescan: &pendingRefresh
            )
            if routedRelayoutMetadataToFollowUp {
                pendingRefresh.workspaceMonitorRelocations =
                    refresh.workspaceMonitorRelocations
                pendingRefresh.reconcilesWorkspaceMonitorState =
                    refresh.reconcilesWorkspaceMonitorState
                pendingRefresh.subsumesRelayout =
                    refresh.subsumesRelayout
                pendingRefresh.affectedWorkspaceIds =
                    refresh.affectedWorkspaceIds
                pendingRefresh.additionalAffectedWorkspaceIds =
                    refresh.additionalAffectedWorkspaceIds
                absorbPostLayoutActionWorkspaceIds(
                    into: &pendingRefresh
                )
            }
        } else {
            mergeFullRescanFollowUp(
                into: &pendingRefresh,
                from: existingPendingRefresh
            )
        }
    }

    private func restoreCancelledRelayoutFollowUp(
        _ refresh: ScheduledRefresh,
        existingPendingRefresh: ScheduledRefresh,
        into pendingRefresh: inout ScheduledRefresh
    ) {
        let cancelledLayoutFollowUp = FollowUpRefresh(
            kind: refresh.kind,
            reason: refresh.reason,
            affectedWorkspaceIds: refresh.affectedWorkspaceIds,
            additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds,
            workspaceMonitorRelocations: refresh.workspaceMonitorRelocations,
            reconcilesWorkspaceMonitorState: refresh.reconcilesWorkspaceMonitorState,
            suppressesWindowActivation: refresh.suppressesWindowActivation
        )
        let cancelledFollowUp = mergeFollowUpRefresh(
            cancelledLayoutFollowUp,
            with: refresh.followUpRefresh
        )
        pendingRefresh.followUpRefresh = mergeFollowUpRefresh(
            cancelledFollowUp,
            with: pendingRefresh.followUpRefresh
        )
        pendingRefresh.workspaceMonitorRelocations =
            existingPendingRefresh.workspaceMonitorRelocations
        pendingRefresh.reconcilesWorkspaceMonitorState =
            existingPendingRefresh.reconcilesWorkspaceMonitorState
    }
}

extension LayoutRefreshController {
    func executeScheduledRelayout(refresh: ScheduledRefresh, generation: UInt64) -> Bool {
        guard !layoutState.isIncrementalRefreshInProgress else { return false }
        guard !layoutState.isImmediateLayoutInProgress else { return false }
        layoutState.isIncrementalRefreshInProgress = true
        defer { layoutState.isIncrementalRefreshInProgress = false }
        return executeRelayout(
            refresh: refresh,
            useScrollAnimationPath: false,
            recoverFocus: true,
            generation: generation
        )
    }

    func executeRelayout(
        refresh: ScheduledRefresh,
        useScrollAnimationPath: Bool,
        recoverFocus: Bool,
        generation: UInt64
    ) -> Bool {
        guard let controller else { return false }

        if controller.isFrontmostAppLockScreen() || controller.isLockScreenActive {
            return false
        }

        let currentBeforeBuild = refresh.postLayoutActions.map {
            $0.currentWorkspaces(using: controller.workspaceManager)
        }
        let pendingBeforeBuild = currentPendingPostLayoutActions()
        var plan = buildRelayoutEffectPlan(
            useScrollAnimationPath: useScrollAnimationPath,
            recoverFocus: recoverFocus,
            affectedWorkspaceIds: resolvedScheduledWorkspaceIds(refresh)
        )
        applyRefreshMetadata(refresh, includePostLayoutActions: false, to: &plan)
        if !refresh.postLayoutActions.isEmpty || !pendingBeforeBuild.isEmpty {
            let builtSeqs = Dictionary(uniqueKeysWithValues: plan.workspacePlans.map {
                ($0.workspaceId, AcceptedSeq(
                    after: $0.sessionPatch.plannedSeq,
                    domains: .layoutCommit.union(.focusCommit)
                ))
            })
            plan.postLayoutActions += zip(refresh.postLayoutActions, currentBeforeBuild).map {
                $0.forwarded(by: builtSeqs, currentAtEntry: $1)
            }
            forwardPendingPostLayoutActions(pendingBeforeBuild, by: builtSeqs)
        }
        return executeEffectPlan(plan, generation: generation)
    }

    func executeVisibilityRefresh(refresh: ScheduledRefresh, generation: UInt64) -> Bool {
        guard let controller else { return false }

        if controller.isFrontmostAppLockScreen() || controller.isLockScreenActive {
            return false
        }

        var plan = buildVisibilityEffectPlan(
            affectedWorkspaceIds: resolvedScheduledWorkspaceIds(refresh)
                .intersection(currentActiveWorkspaceIds()),
            recoverFocus: refresh.reason.recoversFocusAfterVisibilityChange
        )
        applyRefreshMetadata(refresh, to: &plan)
        return executeEffectPlan(plan, generation: generation)
    }

    func executeImmediateRelayout(refresh: ScheduledRefresh, generation: UInt64) -> Bool {
        guard !layoutState.isImmediateLayoutInProgress else { return false }
        layoutState.isImmediateLayoutInProgress = true
        defer { layoutState.isImmediateLayoutInProgress = false }
        return executeRelayout(
            refresh: refresh,
            useScrollAnimationPath: !niriHandler.scrollAnimationByDisplay.isEmpty,
            recoverFocus: false,
            generation: generation
        )
    }

    func executeWindowRemoval(refresh: ScheduledRefresh, generation: UInt64) -> Bool {
        let payloads = refresh.windowRemovalPayloads
        guard let controller else { return false }
        if controller.isFrontmostAppLockScreen() || controller.isLockScreenActive {
            return false
        }

        var plan = buildWindowRemovalEffectPlan(payloads: payloads)
        applyRefreshMetadata(refresh, to: &plan)
        return executeEffectPlan(plan, generation: generation)
    }

    func executeFullRefresh(refresh: ScheduledRefresh, generation: UInt64) async throws -> Bool {
        guard let controller else { return false }
        guard isCurrentRefreshGeneration(generation) else { return false }

        if controller.isFrontmostAppLockScreen() || controller.isLockScreenActive {
            return false
        }

        await controller.axEventHandler.awaitPendingManagedReplacementBursts(
            for: refresh.rescanScope == .all ? nil : refresh.rescanScope.targetedPIDs
        )
        try Task.checkCancellation()
        guard isCurrentRefreshGeneration(generation) else { return false }

        layoutState.activeFullEnumerationCount += 1
        defer { layoutState.activeFullEnumerationCount -= 1 }

        var plan = try await buildFullEffectPlan(
            removalPayloads: refresh.windowRemovalPayloads,
            scope: refresh.rescanScope,
            permitsMissingRetirement: !layoutState.inventoryStabilityBarrierActive,
            relayoutWorkspaceIds: refresh.subsumesRelayout
                ? resolvedScheduledWorkspaceIds(refresh)
                : nil,
            postLayoutActions: refresh.postLayoutActions
        )
        applyRefreshMetadata(refresh, includePostLayoutActions: false, to: &plan)
        try Task.checkCancellation()
        guard isCurrentRefreshGeneration(generation) else { return false }
        return executeEffectPlan(plan, generation: generation)
    }

    func isCurrentRefreshGeneration(_ generation: UInt64) -> Bool {
        generation == layoutState.refreshGeneration
    }

    func execute(_ refresh: ScheduledRefresh, generation: UInt64) async -> Bool {
        guard isCurrentRefreshGeneration(generation) else { return false }
        do {
            switch refresh.kind {
            case .fullRescan:
                return try await executeFullRefresh(refresh: refresh, generation: generation)
            case .relayout:
                return executeScheduledRelayout(refresh: refresh, generation: generation)
            case .immediateRelayout:
                return executeImmediateRelayout(refresh: refresh, generation: generation)
            case .visibilityRefresh:
                return executeVisibilityRefresh(refresh: refresh, generation: generation)
            case .windowRemoval:
                return executeWindowRemoval(refresh: refresh, generation: generation)
            }
        } catch {
            return false
        }
    }
}

extension LayoutRefreshController {
    @MainActor
    struct RefreshMerge {
        private let controller: LayoutRefreshController
        private let refresh: ScheduledRefresh
        private var pendingRefresh: ScheduledRefresh
        private var relayoutWorkspaceScope: LayoutRefreshController.WorkspaceRefreshScope?
        private let existingAffectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
        private let existingAdditionalAffectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
        private let windowRemovalPayloads: [WindowRemovalPayload]
        private var workspaceMonitorRelocations: [WindowToken: ScheduledWorkspaceMonitorRelocation]
        private var reconcilesWorkspaceMonitorState: Bool
        private let suppressesWindowActivation: Bool
        private let existingWorkspaceMonitorRelocations: [WindowToken: ScheduledWorkspaceMonitorRelocation]
        private let existingReconcilesWorkspaceMonitorState: Bool
        private var routedRelayoutMetadataToFollowUp: Bool
        init(existing: ScheduledRefresh, incoming: ScheduledRefresh, controller: LayoutRefreshController) {
            self.controller = controller
            refresh = incoming
            pendingRefresh = existing
            self.relayoutWorkspaceScope = controller.mergedRelayoutWorkspaceScope(
                controller.scheduledRelayoutWorkspaceScope(pendingRefresh),
                controller.scheduledRelayoutWorkspaceScope(refresh)
            )
            self.existingAffectedWorkspaceIds = pendingRefresh.affectedWorkspaceIds
            self.existingAdditionalAffectedWorkspaceIds =
                pendingRefresh.additionalAffectedWorkspaceIds
            self.windowRemovalPayloads = controller.mergeWindowRemovalPayloads(
                pendingRefresh.windowRemovalPayloads,
                with: refresh.windowRemovalPayloads
            )
            self.workspaceMonitorRelocations = controller.mergedWorkspaceMonitorRelocations(
                pendingRefresh.workspaceMonitorRelocations,
                refresh.workspaceMonitorRelocations
            )
            self.reconcilesWorkspaceMonitorState = pendingRefresh.reconcilesWorkspaceMonitorState
                || refresh.reconcilesWorkspaceMonitorState
            self.suppressesWindowActivation = pendingRefresh.suppressesWindowActivation
                || refresh.suppressesWindowActivation
            self.existingWorkspaceMonitorRelocations = pendingRefresh.workspaceMonitorRelocations
            self.existingReconcilesWorkspaceMonitorState =
                pendingRefresh.reconcilesWorkspaceMonitorState
            self.routedRelayoutMetadataToFollowUp = false
        }

        mutating func execute() -> ScheduledRefresh {
            switch pendingRefresh.kind {
            case .fullRescan: mergeFullRescan()
            case .visibilityRefresh: mergeVisibilityRefresh()
            case .windowRemoval: mergeWindowRemoval()
            case .immediateRelayout: mergeImmediateRelayout()
            case .relayout: mergeRelayout()
            }
            resolveWorkspaceScope()
            resolveMetadata()
            return pendingRefresh
        }
    }
}

extension LayoutRefreshController.RefreshMerge {
    private mutating func resolveWorkspaceScope() {
        if routedRelayoutMetadataToFollowUp {
            relayoutWorkspaceScope =
                controller.scheduledRelayoutWorkspaceScope(pendingRefresh)
        }
        let resolvedRelayoutWorkspaceScope = pendingRefresh.kind == .fullRescan
            ? controller.mergedRelayoutWorkspaceScope(
                relayoutWorkspaceScope,
                controller.scheduledRelayoutWorkspaceScope(pendingRefresh)
            )
            : nil
        if let resolvedRelayoutWorkspaceScope {
            pendingRefresh.subsumesRelayout = true
            pendingRefresh.affectedWorkspaceIds =
                resolvedRelayoutWorkspaceScope.affectedWorkspaceIds
            pendingRefresh.additionalAffectedWorkspaceIds =
                resolvedRelayoutWorkspaceScope.additionalAffectedWorkspaceIds
        } else {
            var mergedScope = controller.mergedWorkspaceRefreshScope(
                LayoutRefreshController.WorkspaceRefreshScope(
                    affectedWorkspaceIds: pendingRefresh.affectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: pendingRefresh.additionalAffectedWorkspaceIds
                ),
                LayoutRefreshController.WorkspaceRefreshScope(
                    affectedWorkspaceIds: existingAffectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: existingAdditionalAffectedWorkspaceIds
                )
            )
            mergedScope = controller.mergedWorkspaceRefreshScope(
                mergedScope,
                LayoutRefreshController.WorkspaceRefreshScope(
                    affectedWorkspaceIds: refresh.affectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds
                )
            )
            pendingRefresh.affectedWorkspaceIds = mergedScope.affectedWorkspaceIds
            pendingRefresh.additionalAffectedWorkspaceIds =
                mergedScope.additionalAffectedWorkspaceIds
        }
    }

    private mutating func resolveMetadata() {
        pendingRefresh.windowRemovalPayloads = windowRemovalPayloads
        pendingRefresh.workspaceMonitorRelocations = controller.mergedWorkspaceMonitorRelocations(
            pendingRefresh.workspaceMonitorRelocations,
            workspaceMonitorRelocations
        )
        pendingRefresh.reconcilesWorkspaceMonitorState =
            pendingRefresh.reconcilesWorkspaceMonitorState
                || reconcilesWorkspaceMonitorState
        pendingRefresh.suppressesWindowActivation =
            pendingRefresh.suppressesWindowActivation
                || suppressesWindowActivation
        if routedRelayoutMetadataToFollowUp {
            pendingRefresh.workspaceMonitorRelocations =
                existingWorkspaceMonitorRelocations
            pendingRefresh.reconcilesWorkspaceMonitorState =
                existingReconcilesWorkspaceMonitorState
        }
    }

    private mutating func mergeFullRescan() {
        switch refresh.kind {
        case .fullRescan:
            pendingRefresh.reason = refresh.reason
            pendingRefresh.rescanScope = pendingRefresh.rescanScope.merged(with: refresh.rescanScope)
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            controller.mergeFullRescanFollowUp(into: &pendingRefresh, from: refresh)
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        case .immediateRelayout,
             .relayout:
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            routedRelayoutMetadataToFollowUp = controller.mergeRelayoutIntoFullRescan(
                refresh,
                fullRescan: &pendingRefresh
            )
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        case .visibilityRefresh,
             .windowRemoval:
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        }
    }

    private mutating func mergeVisibilityRefresh() {
        switch refresh.kind {
        case .fullRescan,
             .windowRemoval,
             .immediateRelayout,
             .relayout:
            var upgradedRefresh = refresh
            upgradedRefresh.postLayoutActions.append(contentsOf: pendingRefresh.postLayoutActions)
            controller.mergeAbsorbedVisibility(into: &upgradedRefresh, from: pendingRefresh)
            controller.mergeAbsorbedVisibility(into: &upgradedRefresh, from: refresh)
            pendingRefresh = upgradedRefresh
        case .visibilityRefresh:
            pendingRefresh.reason = refresh.reason
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
        }
    }

    private mutating func mergeWindowRemoval() {
        switch refresh.kind {
        case .fullRescan:
            upgradeToFullRescan()
        case .windowRemoval:
            pendingRefresh.reason = refresh.reason
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        case .immediateRelayout:
            mergeWindowRemovalWithImmediateRelayout()
        case .relayout:
            mergeWindowRemovalWithRelayout()
        case .visibilityRefresh:
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        }
    }

    private mutating func mergeImmediateRelayout() {
        switch refresh.kind {
        case .fullRescan:
            upgradeToFullRescan()
        case .windowRemoval:
            upgradeToWindowRemoval()
        case .visibilityRefresh:
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        case .immediateRelayout:
            pendingRefresh.reason = refresh.reason
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            pendingRefresh.followUpRefresh = controller.mergeFollowUpRefresh(
                pendingRefresh.followUpRefresh,
                with: refresh.followUpRefresh
            )
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        case .relayout:
            mergeImmediateRelayoutWithRelayout()
        }
    }

    private mutating func mergeRelayout() {
        switch refresh.kind {
        case .fullRescan:
            upgradeToFullRescan()
        case .windowRemoval:
            upgradeToWindowRemoval()
        case .visibilityRefresh:
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        case .relayout:
            pendingRefresh.reason = refresh.reason
            pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
            pendingRefresh.followUpRefresh = controller.mergeFollowUpRefresh(
                pendingRefresh.followUpRefresh,
                with: refresh.followUpRefresh
            )
            controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
        case .immediateRelayout:
            mergeRelayoutWithImmediateRelayout()
        }
    }

    private mutating func upgradeToFullRescan() {
        var upgradedRefresh = refresh
        upgradedRefresh.postLayoutActions.insert(
            contentsOf: pendingRefresh.postLayoutActions,
            at: 0
        )
        controller.mergeFullRescanFollowUp(
            into: &upgradedRefresh,
            from: pendingRefresh,
            absorbedPrecedesExistingFollowUp: true
        )
        controller.mergeAbsorbedVisibility(into: &upgradedRefresh, from: pendingRefresh)
        controller.mergeAbsorbedVisibility(into: &upgradedRefresh, from: refresh)
        pendingRefresh = upgradedRefresh
    }

    private mutating func mergeWindowRemovalWithImmediateRelayout() {
        pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
        controller.mergeFollowUp(
            into: &pendingRefresh,
            kind: .immediateRelayout,
            reason: refresh.reason,
            affectedWorkspaceIds: refresh.affectedWorkspaceIds,
            additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds,
            workspaceMonitorRelocations: refresh.workspaceMonitorRelocations,
            reconcilesWorkspaceMonitorState: refresh.reconcilesWorkspaceMonitorState,
            suppressesWindowActivation: refresh.suppressesWindowActivation
        )
        workspaceMonitorRelocations = pendingRefresh.workspaceMonitorRelocations
        reconcilesWorkspaceMonitorState =
            pendingRefresh.reconcilesWorkspaceMonitorState
        controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
    }

    private mutating func mergeWindowRemovalWithRelayout() {
        pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
        controller.mergeFollowUp(
            into: &pendingRefresh,
            kind: .relayout,
            reason: refresh.reason,
            affectedWorkspaceIds: refresh.affectedWorkspaceIds,
            additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds,
            workspaceMonitorRelocations: refresh.workspaceMonitorRelocations,
            reconcilesWorkspaceMonitorState: refresh.reconcilesWorkspaceMonitorState,
            suppressesWindowActivation: refresh.suppressesWindowActivation
        )
        workspaceMonitorRelocations = pendingRefresh.workspaceMonitorRelocations
        reconcilesWorkspaceMonitorState =
            pendingRefresh.reconcilesWorkspaceMonitorState
        controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
    }

    private mutating func upgradeToWindowRemoval() {
        var upgradedRefresh = refresh
        upgradedRefresh.postLayoutActions.append(contentsOf: pendingRefresh.postLayoutActions)
        controller.mergeDeferredLayout(
            into: &upgradedRefresh,
            from: pendingRefresh
        )
        controller.mergeAbsorbedVisibility(into: &upgradedRefresh, from: pendingRefresh)
        controller.mergeAbsorbedVisibility(into: &upgradedRefresh, from: refresh)
        pendingRefresh = upgradedRefresh
        workspaceMonitorRelocations = refresh.workspaceMonitorRelocations
        reconcilesWorkspaceMonitorState =
            refresh.reconcilesWorkspaceMonitorState
    }

    private mutating func mergeImmediateRelayoutWithRelayout() {
        pendingRefresh.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
        controller.mergeFollowUp(
            into: &pendingRefresh,
            kind: .relayout,
            reason: refresh.reason,
            affectedWorkspaceIds: refresh.affectedWorkspaceIds,
            additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds,
            reconcilesWorkspaceMonitorState: refresh.reconcilesWorkspaceMonitorState,
            suppressesWindowActivation: refresh.suppressesWindowActivation
        )
        controller.mergeAbsorbedVisibility(into: &pendingRefresh, from: refresh)
    }

    private mutating func mergeRelayoutWithImmediateRelayout() {
        var upgradedRefresh = refresh
        upgradedRefresh.postLayoutActions.append(contentsOf: pendingRefresh.postLayoutActions)
        upgradedRefresh.followUpRefresh = controller.mergeFollowUpRefresh(
            pendingRefresh.followUpRefresh,
            with: refresh.followUpRefresh
        )
        controller.mergeFollowUp(
            into: &upgradedRefresh,
            kind: .relayout,
            reason: pendingRefresh.reason,
            affectedWorkspaceIds: pendingRefresh.affectedWorkspaceIds,
            additionalAffectedWorkspaceIds: pendingRefresh.additionalAffectedWorkspaceIds,
            reconcilesWorkspaceMonitorState: pendingRefresh.reconcilesWorkspaceMonitorState,
            suppressesWindowActivation: pendingRefresh.suppressesWindowActivation
        )
        controller.mergeAbsorbedVisibility(into: &upgradedRefresh, from: pendingRefresh)
        controller.mergeAbsorbedVisibility(into: &upgradedRefresh, from: refresh)
        pendingRefresh = upgradedRefresh
    }
}

extension LayoutRefreshController {
    func requestFullRescan(
        reason: RefreshReason,
        scope: RescanScope = .all,
        reconcilesWorkspaceMonitorState: Bool? = nil
    ) {
        assert(reason.requestRoute == .fullRescan, "Invalid full-rescan reason: \(reason)")
        scheduleFullRescan(
            reason: reason,
            scope: scope.isEmpty ? .all : scope,
            reconcilesWorkspaceMonitorState: reconcilesWorkspaceMonitorState
        )
    }

    func requestRelayout(
        reason: RefreshReason,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = [],
        suppressWindowActivation: Bool = false
    ) {
        assert(reason.requestRoute == .relayout, "Invalid relayout reason: \(reason)")
        scheduleRefreshSession(
            reason.relayoutSchedulingPolicy,
            reason: reason,
            affectedWorkspaceIds: affectedWorkspaceIds,
            suppressWindowActivation: suppressWindowActivation
        )
    }

    func requestImmediateRelayout(
        reason: RefreshReason,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = [],
        postLayout: PostLayoutAction? = nil,
        postLayoutInvalidated: PostLayoutAction? = nil,
        postLayoutDomains: InvalidationDomain = [.workspace, .layout, .focus, .fullscreen],
        postLayoutGateWorkspaceIds: Set<WorkspaceDescriptor.ID>? = nil,
        keyboardFocusTarget: RefreshPostLayoutAction.KeyboardFocusTarget? = nil
    ) {
        assert(reason.requestRoute == .immediateRelayout, "Invalid immediate-relayout reason: \(reason)")
        let postLayoutWorkspaceIds = postLayoutGateWorkspaceIds
            ?? self.postLayoutWorkspaceIds(for: affectedWorkspaceIds)
        let postLayoutAction = makePostLayoutAction(
            postLayout,
            workspaceIds: postLayoutWorkspaceIds,
            domains: postLayoutDomains,
            keyboardFocusTarget: keyboardFocusTarget,
            invalidatedAction: postLayoutInvalidated
        )
        enqueueRefresh(
            .init(
                kind: .immediateRelayout,
                reason: reason,
                affectedWorkspaceIds: affectedWorkspaceIds,
                postLayout: postLayoutAction
            )
        )
    }

    func renderInteractiveResize(for workspaceId: WorkspaceDescriptor.ID, isInteractiveMove: Bool = false) {
        guard let controller,
              let engine = controller.niriEngine,
              let monitor = controller.workspaceManager.monitor(for: workspaceId)
        else { return }
        _ = niriHandler.applyFramesOnDemand(
            wsId: workspaceId,
            state: controller.workspaceManager.niriViewportState(for: workspaceId),
            engine: engine,
            monitor: monitor,
            animationTime: nil,
            isInteractiveMove: isInteractiveMove
        )
    }

    func requestLayoutCommandRelayout(
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        postLayout: PostLayoutAction? = nil,
        postLayoutDomains: InvalidationDomain = [.workspace, .layout, .focus, .fullscreen]
    ) {
        assert(!affectedWorkspaceIds.isEmpty, "Layout command relayout must name affected workspaces")
        controller?.workspaceManager.invalidateLayout(for: affectedWorkspaceIds)
        requestImmediateRelayout(
            reason: .layoutCommand,
            affectedWorkspaceIds: affectedWorkspaceIds,
            postLayout: postLayout,
            postLayoutDomains: postLayoutDomains
        )
    }

    func requestVisibilityRefresh(
        reason: RefreshReason,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = [],
        postLayout: PostLayoutAction? = nil,
        postLayoutInvalidated: PostLayoutAction? = nil
    ) {
        assert(reason.requestRoute == .visibilityRefresh, "Invalid visibility-refresh reason: \(reason)")
        enqueueRefresh(
            .init(
                kind: .visibilityRefresh,
                reason: reason,
                affectedWorkspaceIds: affectedWorkspaceIds,
                postLayout: makePostLayoutAction(
                    postLayout,
                    workspaceIds: affectedWorkspaceIds.isEmpty
                        ? currentActiveWorkspaceIds()
                        : affectedWorkspaceIds,
                    invalidatedAction: postLayoutInvalidated
                )
            )
        )
    }

    func requestWindowRemoval(_ payload: WindowRemovalPayload, postLayout: PostLayoutAction? = nil) {
        assert(RefreshReason.windowDestroyed.requestRoute == .windowRemoval, "Invalid window-removal reason")
        enqueueRefresh(
            .init(
                kind: .windowRemoval,
                reason: .windowDestroyed,
                postLayout: makePostLayoutAction(postLayout, workspaceIds: [payload.workspaceId]),
                windowRemovalPayload: payload
            )
        )
    }

    func commitWorkspaceTransition(
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = [],
        reason: RefreshReason = .workspaceTransition,
        postLayoutGateWorkspaceIds: Set<WorkspaceDescriptor.ID>? = nil,
        postLayout: PostLayoutAction? = nil,
        postLayoutInvalidated: PostLayoutAction? = nil,
        keyboardFocusTarget: RefreshPostLayoutAction.KeyboardFocusTarget? = nil
    ) {
        requestImmediateRelayout(
            reason: reason,
            affectedWorkspaceIds: affectedWorkspaces,
            postLayout: postLayout,
            postLayoutInvalidated: postLayoutInvalidated,
            postLayoutGateWorkspaceIds: postLayoutGateWorkspaceIds,
            keyboardFocusTarget: keyboardFocusTarget
        )
    }

    func makePostLayoutAction(
        _ postLayout: PostLayoutAction?,
        workspaceIds: Set<WorkspaceDescriptor.ID>,
        domains: InvalidationDomain = [.workspace, .layout, .focus, .fullscreen],
        keyboardFocusTarget: RefreshPostLayoutAction.KeyboardFocusTarget? = nil,
        invalidatedAction: PostLayoutAction? = nil
    ) -> RefreshPostLayoutAction? {
        guard let postLayout else { return nil }
        guard let controller, !workspaceIds.isEmpty else { return nil }
        let plannedSeq = controller.workspaceManager.worldSeq
        var seqs: [WorkspaceDescriptor.ID: UInt64] = [:]
        seqs.reserveCapacity(workspaceIds.count)
        for workspaceId in workspaceIds {
            seqs[workspaceId] = plannedSeq
        }
        return RefreshPostLayoutAction(
            workspaceSeqs: seqs,
            domains: domains,
            keyboardFocusTarget: keyboardFocusTarget,
            action: postLayout,
            invalidatedAction: invalidatedAction
        )
    }

    func acceptedPostLayoutAction(
        _ postLayout: PostLayoutAction?,
        workspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> RefreshPostLayoutAction? {
        guard let action = makePostLayoutAction(postLayout, workspaceIds: workspaceIds),
              let controller,
              action.isCurrent(using: controller.workspaceManager)
        else {
            return nil
        }
        return action
    }

    private func postLayoutWorkspaceIds(
        for affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> Set<WorkspaceDescriptor.ID> {
        affectedWorkspaceIds.isEmpty ? currentActiveWorkspaceIds() : affectedWorkspaceIds
    }

    private func scheduleFullRescan(
        reason: RefreshReason,
        scope: RescanScope,
        reconcilesWorkspaceMonitorState: Bool?
    ) {
        enqueueRefresh(
            .init(
                kind: .fullRescan,
                reason: reason,
                rescanScope: scope,
                reconcilesWorkspaceMonitorState: reconcilesWorkspaceMonitorState
            )
        )
    }

    private func scheduleRefreshSession(
        _ policy: RelayoutSchedulingPolicy,
        reason: RefreshReason,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = [],
        suppressWindowActivation: Bool = false
    ) {
        if policy.shouldDropWhileBusy {
            if layoutState.isIncrementalRefreshInProgress || layoutState.isImmediateLayoutInProgress {
                return
            }
            if !niriHandler.scrollAnimationByDisplay.isEmpty {
                return
            }
        }
        let refresh = ScheduledRefresh(
            kind: .relayout,
            reason: reason,
            affectedWorkspaceIds: affectedWorkspaceIds,
            suppressesWindowActivation: suppressWindowActivation
        )
        let debounce = policy.debounceInterval
        if debounce > 0 {
            enqueueDebouncedRelayout(refresh, debounce: debounce)
        } else {
            enqueueRefresh(refresh)
        }
    }

    private func enqueueDebouncedRelayout(_ refresh: ScheduledRefresh, debounce intervalNanos: UInt64) {
        if layoutState.activeRefresh != nil {
            enqueueRefresh(refresh)
            return
        }
        performanceCounters?.refreshesEnqueued &+= 1
        mergePendingRefresh(refresh)
        guard layoutState.pendingDebounceTask == nil else { return }
        layoutState.pendingDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: intervalNanos)
            guard let self else { return }
            self.layoutState.pendingDebounceTask = nil
            self.startNextRefreshIfNeeded()
        }
    }

    func selectTabInNiri(
        info: TabRailInfo,
        visualIndex: Int,
        expectedToken: WindowToken?
    ) {
        niriHandler.selectTabInNiri(
            info: info,
            visualIndex: visualIndex,
            expectedToken: expectedToken
        )
    }
}

extension LayoutRefreshController {
    func fullRescanAdmissionAssignment(
        _ window: FullRescanEvaluatedWindow,
        defaultWorkspace: WorkspaceDescriptor.ID,
        context: FullRescanMutationContext
    ) -> FullRescanAdmissionAssignment {
        let controller = context.controller
        let pid = window.identity.token.pid
        let winId = window.identity.token.windowId
        let existingEntry = window.identity.existingEntry
        let appFullscreen = window.decision.appFullscreen
        let decision = window.decision.evaluation.decision
        let deferredTrackedEntry = window.decision.deferredTrackedEntry
        let shouldPreservePreFullscreenState = window.decision.shouldPreservePreFullscreenState
        if let existingEntry {
            if shouldPreservePreFullscreenState {
                controller.workspaceManager.restoreNativeFullscreenRecord(for: existingEntry.token)
                markNativeFullscreenRestoredForFrameApply(existingEntry.token)
                let restoredEntry = controller.workspaceManager.entry(for: existingEntry.token) ?? existingEntry
                return .init(
                    workspaceId: restoredEntry.workspaceId,
                    ruleEffects: restoredEntry.ruleEffects,
                    admissionHints: restoredEntry.admissionHints
                )
            } else if appFullscreen {
                _ = controller.workspaceManager.markNativeFullscreenSuspended(
                    existingEntry.token,
                    ownsNativeFocus: false
                )
                let existingAssignment = controller.workspaceAssignment(pid: pid, windowId: winId)
                return .init(
                    workspaceId: deferredTrackedEntry?.workspaceId ?? existingAssignment ?? defaultWorkspace,
                    ruleEffects: deferredTrackedEntry?.ruleEffects ?? decision.ruleEffects,
                    admissionHints: deferredTrackedEntry?.admissionHints ?? decision.admissionHints
                )
            } else if let deferredTrackedEntry {
                return .init(
                    workspaceId: deferredTrackedEntry.workspaceId,
                    ruleEffects: deferredTrackedEntry.ruleEffects,
                    admissionHints: deferredTrackedEntry.admissionHints
                )
            }
        }
        let existingAssignment = controller.workspaceAssignment(pid: pid, windowId: winId)
        return .init(
            workspaceId: existingAssignment ?? defaultWorkspace,
            ruleEffects: decision.ruleEffects,
            admissionHints: decision.admissionHints
        )
    }

    func prepareFullRescanAdmission(
        _ window: FullRescanEvaluatedWindow,
        trackedMode: TrackedWindowMode,
        assignment: FullRescanAdmissionAssignment,
        initialPlacement: WorkspacePlacementResolution?,
        context: FullRescanMutationContext
    ) -> FullRescanAdmission {
        let controller = context.controller
        let existingEntry = window.identity.existingEntry
        let refreshedEntry = existingEntry
            .flatMap { controller.workspaceManager.entry(for: $0.token) }
            ?? existingEntry
        let admittedMode = refreshedEntry?.mode ?? trackedMode
        let metadata = fullRescanReplacementMetadata(
            window,
            refreshedEntry: refreshedEntry,
            assignment: assignment,
            admittedMode: admittedMode
        )
        var resolvedMonitorId: Monitor.ID?
        let placement = if let initialPlacement, refreshedEntry == nil,
                           initialPlacement.workspaceId == assignment.workspaceId,
                           let createContext = window.decision.createPlacementContext,
                           !window.decision.appFullscreen, window.candidate.minimizedAttribute != true,
                           window.candidate.windowServerInfo?.isOrderedIn != false
        {
            controller.initialPlacement(
                for: window.identity.token, metadata: metadata,
                context: InitialPlacementContext(initialPlacement.rung, captured: createContext),
                resolvedMonitorId: &resolvedMonitorId
            )
        } else {
            Optional<InitialWindowPlacement>.none
        }
        return FullRescanAdmission(
            assignment: assignment,
            refreshedEntry: refreshedEntry,
            admittedMode: admittedMode,
            managedReplacementMetadata: metadata,
            initialPlacement: placement, resolvedMonitorId: resolvedMonitorId
        )
    }

    private func fullRescanReplacementMetadata(
        _ window: FullRescanEvaluatedWindow,
        refreshedEntry: WindowState?,
        assignment: FullRescanAdmissionAssignment,
        admittedMode: TrackedWindowMode
    ) -> ManagedReplacementMetadata {
        let bundleId = window.identity.bundleId
        let evaluation = window.decision.evaluation
        let wsForWindow = assignment.workspaceId
        let parentWindowId = if let windowServer = evaluation.facts.windowServer {
            windowServer.parentId == 0 ? nil : windowServer.parentId
        } else {
            refreshedEntry?.managedReplacementMetadata?.parentWindowId
        }
        return ManagedReplacementMetadata(
            bundleId: evaluation.facts.ax.bundleId ?? bundleId ?? refreshedEntry?.managedReplacementMetadata?
                .bundleId,
            workspaceId: wsForWindow,
            mode: admittedMode,
            role: evaluation.facts.ax.role ?? refreshedEntry?.managedReplacementMetadata?.role,
            subrole: evaluation.facts.ax.subrole ?? refreshedEntry?.managedReplacementMetadata?.subrole,
            title: evaluation.facts.ax.title ?? refreshedEntry?.managedReplacementMetadata?.title,
            windowLevel: evaluation.facts.windowServer?.level ?? refreshedEntry?.managedReplacementMetadata?
                .windowLevel,
            parentWindowId: parentWindowId,
            frame: evaluation.facts.windowServer?.frame ?? refreshedEntry?.managedReplacementMetadata?.frame,
            transientWindowServerEvidence: refreshedEntry?.managedReplacementMetadata?
                .transientWindowServerEvidence == true
                || evaluation.facts.windowServer?.hasTransientSurfaceEvidence == true,
            degradedWindowServerChildEvidence: refreshedEntry?.managedReplacementMetadata?
                .degradedWindowServerChildEvidence == true
                || evaluation.facts.degradedWindowServerChildEvidence,
            isModal: evaluation.facts.ax.isModal ?? refreshedEntry?.managedReplacementMetadata?.isModal
        )
    }

    func admitFullRescanWindow(
        _ window: FullRescanEvaluatedWindow,
        admission: FullRescanAdmission,
        context: FullRescanMutationContext
    ) -> WindowToken {
        let controller = context.controller
        let ax = window.candidate.axRef
        let pid = window.identity.token.pid
        let winId = window.identity.token.windowId
        let appFullscreen = window.decision.appFullscreen
        let shouldPreservePreFullscreenState = window.decision.shouldPreservePreFullscreenState
        let refreshedEntry = admission.refreshedEntry
        let admittedMode = admission.admittedMode
        let managedReplacementMetadata = admission.managedReplacementMetadata
        let wsForWindow = admission.assignment.workspaceId
        let ruleEffects = admission.assignment.ruleEffects
        let admissionHints = admission.assignment.admissionHints
        let isMinimized = refreshedEntry?.observedState.isMinimized ?? window.candidate.minimizedAttribute ?? false
        if let refreshedEntry,
           !Self.shouldReadmitTrackedWindow(
               entry: refreshedEntry,
               target: .init(
                   workspaceId: wsForWindow,
                   mode: admittedMode,
                   ruleEffects: ruleEffects
               ),
               shouldPreservePreFullscreenState: shouldPreservePreFullscreenState,
               appFullscreen: appFullscreen
           )
        {
            _ = controller.workspaceManager.setManagedReplacementMetadata(
                managedReplacementMetadata,
                for: refreshedEntry.token
            )
            return refreshedEntry.token
        } else {
            if isMinimized {
                controller.axManager.setWindowNativeSuppressed(true, token: window.identity.token)
            }
            return controller.workspaceManager.addWindow(
                ax,
                pid: pid,
                windowId: winId,
                to: wsForWindow,
                mode: admittedMode,
                ruleEffects: ruleEffects,
                admissionHints: admissionHints,
                allowsNativeFocusAdoption: !appFullscreen && !isMinimized
                    && window.candidate.windowServerInfo?.isOrderedIn != false,
                isMinimized: isMinimized,
                managedReplacementMetadata: managedReplacementMetadata,
                initialPlacement: admission.initialPlacement, resolvedMonitorId: admission.resolvedMonitorId
            )
        }
    }
}

extension LayoutRefreshController {
    func reconcileFullRescanBindings(
        context: FullRescanMutationContext
    ) {
        let controller = context.controller
        let scope = context.scope
        let enumerationSnapshot = context.enumerationSnapshot
        let retainedEntries = controller.workspaceManager.allEntries()
        let scopedBindingPIDs: Set<pid_t>? = switch scope {
        case .all:
            nil
        case let .targeted(appPIDs, _, _, _):
            Set(
                enumerationSnapshot.successfullyEnumeratedPIDs
                    .union(
                        controller.axManager.pendingManagedWindowBindingRetryPIDs(
                            intersecting: appPIDs
                        )
                    )
                    .filter { pid in
                        AppAXContextRegistry.contexts[pid] != nil
                            || retainedEntries.contains { $0.pid == pid }
                    }
            )
        }
        controller.axManager.reconcileManagedWindowBindings(
            retainedEntries,
            scopedPIDs: scopedBindingPIDs
        )
        controller.axEventHandler.pruneIdentityAliases(
            retainingWindowIds: Set(retainedEntries.map(\.windowId))
                .union(controller.axEventHandler.activeAdmissionRetryWindowIds)
                .union(controller.axEventHandler.admissionQuarantineByWindowId.keys)
        )
    }
}
