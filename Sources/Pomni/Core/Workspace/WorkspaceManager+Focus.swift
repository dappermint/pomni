// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Dispatch
import Foundation
import QuartzCore

enum SessionSurfaceInvalidationScope: Equatable, Sendable {
    case full
    case layoutEdge
    case bars
}

extension WorkspaceManager {
    @discardableResult
    func beginManagedFocusRequest(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor monitorId: Monitor.ID? = nil,
        requestId: UInt64
    ) -> Bool {
        applyManagedFocusRequest(
            token,
            in: workspaceId,
            onMonitor: monitorId,
            requestId: requestId,
            rehomeInteractionMonitor: false
        )
    }

    @discardableResult
    func rehomeManagedFocusRequest(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor monitorId: Monitor.ID,
        requestId: UInt64
    ) -> Bool {
        applyManagedFocusRequest(
            token,
            in: workspaceId,
            onMonitor: monitorId,
            requestId: requestId,
            rehomeInteractionMonitor: true
        )
    }

    private func applyManagedFocusRequest(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor monitorId: Monitor.ID?,
        requestId: UInt64,
        rehomeInteractionMonitor: Bool
    ) -> Bool {
        let normalizedMonitorId = monitorId.flatMap { self.monitor(byId: $0)?.id }
        var changed = rememberFocus(token, in: workspaceId)
        var interactionChanged = false
        if rehomeInteractionMonitor, let normalizedMonitorId {
            interactionChanged = updateInteractionMonitor(
                normalizedMonitorId,
                preservePrevious: true,
                notify: false,
                drainRuntimeOverrides: false
            )
            changed = interactionChanged || changed
        }
        changed = applyFocusReconcileEvent(
            .managedFocusRequested(
                token: token,
                workspaceId: workspaceId,
                monitorId: normalizedMonitorId,
                requestId: requestId,
                source: .workspaceManager
            )
        ) || changed
        if interactionChanged {
            drainPendingRuntimeMonitorOverrideClears()
        }
        if changed {
            notifySessionStateChanged()
        }
        return changed
    }

    @discardableResult
    func recordExternalFocus(
        pid: pid_t? = nil,
        windowId: Int? = nil,
        verifiedManagedParentToken: WindowToken? = nil,
        modalParentToken: WindowToken? = nil,
        preservePendingManagedFocus: Bool = false
    ) -> Bool {
        let exactToken: WindowToken? = if let pid, let windowId {
            WindowToken(pid: pid, windowId: windowId)
        } else {
            nil
        }
        let changed = applyFocusReconcileEvent(
            .nativeFocusOwnerChanged(
                owner: .external(
                    pid: pid,
                    windowId: windowId,
                    verifiedManagedParentToken: selectedParent(verifiedManagedParentToken, of: exactToken),
                    modalParentToken: selectedParent(modalParentToken, of: exactToken)
                ),
                preservePendingManagedFocus: preservePendingManagedFocus,
                source: .workspaceManager
            )
        )
        if changed {
            notifySessionStateChanged()
        }
        return changed
    }

    private func selectedParent(_ parent: WindowToken?, of child: WindowToken?) -> WindowToken? {
        guard let parent, parent != child, parent == selectedManagedToken, entry(for: parent) != nil else { return nil }
        return parent
    }

    @discardableResult
    func externalizeNativeFocus(matching token: WindowToken) -> Bool {
        guard nativeManagedFocusToken == token else { return false }
        return recordExternalFocus(pid: token.pid, windowId: token.windowId)
    }

    @discardableResult
    func recordOwnedSurfaceFocus() -> Bool {
        let changed = applyFocusReconcileEvent(
            .nativeFocusOwnerChanged(
                owner: .ownedSurface,
                preservePendingManagedFocus: false,
                source: .workspaceManager
            )
        )
        if changed {
            notifySessionStateChanged()
        }
        return changed
    }

    var externalFocusToken: WindowToken? {
        nativeFocusOwner.externalToken
    }

    var externalFocusIdentity: ExternalFocusIdentity? {
        nativeFocusOwner.externalIdentity
    }

    func clearExternalFocusIdentity(matching token: WindowToken? = nil, pid: pid_t? = nil) {
        guard let current = externalFocusToken else { return }
        if let token, current != token { return }
        if let pid, current.pid != pid { return }
        let owner: NativeFocusOwner = activeNativeFullscreenFocusOwnerToken == current
            ? .none : .external(pid: current.pid, windowId: nil)
        if applyFocusReconcileEvent(
            .nativeFocusOwnerChanged(
                owner: owner,
                preservePendingManagedFocus: true,
                source: .workspaceManager
            )
        ) {
            notifySessionStateChanged()
        }
    }

    func setSystemModalFocus(_ token: WindowToken?) {
        guard systemModalFocusToken != token else { return }
        if applyFocusReconcileEvent(
            .systemModalFocusChanged(token: token, source: .workspaceManager)
        ) {
            notifySessionStateChanged()
        }
    }
}

extension WorkspaceManager {
    func pendingManagedFocusMatches(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        requestId: UInt64
    ) -> Bool {
        let request = focusSessionSnapshot.pendingManagedFocus
        return request.token == token
            && request.workspaceId == workspaceId
            && request.requestId == requestId
    }

    func eligibleFocusCandidate(
        _ token: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode
    ) -> WindowToken? {
        guard let token, withEntry(token, { isFocusResolutionEligible($0, in: workspaceId, mode: mode) }) == true
        else {
            return nil
        }
        return token
    }

    func isFocusResolutionEligible(
        _ entry: borrowing WindowState,
        in workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode
    ) -> Bool {
        guard entry.workspaceId == workspaceId,
              entry.mode == mode,
              !isWindowSuppressedByMacOS(entry)
        else {
            return false
        }

        guard let hiddenState = entry.hiddenState else {
            return true
        }

        return hiddenState.workspaceInactive
    }
}

extension WorkspaceManager {
    @discardableResult
    func rememberFocus(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        let mode = windowMode(for: token) ?? .tiling
        let changed = focusSessionSnapshot.lastFocusedByWorkspace[workspaceId] != token
            || focusSessionSnapshot.focusFallbackToken(in: workspaceId, mode: mode) != token
        guard changed else { return false }
        recordReconcileEvent(
            .focusRemembered(
                token: token,
                workspaceId: workspaceId,
                mode: mode,
                source: .workspaceManager
            )
        )
        return true
    }

    @discardableResult
    private func rememberFocusFallback(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        let mode = windowMode(for: token) ?? .tiling
        guard focusSessionSnapshot.focusFallbackToken(in: workspaceId, mode: mode) != token else { return false }
        recordReconcileEvent(
            .focusFallbackRemembered(
                token: token,
                workspaceId: workspaceId,
                mode: mode,
                source: .workspaceManager
            )
        )
        return true
    }

    @discardableResult
    func commitWorkspaceSelection(
        nodeId: NodeId?,
        focusedToken: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor _: Monitor.ID? = nil
    ) -> Bool {
        var changed = false

        if let nodeId {
            let currentSelection = niriViewportState(for: workspaceId).selectedNodeId
            if currentSelection != nodeId {
                recordReconcileEvent(
                    .selectionChanged(
                        workspaceId: workspaceId,
                        nodeId: nodeId,
                        source: .workspaceManager
                    )
                )
                changed = true
            }
        }

        if let focusedToken {
            changed = rememberFocus(focusedToken, in: workspaceId) || changed
        }

        return changed
    }

    @discardableResult
    func applySessionPatch(_ patch: WorkspaceSessionPatch) -> Bool {
        guard isSeqCurrent(
            patch.plannedSeq,
            for: patch.workspaceId,
            domains: .layoutCommit
        ) else {
            return false
        }

        var changed = false

        if var viewportState = patch.viewportState {
            normalizeNiriRefreshRate(&viewportState, for: patch.workspaceId)
            recordReconcileEvent(
                .viewportCommitted(
                    workspaceId: patch.workspaceId,
                    state: viewportState,
                    source: .workspaceManager
                )
            )
            changed = true
        }

        if let rememberedFocusToken = patch.rememberedFocusToken {
            if isSeqCurrent(
                patch.plannedSeq,
                for: patch.workspaceId,
                domains: .focusCommit
            ) {
                changed = rememberFocusFallback(rememberedFocusToken, in: patch.workspaceId) || changed
            }
        }

        return changed
    }

    func lastFocusedToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId]
    }

    func lastFloatingFocusedToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        focusSessionSnapshot.lastFloatingFocusedByWorkspace[workspaceId]
    }

    func rememberedTiledFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        if let pendingToken = eligibleFocusCandidate(
               focusSessionSnapshot.pendingManagedFocus.token,
               in: workspaceId,
               mode: .tiling
           ),
           focusSessionSnapshot.pendingManagedFocus.workspaceId == workspaceId
        {
            return pendingToken
        }

        if let remembered = eligibleFocusCandidate(
            focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId],
            in: workspaceId,
            mode: .tiling
        ) {
            return remembered
        }

        return eligibleFocusCandidate(
            focusSessionSnapshot.selectedManagedToken,
            in: workspaceId,
            mode: .tiling
        )
    }

    func preferredFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        if let remembered = rememberedTiledFocusToken(in: workspaceId) {
            return remembered
        }

        return windowQueries.firstToken(in: workspaceId, mode: .tiling) {
            isFocusResolutionEligible($0, in: workspaceId, mode: .tiling)
        }
    }

    func resolveWorkspaceFocusToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        if let mostRecent = focusSessionSnapshot.lastFocusedByWorkspace[workspaceId],
           let mode = windowMode(for: mostRecent),
           let remembered = eligibleFocusCandidate(mostRecent, in: workspaceId, mode: mode)
        {
            return remembered
        }

        if let remembered = eligibleFocusCandidate(
            focusSessionSnapshot.lastTiledFocusedByWorkspace[workspaceId],
            in: workspaceId,
            mode: .tiling
        ) {
            return remembered
        }
        if let preferredTiled = preferredFocusToken(in: workspaceId) {
            return preferredTiled
        }
        if let rememberedFloating = eligibleFocusCandidate(
            focusSessionSnapshot.lastFloatingFocusedByWorkspace[workspaceId],
            in: workspaceId,
            mode: .floating
        ) {
            return rememberedFloating
        }
        if let confirmed = eligibleFocusCandidate(
            focusSessionSnapshot.selectedManagedToken,
            in: workspaceId,
            mode: .floating
        ) {
            return confirmed
        }
        return windowQueries.firstToken(in: workspaceId, mode: .floating) {
            isFocusResolutionEligible($0, in: workspaceId, mode: .floating)
        }
    }

    @discardableResult
    func resolveAndSetWorkspaceFocusToken(
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor _: Monitor.ID? = nil
    ) -> WindowToken? {
        if let token = resolveWorkspaceFocusToken(in: workspaceId) {
            _ = rememberFocus(token, in: workspaceId)
            return token
        }

        clearWorkspaceFocus(in: workspaceId)
        return nil
    }

    func clearWorkspaceFocus(in workspaceId: WorkspaceDescriptor.ID) {
        let focus = focusSessionSnapshot
        let clearsPending = focus.pendingManagedFocus != .empty
            && focus.pendingManagedFocus.workspaceId == workspaceId
        let clearsFocused = focus.selectedManagedToken.flatMap { entry(for: $0)?.workspaceId } == workspaceId
        if clearsPending || clearsFocused,
           applyFocusReconcileEvent(.workspaceFocusCleared(workspaceId: workspaceId, source: .workspaceManager))
        {
            notifySessionStateChanged()
        }
    }

    var suppressedFocusToken: WindowToken? {
        focusSessionSnapshot.suppressedFocusToken
    }

    var systemModalFocusToken: WindowToken? {
        focusSessionSnapshot.systemModalFocusToken
    }

    var renderableFocusToken: WindowToken? {
        nativeManagedFocusToken
    }

    func focusInvalidationWorkspaceId(for focus: FocusSessionSnapshot) -> WorkspaceDescriptor.ID? {
        focus.pendingManagedFocus.workspaceId
            ?? focus.selectedManagedToken.flatMap { windowQueries.entry(for: $0)?.workspaceId }
    }

    func noteFocusInvalidation(
        previousWorkspaceId: WorkspaceDescriptor.ID?,
        currentWorkspaceId: WorkspaceDescriptor.ID?,
        surfaceScope: SessionSurfaceInvalidationScope = .full
    ) {
        if let currentWorkspaceId {
            noteInvalidation(
                workspaceId: currentWorkspaceId,
                domains: .focus,
                surfaceScope: surfaceScope
            )
        }
        if let previousWorkspaceId, previousWorkspaceId != currentWorkspaceId {
            noteInvalidation(
                workspaceId: previousWorkspaceId,
                domains: .focus,
                surfaceScope: surfaceScope
            )
        }
        if previousWorkspaceId == nil, currentWorkspaceId == nil {
            noteInvalidation(workspaceId: nil, domains: .focus, surfaceScope: surfaceScope)
        }
    }
}

extension WorkspaceManager {
    @discardableResult
    func setInteractionMonitor(_ monitorId: Monitor.ID?, preservePrevious: Bool = true) -> Bool {
        let normalizedMonitorId = monitorId.flatMap { self.monitor(byId: $0)?.id }
        return updateInteractionMonitor(normalizedMonitorId, preservePrevious: preservePrevious, notify: true)
    }

    @discardableResult
    func setManagedFocus(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor monitorId: Monitor.ID? = nil
    ) -> Bool {
        let normalizedMonitorId = monitorId.flatMap { self.monitor(byId: $0)?.id }
        guard canConfirmManagedFocus(token, in: workspaceId, requestId: nil) else {
            return false
        }
        var changed = rememberFocus(token, in: workspaceId)
        if let normalizedMonitorId {
            changed = updateInteractionMonitor(normalizedMonitorId, preservePrevious: true, notify: false) || changed
        }
        changed = applyManagedFocusConfirmation(
            token, workspaceId: workspaceId, monitorId: normalizedMonitorId, requestId: nil
        ) || changed
        if changed {
            notifySessionStateChanged()
        }
        drainPendingRuntimeMonitorOverrideClears()
        return changed
    }

    @discardableResult
    func confirmManagedFocus(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor monitorId: Monitor.ID? = nil,
        activateWorkspaceOnMonitor: Bool,
        requestId: UInt64? = nil
    ) -> Bool {
        let normalizedMonitorId = monitorId.flatMap { self.monitor(byId: $0)?.id } ?? self.monitorId(for: workspaceId)
        guard canConfirmManagedFocus(token, in: workspaceId, requestId: requestId) else {
            return false
        }
        var changed = false

        if activateWorkspaceOnMonitor,
           let normalizedMonitorId,
           let monitor = monitor(byId: normalizedMonitorId)
        {
            changed = setActiveWorkspaceInternal(
                workspaceId,
                on: normalizedMonitorId,
                anchorPoint: monitor.workspaceAnchorPoint,
                updateInteractionMonitor: false,
                notify: false
            ) || changed
        }

        if let normalizedMonitorId {
            changed = updateInteractionMonitor(normalizedMonitorId, preservePrevious: true, notify: false) || changed
        }

        changed = rememberFocus(token, in: workspaceId) || changed
        changed = applyManagedFocusConfirmation(
            token, workspaceId: workspaceId, monitorId: normalizedMonitorId, requestId: requestId
        ) || changed

        if changed {
            notifySessionStateChanged()
        }

        drainPendingRuntimeMonitorOverrideClears()
        return changed
    }

    private func applyManagedFocusConfirmation(
        _ token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        requestId: UInt64?
    ) -> Bool {
        applyFocusReconcileEvent(
            .managedFocusConfirmed(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId,
                requestId: requestId,
                source: .workspaceManager
            )
        )
    }

    func canConfirmManagedFocus(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        requestId: UInt64?
    ) -> Bool {
        if let requestId {
            return pendingManagedFocusMatches(
                token: token,
                workspaceId: workspaceId,
                requestId: requestId
            )
        }
        let request = focusSessionSnapshot.pendingManagedFocus
        guard request != .empty else {
            return true
        }
        return request.requestId == nil
            && request.token == token
            && request.workspaceId == workspaceId
    }

    @discardableResult
    func cancelManagedFocusRequest(
        matching token: WindowToken? = nil,
        workspaceId: WorkspaceDescriptor.ID? = nil,
        requestId: UInt64?
    ) -> Bool {
        let changed = applyFocusReconcileEvent(
            .managedFocusCancelled(
                token: token,
                workspaceId: workspaceId,
                requestId: requestId,
                source: .workspaceManager
            )
        )

        if changed {
            notifySessionStateChanged()
        }

        drainPendingRuntimeMonitorOverrideClears()
        return changed
    }

    @discardableResult
    func cancelCurrentManagedFocusRequest(
        matching token: WindowToken? = nil,
        workspaceId: WorkspaceDescriptor.ID? = nil
    ) -> Bool {
        let request = focusSessionSnapshot.pendingManagedFocus
        let matchesToken = token.map { request.token == $0 } ?? true
        let matchesWorkspace = workspaceId.map { request.workspaceId == $0 } ?? true
        guard matchesToken, matchesWorkspace, request != .empty else {
            return false
        }
        return cancelManagedFocusRequest(
            matching: token,
            workspaceId: workspaceId,
            requestId: request.requestId
        )
    }

    @discardableResult
    func clearNativeFocusOwner() -> Bool {
        let changed = applyFocusReconcileEvent(
            .nativeFocusOwnerChanged(
                owner: .none,
                preservePendingManagedFocus: false,
                source: .workspaceManager
            )
        )
        if changed {
            notifySessionStateChanged()
        }
        return changed
    }
}

extension WorkspaceManager {
    func isFloatingFocusToggleSource(
        _ focusedToken: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let focusedToken, let entry = entry(for: focusedToken) else { return false }
        return entry.workspaceId == workspaceId && entry.mode == .floating
    }

    func floatingFocusToggleTarget(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        let candidates = floatingEntries(in: workspaceId).filter { isFloatingWindowDisplayable($0) }
        if let remembered = lastFloatingFocusedToken(in: workspaceId),
           candidates.contains(where: { $0.token == remembered })
        {
            return remembered
        }
        return candidates.max { ($0.pid, $0.windowId) < ($1.pid, $1.windowId) }?.token
    }
}

extension WorkspaceManager {
    func auxiliaryFocusStateChanged(from previous: FocusSessionSnapshot) -> Bool {
        let current = focusSessionSnapshot
        return current.lastTiledFocusedByWorkspace != previous.lastTiledFocusedByWorkspace
            || current.lastFloatingFocusedByWorkspace != previous.lastFloatingFocusedByWorkspace
            || current.lastFocusedByWorkspace != previous.lastFocusedByWorkspace
            || current.lastTiledFocusedToken != previous.lastTiledFocusedToken
            || current.nativeFocusOwner != previous.nativeFocusOwner
            || current.suppressedFocusToken != previous.suppressedFocusToken
            || current.systemModalFocusToken != previous.systemModalFocusToken
    }

    func noteAuxiliaryFocusInvalidationIfNeeded(
        for event: WMEvent,
        previousFocus: FocusSessionSnapshot,
        plan: ActionPlan
    ) {
        switch event {
        case .managedFocusConfirmed,
             .windowModeChanged,
             .windowRekeyed:
            guard auxiliaryFocusStateChanged(from: previousFocus) else { return }
            let workspaceId = focusInvalidationWorkspaceId(for: focusSessionSnapshot)
            noteFocusInvalidation(previousWorkspaceId: workspaceId, currentWorkspaceId: workspaceId)
        case let .windowRemoved(_, eventWorkspaceId, _):
            guard auxiliaryFocusStateChanged(from: previousFocus) else { return }
            let previousWorkspaceId = eventWorkspaceId ?? focusInvalidationWorkspaceId(for: previousFocus)
            let currentWorkspaceId = focusInvalidationWorkspaceId(for: focusSessionSnapshot)
            noteFocusInvalidation(previousWorkspaceId: previousWorkspaceId, currentWorkspaceId: currentWorkspaceId)
        case .suppressedFocusChanged,
             .systemModalFocusChanged:
            guard plan.focusSession != nil else { return }
            let workspaceId = focusInvalidationWorkspaceId(for: focusSessionSnapshot)
            noteFocusInvalidation(
                previousWorkspaceId: workspaceId,
                currentWorkspaceId: workspaceId
            )
        case .nativeFullscreenPlaceholderSelected,
             .workspaceFocusCleared:
            guard plan.focusSession != nil else { return }
            noteFocusInvalidation(
                previousWorkspaceId: focusInvalidationWorkspaceId(for: previousFocus),
                currentWorkspaceId: focusInvalidationWorkspaceId(for: focusSessionSnapshot)
            )
        default:
            break
        }
    }
}

extension WorkspaceManager {
    func noteInvalidation(for event: WMEvent, plan: borrowing ActionPlan) {
        switch event.reconcileDomain {
        case .window: noteWindowInvalidation(for: event, plan: plan)
        case .focus: noteFocusEventInvalidation(for: event)
        case .session: noteSessionEventInvalidation(for: event)
        case .viewport: break
        }
    }

    private func noteHiddenStateInvalidation(
        _ hiddenState: HiddenState?,
        of token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        let isLayoutEdge = switch hiddenState?.reason {
        case .none,
             .layoutTransient:
            windowQueries.layoutReason(for: token) == .standard
        case .workspaceInactive:
            false
        }
        noteInvalidation(
            workspaceId: workspaceId,
            domains: [.workspace, .layout, .focus],
            surfaceScope: isLayoutEdge ? .layoutEdge : .full
        )
    }

    private func noteReplacementInvalidation(
        in workspaceId: WorkspaceDescriptor.ID,
        restoredTo restoredWorkspaceId: WorkspaceDescriptor.ID?,
        barsOnly: Bool,
        utilityChanged: Bool
    ) {
        var domains: InvalidationDomain = restoredWorkspaceId == nil ? .focus : [.layout, .focus]
        if utilityChanged { domains.insert(.windowRole) }
        noteInvalidation(
            workspaceId: workspaceId,
            domains: domains,
            surfaceScope: barsOnly && restoredWorkspaceId == nil ? .bars : .full
        )
        if let restoredWorkspaceId, restoredWorkspaceId != workspaceId {
            noteInvalidation(workspaceId: restoredWorkspaceId, domains: domains)
        }
    }

    private func noteWindowInvalidation(for event: WMEvent, plan: borrowing ActionPlan) {
        switch event {
        case let .windowAdmitted(_, workspaceId, _, _, _, _, _, _, _, _, _, _),
             let .windowModeChanged(_, workspaceId, _, _, _):
            noteInvalidation(workspaceId: workspaceId, domains: [.workspace, .layout, .focus])

        case let .windowMinimizedChanged(token, workspaceId, _, _),
             let .windowNativeWithdrawalChanged(token, workspaceId, _, _),
             let .windowRekeyed(token, _, workspaceId, _, _, _, _, _):
            noteGeometryTransition(for: token, in: workspaceId, domains: [.workspace, .layout, .focus])

        case let .managedReplacementMetadataChanged(_, workspaceId, _, _, barsOnly, utilityChanged, _):
            noteReplacementInvalidation(
                in: workspaceId, restoredTo: plan.persistedHydration?.workspaceId, barsOnly: barsOnly,
                utilityChanged: utilityChanged
            )

        case let .hiddenStateChanged(token, workspaceId, _, hiddenState, _):
            noteHiddenStateInvalidation(hiddenState, of: token, in: workspaceId)

        case let .floatingGeometryUpdated(_, workspaceId, _, _, _, _, _),
             let .hostedWindowGeometryObserved(_, workspaceId, _, _, _):
            noteInvalidation(
                workspaceId: workspaceId,
                domains: [.workspace, .layout]
            )

        case let .floatingStateChanged(_, workspaceId, _, _),
             let .manualLayoutOverrideChanged(_, workspaceId, _, _),
             let .layoutOperationPerformed(workspaceId, _, _):
            noteInvalidation(workspaceId: workspaceId, domains: .layout)

        case .niriPlacementsResolved,
             .topLevelInventoryObserved,
             .windowAdmissionHintsChanged:
            break

        case let .hiddenApplicationsChanged(_, affectedWorkspaceIds, _):
            noteInvalidation(
                workspaceIds: affectedWorkspaceIds,
                domains: [.workspace, .layout, .focus, .fullscreen]
            )

        case let .appVisibilityInvalidated(_, affectedWorkspaceIds, _):
            noteInvalidation(workspaceIds: affectedWorkspaceIds, domains: [.focus])

        case let .workspaceAssigned(_, fromWorkspaceId, toWorkspaceId, _, _):
            noteInvalidation(workspaceId: toWorkspaceId, domains: [.workspace, .layout, .focus])
            if let fromWorkspaceId {
                noteInvalidation(workspaceId: fromWorkspaceId, domains: [.workspace, .layout, .focus])
            }

        case let .windowRemoved(token, workspaceId, _):
            noteGeometryTransition(for: token, in: workspaceId ?? windowQueries.entry(for: token)?.workspaceId)

        case let .nativeFullscreenTransition(token, workspaceId, _, _, _):
            noteNativeFullscreenInvalidation(for: token, in: workspaceId)

        default: preconditionFailure("Expected a Window event")
        }
    }

    private func noteNativeFullscreenInvalidation(for token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) {
        if let windowId = UInt32(exactly: token.windowId) {
            AXWindowService.invalidateCachedTitle(windowId: windowId)
        }
        noteGeometryTransition(for: token, in: workspaceId)
    }

    private func noteGeometryTransition(
        for token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID?,
        domains: InvalidationDomain = [.workspace, .layout, .focus, .fullscreen]
    ) {
        noteInvalidation(workspaceId: workspaceId, domains: domains)
    }

    private func noteFocusEventInvalidation(for event: WMEvent) {
        switch event {
        case let .managedFocusRequested(_, workspaceId, _, _, _),
             let .managedFocusConfirmed(_, workspaceId, _, _, _):
            noteInvalidation(workspaceId: workspaceId, domains: .focus)

        case let .managedFocusCancelled(token, workspaceId, _, _):
            noteInvalidation(
                workspaceId: workspaceId ?? token.flatMap { windowQueries.entry(for: $0)?.workspaceId },
                domains: .focus
            )

        case let .focusRemembered(_, workspaceId, _, _),
             let .focusFallbackRemembered(_, workspaceId, _, _):
            noteInvalidation(workspaceId: workspaceId, domains: .focus)

        case .focusForgotten,
             .interactionMonitorChanged,
             .nativeFullscreenPlaceholderSelected,
             .suppressedFocusChanged,
             .systemModalFocusChanged,
             .workspaceFocusCleared:
            break

        case .focusLeaseChanged,
             .nativeFocusOwnerChanged:
            noteInvalidation(workspaceId: nil, domains: .focus)

        default: preconditionFailure("Expected a FocusEvent event")
        }
    }

    private func noteSessionEventInvalidation(for event: WMEvent) {
        switch event {
        case .spaceTopologyChanged,
             .userCommand,
             .visibleWorkspacesChanged:
            break
        case .topologyChanged,
             .activeSpaceChanged,
             .systemSleep,
             .systemWake:
            noteInvalidation(workspaceId: nil, domains: [.workspace, .layout, .focus, .fullscreen])
        default: preconditionFailure("Expected a SessionEvent event")
        }
    }

    func eventRequiresRuntimeInvalidation(_ event: WMEvent) -> Bool {
        event.requiresRuntimeInvalidation
    }

    func invalidateLayout(for ids: Set<WorkspaceDescriptor.ID>) {
        noteInvalidation(workspaceIds: ids, domains: .layout)
    }

    func invalidateAllLayouts() {
        noteInvalidation(workspaceId: nil, domains: .layout)
    }
}
