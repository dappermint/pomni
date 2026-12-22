// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

enum StateReducer {
    struct ReductionContext {
        let existingEntry: WindowState?
        let currentSnapshot: ReconcileSnapshot
        let windowExistedBeforeMutation: Bool
    }

    static func reduce(
        event: WMEvent,
        existingEntry: WindowState?,
        currentSnapshot: ReconcileSnapshot,
        monitors: [Monitor],
        windowExistedBeforeMutation: Bool = false
    ) -> ActionPlan {
        var plan = ActionPlan()

        let context = ReductionContext(
            existingEntry: existingEntry,
            currentSnapshot: currentSnapshot,
            windowExistedBeforeMutation: windowExistedBeforeMutation
        )
        switch event.reconcileDomain {
        case .window:
            _ = reduceWindowEvent(event, context: context, plan: &plan)
        case .focus:
            _ = reduceFocusEvent(event, context: context, plan: &plan)
        case .session:
            _ = reduceSessionEvent(event, context: context, plan: &plan)
        case .viewport:
            _ = reduceViewportEvent(event, context: context, plan: &plan)
        }

        if plan.restoreIntent == nil, plan.mutatesRuntimeState, let existingEntry {
            let restoreIntent = restoreIntent(for: existingEntry, monitors: monitors)
            if existingEntry.restoreIntent != restoreIntent {
                plan.restoreIntent = restoreIntent
            }
        }

        return plan
    }

    static func restoreIntent(
        for entry: WindowState,
        monitors: [Monitor]
    ) -> RestoreIntent {
        let preferredMonitorId = entry.desiredState.monitorId
            ?? entry.observedState.monitorId
            ?? entry.floatingState?.referenceMonitorId
        let preferredMonitor = preferredMonitorId.flatMap { id in
            monitors.first { $0.id == id }
        }
        let floatingState = entry.floatingState
        return RestoreIntent(
            topologyProfile: TopologyProfile(monitors: monitors),
            workspaceId: entry.workspaceId,
            preferredMonitor: preferredMonitor.map(DisplayFingerprint.init),
            floatingFrame: entry.desiredState.floatingFrame ?? floatingState?.lastFrame,
            normalizedFloatingOrigin: floatingState?.normalizedOrigin,
            restoreToFloating: entry.mode == .floating,
            rescueEligible: entry.desiredState.rescueEligible || floatingState?.restoreToFloating == true,
            niriPlacement: niriRestorePlacement(for: entry),
            detachedNiriContainerSizingState: entry.restoreIntent?.detachedNiriContainerSizingState,
            detachedNiriSizingIsSavedWidth: entry.restoreIntent?.detachedNiriSizingIsSavedWidth == true
        )
    }

    static func niriRestorePlacement(for entry: borrowing WindowState) -> PersistedNiriPlacement? {
        let hasDetachedNiriPlacement = entry.restoreIntent?.detachedNiriContainerSizingState != nil
        let staysOnRestoreWorkspace = entry.restoreIntent?.workspaceId == entry.workspaceId
        let keepsTilingPlacement = entry.mode == .tiling && staysOnRestoreWorkspace
        let preservesNiriPlacement = hasDetachedNiriPlacement || keepsTilingPlacement
        let preservedNiriPlacement = preservesNiriPlacement ? entry.restoreIntent?.niriPlacement : nil
        return staysOnRestoreWorkspace
            ? preservedNiriPlacement
            : preservedNiriPlacement?.withoutColumnPosition
    }

    static func lifecyclePhase(for mode: TrackedWindowMode) -> WindowLifecyclePhase {
        switch mode {
        case .tiling:
            .tiled
        case .floating:
            .floating
        }
    }

    static func baseObservedState(
        from entry: WindowState?,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?
    ) -> ObservedWindowState {
        var state = entry?.observedState ?? ObservedWindowState.initial(
            workspaceId: workspaceId,
            monitorId: monitorId
        )
        state.workspaceId = workspaceId
        state.monitorId = monitorId ?? state.monitorId
        return state
    }

    static func baseDesiredState(
        from entry: WindowState?,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        mode: TrackedWindowMode
    ) -> DesiredWindowState {
        var state = entry?.desiredState ?? DesiredWindowState.initial(
            workspaceId: workspaceId,
            monitorId: monitorId,
            disposition: mode
        )
        state.workspaceId = workspaceId
        state.monitorId = monitorId ?? state.monitorId
        state.disposition = mode
        state.rescueEligible = mode == .floating || state.rescueEligible
        return state
    }

    private static func reduceWindowEvent(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) -> Bool {
        switch event {
        case .windowAdmitted:
            reduceAdmission(event, context: context, plan: &plan)
            return true
        case .windowRekeyed,
             .windowRemoved:
            reduceIdentity(event, context: context, plan: &plan)
            return true
        case .workspaceAssigned,
             .windowModeChanged:
            reduceWorkspaceAssignment(event, context: context, plan: &plan)
            return true
        case .hostedWindowGeometryObserved:
            reduceHostedGeometry(event, context: context, plan: &plan)
            return true
        case .floatingGeometryUpdated,
             .floatingStateChanged,
             .manualLayoutOverrideChanged,
             .windowAdmissionHintsChanged,
             .topLevelInventoryObserved:
            reduceFloatingState(event, context: context, plan: &plan)
            return true
        case .niriPlacementsResolved,
             .layoutOperationPerformed,
             .managedReplacementMetadataChanged:
            reducePlacementNotes(event, context: context, plan: &plan)
            return true
        case .windowMinimizedChanged,
             .windowNativeWithdrawalChanged:
            reduceNativeWindowSuppression(event, context: context, plan: &plan)
            return true
        case .hiddenApplicationsChanged,
             .appVisibilityInvalidated:
            reduceApplicationVisibility(event, context: context, plan: &plan)
            return true
        case .hiddenStateChanged,
             .nativeFullscreenTransition:
            reduceWindowVisibility(event, context: context, plan: &plan)
            return true
        default:
            return false
        }
    }

    private static func reduceFocusEvent(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) -> Bool {
        switch event {
        case .focusLeaseChanged:
            reduceFocusLease(event, context: context, plan: &plan)
            return true
        case .managedFocusRequested,
             .managedFocusConfirmed:
            reduceFocusRequest(event, context: context, plan: &plan)
            return true
        case .managedFocusCancelled,
             .nativeFocusOwnerChanged:
            reduceFocusOwnership(event, context: context, plan: &plan)
            return true
        case .focusRemembered,
             .focusFallbackRemembered,
             .focusForgotten:
            reduceFocusHistory(event, context: context, plan: &plan)
            return true
        case .suppressedFocusChanged,
             .systemModalFocusChanged,
             .nativeFullscreenPlaceholderSelected,
             .interactionMonitorChanged:
            reduceFocusSuppression(event, context: context, plan: &plan)
            return true
        case .workspaceFocusCleared:
            reduceWorkspaceFocus(event, context: context, plan: &plan)
            return true
        default:
            return false
        }
    }

    private static func reduceViewportEvent(
        _ event: WMEvent,
        context: ReductionContext,
        plan: inout ActionPlan
    ) -> Bool {
        switch event {
        case .viewportChanged,
             .viewportCommitted,
             .viewportForgotten,
             .selectionChanged:
            reduceViewport(event, context: context, plan: &plan)
            return true
        default:
            return false
        }
    }

    private static func reduceSessionEvent(
        _ event: WMEvent,
        context: ReductionContext,
        plan: inout ActionPlan
    ) -> Bool {
        switch event {
        case .visibleWorkspacesChanged,
             .spaceTopologyChanged,
             .topologyChanged,
             .activeSpaceChanged,
             .systemSleep,
             .systemWake,
             .userCommand:
            reduceSessionNotes(event, context: context, plan: &plan)
            return true
        default:
            return false
        }
    }
}

extension StateReducer {
    static func reduceFocusLease(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .focusLeaseChanged(lease, _):
            setFocusSession(
                updatingFocusLease(
                    in: currentSnapshot.focusSession,
                    lease: lease
                ),
                current: currentSnapshot.focusSession,
                plan: &plan
            )
            if let lease {
                plan.notes = ["focus_lease=\(lease.owner.rawValue)", lease.reason].filter { !$0.isEmpty }
            } else {
                plan.notes = ["focus_lease=cleared"]
            }
        default:
            break
        }
    }

    static func reduceFocusRequest(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .managedFocusRequested(token, workspaceId, monitorId, requestId, _):
            setFocusSession(
                managedFocusRequested(
                    from: currentSnapshot.focusSession,
                    token: token,
                    workspaceId: workspaceId,
                    monitorId: monitorId,
                    requestId: requestId
                ),
                current: currentSnapshot.focusSession,
                plan: &plan
            )
        case let .managedFocusConfirmed(token, workspaceId, monitorId, requestId, _):
            let focusSession = managedFocusConfirmed(
                from: currentSnapshot.focusSession,
                target: ManagedFocusConfirmation(
                    token: token,
                    workspaceId: workspaceId,
                    monitorId: monitorId,
                    requestId: requestId,
                    mode: currentSnapshot.windows.first(where: { $0.token == token })?.mode
                )
            )
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
        default:
            break
        }
    }

    static func reduceFocusOwnership(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .managedFocusCancelled(token, workspaceId, requestId, _):
            setFocusSession(
                managedFocusCancelled(
                    from: currentSnapshot.focusSession,
                    token: token,
                    workspaceId: workspaceId,
                    requestId: requestId
                ),
                current: currentSnapshot.focusSession,
                plan: &plan
            )
        case let .nativeFocusOwnerChanged(owner, preservePendingManagedFocus, _):
            var focusSession = currentSnapshot.focusSession
            focusSession.nativeFocusOwner = owner
            switch owner {
            case let .managed(token):
                focusSession.selectedManagedToken = token
                focusSession.recordWindowFocus(token)
            case let .external(identity):
                guard let token = identity.exactToken else { break }
                if currentSnapshot.windows.contains(where: { $0.token == token }) {
                    focusSession.recordWindowFocus(token)
                }
            default:
                break
            }
            if !preservePendingManagedFocus {
                focusSession.pendingManagedFocus = .empty
            }
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
        default:
            break
        }
    }

    static func reduceFocusHistory(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .focusRemembered(token, workspaceId, mode, _):
            var focusSession = currentSnapshot.focusSession
            if focusSession.rememberFocus(token, in: workspaceId, mode: mode) {
                plan.focusSession = focusSession
            }
        case let .focusFallbackRemembered(token, workspaceId, mode, _):
            var focusSession = currentSnapshot.focusSession
            if focusSession.rememberFocusFallback(token, in: workspaceId, mode: mode) {
                plan.focusSession = focusSession
            }
        case let .focusForgotten(workspaceIds, _):
            var focusSession = currentSnapshot.focusSession
            for workspaceId in workspaceIds {
                focusSession.lastTiledFocusedByWorkspace.removeValue(forKey: workspaceId)
                focusSession.lastFloatingFocusedByWorkspace.removeValue(forKey: workspaceId)
                focusSession.lastFocusedByWorkspace.removeValue(forKey: workspaceId)
            }
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
        default:
            break
        }
    }

    static func reduceFocusSuppression(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .suppressedFocusChanged(token, _):
            var focusSession = currentSnapshot.focusSession
            focusSession.suppressedFocusToken = token
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
        case let .systemModalFocusChanged(token, _):
            var focusSession = currentSnapshot.focusSession
            focusSession.systemModalFocusToken = token
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
        case let .nativeFullscreenPlaceholderSelected(token, _, _):
            var focusSession = currentSnapshot.focusSession
            focusSession.selectedManagedToken = token
            focusSession.recordWindowFocus(token)
            focusSession.nativeFocusOwner = .external(pid: token.pid, windowId: token.windowId)
            focusSession.clearPendingManagedFocus()
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
        case let .interactionMonitorChanged(monitorId, previousMonitorId, _):
            var focusSession = currentSnapshot.focusSession
            focusSession.interactionMonitorId = monitorId
            focusSession.previousInteractionMonitorId = previousMonitorId
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
        default:
            break
        }
    }

    static func reduceWorkspaceFocus(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .workspaceFocusCleared(workspaceId, _):
            var focusSession = currentSnapshot.focusSession
            focusSession.clearPendingManagedFocus(
                matching: nil,
                workspaceId: workspaceId,
                requestId: focusSession.pendingManagedFocus.requestId
            )
            if let focusedToken = focusSession.selectedManagedToken,
               currentSnapshot.windows.first(where: { $0.token == focusedToken })?.workspaceId == workspaceId
            {
                focusSession.selectedManagedToken = nil
                if case .managed(focusedToken) = focusSession.nativeFocusOwner {
                    focusSession.nativeFocusOwner = .none
                } else if case let .external(identity) = focusSession.nativeFocusOwner,
                          identity.parentToken == focusedToken
                {
                    focusSession.nativeFocusOwner = .external(identity.clearingVerifiedManagedParent())
                }
            }
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
        default:
            break
        }
    }
}

extension StateReducer {
    struct ManagedFocusConfirmation {
        let token: WindowToken
        let workspaceId: WorkspaceDescriptor.ID
        let monitorId: Monitor.ID?
        let requestId: UInt64?
        let mode: TrackedWindowMode?
    }

    static func updatingFocusLease(
        in focusSession: FocusSessionSnapshot,
        lease: FocusPolicyLease?
    ) -> FocusSessionSnapshot {
        var focusSession = focusSession
        focusSession.focusLease = lease
        return focusSession
    }

    static func managedFocusRequested(
        from focusSession: FocusSessionSnapshot,
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        requestId: UInt64
    ) -> FocusSessionSnapshot {
        var focusSession = focusSession
        focusSession.pendingManagedFocus = PendingManagedFocusSnapshot(
            token: token,
            workspaceId: workspaceId,
            monitorId: monitorId,
            requestId: requestId
        )
        return focusSession
    }

    static func managedFocusConfirmed(
        from focusSession: FocusSessionSnapshot,
        target: ManagedFocusConfirmation
    ) -> FocusSessionSnapshot {
        let token = target.token
        let workspaceId = target.workspaceId
        let mode = target.mode
        let requestId = target.requestId
        let monitorId = target.monitorId
        if let requestId {
            guard focusSession.pendingManagedFocus.requestId == requestId,
                  focusSession.pendingManagedFocus.token == token,
                  focusSession.pendingManagedFocus.workspaceId == workspaceId
            else {
                return focusSession
            }
        } else if focusSession.pendingManagedFocus != .empty {
            guard focusSession.pendingManagedFocus.requestId == nil,
                  focusSession.pendingManagedFocus.token == token,
                  focusSession.pendingManagedFocus.workspaceId == workspaceId
            else {
                return focusSession
            }
        }
        return adoptingManagedFocus(
            in: focusSession,
            token: token,
            monitorId: monitorId,
            mode: mode
        )
    }

    static func adoptingManagedFocus(
        in focusSession: FocusSessionSnapshot,
        token: WindowToken,
        monitorId: Monitor.ID?,
        mode: TrackedWindowMode?
    ) -> FocusSessionSnapshot {
        var focusSession = focusSession
        focusSession.selectedManagedToken = token
        focusSession.recordWindowFocus(token)
        focusSession.nativeFocusOwner = .managed(token)
        focusSession.pendingManagedFocus = .empty
        if mode != .floating {
            _ = focusSession.recordTiledFocus(token)
        }
        if focusSession.interactionMonitorId != monitorId {
            if let currentMonitorId = focusSession.interactionMonitorId,
               currentMonitorId != monitorId
            {
                focusSession.previousInteractionMonitorId = currentMonitorId
            }
            focusSession.interactionMonitorId = monitorId
        }
        if focusSession.suppressedFocusToken == token {
            focusSession.suppressedFocusToken = nil
        }
        return focusSession
    }

    static func managedFocusCancelled(
        from focusSession: FocusSessionSnapshot,
        token: WindowToken?,
        workspaceId: WorkspaceDescriptor.ID?,
        requestId: UInt64?
    ) -> FocusSessionSnapshot {
        var focusSession = focusSession
        let matchesToken = token.map { focusSession.pendingManagedFocus.token == $0 } ?? true
        let matchesWorkspace = workspaceId.map { focusSession.pendingManagedFocus.workspaceId == $0 } ?? true
        let matchesRequest = requestId.map { focusSession.pendingManagedFocus.requestId == $0 }
            ?? (focusSession.pendingManagedFocus.requestId == nil)
        if matchesToken, matchesWorkspace, matchesRequest {
            focusSession.pendingManagedFocus = .empty
        }
        return focusSession
    }

    static func setFocusSession(
        _ next: FocusSessionSnapshot,
        current: FocusSessionSnapshot,
        plan: inout ActionPlan
    ) {
        guard next != current else { return }
        plan.focusSession = next
    }

    static func setViewport(
        _ next: ViewportState,
        for workspaceId: WorkspaceDescriptor.ID,
        currentSnapshot: ReconcileSnapshot,
        plan: inout ActionPlan
    ) {
        if let current = currentSnapshot.viewports[workspaceId], current == next {
            return
        }
        plan.viewport = .set(workspaceId: workspaceId, state: next)
    }

    static func rekeyedFocusSession(
        from focusSession: FocusSessionSnapshot,
        oldToken: WindowToken,
        newToken: WindowToken
    ) -> FocusSessionSnapshot {
        var focusSession = focusSession
        if focusSession.selectedManagedToken == oldToken {
            focusSession.selectedManagedToken = newToken
        }
        if case .managed(oldToken) = focusSession.nativeFocusOwner {
            focusSession.nativeFocusOwner = .managed(newToken)
        }
        if focusSession.pendingManagedFocus.token == oldToken {
            focusSession.pendingManagedFocus.token = newToken
        }
        focusSession.replaceRememberedFocus(from: oldToken, to: newToken)
        if case let .external(identity) = focusSession.nativeFocusOwner {
            focusSession.nativeFocusOwner = .external(identity.rekeying(from: oldToken, to: newToken))
        }
        if focusSession.suppressedFocusToken == oldToken {
            focusSession.suppressedFocusToken = newToken
        }
        if focusSession.systemModalFocusToken == oldToken {
            focusSession.systemModalFocusToken = newToken
        }
        return focusSession
    }

    static func removingFocusState(
        from focusSession: FocusSessionSnapshot,
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID?
    ) -> FocusSessionSnapshot {
        var focusSession = focusSession
        if focusSession.selectedManagedToken == token {
            focusSession.selectedManagedToken = nil
        }
        if case .managed(token) = focusSession.nativeFocusOwner {
            focusSession.nativeFocusOwner = .none
        } else if case let .external(identity) = focusSession.nativeFocusOwner {
            focusSession.nativeFocusOwner = .external(identity.removingManagedToken(token))
        }
        if focusSession.pendingManagedFocus.token == token {
            focusSession.pendingManagedFocus = .empty
        }
        if focusSession.systemModalFocusToken == token {
            focusSession.systemModalFocusToken = nil
        }
        if focusSession.suppressedFocusToken == token {
            focusSession.suppressedFocusToken = nil
        }
        focusSession.clearRememberedFocus(token, workspaceId: workspaceId)
        return focusSession
    }

    static func reassigningFocusState(
        from focusSession: FocusSessionSnapshot,
        token: WindowToken,
        sourceWorkspaceId: WorkspaceDescriptor.ID?,
        workspaceId: WorkspaceDescriptor.ID
    ) -> FocusSessionSnapshot? {
        var focusSession = focusSession
        var changed = false

        if let sourceWorkspaceId, sourceWorkspaceId != workspaceId {
            if focusSession.lastTiledFocusedByWorkspace[sourceWorkspaceId] == token {
                focusSession.lastTiledFocusedByWorkspace.removeValue(forKey: sourceWorkspaceId)
                changed = true
            }
            if focusSession.lastFloatingFocusedByWorkspace[sourceWorkspaceId] == token {
                focusSession.lastFloatingFocusedByWorkspace.removeValue(forKey: sourceWorkspaceId)
                changed = true
            }
            if focusSession.lastFocusedByWorkspace[sourceWorkspaceId] == token {
                focusSession.lastFocusedByWorkspace.removeValue(forKey: sourceWorkspaceId)
                changed = true
            }
        }

        if focusSession.pendingManagedFocus.token == token,
           let pendingWorkspaceId = focusSession.pendingManagedFocus.workspaceId,
           pendingWorkspaceId != workspaceId
        {
            changed = focusSession.clearPendingManagedFocus() || changed
        }

        return changed ? focusSession : nil
    }
}

extension StateReducer {
    static func reducePlacementNotes(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let existingEntry = context.existingEntry
        switch event {
        case let .niriPlacementsResolved(placements, _):
            plan.notes = ["niri_placements=\(placements.count)"]
        case let .layoutOperationPerformed(_, operation, _):
            plan.notes = ["layout_op=\(operation.summary)"]
        case let .managedReplacementMetadataChanged(_, workspaceId, monitorId, _, _, _, _):
            plan.observedState = baseObservedState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId
            )
            plan.desiredState = baseDesiredState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId,
                mode: existingEntry?.mode ?? .tiling
            )
            plan.notes = ["managed_replacement_metadata_changed"]
        default:
            break
        }
    }

    static func reduceSessionNotes(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        switch event {
        case let .visibleWorkspacesChanged(sessions, _):
            plan.notes = ["visible_workspaces=\(sessions.count)"]
        case let .spaceTopologyChanged(topology, _):
            plan.notes = ["space_topology displays=\(topology.displays.count)"]
        case let .topologyChanged(displays, _):
            plan.notes = ["topology=\(displays.count)"]
        case .activeSpaceChanged:
            plan.notes = ["active_space_changed"]
        case .systemSleep:
            plan.notes = ["system_sleep"]
        case .systemWake:
            plan.notes = ["system_wake"]
        case .userCommand:
            plan.notes = ActionPlan.userCommandNotes
        default:
            break
        }
    }

    static func reduceViewport(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .viewportChanged(workspaceId, state, _):
            var viewport = state
            viewport.clearOffsetTransition()
            setViewport(viewport, for: workspaceId, currentSnapshot: currentSnapshot, plan: &plan)
        case let .viewportCommitted(workspaceId, state, _):
            var viewport = state
            viewport.clearOffsetTransition()
            setViewport(viewport, for: workspaceId, currentSnapshot: currentSnapshot, plan: &plan)
        case let .viewportForgotten(workspaceIds, _):
            let present = workspaceIds.filter { currentSnapshot.viewports[$0] != nil }
            if !present.isEmpty {
                plan.viewport = .remove(workspaceIds: present)
            }
        case let .selectionChanged(workspaceId, nodeId, _):
            var viewport = currentSnapshot.viewports[workspaceId] ?? ViewportState()
            viewport.selectedNodeId = nodeId
            setViewport(viewport, for: workspaceId, currentSnapshot: currentSnapshot, plan: &plan)
        default:
            break
        }
    }
}

extension StateReducer {
    static func reduceNativeWindowSuppression(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let token: WindowToken
        switch event {
        case let .windowMinimizedChanged(changedToken, _, true, _),
             let .windowNativeWithdrawalChanged(changedToken, _, true, _):
            token = changedToken
        default:
            return
        }
        var focus = context.currentSnapshot.focusSession
        if focus.pendingManagedFocus.token == token {
            focus.pendingManagedFocus = .empty
        }
        switch focus.nativeFocusOwner {
        case let .managed(focusedToken) where focusedToken == token:
            focus.nativeFocusOwner = .none
        case let .external(identity) where identity.exactToken == token:
            focus.nativeFocusOwner = .external(identity.downgradingToPIDOnly())
        case let .external(identity) where identity.parentToken == token:
            focus.nativeFocusOwner = .external(identity.clearingVerifiedManagedParent())
        default:
            break
        }
        if focus.systemModalFocusToken == token {
            focus.systemModalFocusToken = nil
        }
        setFocusSession(focus, current: context.currentSnapshot.focusSession, plan: &plan)
    }
}

extension StateReducer {
    static func reduceAdmission(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let existingEntry = context.existingEntry
        let currentSnapshot = context.currentSnapshot
        let windowExistedBeforeMutation = context.windowExistedBeforeMutation
        switch event {
        case let .windowAdmitted(token, workspaceId, monitorId, mode, _, _, _, _, adoptNativeFocus, _, _, initialFrame):
            plan.lifecyclePhase = lifecyclePhase(for: mode)
            var observedState = baseObservedState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId
            )
            if let initialFrame {
                observedState.frame = initialFrame
            }
            plan.observedState = observedState
            plan.desiredState = baseDesiredState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId,
                mode: mode
            )
            if !windowExistedBeforeMutation,
               adoptNativeFocus,
               currentSnapshot.focusSession.pendingManagedFocus == .empty,
               currentSnapshot.focusSession.nativeFocusOwner.externalToken == token
            {
                var focusSession = adoptingManagedFocus(
                    in: currentSnapshot.focusSession,
                    token: token,
                    monitorId: monitorId,
                    mode: mode
                )
                _ = focusSession.rememberFocus(token, in: workspaceId, mode: mode)
                plan.focusSession = focusSession
            } else if windowExistedBeforeMutation,
                      currentSnapshot.focusSession.pendingManagedFocus.token == token,
                      let pendingWorkspace = currentSnapshot.focusSession.pendingManagedFocus.workspaceId,
                      pendingWorkspace != workspaceId
            {
                plan.focusSession = reassigningFocusState(
                    from: currentSnapshot.focusSession, token: token,
                    sourceWorkspaceId: pendingWorkspace, workspaceId: workspaceId
                )
            }
        default:
            break
        }
    }

    static func reduceIdentity(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let existingEntry = context.existingEntry
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .windowRekeyed(from, to, workspaceId, monitorId, _, _, _, _):
            plan.lifecyclePhase = .replacing
            plan.observedState = baseObservedState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId
            )
            plan.desiredState = baseDesiredState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId,
                mode: existingEntry?.mode ?? .tiling
            )
            plan.focusSession = rekeyedFocusSession(
                from: currentSnapshot.focusSession,
                oldToken: from,
                newToken: to
            )
        case let .windowRemoved(token, workspaceId, _):
            plan.lifecyclePhase = .destroyed
            plan.focusSession = removingFocusState(
                from: currentSnapshot.focusSession,
                token: token,
                workspaceId: workspaceId
            )
        default:
            break
        }
    }

    static func reduceWorkspaceAssignment(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let existingEntry = context.existingEntry
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .workspaceAssigned(token, sourceWorkspaceId, workspaceId, monitorId, _):
            plan.observedState = baseObservedState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId
            )
            plan.desiredState = baseDesiredState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId,
                mode: existingEntry?.mode ?? .tiling
            )
            if let focusSession = reassigningFocusState(
                from: currentSnapshot.focusSession,
                token: token,
                sourceWorkspaceId: sourceWorkspaceId,
                workspaceId: workspaceId
            ) {
                plan.focusSession = focusSession
            }
        case let .windowModeChanged(token, workspaceId, monitorId, mode, _):
            plan.lifecyclePhase = lifecyclePhase(for: mode)
            plan.observedState = baseObservedState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId
            )
            plan.desiredState = baseDesiredState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId,
                mode: mode
            )
            var focusSession = currentSnapshot.focusSession
            if focusSession.reconcileRememberedFocus(afterModeChangeOf: token, in: workspaceId, to: mode) {
                plan.focusSession = focusSession
            }
        default:
            break
        }
    }

    static func reduceHostedGeometry(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        guard case let .hostedWindowGeometryObserved(_, _, monitorId, frame, _) = event,
              let entry = context.existingEntry, entry.target.hostedMetadata != nil else { return }
        var observed = entry.observedState
        observed.frame = frame
        if let monitorId { observed.monitorId = monitorId }
        plan.observedState = observed
        if entry.mode == .floating {
            var desired = entry.desiredState
            desired.floatingFrame = frame
            if let monitorId { desired.monitorId = monitorId }
            plan.desiredState = desired
        }
    }

    static func reduceFloatingState(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let existingEntry = context.existingEntry
        switch event {
        case let .floatingGeometryUpdated(_, workspaceId, referenceMonitorId, frame, _, restoreToFloating, _):
            plan.lifecyclePhase = .floating
            var observedState = baseObservedState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: referenceMonitorId ?? existingEntry?.observedState.monitorId
            )
            observedState.frame = frame
            plan.observedState = observedState

            var desiredState = baseDesiredState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: referenceMonitorId ?? existingEntry?.desiredState.monitorId,
                mode: .floating
            )
            desiredState.floatingFrame = frame
            desiredState.rescueEligible = restoreToFloating
            plan.desiredState = desiredState
        case let .floatingStateChanged(_, _, state, _):
            plan.notes = ["floating_state=\(state != nil)"]
        case let .manualLayoutOverrideChanged(_, _, layoutOverride, _):
            plan.notes = ["manual_layout_override=\(layoutOverride.map(\.rawValue) ?? "cleared")"]
        case .windowAdmissionHintsChanged:
            break
        case .topLevelInventoryObserved:
            break
        default:
            break
        }
    }

    static func reduceApplicationVisibility(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let currentSnapshot = context.currentSnapshot
        switch event {
        case let .hiddenApplicationsChanged(pids, affectedWorkspaceIds, _):
            var focusSession = currentSnapshot.focusSession
            if let pendingToken = focusSession.pendingManagedFocus.token,
               pids.contains(pendingToken.pid)
            {
                focusSession.pendingManagedFocus = .empty
            }
            switch focusSession.nativeFocusOwner {
            case let .managed(token) where pids.contains(token.pid):
                focusSession.nativeFocusOwner = .external(pid: nil, windowId: nil)
            case let .external(identity) where identity.pid.map(pids.contains) == true:
                focusSession.nativeFocusOwner = .external(identity.downgradingToPIDOnly())
            case let .external(identity)
                where identity.parentToken.map({ pids.contains($0.pid) }) == true:
                focusSession.nativeFocusOwner = .external(identity.clearingVerifiedManagedParent())
            case .managed,
                 .external,
                 .ownedSurface,
                 .none:
                break
            }
            setFocusSession(focusSession, current: currentSnapshot.focusSession, plan: &plan)
            plan.notes = ["hidden_apps=\(pids.count)", "workspaces=\(affectedWorkspaceIds.count)"]
        case let .appVisibilityInvalidated(pid, affectedWorkspaceIds, _):
            plan.notes = ["app_visibility_invalidated=\(pid)", "workspaces=\(affectedWorkspaceIds.count)"]
        default:
            break
        }
    }

    static func reduceWindowVisibility(_ event: WMEvent, context: ReductionContext, plan: inout ActionPlan) {
        let existingEntry = context.existingEntry
        switch event {
        case let .hiddenStateChanged(_, workspaceId, monitorId, hiddenState, _):
            var observedState = baseObservedState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId
            )
            observedState.isVisible = hiddenState == nil
            plan.observedState = observedState
            if let hiddenState {
                plan.lifecyclePhase = hiddenState.offscreenSide == nil ? .hidden : .offscreen
            } else {
                plan.lifecyclePhase = lifecyclePhase(for: existingEntry?.mode ?? .tiling)
            }
        case let .nativeFullscreenTransition(_, workspaceId, monitorId, change, _):
            var observedState = baseObservedState(
                from: existingEntry,
                workspaceId: workspaceId,
                monitorId: monitorId
            )
            observedState.isNativeFullscreen = change.isNativeFullscreenActive
            plan.observedState = observedState
            plan.lifecyclePhase = change.isNativeFullscreenActive
                ? .nativeFullscreen
                : lifecyclePhase(for: existingEntry?.mode ?? .tiling)
        default:
            break
        }
    }
}
