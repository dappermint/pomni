// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
import Foundation

enum WMEventSource: String, Equatable {
    case ax
    case workspaceManager
    case service
    case command
    case mouse
    case focusPolicy
    case layoutRefresh
}

enum NativeFullscreenLayoutChange: Equatable {
    case suspended(LayoutReason)
    case restored

    var isNativeFullscreenActive: Bool {
        self == .suspended(.nativeFullscreen)
    }
}

enum WMEvent: Equatable {
    case windowAdmitted(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        mode: TrackedWindowMode,
        target: WindowTarget,
        ruleEffects: ManagedWindowRuleEffects,
        admissionHints: ManagedWindowAdmissionHints,
        lifetimeAuthority: ManagedWindowLifetimeAuthority,
        adoptNativeFocus: Bool,
        managedReplacementMetadata: ManagedReplacementMetadata?,
        source: WMEventSource,
        initialFrame: CGRect? = nil
    )
    case topLevelInventoryObserved(
        tokens: Set<WindowToken>,
        source: WMEventSource
    )
    case windowRekeyed(
        from: WindowToken,
        to: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        reason: ReplacementCorrelation.Reason,
        newAXRef: AXWindowRef,
        managedReplacementMetadata: ManagedReplacementMetadata?,
        source: WMEventSource
    )
    case windowRemoved(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID?,
        source: WMEventSource
    )
    case workspaceAssigned(
        token: WindowToken,
        from: WorkspaceDescriptor.ID?,
        to: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        source: WMEventSource
    )
    case windowModeChanged(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        mode: TrackedWindowMode,
        source: WMEventSource
    )
    case hostedWindowGeometryObserved(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        frame: CGRect,
        source: WMEventSource
    )
    case floatingGeometryUpdated(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        referenceMonitorId: Monitor.ID?,
        frame: CGRect,
        normalizedOrigin: CGPoint?,
        restoreToFloating: Bool,
        source: WMEventSource
    )
    case floatingStateChanged(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        state: FloatingState?,
        source: WMEventSource
    )
    case manualLayoutOverrideChanged(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        layoutOverride: ManualWindowOverride?,
        source: WMEventSource
    )
    case windowAdmissionHintsChanged(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        admissionHints: ManagedWindowAdmissionHints,
        source: WMEventSource
    )
    case niriPlacementsResolved(
        placements: [WindowToken: PersistedNiriPlacement],
        source: WMEventSource
    )
    case hiddenApplicationsChanged(
        pids: Set<pid_t>,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        source: WMEventSource
    )
    case appVisibilityInvalidated(
        pid: pid_t,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        source: WMEventSource
    )
    case windowMinimizedChanged(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        minimized: Bool,
        source: WMEventSource
    )
    case windowNativeWithdrawalChanged(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        withdrawn: Bool,
        source: WMEventSource
    )
    case hiddenStateChanged(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        hiddenState: HiddenState?,
        source: WMEventSource
    )
    case nativeFullscreenTransition(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        change: NativeFullscreenLayoutChange,
        source: WMEventSource
    )
    case managedReplacementMetadataChanged(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        metadata: ManagedReplacementMetadata?,
        barsOnly: Bool,
        utilityChanged: Bool,
        source: WMEventSource
    )
    case topologyChanged(
        displays: [DisplayFingerprint],
        source: WMEventSource
    )
    case activeSpaceChanged(source: WMEventSource)
    case focusLeaseChanged(
        lease: FocusPolicyLease?,
        source: WMEventSource
    )
    case managedFocusRequested(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        requestId: UInt64,
        source: WMEventSource
    )
    case managedFocusConfirmed(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        requestId: UInt64?,
        source: WMEventSource
    )
    case managedFocusCancelled(
        token: WindowToken?,
        workspaceId: WorkspaceDescriptor.ID?,
        requestId: UInt64?,
        source: WMEventSource
    )
    case nativeFocusOwnerChanged(
        owner: NativeFocusOwner,
        preservePendingManagedFocus: Bool,
        source: WMEventSource
    )
    case focusRemembered(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        source: WMEventSource
    )
    case focusFallbackRemembered(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        source: WMEventSource
    )
    case focusForgotten(
        workspaceIds: Set<WorkspaceDescriptor.ID>,
        source: WMEventSource
    )
    case suppressedFocusChanged(
        token: WindowToken?,
        source: WMEventSource
    )
    case systemModalFocusChanged(
        token: WindowToken?,
        source: WMEventSource
    )
    case workspaceFocusCleared(
        workspaceId: WorkspaceDescriptor.ID,
        source: WMEventSource
    )
    case nativeFullscreenPlaceholderSelected(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        source: WMEventSource
    )
    case interactionMonitorChanged(
        monitorId: Monitor.ID?,
        previousMonitorId: Monitor.ID?,
        source: WMEventSource
    )
    case layoutOperationPerformed(
        workspaceId: WorkspaceDescriptor.ID,
        operation: LayoutOperation,
        source: WMEventSource
    )
    case viewportChanged(
        workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        source: WMEventSource
    )
    case viewportCommitted(
        workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        source: WMEventSource
    )
    case viewportForgotten(
        workspaceIds: Set<WorkspaceDescriptor.ID>,
        source: WMEventSource
    )
    case selectionChanged(
        workspaceId: WorkspaceDescriptor.ID,
        nodeId: NodeId,
        source: WMEventSource
    )
    case visibleWorkspacesChanged(
        sessions: [Monitor.ID: MonitorSession],
        source: WMEventSource
    )
    case spaceTopologyChanged(
        topology: SpaceTopology,
        source: WMEventSource
    )
    case systemSleep(source: WMEventSource)
    case systemWake(source: WMEventSource)
    case userCommand(
        workspaceId: WorkspaceDescriptor.ID?,
        label: String,
        source: WMEventSource
    )
}

extension WMEvent {
    @MainActor
    private static let placeholderAXElement = AXUIElementCreateSystemWide()

    @MainActor
    func strippingAXReferences() -> WMEvent {
        switch self {
        case let .windowAdmitted(
            token,
            workspaceId,
            monitorId,
            mode,
            target,
            ruleEffects,
            admissionHints,
            lifetimeAuthority,
            adoptNativeFocus,
            metadata,
            source,
            initialFrame
        ):
            .windowAdmitted(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId,
                mode: mode,
                target: target.axRef.map {
                    .external(AXWindowRef(element: Self.placeholderAXElement, windowId: $0.windowId))
                } ?? target,
                ruleEffects: ruleEffects,
                admissionHints: admissionHints,
                lifetimeAuthority: lifetimeAuthority,
                adoptNativeFocus: adoptNativeFocus,
                managedReplacementMetadata: metadata,
                source: source,
                initialFrame: initialFrame
            )
        case let .windowRekeyed(from, to, workspaceId, monitorId, reason, newAXRef, metadata, source):
            .windowRekeyed(
                from: from,
                to: to,
                workspaceId: workspaceId,
                monitorId: monitorId,
                reason: reason,
                newAXRef: AXWindowRef(element: Self.placeholderAXElement, windowId: newAXRef.windowId),
                managedReplacementMetadata: metadata,
                source: source
            )
        default:
            self
        }
    }

    var token: WindowToken? {
        switch self {
        case let .windowAdmitted(token, _, _, _, _, _, _, _, _, _, _, _),
             let .windowRemoved(token, _, _),
             let .workspaceAssigned(token, _, _, _, _),
             let .windowModeChanged(token, _, _, _, _),
             let .floatingGeometryUpdated(token, _, _, _, _, _, _),
             let .hostedWindowGeometryObserved(token, _, _, _, _),
             let .floatingStateChanged(token, _, _, _),
             let .manualLayoutOverrideChanged(token, _, _, _),
             let .windowAdmissionHintsChanged(token, _, _, _),
             let .hiddenStateChanged(token, _, _, _, _),
             let .windowMinimizedChanged(token, _, _, _),
             let .windowNativeWithdrawalChanged(token, _, _, _),
             let .nativeFullscreenTransition(token, _, _, _, _),
             let .managedReplacementMetadataChanged(token, _, _, _, _, _, _),
             let .managedFocusRequested(token, _, _, _, _),
             let .managedFocusConfirmed(token, _, _, _, _):
            token
        case let .windowRekeyed(_, to, _, _, _, _, _, _):
            to
        case let .managedFocusCancelled(token, _, _, _):
            token
        case .activeSpaceChanged,
             .appVisibilityInvalidated,
             .focusFallbackRemembered,
             .focusForgotten,
             .focusLeaseChanged,
             .focusRemembered,
             .interactionMonitorChanged,
             .layoutOperationPerformed,
             .hiddenApplicationsChanged,
             .nativeFocusOwnerChanged,
             .nativeFullscreenPlaceholderSelected,
             .niriPlacementsResolved,
             .selectionChanged,
             .spaceTopologyChanged,
             .suppressedFocusChanged,
             .systemModalFocusChanged,
             .systemSleep,
             .systemWake,
             .topLevelInventoryObserved,
             .topologyChanged,
             .userCommand,
             .viewportChanged,
             .viewportCommitted,
             .viewportForgotten,
             .visibleWorkspacesChanged,
             .workspaceFocusCleared:
            nil
        }
    }

    var summary: String {
        switch self {
        case let .windowAdmitted(token, workspaceId, _, mode, _, _, _, _, _, _, _, _):
            "window_admitted token=\(token) workspace=\(workspaceId.uuidString) mode=\(mode)"
        case let .topLevelInventoryObserved(tokens, _):
            "top_level_inventory_observed count=\(tokens.count)"
        case let .windowRekeyed(from, to, workspaceId, _, reason, _, _, _):
            "window_rekeyed from=\(from) to=\(to) workspace=\(workspaceId.uuidString) reason=\(reason.rawValue)"
        case let .windowRemoved(token, workspaceId, _):
            "window_removed token=\(token) workspace=\(workspaceId?.uuidString ?? "nil")"
        case let .workspaceAssigned(token, from, to, _, _):
            "workspace_assigned token=\(token) from=\(from?.uuidString ?? "nil") to=\(to.uuidString)"
        case let .windowModeChanged(token, workspaceId, _, mode, _):
            "window_mode_changed token=\(token) workspace=\(workspaceId.uuidString) mode=\(mode)"
        case let .hostedWindowGeometryObserved(token, workspaceId, _, frame, _):
            "hosted_window_geometry_observed token=\(token) workspace=\(workspaceId.uuidString) frame=\(frame.debugDescription)"
        case let .floatingGeometryUpdated(token, workspaceId, _, frame, _, restoreToFloating, _):
            "floating_geometry_updated token=\(token) workspace=\(workspaceId.uuidString) frame=\(frame.debugDescription) restore=\(restoreToFloating)"
        case let .floatingStateChanged(token, workspaceId, state, _):
            "floating_state_changed token=\(token) workspace=\(workspaceId.uuidString) state=\(state != nil)"
        case let .manualLayoutOverrideChanged(token, workspaceId, layoutOverride, _):
            "manual_layout_override_changed token=\(token) workspace=\(workspaceId.uuidString) override=\(layoutOverride.map(\.rawValue) ?? "nil")"
        case let .windowAdmissionHintsChanged(token, workspaceId, admissionHints, _):
            "window_admission_hints_changed token=\(token) workspace=\(workspaceId.uuidString) initial_niri_container_primary_span=\(admissionHints.initialNiriContainerPrimarySpan.map { String($0) } ?? "nil")"
        case let .niriPlacementsResolved(placements, _):
            "niri_placements_resolved count=\(placements.count)"
        case let .hiddenApplicationsChanged(pids, affectedWorkspaceIds, _):
            "hidden_applications_changed pids=\(pids.count) workspaces=\(affectedWorkspaceIds.count)"
        case let .appVisibilityInvalidated(pid, affectedWorkspaceIds, _):
            "app_visibility_invalidated pid=\(pid) workspaces=\(affectedWorkspaceIds.count)"
        case let .hiddenStateChanged(token, workspaceId, _, hiddenState, _):
            "hidden_state_changed token=\(token) workspace=\(workspaceId.uuidString) hidden=\(hiddenState != nil)"
        case let .windowMinimizedChanged(token, workspaceId, minimized, _):
            "window_minimized token=\(token) workspace=\(workspaceId.uuidString) minimized=\(minimized)"
        case let .windowNativeWithdrawalChanged(token, workspaceId, withdrawn, _):
            "window_native_withdrawal token=\(token) workspace=\(workspaceId.uuidString) withdrawn=\(withdrawn)"
        case let .nativeFullscreenTransition(token, workspaceId, _, change, _):
            "native_fullscreen token=\(token) workspace=\(workspaceId.uuidString) active=\(change.isNativeFullscreenActive)"
        case let .managedReplacementMetadataChanged(token, workspaceId, monitorId, _, _, _, _):
            "managed_replacement_metadata_changed token=\(token) workspace=\(workspaceId.uuidString) monitor=\(String(describing: monitorId))"
        case let .topologyChanged(displays, _):
            "topology_changed displays=\(displays.count)"
        case .activeSpaceChanged:
            "active_space_changed"
        case let .focusLeaseChanged(lease, _):
            "focus_lease_changed owner=\(lease?.owner.rawValue ?? "nil") reason=\(lease?.reason ?? "")"
        case let .managedFocusRequested(token, workspaceId, monitorId, requestId, _):
            "managed_focus_requested token=\(token) workspace=\(workspaceId.uuidString) monitor=\(String(describing: monitorId)) request=\(requestId)"
        case let .managedFocusConfirmed(token, workspaceId, monitorId, requestId, _):
            "managed_focus_confirmed token=\(token) workspace=\(workspaceId.uuidString) monitor=\(String(describing: monitorId)) request=\(requestId.map { String($0) } ?? "nil")"
        case let .managedFocusCancelled(token, workspaceId, requestId, _):
            "managed_focus_cancelled token=\(token.map(String.init(describing:)) ?? "nil") workspace=\(workspaceId?.uuidString ?? "nil") request=\(requestId.map { String($0) } ?? "nil")"
        case let .nativeFocusOwnerChanged(owner, preservePendingManagedFocus, _):
            "native_focus_owner_changed owner=\(owner) preserve_pending=\(preservePendingManagedFocus)"
        case let .focusRemembered(token, workspaceId, mode, _):
            "focus_remembered token=\(token) workspace=\(workspaceId.uuidString) mode=\(mode)"
        case let .focusFallbackRemembered(token, workspaceId, mode, _):
            "focus_fallback_remembered token=\(token) workspace=\(workspaceId.uuidString) mode=\(mode)"
        case let .focusForgotten(workspaceIds, _):
            "focus_forgotten workspaces=\(workspaceIds.count)"
        case let .suppressedFocusChanged(token, _):
            "suppressed_focus_changed token=\(token.map(String.init(describing:)) ?? "nil")"
        case let .systemModalFocusChanged(token, _):
            "system_modal_focus_changed token=\(token.map(String.init(describing:)) ?? "nil")"
        case let .workspaceFocusCleared(workspaceId, _):
            "workspace_focus_cleared workspace=\(workspaceId.uuidString)"
        case let .nativeFullscreenPlaceholderSelected(token, workspaceId, _):
            "native_fullscreen_placeholder_selected token=\(token) workspace=\(workspaceId.uuidString)"
        case let .interactionMonitorChanged(monitorId, previousMonitorId, _):
            "interaction_monitor_changed monitor=\(String(describing: monitorId)) previous=\(String(describing: previousMonitorId))"
        case let .layoutOperationPerformed(workspaceId, operation, _):
            "layout_operation workspace=\(workspaceId.uuidString) op=\(operation.summary)"
        case let .viewportChanged(workspaceId, state, _):
            "viewport_changed workspace=\(workspaceId.uuidString) selected=\(state.selectedNodeId.map(String.init(describing:)) ?? "nil") column=\(state.activeColumnIndex) target=\(state.viewOffset)"
        case let .viewportCommitted(workspaceId, state, _):
            "viewport_committed workspace=\(workspaceId.uuidString) selected=\(state.selectedNodeId.map(String.init(describing:)) ?? "nil") column=\(state.activeColumnIndex)"
        case let .viewportForgotten(workspaceIds, _):
            "viewport_forgotten workspaces=\(workspaceIds.count)"
        case let .selectionChanged(workspaceId, nodeId, _):
            "selection_changed workspace=\(workspaceId.uuidString) node=\(nodeId)"
        case let .visibleWorkspacesChanged(sessions, _):
            "visible_workspaces_changed monitors=\(sessions.count)"
        case let .spaceTopologyChanged(topology, _):
            "space_topology_changed displays=\(topology.displays.count) windows=\(topology.windowSpace.count)"
        case .systemSleep:
            "system_sleep"
        case .systemWake:
            "system_wake"
        case let .userCommand(workspaceId, label, _):
            "user_command label=\(label) workspace=\(workspaceId?.uuidString ?? "nil")"
        }
    }
}

extension WMEvent {
    static func windowAdmitted(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        mode: TrackedWindowMode = .tiling,
        axRef: AXWindowRef,
        ruleEffects: ManagedWindowRuleEffects = .none,
        admissionHints: ManagedWindowAdmissionHints = .none,
        lifetimeAuthority: ManagedWindowLifetimeAuthority = .axTopLevelInventory,
        adoptNativeFocus: Bool = false,
        managedReplacementMetadata: ManagedReplacementMetadata? = nil,
        source: WMEventSource
    ) -> WMEvent {
        .windowAdmitted(
            token: token,
            workspaceId: workspaceId,
            monitorId: monitorId,
            mode: mode,
            target: .external(axRef),
            ruleEffects: ruleEffects,
            admissionHints: admissionHints,
            lifetimeAuthority: lifetimeAuthority,
            adoptNativeFocus: adoptNativeFocus,
            managedReplacementMetadata: managedReplacementMetadata,
            source: source
        )
    }
}

extension WMEvent {
    var requiresRuntimeInvalidation: Bool {
        switch self {
        case .activeSpaceChanged,
             .appVisibilityInvalidated,
             .floatingStateChanged,
             .hiddenApplicationsChanged,
             .windowMinimizedChanged,
             .windowNativeWithdrawalChanged,
             .layoutOperationPerformed,
             .manualLayoutOverrideChanged,
             .systemSleep,
             .systemWake,
             .topologyChanged:
            true
        case .floatingGeometryUpdated,
             .hostedWindowGeometryObserved,
             .focusFallbackRemembered,
             .focusForgotten,
             .focusLeaseChanged,
             .focusRemembered,
             .hiddenStateChanged,
             .interactionMonitorChanged,
             .managedFocusCancelled,
             .managedFocusConfirmed,
             .managedFocusRequested,
             .managedReplacementMetadataChanged,
             .nativeFocusOwnerChanged,
             .nativeFullscreenPlaceholderSelected,
             .nativeFullscreenTransition,
             .niriPlacementsResolved,
             .selectionChanged,
             .spaceTopologyChanged,
             .suppressedFocusChanged,
             .systemModalFocusChanged,
             .topLevelInventoryObserved,
             .userCommand,
             .viewportChanged,
             .viewportCommitted,
             .viewportForgotten,
             .visibleWorkspacesChanged,
             .windowAdmitted,
             .windowAdmissionHintsChanged,
             .windowModeChanged,
             .windowRekeyed,
             .windowRemoved,
             .workspaceAssigned,
             .workspaceFocusCleared:
            false
        }
    }
}

enum ReconcileEventDomain {
    case window
    case focus
    case viewport
    case session
}

extension WMEvent {
    var reconcileDomain: ReconcileEventDomain {
        switch self {
        case .windowAdmitted,
             .windowRekeyed,
             .windowRemoved,
             .workspaceAssigned,
             .windowModeChanged,
             .floatingGeometryUpdated,
             .hostedWindowGeometryObserved,
             .floatingStateChanged,
             .manualLayoutOverrideChanged,
             .windowAdmissionHintsChanged,
             .topLevelInventoryObserved,
             .niriPlacementsResolved,
             .layoutOperationPerformed,
             .managedReplacementMetadataChanged,
             .hiddenApplicationsChanged,
             .windowMinimizedChanged,
             .windowNativeWithdrawalChanged,
             .appVisibilityInvalidated,
             .hiddenStateChanged,
             .nativeFullscreenTransition:
            .window
        case .focusLeaseChanged,
             .managedFocusRequested,
             .managedFocusConfirmed,
             .managedFocusCancelled,
             .nativeFocusOwnerChanged,
             .focusRemembered,
             .focusFallbackRemembered,
             .focusForgotten,
             .suppressedFocusChanged,
             .systemModalFocusChanged,
             .nativeFullscreenPlaceholderSelected,
             .interactionMonitorChanged,
             .workspaceFocusCleared:
            .focus
        case .viewportChanged,
             .viewportCommitted,
             .viewportForgotten,
             .selectionChanged:
            .viewport
        case .visibleWorkspacesChanged,
             .spaceTopologyChanged,
             .topologyChanged,
             .activeSpaceChanged,
             .systemSleep,
             .systemWake,
             .userCommand:
            .session
        }
    }
}

struct ReconcileInvariantViolation: Equatable {
    let code: String
    let message: String

    var traceNote: String {
        "invariant[\(code)]=\(message)"
    }
}

struct ReconcileTxn: Equatable {
    let timestamp: Date
    let event: WMEvent
    let normalizedEvent: WMEvent
    let plan: ActionPlan
    let snapshot: ReconcileSnapshot
    let invariantViolations: [ReconcileInvariantViolation]
}

enum EventNormalizer {
    static func normalize(
        event: WMEvent,
        existingEntry: WindowState?,
        monitors _: [Monitor]
    ) -> WMEvent {
        switch event {
        case .windowAdmitted,
             .windowRekeyed,
             .windowRemoved:
            normalizeAdmission(event, existingEntry: existingEntry)
        case .workspaceAssigned,
             .windowModeChanged,
             .floatingGeometryUpdated,
             .hostedWindowGeometryObserved:
            normalizePlacement(event, existingEntry: existingEntry)
        case .hiddenStateChanged,
             .nativeFullscreenTransition,
             .managedReplacementMetadataChanged:
            normalizeVisibility(event, existingEntry: existingEntry)
        case let .topologyChanged(displays, source): normalizedTopology(displays, source: source)
        case let .focusLeaseChanged(lease, source): normalizedFocusLease(lease, source: source)
        default:
            event
        }
    }

    private static func normalizeAdmission(_ event: WMEvent, existingEntry: WindowState?) -> WMEvent {
        switch event {
        case let .windowAdmitted(
            token,
            workspaceId,
            monitorId,
            mode,
            target,
            ruleEffects,
            admissionHints,
            lifetimeAuthority,
            adoptNativeFocus,
            metadata,
            source,
            initialFrame
        ):
            return .windowAdmitted(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId ?? existingEntry?.observedState.monitorId ?? existingEntry?.desiredState.monitorId,
                mode: mode,
                target: target,
                ruleEffects: ruleEffects,
                admissionHints: admissionHints,
                lifetimeAuthority: lifetimeAuthority,
                adoptNativeFocus: adoptNativeFocus,
                managedReplacementMetadata: metadata,
                source: source,
                initialFrame: initialFrame
            )
        case let .windowRekeyed(from, to, workspaceId, monitorId, reason, newAXRef, metadata, source):
            return .windowRekeyed(
                from: from,
                to: to,
                workspaceId: workspaceId,
                monitorId: monitorId ?? existingEntry?.observedState.monitorId ?? existingEntry?.desiredState.monitorId,
                reason: reason,
                newAXRef: newAXRef,
                managedReplacementMetadata: metadata,
                source: source
            )
        case let .windowRemoved(token, workspaceId, source):
            return .windowRemoved(
                token: token,
                workspaceId: workspaceId ?? existingEntry?.workspaceId,
                source: source
            )
        default:
            return event
        }
    }

    private static func normalizePlacement(_ event: WMEvent, existingEntry: WindowState?) -> WMEvent {
        switch event {
        case let .workspaceAssigned(token, from, to, monitorId, source):
            return .workspaceAssigned(
                token: token,
                from: from ?? existingEntry?.workspaceId,
                to: to,
                monitorId: monitorId ?? existingEntry?.observedState.monitorId ?? existingEntry?.desiredState.monitorId,
                source: source
            )
        case let .windowModeChanged(token, workspaceId, monitorId, mode, source):
            return .windowModeChanged(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId ?? existingEntry?.observedState.monitorId ?? existingEntry?.desiredState.monitorId,
                mode: mode,
                source: source
            )
        case let .hostedWindowGeometryObserved(token, workspaceId, monitorId, frame, source):
            return .hostedWindowGeometryObserved(
                token: token, workspaceId: workspaceId,
                monitorId: monitorId ?? existingEntry?.observedState.monitorId ?? existingEntry?.desiredState.monitorId,
                frame: frame, source: source
            )
        case let .floatingGeometryUpdated(
            token,
            workspaceId,
            referenceMonitorId,
            frame,
            normalizedOrigin,
            restoreToFloating,
            source
        ):
            return .floatingGeometryUpdated(
                token: token,
                workspaceId: workspaceId,
                referenceMonitorId: referenceMonitorId
                    ?? existingEntry?.floatingState?.referenceMonitorId
                    ?? existingEntry?.desiredState.monitorId
                    ?? existingEntry?.observedState.monitorId,
                frame: frame,
                normalizedOrigin: normalizedOrigin,
                restoreToFloating: restoreToFloating,
                source: source
            )
        default:
            return event
        }
    }

    private static func normalizeVisibility(_ event: WMEvent, existingEntry: WindowState?) -> WMEvent {
        switch event {
        case let .hiddenStateChanged(token, workspaceId, monitorId, hiddenState, source):
            return .hiddenStateChanged(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId ?? existingEntry?.observedState.monitorId ?? existingEntry?.desiredState.monitorId,
                hiddenState: hiddenState,
                source: source
            )
        case let .nativeFullscreenTransition(token, workspaceId, monitorId, change, source):
            return .nativeFullscreenTransition(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId ?? existingEntry?.observedState.monitorId ?? existingEntry?.desiredState.monitorId,
                change: change,
                source: source
            )
        case let .managedReplacementMetadataChanged(
            token, workspaceId, monitorId, metadata, barsOnly, utilityChanged, source
        ):
            return .managedReplacementMetadataChanged(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId ?? existingEntry?.observedState.monitorId ?? existingEntry?.desiredState.monitorId,
                metadata: metadata,
                barsOnly: barsOnly,
                utilityChanged: utilityChanged,
                source: source
            )
        default:
            return event
        }
    }

    private static func normalizeReason(_ reason: String?) -> String? {
        guard let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }

    private static func normalizeDisplays(_ displays: [DisplayFingerprint]) -> [DisplayFingerprint] {
        Array(Set(displays)).sorted { lhs, rhs in
            if lhs.anchorPoint.y != rhs.anchorPoint.y {
                return lhs.anchorPoint.y < rhs.anchorPoint.y
            }
            if lhs.anchorPoint.x != rhs.anchorPoint.x {
                return lhs.anchorPoint.x < rhs.anchorPoint.x
            }
            if lhs.name != rhs.name {
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return lhs.displayId < rhs.displayId
        }
    }

    private static func normalizeLease(_ lease: FocusPolicyLease?) -> FocusPolicyLease? {
        guard let lease else { return nil }
        return FocusPolicyLease(
            owner: lease.owner,
            reason: normalizeReason(lease.reason) ?? lease.reason,
            expiresAt: lease.expiresAt
        )
    }

    private static func normalizedTopology(_ displays: [DisplayFingerprint], source: WMEventSource) -> WMEvent {
        .topologyChanged(displays: normalizeDisplays(displays), source: source)
    }

    private static func normalizedFocusLease(_ lease: FocusPolicyLease?, source: WMEventSource) -> WMEvent {
        .focusLeaseChanged(lease: normalizeLease(lease), source: source)
    }
}

enum LayoutOperation: Equatable {
    case columnMoved
    case columnMovedToWorkspace(to: WorkspaceDescriptor.ID)
    case containerPrimarySpanChanged
    case displayModeChanged
    case fullscreenToggled(token: WindowToken)
    case groupMemberMoved(token: WindowToken)
    case groupMembershipChanged(token: WindowToken)
    case interactiveMoveEnded(token: WindowToken)
    case interactiveResizeEnded(token: WindowToken)
    case preselectionChanged
    case sizesBalanced
    case splitOrientationToggled
    case splitRatioChanged
    case splitSwapped
    case tabActivated(token: WindowToken)
    case windowConsumedOrExpelled(token: WindowToken)
    case windowInserted(token: WindowToken)
    case windowMovedInColumn(token: WindowToken)
    case windowMovedToRoot
    case windowMovedToWorkspace(token: WindowToken, to: WorkspaceDescriptor.ID)
    case windowSizeChanged(token: WindowToken)
    case windowsSwapped
    case treeReplaced

    var summary: String {
        switch self {
        case .columnMoved:
            "column_moved"
        case let .columnMovedToWorkspace(to):
            "column_moved_to_workspace to=\(to.uuidString)"
        case .containerPrimarySpanChanged:
            "container_primary_span_changed"
        case .displayModeChanged:
            "display_mode_changed"
        case let .fullscreenToggled(token):
            "fullscreen_toggled token=\(token)"
        case let .groupMemberMoved(token):
            "group_member_moved token=\(token)"
        case let .groupMembershipChanged(token):
            "group_membership_changed token=\(token)"
        case let .interactiveMoveEnded(token):
            "interactive_move_ended token=\(token)"
        case let .interactiveResizeEnded(token):
            "interactive_resize_ended token=\(token)"
        case .preselectionChanged:
            "preselection_changed"
        case .sizesBalanced:
            "sizes_balanced"
        case .splitOrientationToggled:
            "split_orientation_toggled"
        case .splitRatioChanged:
            "split_ratio_changed"
        case .splitSwapped:
            "split_swapped"
        case let .tabActivated(token):
            "tab_activated token=\(token)"
        case let .windowConsumedOrExpelled(token):
            "window_consumed_or_expelled token=\(token)"
        case let .windowInserted(token):
            "window_inserted token=\(token)"
        case let .windowMovedInColumn(token):
            "window_moved_in_column token=\(token)"
        case .windowMovedToRoot:
            "window_moved_to_root"
        case let .windowMovedToWorkspace(token, to):
            "window_moved_to_workspace token=\(token) to=\(to.uuidString)"
        case let .windowSizeChanged(token):
            "window_size_changed token=\(token)"
        case .windowsSwapped:
            "windows_swapped"
        case .treeReplaced:
            "tree_replaced"
        }
    }
}

struct TopologyTransitionPlan: Equatable {
    let previousMonitors: [Monitor]
    let newMonitors: [Monitor]
    var visibleAssignments: [Monitor.ID: WorkspaceDescriptor.ID]
    var disconnectedVisibleWorkspaceCache: [MonitorRestoreKey: WorkspaceDescriptor.ID]
    var interactionMonitorId: Monitor.ID?
    var previousInteractionMonitorId: Monitor.ID?
    var refreshRestoreIntents: Bool
}

enum PersistedRestoreClaimSource: Equatable {
    case boot(index: Int)
    case departure
}

struct PersistedHydrationMutation: Equatable {
    let workspaceId: WorkspaceDescriptor.ID
    let monitorId: Monitor.ID?
    let targetMode: TrackedWindowMode
    let floatingFrame: CGRect?
    let niriPlacement: PersistedNiriPlacement?
    let detachedNiriContainerSizingState: NiriContainerSizingState?
    let consumedKey: PersistedWindowRestoreKey
    let consumedEntry: PersistedWindowRestoreConsumptionKey
    let claimSource: PersistedRestoreClaimSource
    var reservesEntryForItsTitle = false
    var isTitleClaim = false
}

struct RestoreRefreshPlan: Equatable {
    var refreshRestoreIntents: Bool
    var interactionMonitorId: Monitor.ID?
    var previousInteractionMonitorId: Monitor.ID?
}

enum ViewportPlan: Equatable {
    case set(workspaceId: WorkspaceDescriptor.ID, state: ViewportState)
    case remove(workspaceIds: Set<WorkspaceDescriptor.ID>)
}

struct ActionPlan: Equatable {
    var lifecyclePhase: WindowLifecyclePhase?
    var observedState: ObservedWindowState?
    var desiredState: DesiredWindowState?
    var restoreIntent: RestoreIntent?
    var focusSession: FocusSessionSnapshot?
    var viewport: ViewportPlan?
    var restoreRefresh: RestoreRefreshPlan?
    var topologyTransition: TopologyTransitionPlan?
    var persistedHydration: PersistedHydrationMutation?
    var notes: [String] = []

    var isEmpty: Bool {
        !mutatesRuntimeState && notes.isEmpty
    }

    var mutatesRuntimeState: Bool {
        lifecyclePhase != nil
            || observedState != nil
            || desiredState != nil
            || restoreIntent != nil
            || focusSession != nil
            || viewport != nil
            || restoreRefresh != nil
            || topologyTransition != nil
            || persistedHydration != nil
    }

    var summary: String {
        var parts: [String] = []
        if let lifecyclePhase {
            parts.append("phase=\(lifecyclePhase.rawValue)")
        }
        if let desiredState {
            parts.append("desired=\(desiredState.summary)")
        }
        if let focusSession {
            parts.append("focus=\(describe(focusSession))")
        }
        if let viewport {
            switch viewport {
            case let .set(workspaceId, state):
                parts.append(
                    "viewport=\(workspaceId.uuidString):selected=\(state.selectedNodeId.map(String.init(describing:)) ?? "nil"),column=\(state.activeColumnIndex)"
                )
            case let .remove(workspaceIds):
                parts.append("viewport_removed=\(workspaceIds.count)")
            }
        }
        if let restoreRefresh {
            if restoreRefresh.refreshRestoreIntents {
                parts.append("restore_refresh=true")
            }
            parts.append(
                "interaction=\(String(describing: restoreRefresh.interactionMonitorId))->\(String(describing: restoreRefresh.previousInteractionMonitorId))"
            )
        }
        if let topologyTransition {
            parts.append(
                "topology=\(topologyTransition.previousMonitors.count)->\(topologyTransition.newMonitors.count)"
            )
            parts.append("visible_assignments=\(topologyTransition.visibleAssignments.count)")
        }
        if let persistedHydration {
            parts.append(
                "hydration=workspace=\(persistedHydration.workspaceId.uuidString),mode=\(persistedHydration.targetMode)"
            )
        }
        if !notes.isEmpty {
            parts.append(contentsOf: notes)
        }
        return parts.joined(separator: " ")
    }

    private func describe(_ focusSession: FocusSessionSnapshot) -> String {
        var parts: [String] = []
        parts.append("selected=\(focusSession.selectedManagedToken.map(String.init(describing:)) ?? "nil")")
        parts.append("native=\(focusSession.nativeFocusOwner)")
        parts.append("pending=\(focusSession.pendingManagedFocus.token.map(String.init(describing:)) ?? "nil")")
        if let requestId = focusSession.pendingManagedFocus.requestId {
            parts.append("request=\(requestId)")
        }
        if let leaseOwner = focusSession.focusLease?.owner.rawValue {
            parts.append("lease=\(leaseOwner)")
        }
        return parts.joined(separator: ",")
    }
}

extension ActionPlan {
    static var userCommandNotes: [String] {
        ["user_command"]
    }
}
