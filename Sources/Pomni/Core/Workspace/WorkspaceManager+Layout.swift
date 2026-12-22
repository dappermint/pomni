// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    typealias NativeFullscreenTransition = WorkspaceNativeFullscreenTransition
    typealias NativeFullscreenRecord = WorkspaceNativeFullscreenRecord

    func removeAnimationMotions<S: Sequence>(
        for workspaceIds: S
    ) where S.Element == WorkspaceDescriptor.ID {
        let activeWorkspaceIds = Set(workspaceIds.filter { animationDriver.hasMotion(in: $0) })
        guard !activeWorkspaceIds.isEmpty else { return }
        onAnimationMotionsWillBeRemoved?(activeWorkspaceIds)
        animationDriver.removeMotions(for: activeWorkspaceIds)
    }
}

extension WorkspaceManager {
    @discardableResult
    func withEngineMutationScope<T>(
        in workspaceId: WorkspaceDescriptor.ID? = nil,
        label: String = "engine_mutation",
        source: WMEventSource = .command,
        _ body: () -> T
    ) -> T {
        var result: T?
        commitWorldScope(in: workspaceId, label: label, source: source) { result = body() }
        return result!
    }

    @discardableResult
    func withBatchedLayoutBuild(_ build: () -> [WorkspaceLayoutPlan]) -> [WorkspaceLayoutPlan] {
        var plans: [WorkspaceLayoutPlan] = []
        commitWorldScope(in: nil, label: "layout_build", source: .layoutRefresh) {
            plans = build()
            for index in plans.indices {
                guard let viewportState = plans[index].sessionPatch.viewportState else { continue }
                self.applyViewportInBatch(viewportState, for: plans[index].workspaceId)
                plans[index].sessionPatch.viewportState = nil
            }
            let committedSeq = self.worldSeq
            for index in plans.indices {
                plans[index].sessionPatch.plannedSeq = committedSeq
            }
        }
        return plans
    }

    @discardableResult
    func withBatchedWorkspaceMove(
        sourceWorkspaceId: WorkspaceDescriptor.ID,
        targetWorkspaceId: WorkspaceDescriptor.ID,
        _ engineMove: (inout ViewportState, inout ViewportState)
            -> (result: NiriLayoutEngine.WorkspaceMoveResult, tokens: [WindowToken])?
    ) -> NiriLayoutEngine.WorkspaceMoveResult? {
        var sourceState = niriViewportState(for: sourceWorkspaceId)
        var targetState = niriViewportState(for: targetWorkspaceId)
        var captured: NiriLayoutEngine.WorkspaceMoveResult?
        commitWorldEvent(
            .userCommand(workspaceId: nil, label: "workspace_move", source: .command),
            monitors: monitors,
            preMutate: {
                guard let moved = engineMove(&sourceState, &targetState) else { return }
                captured = moved.result
                self.normalizeNiriRefreshRate(&sourceState, for: sourceWorkspaceId)
                self.normalizeNiriRefreshRate(&targetState, for: targetWorkspaceId)
                self.applyViewportInBatch(sourceState, for: sourceWorkspaceId)
                self.applyViewportInBatch(targetState, for: targetWorkspaceId)
                for token in moved.tokens {
                    self.setWorkspace(for: token, to: targetWorkspaceId)
                }
                self.captureLiveNiriPlacements(containing: moved.tokens, in: targetWorkspaceId)
            },
            resolvePlan: { plan, _, _ in plan }
        )
        return captured
    }

    func withBatchedNiriSourceMutation(
        workspaceId: WorkspaceDescriptor.ID,
        _ engineMutation: (inout ViewportState) -> Void
    ) {
        var sourceState = niriViewportState(for: workspaceId)
        commitWorldEvent(
            .userCommand(workspaceId: nil, label: "niri_source_mutation", source: .command),
            monitors: monitors,
            preMutate: {
                engineMutation(&sourceState)
                self.normalizeNiriRefreshRate(&sourceState, for: workspaceId)
                self.applyViewportInBatch(sourceState, for: workspaceId)
            },
            resolvePlan: { plan, _, _ in plan }
        )
    }

    func invalidateNiriCachedPrimarySpans() {
        guard let niriEngine else { return }
        withEngineMutationScope(label: "gap_settings_changed") {
            niriEngine.invalidateCachedPrimarySpans()
        }
    }
}

extension WorkspaceManager {
    func commitNiriBatch(_ plan: NiriBatchPlan) -> Bool {
        guard worldSeq == plan.seq, let engine = niriEngine, !engine.isMutationSanctioned else { return false }
        guard !plan.edits.isEmpty else { return true }
        let before = plan.viewports.map { recordedViewportStates[$0.workspaceId] }
        commitWorldEvent(
            .userCommand(workspaceId: nil, label: "niri_batch", source: .command),
            monitors: monitors,
            preMutate: { applyNiriBatch(plan) },
            resolvePlan: { plan, _, _ in plan }
        )
        for (patch, previous) in zip(plan.viewports, before) {
            animationDriver.reconcileViewportCommit(
                workspaceId: patch.workspaceId, previous: previous,
                next: niriViewportState(for: patch.workspaceId), transition: OffsetTransition()
            )
        }
        noteInvalidation(workspaceIds: plan.workspaceIds, domains: [.workspace, .focus])
        schedulePersistedWindowRestoreCatalogSave()
        return true
    }
}

extension WorkspaceManager {
    func niriViewportState(for workspaceId: WorkspaceDescriptor.ID) -> ViewportState {
        recordedViewportStates[workspaceId] ?? ViewportState()
    }

    func normalizeNiriRefreshRate(
        _ state: inout ViewportState,
        for workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let refreshRate = niriEngine?.monitorForWorkspace(workspaceId)?.refreshRate else { return }
        state.displayRefreshRate = refreshRate
    }

    func updateNiriViewportState(
        _ state: ViewportState,
        for workspaceId: WorkspaceDescriptor.ID
    ) {
        var state = state
        normalizeNiriRefreshRate(&state, for: workspaceId)
        recordReconcileEvent(
            .viewportChanged(
                workspaceId: workspaceId,
                state: state,
                source: .workspaceManager
            )
        )
    }

    func niriViewportChangeRequiresInvalidation(
        previous: ViewportState?,
        next: ViewportState,
        pendingOffsetAnimation: Bool
    ) -> Bool {
        guard let previous else {
            return next.selectedNodeId != nil || !pendingOffsetAnimation
        }
        if previous.selectedNodeId != next.selectedNodeId {
            return true
        }
        if previous.activeColumnIndex != next.activeColumnIndex {
            return true
        }
        if previous.viewOffset != next.viewOffset {
            return true
        }
        if previous.fullscreenViewportRestore != next.fullscreenViewportRestore {
            return true
        }
        if previous.activatePrevColumnOnRemoval != next.activatePrevColumnOnRemoval {
            return true
        }
        return false
    }

    @discardableResult
    func withNiriViewportState<Result>(
        for workspaceId: WorkspaceDescriptor.ID,
        committingIf shouldCommit: (Result) -> Bool = { _ in true },
        _ mutate: (inout ViewportState) -> Result
    ) -> Result {
        var state = niriViewportState(for: workspaceId)
        return withEngineMutationScope(in: workspaceId, label: "viewport_mutation") {
            let result = mutate(&state)
            if shouldCommit(result) {
                self.normalizeNiriRefreshRate(&state, for: workspaceId)
                self.applyViewportInBatch(state, for: workspaceId)
            }
            return result
        }
    }
}

extension WorkspaceManager {
    func applyActionPlan(
        _ plan: ActionPlan,
        to token: WindowToken?
    ) -> ActionPlan {
        var resolvedPlan = plan
        resolvedPlan.restoreIntent = nil

        if let restoreRefresh = plan.restoreRefresh {
            applyRestoreRefresh(restoreRefresh)
        }

        applyPlannedFocusAndViewport(plan)

        if let topologyTransition = plan.topologyTransition {
            applyTopologyTransition(topologyTransition)
            notifySessionStateChanged()
        }

        guard let token else {
            if resolvedPlan.restoreRefresh?.refreshRestoreIntents == true || resolvedPlan.topologyTransition != nil {
                schedulePersistedWindowRestoreCatalogSave()
            }
            return resolvedPlan
        }

        if let persistedHydration = plan.persistedHydration {
            _ = applyPersistedHydrationMutation(persistedHydration, to: token)
        }

        if let restoreIntent = applyPlannedWindowState(plan, to: token) {
            resolvedPlan.restoreIntent = restoreIntent
        }
        if !resolvedPlan.isEmpty {
            schedulePersistedWindowRestoreCatalogSave()
        }

        return resolvedPlan
    }

    @discardableResult
    func applyFocusReconcileEvent(_ event: WMEvent) -> Bool {
        let previousFocusSession = focusSessionSnapshot
        recordReconcileEvent(event)
        return focusSessionSnapshot != previousFocusSession
    }

    func plannedRestoreRefresh(
        from eventPlan: RestorePlanner.EventPlan,
        snapshot: ReconcileSnapshot
    ) -> RestoreRefreshPlan? {
        let hasInteractionChange = eventPlan.interactionMonitorId != snapshot.interactionMonitorId
            || eventPlan.previousInteractionMonitorId != snapshot.previousInteractionMonitorId
        guard eventPlan.refreshRestoreIntents || hasInteractionChange else {
            return nil
        }

        return RestoreRefreshPlan(
            refreshRestoreIntents: eventPlan.refreshRestoreIntents,
            interactionMonitorId: eventPlan.interactionMonitorId,
            previousInteractionMonitorId: eventPlan.previousInteractionMonitorId
        )
    }
}

extension WorkspaceManager {
    @discardableResult
    func recordReconcileEvent(_ event: WMEvent, preMutate: () -> Void = {}) -> ReconcileTxn {
        if case let .viewportForgotten(workspaceIds, _) = event {
            removeAnimationMotions(for: workspaceIds)
        }
        let previousFocus = focusSessionSnapshot
        let viewportWorkspaceId = viewportWorkspaceId(for: event)
        let previousViewport = viewportWorkspaceId.flatMap { recordedViewportStates[$0] }
        let txn = commitWorldEvent(
            event,
            monitors: monitors,
            preMutate: preMutate,
            resolvePlan: { plan, token, snapshot in
                let plan = self.resolvedRestorePlan(plan, for: token, event: event, snapshot: snapshot)
                return self.applyActionPlan(plan, to: token)
            }
        )
        if case let .workspaceAssigned(token, _, destination, _, _) = event,
           entry(for: token)?.target.hostedMetadata?.role == .main
        {
            onHostedFamilyWorkspaceChanged?(token, destination)
        }
        if txn.plan.mutatesRuntimeState || eventRequiresRuntimeInvalidation(event) {
            noteInvalidation(for: event, plan: txn.plan)
        }
        noteAuxiliaryFocusInvalidationIfNeeded(for: event, previousFocus: previousFocus, plan: txn.plan)
        if let viewportWorkspaceId {
            noteViewportInvalidationIfNeeded(
                for: viewportWorkspaceId,
                previousViewport: previousViewport,
                pendingOffsetAnimation: viewportEventState(for: event)?.hasPendingOffsetAnimation == true
            )
            if let eventState = viewportEventState(for: event) {
                animationDriver.reconcileViewportCommit(
                    workspaceId: viewportWorkspaceId,
                    previous: previousViewport,
                    next: recordedViewportStates[viewportWorkspaceId] ?? eventState,
                    transition: eventState.offsetTransition
                )
            }
        }
        return txn
    }

    private func resolvedRestorePlan(
        _ plan: ActionPlan,
        for token: WindowToken?,
        event: WMEvent,
        snapshot: ReconcileSnapshot
    ) -> ActionPlan {
        var plan = plan
        let restoreEventPlan = RestorePlanner().planEvent(
            .init(
                event: event,
                snapshot: snapshot,
                monitors: monitors
            )
        )
        if let restoreRefresh = plannedRestoreRefresh(
            from: restoreEventPlan,
            snapshot: snapshot
        ) {
            plan.restoreRefresh = restoreRefresh
        }
        if plan.lifecyclePhase != .destroyed, let token,
           let persistedHydration = plannedPersistedHydrationMutation(for: token)
        {
            plan = mergePersistedHydration(
                persistedHydration,
                into: plan,
                existingEntry: windowQueries.entry(for: token)
            )
        }
        if !restoreEventPlan.notes.isEmpty {
            plan.notes.append(contentsOf: restoreEventPlan.notes)
        }
        return plan
    }
}

extension WorkspaceManager {
    func recordLayoutOperation(
        _ operation: LayoutOperation,
        in workspaceId: WorkspaceDescriptor.ID,
        source: WMEventSource = .command,
        preMutate: () -> Void = {}
    ) {
        recordReconcileEvent(
            .layoutOperationPerformed(workspaceId: workspaceId, operation: operation, source: source),
            preMutate: preMutate
        )
    }

    func viewportWorkspaceId(for event: WMEvent) -> WorkspaceDescriptor.ID? {
        switch event {
        case let .selectionChanged(workspaceId, _, _),
             let .viewportChanged(workspaceId, _, _):
            workspaceId
        case let .viewportCommitted(workspaceId, _, _):
            workspaceId
        default:
            nil
        }
    }

    func viewportEventState(for event: WMEvent) -> ViewportState? {
        switch event {
        case let .viewportChanged(_, state, _):
            state
        case let .viewportCommitted(_, state, _):
            state
        default:
            nil
        }
    }

    func noteViewportInvalidationIfNeeded(
        for workspaceId: WorkspaceDescriptor.ID,
        previousViewport: ViewportState?,
        pendingOffsetAnimation: Bool
    ) {
        guard let nextViewport = recordedViewportStates[workspaceId],
              niriViewportChangeRequiresInvalidation(
                  previous: previousViewport,
                  next: nextViewport,
                  pendingOffsetAnimation: pendingOffsetAnimation
              )
        else {
            return
        }
        noteInvalidation(workspaceId: workspaceId, domains: [.workspace, .layout])
    }
}

extension WorkspaceManager {
    func isInactiveTabMember(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let engine = niriEngine,
              let window = engine.findNode(for: token, in: workspaceId),
              let column = engine.column(of: window),
              column.isTabbed,
              !engine.isExcludedFromProjection(token, in: workspaceId),
              let activeWindow = engine.projectedActiveWindow(in: column, workspaceId: workspaceId)
        else {
            return false
        }
        return activeWindow !== window
    }

    func reconcileSnapshot() -> ReconcileSnapshot {
        var snapshot = reconcileReductionSnapshot()
        populateReconcileLayouts(&snapshot)
        return snapshot
    }

    func reconcileReductionSnapshot() -> ReconcileSnapshot {
        ReconcileSnapshot(
            topologyProfile: currentTopologyProfile(),
            focusSession: focusSessionSnapshot,
            windows: windowQueries.reconcileWindowSnapshots(),
            viewports: recordedViewportStates
        )
    }

    func populateReconcileLayouts(_ snapshot: inout ReconcileSnapshot) {
        var workspaceIds: Set<WorkspaceDescriptor.ID> = []
        do {
            let windows = snapshot.windows.span
            workspaceIds.reserveCapacity(min(windows.count, workspaceCatalog.count))
            for index in 0 ..< windows.count {
                workspaceIds.insert(windows[index].workspaceId)
            }
        }
        var layouts: [WorkspaceDescriptor.ID: LayoutTopology] = [:]
        for workspaceId in workspaceIds {
            let topology = layoutTopology(for: workspaceId)
            if topology.hasColumns {
                layouts[workspaceId] = topology
            }
        }
        snapshot.layouts = layouts
    }
}

extension WorkspaceManager {
    func invalidateSettingsProjectionCaches() {
        projections.invalidateSettingsProjectionCaches()
    }

    func invalidateWorkspaceProjectionCaches() {
        projections.invalidateWorkspaceProjectionCaches()
    }

    func sortedMonitors() -> [Monitor] {
        projections.sortedMonitors()
    }

    func currentTopologyProfile() -> TopologyProfile {
        projections.currentTopologyProfile()
    }

    func configuredWorkspaceNames() -> [String] {
        projections.configuredWorkspaceNames()
    }

    func configuredWorkspaceNameSet() -> Set<String> {
        projections.configuredWorkspaceNameSet()
    }

    func monitorDescriptionByWorkspaceName() -> [String: MonitorDescription] {
        projections.monitorDescriptionByWorkspaceName()
    }

    func workspaceIdsByMonitor() -> [Monitor.ID: [WorkspaceDescriptor.ID]] {
        projections.workspaceIdsByMonitor()
    }

    func monitorIdShowingWorkspace(_ workspaceId: WorkspaceDescriptor.ID) -> Monitor.ID? {
        projections.monitorIdShowingWorkspace(workspaceId)
    }

    func isWorkspaceOutsideVisibleSessions(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        let sessions = monitorSessionSnapshots
        let currentMonitors = monitors.span
        for index in currentMonitors.indices {
            guard let visible = sessions[currentMonitors[index].id]?.visibleWorkspaceId,
                  visible != workspaceId, workspaceCatalog.contains(visible)
            else { return false }
        }
        return !currentMonitors.isEmpty
    }

    func visibleWorkspaceIds() -> Set<WorkspaceDescriptor.ID> {
        projections.visibleWorkspaceIds()
    }

    func visibleWorkspaceMap() -> [Monitor.ID: WorkspaceDescriptor.ID] {
        projections.visibleWorkspaceMap()
    }
}

extension WorkspaceManager {
    func mergePersistedHydration(
        _ hydration: PersistedHydrationMutation,
        into plan: ActionPlan,
        existingEntry: WindowState?
    ) -> ActionPlan {
        var mergedPlan = plan
        let monitorId = hydration.monitorId

        var observedState = mergedPlan.observedState
            ?? existingEntry?.observedState
            ?? ObservedWindowState.initial(
                workspaceId: hydration.workspaceId,
                monitorId: monitorId
            )
        observedState.workspaceId = hydration.workspaceId
        observedState.monitorId = monitorId ?? observedState.monitorId
        mergedPlan.observedState = observedState

        var desiredState = mergedPlan.desiredState
            ?? existingEntry?.desiredState
            ?? DesiredWindowState.initial(
                workspaceId: hydration.workspaceId,
                monitorId: monitorId,
                disposition: hydration.targetMode
            )
        desiredState.workspaceId = hydration.workspaceId
        desiredState.monitorId = monitorId ?? desiredState.monitorId
        desiredState.disposition = hydration.targetMode
        if let floatingFrame = hydration.floatingFrame {
            desiredState.floatingFrame = floatingFrame
            desiredState.rescueEligible = true
        } else if hydration.targetMode == .floating {
            desiredState.rescueEligible = true
        }
        mergedPlan.desiredState = desiredState
        mergedPlan.lifecyclePhase = hydration.targetMode == .floating ? .floating : .tiled
        mergedPlan.persistedHydration = hydration
        mergedPlan.notes.append("persisted_hydration")
        return mergedPlan
    }
}

extension WorkspaceManager {
    @discardableResult
    func recordTopologyChange(to newMonitors: [Monitor]) -> ReconcileTxn {
        let normalizedMonitors = newMonitors.isEmpty ? [Monitor.fallback()] : newMonitors
        let snapshot = reconcileSnapshot()
        let topologyResolutionContext = monitorResolutionContext(for: normalizedMonitors)
        let topologyPlan = plannedTopologyChange(
            to: normalizedMonitors,
            snapshot: snapshot,
            topologyResolutionContext: topologyResolutionContext
        )
        let event = WMEvent.topologyChanged(
            displays: topologyResolutionContext.topologyProfile.displays,
            source: .workspaceManager
        )

        let txn = commitWorldEvent(
            event,
            monitors: normalizedMonitors,
            resolvePlan: { plan, _, _ in
                var plan = plan
                plan.topologyTransition = TopologyTransitionPlan(
                    previousMonitors: topologyPlan.previousMonitors,
                    newMonitors: topologyPlan.newMonitors,
                    visibleAssignments: topologyPlan.visibleAssignments,
                    disconnectedVisibleWorkspaceCache: topologyPlan.disconnectedVisibleWorkspaceCache,
                    interactionMonitorId: topologyPlan.interactionMonitorId,
                    previousInteractionMonitorId: topologyPlan.previousInteractionMonitorId,
                    refreshRestoreIntents: topologyPlan.refreshRestoreIntents
                )
                plan.notes.append("restore_refresh=topology")
                if !topologyPlan.notes.isEmpty {
                    plan.notes.append(contentsOf: topologyPlan.notes)
                }
                return self.applyActionPlan(plan, to: nil)
            }
        )
        if txn.plan.mutatesRuntimeState || eventRequiresRuntimeInvalidation(event) {
            noteInvalidation(for: event, plan: txn.plan)
        }
        return txn
    }

    private func plannedTopologyChange(
        to normalizedMonitors: [Monitor],
        snapshot: ReconcileSnapshot,
        topologyResolutionContext: MonitorResolutionContext
    ) -> MonitorTopologyRestorePlan {
        let runtimeOverrideReconnectPreferences = runtimeOverrideReconnectAssignments(
            previousMonitors: monitors,
            newMonitors: normalizedMonitors
        )
        return MonitorTopologyRestorePlanner.plan(
            .init(
                snapshot: snapshot,
                previousMonitors: monitors,
                newMonitors: normalizedMonitors,
                visibleWorkspaceMap: activeVisibleWorkspaceMap(),
                disconnectedVisibleWorkspaceCache: disconnectedWorkspaceAssignments,
                runtimeOverrideReconnectPreferences: runtimeOverrideReconnectPreferences,
                interactionMonitorId: focusSessionSnapshot.interactionMonitorId,
                previousInteractionMonitorId: focusSessionSnapshot.previousInteractionMonitorId,
                workspaceExists: { [weak self] workspaceId in
                    self?.descriptor(for: workspaceId) != nil
                },
                homeMonitorId: { [weak self] workspaceId, monitors in
                    guard let self else { return nil }
                    let context = monitors == topologyResolutionContext.monitors
                        ? topologyResolutionContext
                        : self.monitorResolutionContext(for: monitors)
                    return self.homeMonitor(for: workspaceId, context: context)?.id
                },
                effectiveMonitorId: { [weak self] workspaceId, monitors in
                    guard let self else { return nil }
                    let context = monitors == topologyResolutionContext.monitors
                        ? topologyResolutionContext
                        : self.monitorResolutionContext(for: monitors)
                    return self.effectiveMonitor(for: workspaceId, context: context)?.id
                }
            )
        )
    }

    func applyMonitorConfigurationChange(_ newMonitors: [Monitor]) {
        _ = recordTopologyChange(to: newMonitors)
    }
}
