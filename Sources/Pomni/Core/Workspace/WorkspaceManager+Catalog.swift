// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniAutomation
import PomniIPC
import QuartzCore

extension WorkspaceManager {
    func configureWorkspaceNumberHotkeys() {
        settings.liveWorkspaceNamesForHotkeys = { [weak self] in
            self?.workspaceCatalog.descriptors.values.map(\.name) ?? []
        }
        settings.reconcileDynamicHotkeys()
    }

    func garbageCollectUnusedWorkspaces(focusedWorkspaceId: WorkspaceDescriptor.ID?) {
        let configured = configuredWorkspaceNameSet()
        let visible = visibleWorkspaceIds()
        var toRemove: [WorkspaceDescriptor.ID] = []
        for (id, workspace) in workspaceCatalog.descriptors {
            if configured.contains(workspace.name) {
                continue
            }
            if focusedWorkspaceId == id || visible.contains(id) {
                continue
            }
            if windowQueries.windowCount(in: id) != 0 {
                continue
            }
            toRemove.append(id)
        }

        removeWorkspaces(toRemove)
    }

    func sortedWorkspaces() -> [WorkspaceDescriptor] {
        workspaceCatalog.sortedWorkspaces()
    }

    func clearRuntimeMonitorOverrides(
        _ workspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> Set<WorkspaceDescriptor.ID> {
        let context = monitorResolutionContext()
        var cleared: Set<WorkspaceDescriptor.ID> = []
        for workspaceId in workspaceIds {
            guard var workspace = workspaceCatalog.descriptor(for: workspaceId),
                  workspace.runtimeMonitorOverride != nil
            else {
                continue
            }
            workspace.runtimeMonitorOverride = nil
            if let homeMonitor = homeMonitor(for: workspaceId, context: context) {
                workspace.assignedMonitorPoint = homeMonitor.workspaceAnchorPoint
            }
            workspaceCatalog.storeDescriptor(workspace)
            cleared.insert(workspaceId)
        }
        if !cleared.isEmpty {
            workspaceCatalog.invalidateSortedWorkspaces()
        }
        return cleared
    }
}

extension WorkspaceManager {
    func synchronizeConfiguredWorkspaces() {
        let configuredNames = configuredWorkspaceNames()
        let configuredSet = Set(configuredNames)

        for name in configuredNames {
            _ = workspaceId(for: name, createIfMissing: true)
        }

        let toRemove = workspaceCatalog.descriptors.compactMap { workspaceId, workspace -> WorkspaceDescriptor.ID? in
            guard !configuredSet.contains(workspace.name) else { return nil }
            guard windowQueries.windows(in: workspaceId).isEmpty else { return nil }
            return workspaceId
        }
        removeWorkspaces(toRemove)
    }

    func removeWorkspaces(_ ids: [WorkspaceDescriptor.ID]) {
        guard !ids.isEmpty else { return }
        removeCatalogEntries(ids, unique: Set(ids))
    }

    private func removeCatalogEntries(_ ids: [WorkspaceDescriptor.ID], unique toRemove: Set<WorkspaceDescriptor.ID>) {
        for id in toRemove {
            noteInvalidation(workspaceId: id, domains: [.workspace, .layout, .focus])
        }
        let rememberedIds = toRemove.filter {
            focusSessionSnapshot.lastTiledFocusedByWorkspace[$0] != nil
                || focusSessionSnapshot.lastFloatingFocusedByWorkspace[$0] != nil
                || focusSessionSnapshot.lastFocusedByWorkspace[$0] != nil
        }
        if !rememberedIds.isEmpty {
            recordReconcileEvent(.focusForgotten(workspaceIds: rememberedIds, source: .workspaceManager))
        }
        let viewportIds = toRemove.filter { recordedViewportStates[$0] != nil }
        if !viewportIds.isEmpty {
            recordReconcileEvent(.viewportForgotten(workspaceIds: viewportIds, source: .workspaceManager))
        }
        workspaceCatalog.removeDescriptors(ids)
        pendingRuntimeMonitorOverrideClearWorkspaceIds.subtract(toRemove)
        withEngineMutationScope(label: "workspace_removed_engine_cleanup", source: .workspaceManager) {
            for id in toRemove {
                niriEngine?.removeWorkspaceState(id)
            }
        }
        removeWorkspaceRuntimeState(for: ids)

        workspaceCatalog.finishRemovingDescriptors(toRemove)
        invalidateWorkspaceProjectionCaches()

        for monitorId in monitorSessionSnapshots.keys {
            updateMonitorSession(monitorId) { session in
                if let visibleWorkspaceId = session.visibleWorkspaceId,
                   toRemove.contains(visibleWorkspaceId)
                {
                    session.visibleWorkspaceId = nil
                }
                if let previousVisibleWorkspaceId = session.previousVisibleWorkspaceId,
                   toRemove.contains(previousVisibleWorkspaceId)
                {
                    session.previousVisibleWorkspaceId = nil
                }
            }
        }
        reconcileConfiguredVisibleWorkspaces()
        settings.reconcileDynamicHotkeys()
    }
}

extension WorkspaceManager {
    func updateWorkspace(_ workspaceId: WorkspaceDescriptor.ID, update: (inout WorkspaceDescriptor) -> Void) {
        guard let result = workspaceCatalog.updateWorkspace(workspaceId, update: update) else { return }
        invalidateWorkspaceProjectionCaches()
        if result.previous != result.current {
            noteInvalidation(workspaceId: workspaceId, domains: [.workspace, .layout])
            schedulePersistedWindowRestoreCatalogSave()
        }
    }

    func createWorkspace(
        named name: String,
        assignedMonitorPoint: CGPoint? = nil,
        requiresConfiguration: Bool = true
    ) -> WorkspaceDescriptor.ID? {
        guard let rawID = WorkspaceIDPolicy.normalizeRawID(name) else { return nil }
        guard !requiresConfiguration || configuredWorkspaceNameSet().contains(rawID) else { return nil }
        let workspace = WorkspaceDescriptor(name: rawID, assignedMonitorPoint: assignedMonitorPoint)
        workspaceCatalog.insertWorkspace(workspace)
        invalidateWorkspaceProjectionCaches()
        noteInvalidation(workspaceId: workspace.id, domains: [.workspace, .layout, .focus])
        settings.reconcileDynamicHotkeys()
        return workspace.id
    }
}

extension WorkspaceManager {
    var workspaces: [WorkspaceDescriptor] {
        sortedWorkspaces()
    }

    func descriptor(for id: WorkspaceDescriptor.ID) -> WorkspaceDescriptor? {
        workspaceCatalog.descriptor(for: id)
    }

    func workspaceId(for name: String, createIfMissing: Bool) -> WorkspaceDescriptor.ID? {
        if let existing = workspaceCatalog.workspaceId(named: name) {
            return existing
        }
        guard createIfMissing else { return nil }
        guard configuredWorkspaceNameSet().contains(name) else { return nil }
        return createWorkspace(named: name)
    }

    func workspaceId(named name: String) -> WorkspaceDescriptor.ID? {
        workspaceCatalog.workspaceId(named: name)
    }

    func createDynamicWorkspace(
        named name: String,
        on monitorId: Monitor.ID
    ) -> WorkspaceDescriptor? {
        if let existingId = workspaceCatalog.workspaceId(named: name) {
            return descriptor(for: existingId)
        }
        guard let monitor = monitor(byId: monitorId),
              let workspaceId = createWorkspace(
                  named: name,
                  assignedMonitorPoint: monitor.workspaceAnchorPoint,
                  requiresConfiguration: false
              )
        else {
            return nil
        }
        return descriptor(for: workspaceId)
    }
}

extension WorkspaceManager {
    func hostedFamilyRoot(for token: WindowToken) -> WindowToken? {
        windowQueries.hostedFamilyRoot(for: token)
    }

    func hostedFamilyTokens(for token: WindowToken) -> [WindowToken] {
        windowQueries.hostedFamilyTokens(for: token)
    }

    func workspaceAssignmentEntries(includingFamiliesOf entries: [WindowState]) -> [WindowState] {
        var included: Set<WindowToken> = []
        return entries.flatMap { entry -> [WindowState] in
            let tokens = hostedFamilyTokens(for: entry.token)
            return (tokens.isEmpty ? [entry.token] : tokens).compactMap { token in
                guard included.insert(token).inserted else { return nil }
                return self.entry(for: token)
            }
        }
    }
}

extension WorkspaceManager {
    @discardableResult
    func addWindow(
        _ ax: AXWindowRef,
        pid: pid_t,
        windowId: Int,
        to defaultWorkspace: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode = .tiling,
        ruleEffects: ManagedWindowRuleEffects = .none,
        admissionHints: ManagedWindowAdmissionHints = .none,
        lifetimeAuthority: ManagedWindowLifetimeAuthority = .axTopLevelInventory,
        allowsNativeFocusAdoption: Bool = true,
        isMinimized: Bool = false,
        managedReplacementMetadata: consuming ManagedReplacementMetadata? = nil,
        initialPlacement: InitialWindowPlacement? = nil,
        resolvedMonitorId: Monitor.ID? = nil
    ) -> WindowToken {
        let token = WindowToken(pid: pid, windowId: windowId)
        if let existingEntry = windowQueries.entry(forWindowId: windowId), existingEntry.token != token {
            Log.reconcile.fault(
                "WorkspaceManager rejected duplicate windowId=\(windowId) existing=\(existingEntry.pid):\(existingEntry.windowId) proposed=\(pid):\(windowId)"
            )
            return existingEntry.token
        }
        let existingIsAX = windowQueries.withEntry(token) { $0.axRef != nil }
        guard existingIsAX != false else { return token }
        let placement = existingIsAX == nil ? initialPlacement : nil
        let workspace = placement?.workspaceId ?? defaultWorkspace
        var managedReplacementMetadata = consume managedReplacementMetadata
        if placement != nil { managedReplacementMetadata?.workspaceId = workspace }
        let adoptNativeFocus = allowsNativeFocusAdoption
            && !isMinimized
            && existingIsAX == nil
            && nativeFullscreenRecord(for: token) == nil
            && focusSessionSnapshot.pendingManagedFocus == .empty
            && focusSessionSnapshot.nativeFocusOwner.externalToken == token
        if let originalToken = nativeFullscreenOriginalToken(forCurrentToken: token),
           var record = nativeFullscreenRecordsByOriginalToken[originalToken],
           record.currentToken == token,
           record.workspaceId != workspace
        {
            record.workspaceId = workspace
            upsertNativeFullscreenRecord(record)
        }
        let txn = recordReconcileEvent(
            .windowAdmitted(
                token: token,
                workspaceId: workspace,
                monitorId: (existingIsAX == nil ? resolvedMonitorId : nil) ?? monitorId(for: workspace),
                mode: mode,
                axRef: ax,
                ruleEffects: ruleEffects,
                admissionHints: admissionHints,
                lifetimeAuthority: lifetimeAuthority,
                adoptNativeFocus: adoptNativeFocus,
                managedReplacementMetadata: managedReplacementMetadata,
                source: .workspaceManager
            )
        )
        finishWindowAdmission(
            token, isMinimized: isMinimized,
            initialPlacement: placement?.niri, changedFocus: txn.plan.focusSession != nil
        )
        return token
    }

    private func finishWindowAdmission(
        _ token: WindowToken, isMinimized: Bool,
        initialPlacement: NiriInitialPlacement?, changedFocus: Bool
    ) {
        if let initialPlacement { niriEngine?.noteInitialPlacement(initialPlacement, for: token) }
        if isMinimized { setWindowMinimized(true, token: token, source: .workspaceManager) }
        publishNativeWindowPresence(token)
        if changedFocus {
            notifySessionStateChanged()
            drainPendingRuntimeMonitorOverrideClears()
        }
    }

    private func publishNativeWindowPresence(_ token: WindowToken) {
        onRuleShortcutFactsChanged?(token)
        if let handle = windowQueries.handle(for: token) {
            onWindowPresenceObserved?(handle)
        }
    }

    @discardableResult
    func addHostedWindow(
        token: WindowToken,
        metadata: HostedWindowMetadata,
        to workspace: WorkspaceDescriptor.ID,
        initialFrame: CGRect
    ) -> WindowToken? {
        guard token.pid == getpid(), token.windowId > 0,
              !metadata.appId.isEmpty,
              metadata.minimumSize.width.isFinite, metadata.minimumSize.width > 0,
              metadata.minimumSize.height.isFinite, metadata.minimumSize.height > 0,
              initialFrame.origin.x.isFinite, initialFrame.origin.y.isFinite,
              initialFrame.width.isFinite, initialFrame.width > 0,
              initialFrame.height.isFinite, initialFrame.height > 0,
              windowQueries.entry(forWindowId: token.windowId) == nil
        else { return nil }
        if let parent = metadata.role.parent {
            guard let entry = entry(for: parent), let owner = entry.target.hostedMetadata,
                  owner.role == .main, owner.instanceID == metadata.instanceID,
                  entry.workspaceId == workspace else { return nil }
        }
        recordReconcileEvent(
            .windowAdmitted(
                token: token,
                workspaceId: workspace,
                monitorId: monitorId(for: workspace),
                mode: metadata.role == .main && !metadata.admitsFloating ? .tiling : .floating,
                target: .hosted(metadata),
                ruleEffects: .none,
                admissionHints: .none,
                lifetimeAuthority: .directLifecycle,
                adoptNativeFocus: false,
                managedReplacementMetadata: nil,
                source: .workspaceManager,
                initialFrame: initialFrame
            )
        )
        if let handle = windowQueries.handle(for: token) {
            onWindowPresenceObserved?(handle)
        }
        return token
    }

    @discardableResult
    func promoteLifetimeAuthorityForObservedTopLevelWindows(_ tokens: Set<WindowToken>) -> Bool {
        var promotableTokens: Set<WindowToken> = []
        for token in tokens where windowQueries.withEntry(token, {
            $0.lifetimeAuthority == .directLifecycle && $0.axRef != nil
        }) == true {
            promotableTokens.insert(token)
        }
        guard !promotableTokens.isEmpty else { return false }
        recordReconcileEvent(
            .topLevelInventoryObserved(
                tokens: promotableTokens,
                source: .workspaceManager
            )
        )
        return true
    }

    @discardableResult
    func rekeyWindow(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        newAXRef: AXWindowRef,
        managedReplacementMetadata: ManagedReplacementMetadata? = nil
    ) -> WindowState? {
        guard let existingEntry = windowQueries.entry(for: oldToken),
              existingEntry.axRef != nil,
              oldToken == newToken || windowQueries.entry(for: newToken) == nil
        else {
            return nil
        }
        if oldToken != newToken,
           let collision = windowQueries.entry(forWindowId: newToken.windowId),
           collision.token != oldToken
        {
            return nil
        }

        if let originalToken = nativeFullscreenOriginalToken(forCurrentToken: oldToken),
           var record = nativeFullscreenRecordsByOriginalToken[originalToken]
        {
            record.currentToken = newToken
            record.workspaceId = existingEntry.workspaceId
            upsertNativeFullscreenRecord(record)
        }

        let previousFocus = focusSessionSnapshot
        persistedRestoreCatalogStore.noteRekeyed(from: oldToken, to: newToken)
        recordReconcileEvent(
            .windowRekeyed(
                from: oldToken,
                to: newToken,
                workspaceId: existingEntry.workspaceId,
                monitorId: monitorId(for: existingEntry.workspaceId),
                reason: managedReplacementMetadata == nil ? .manualRekey : .managedReplacement,
                newAXRef: newAXRef,
                managedReplacementMetadata: managedReplacementMetadata,
                source: .workspaceManager
            )
        )

        if oldToken != newToken { onRuleShortcutFactsChanged?(oldToken) }
        onRuleShortcutFactsChanged?(newToken)
        let focusChanged = auxiliaryFocusStateChanged(from: previousFocus)
        if focusChanged {
            notifySessionStateChanged()
        }

        return windowQueries.entry(for: newToken)
    }
}

extension WorkspaceManager {
    @discardableResult
    func removeWindow(pid: pid_t, windowId: Int) -> WindowState? {
        guard let entry = windowQueries.entry(forPid: pid, windowId: windowId) else { return nil }
        let restoreCatalog = persistedRestoreCatalogStore
        let removedEntry = removeTrackedWindow(entry, restoreCatalog: restoreCatalog)
        restoreCatalog.scheduleSave()
        return removedEntry
    }

    @discardableResult
    func removeHostedWindow(_ token: WindowToken) -> WindowState? {
        guard let entry = windowQueries.entry(for: token),
              entry.target.hostedMetadata != nil
        else { return nil }
        return removeTrackedWindow(entry, restoreCatalog: persistedRestoreCatalogStore)
    }

    @discardableResult
    func removeWindowsForApp(pid: pid_t) -> Set<WorkspaceDescriptor.ID> {
        let entriesToRemove = entries(forPid: pid)
        guard !entriesToRemove.isEmpty else { return [] }
        let restoreCatalog = persistedRestoreCatalogStore
        var affectedWorkspaces: Set<WorkspaceDescriptor.ID> = []

        for entry in entriesToRemove {
            affectedWorkspaces.insert(entry.workspaceId)
            _ = removeTrackedWindow(entry, restoreCatalog: restoreCatalog)
        }

        restoreCatalog.scheduleSave()
        return affectedWorkspaces
    }

    @discardableResult
    private func removeTrackedWindow(
        _ entry: WindowState, restoreCatalog: borrowing PersistedRestoreCatalogStore
    ) -> WindowState {
        let previousFocus = focusSessionSnapshot
        let removesNativeFullscreenFocusOwner = activeNativeFullscreenFocusOwnerToken == entry.token
        let departedEntry = settings.workspaces.restoreReopenedAppWindowsUntracked
            ? departingWindowRestoreEntry(for: entry) : nil
        recordReconcileEvent(
            .windowRemoved(
                token: entry.token,
                workspaceId: entry.workspaceId,
                source: .workspaceManager
            )
        )
        restoreCatalog.noteWindowDeparted(entry.token, entry: departedEntry)
        onRuleShortcutFactsChanged?(entry.token)
        _ = removeNativeFullscreenRecord(containing: entry.token)
        quietArrivalTokens.remove(entry.token)
        if removesNativeFullscreenFocusOwner {
            _ = clearNativeFocusOwner()
        }
        let focusChanged = auxiliaryFocusStateChanged(from: previousFocus)
        if focusChanged {
            notifySessionStateChanged()
        }
        drainPendingRuntimeMonitorOverrideClears()
        onWindowRemoved?(entry)
        return entry
    }

    func setWorkspace(for token: WindowToken, to workspace: WorkspaceDescriptor.ID) {
        if let parent = entry(for: token)?.target.hostedMetadata?.role.parent {
            guard hostedFamilyRoot(for: token) == parent, entry(for: parent)?.workspaceId == workspace else { return }
        }
        let previousWorkspace = windowQueries.workspace(for: token)
        guard previousWorkspace != workspace else { return }
        quietArrivalTokens.remove(token)
        if let originalToken = nativeFullscreenOriginalToken(forCurrentToken: token),
           var record = nativeFullscreenRecordsByOriginalToken[originalToken],
           record.currentToken == token,
           record.workspaceId != workspace
        {
            record.workspaceId = workspace
            upsertNativeFullscreenRecord(record)
        }
        recordReconcileEvent(
            .workspaceAssigned(
                token: token,
                from: previousWorkspace,
                to: workspace,
                monitorId: monitorId(for: workspace),
                source: .workspaceManager
            )
        )
    }

    func workspace(for token: WindowToken) -> WorkspaceDescriptor.ID? {
        windowQueries.workspace(for: token)
    }

    func isHiddenInCorner(_ token: WindowToken) -> Bool {
        windowQueries.isHiddenInCorner(token)
    }

    func setHiddenState(_ state: HiddenState?, for token: WindowToken) {
        if let parent = withEntry(token, { $0.target.hostedMetadata?.role.parent }) ?? nil {
            guard hostedFamilyRoot(for: token) == parent,
                  (withEntry(parent, { $0.hiddenState?.reason }) ?? nil) == state?.reason else { return }
        }
        guard windowQueries.hiddenState(for: token) != state else { return }
        guard let workspaceId = workspace(for: token) else { return }
        recordReconcileEvent(
            .hiddenStateChanged(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId(for: workspaceId),
                hiddenState: state,
                source: .workspaceManager
            )
        )
        drainPendingRuntimeMonitorOverrideClears()
    }

    func hiddenState(for token: WindowToken) -> HiddenState? {
        windowQueries.hiddenState(for: token)
    }

    func layoutReason(for token: WindowToken) -> LayoutReason {
        windowQueries.layoutReason(for: token)
    }

    func isNativeFullscreenSuspended(_ token: WindowToken) -> Bool {
        windowQueries.isNativeFullscreenSuspended(token)
    }

    func setLayoutReason(_ reason: LayoutReason, for token: WindowToken) {
        guard windowQueries.layoutReason(for: token) != reason else { return }
        guard let workspaceId = workspace(for: token) else { return }
        recordReconcileEvent(
            .nativeFullscreenTransition(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId(for: workspaceId),
                change: .suspended(reason),
                source: .workspaceManager
            )
        )
    }

    @discardableResult
    func restoreFromNativeState(
        for token: WindowToken,
        drainPendingRuntimeMonitorOverrides: Bool = true
    ) -> Bool {
        guard let entry = windowQueries.entry(for: token),
              entry.layoutReason != .standard,
              let workspaceId = workspace(for: token)
        else {
            return false
        }
        recordReconcileEvent(
            .nativeFullscreenTransition(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId(for: workspaceId),
                change: .restored,
                source: .workspaceManager
            )
        )
        if drainPendingRuntimeMonitorOverrides, nativeFullscreenRecord(for: token) == nil {
            drainPendingRuntimeMonitorOverrideClears()
        }
        return true
    }

    func showsNativeFullscreenPlaceholder(for token: WindowToken) -> Bool {
        guard layoutReason(for: token) == .nativeFullscreen else { return false }
        guard let record = nativeFullscreenRecord(for: token) else { return false }
        guard record.currentToken == token else { return false }
        return record.transition == .suspended
    }
}

extension WorkspaceManager {
    func isWindowSuppressedByMacOS(_ token: WindowToken) -> Bool {
        isAppHidden(token) || entry(for: token)?.observedState.isNativeSuppressed == true
    }

    func isWindowSuppressedByMacOS(_ entry: borrowing WindowState) -> Bool {
        if isAppHidden(entry.token) { return true }
        return entry.observedState.isNativeSuppressed
    }

    @discardableResult
    func setWindowMinimized(
        _ minimized: Bool,
        token: WindowToken,
        source: WMEventSource = .ax
    ) -> Bool {
        guard let (workspaceId, isMinimized) = withEntry(token, { ($0.workspaceId, $0.observedState.isMinimized) }),
              isMinimized != minimized
        else { return false }
        if let parent = withEntry(token, { $0.target.hostedMetadata?.role.parent }) ?? nil {
            guard hostedFamilyRoot(for: token) == parent,
                  withEntry(parent, { $0.observedState.isMinimized }) == minimized else { return false }
        }
        let txn = recordReconcileEvent(.windowMinimizedChanged(
            token: token,
            workspaceId: workspaceId,
            minimized: minimized,
            source: source
        ))
        if txn.plan.focusSession != nil {
            notifySessionStateChanged()
        }
        drainPendingRuntimeMonitorOverrideClears()
        return true
    }

    @discardableResult
    func setWindowNativeWithdrawn(
        _ withdrawn: Bool,
        token: WindowToken,
        source: WMEventSource = .ax
    ) -> Bool {
        guard let (workspaceId, isNativeWithdrawn) = withEntry(token, {
                  ($0.workspaceId, $0.observedState.isNativeWithdrawn)
              }),
              isNativeWithdrawn != withdrawn
        else { return false }
        let txn = recordReconcileEvent(.windowNativeWithdrawalChanged(
            token: token,
            workspaceId: workspaceId,
            withdrawn: withdrawn,
            source: source
        ))
        if txn.plan.focusSession != nil {
            notifySessionStateChanged()
        }
        drainPendingRuntimeMonitorOverrideClears()
        return true
    }
}

extension WorkspaceManager {
    func entries(in workspace: WorkspaceDescriptor.ID) -> [WindowState] {
        windowQueries.windows(in: workspace)
    }

    func windowCount(in workspace: WorkspaceDescriptor.ID) -> Int {
        windowQueries.windowCount(in: workspace)
    }

    func tiledEntries(in workspace: WorkspaceDescriptor.ID) -> [WindowState] {
        windowQueries.windows(in: workspace, mode: .tiling)
    }

    func barVisibleEntries(
        in workspace: WorkspaceDescriptor.ID,
        showFloatingWindows: Bool = false
    ) -> [WindowState] {
        var entries = tiledEntries(in: workspace)
        if showFloatingWindows {
            entries.append(contentsOf: barVisibleFloatingEntries(in: workspace))
        }
        return entries
    }

    func floatingEntries(in workspace: WorkspaceDescriptor.ID) -> [WindowState] {
        windowQueries.windows(in: workspace, mode: .floating)
    }

    func isFloatingWindowDisplayable(_ entry: borrowing WindowState) -> Bool {
        guard entry.mode == .floating,
              entry.layoutReason == .standard,
              !isWindowSuppressedByMacOS(entry)
        else { return false }
        return entry.hiddenState == nil
    }

    private func barVisibleFloatingEntries(in workspace: WorkspaceDescriptor.ID) -> [WindowState] {
        floatingEntries(in: workspace).filter {
            hiddenState(for: $0.token) == nil
        }
    }

    func handle(for token: WindowToken) -> WindowHandle? {
        windowQueries.handle(for: token)
    }

    func entry(for token: WindowToken) -> WindowState? {
        windowQueries.entry(for: token)
    }

    func withEntry<Result>(_ token: WindowToken, _ read: (borrowing WindowState) -> Result) -> Result? {
        windowQueries.withEntry(token, read)
    }

    func withEntry<Result>(forWindowId windowId: Int, _ read: (borrowing WindowState) -> Result) -> Result? {
        windowQueries.withEntry(forWindowId: windowId, read)
    }

    func entry(for handle: WindowHandle) -> WindowState? {
        windowQueries.entry(for: handle)
    }

    func entry(forPid pid: pid_t, windowId: Int) -> WindowState? {
        windowQueries.entry(forPid: pid, windowId: windowId)
    }

    func entries(forPid pid: pid_t) -> [WindowState] {
        windowQueries.entries(forPid: pid)
    }

    func hasEntries(forPid pid: pid_t) -> Bool {
        windowQueries.hasEntries(forPid: pid)
    }

    func entry(forWindowId windowId: Int) -> WindowState? {
        windowQueries.entry(forWindowId: windowId)
    }

    func allEntries() -> [WindowState] {
        windowQueries.allEntries()
    }

    func allFloatingEntries() -> [WindowState] {
        windowQueries.allEntries(mode: .floating)
    }

    func windowMode(for token: WindowToken) -> TrackedWindowMode? {
        windowQueries.mode(for: token)
    }

    func lifecyclePhase(for token: WindowToken) -> WindowLifecyclePhase? {
        windowQueries.lifecyclePhase(for: token)
    }

    func observedState(for token: WindowToken) -> ObservedWindowState? {
        windowQueries.observedState(for: token)
    }

    func desiredState(for token: WindowToken) -> DesiredWindowState? {
        windowQueries.desiredState(for: token)
    }

    func restoreIntent(for token: WindowToken) -> RestoreIntent? {
        windowQueries.restoreIntent(for: token)
    }

    func admissionHints(for token: WindowToken) -> ManagedWindowAdmissionHints? {
        windowQueries.admissionHints(for: token)
    }

    func cachedConstraints(for token: WindowToken, maxAge: TimeInterval = 5.0) -> WindowSizeConstraints? {
        windowQueries.cachedConstraints(for: token, maxAge: maxAge)
    }

    func observedSizeEvidence(for token: WindowToken) -> ObservedSizeEvidence? {
        windowQueries.observedSizeEvidence(for: token)
    }
}

extension WorkspaceManager {
    func setNiriRestorePlacements(_ placements: [WindowToken: PersistedNiriPlacement]) {
        let changedPlacements = placements.filter { token, placement in
            guard let entry = windowQueries.entry(for: token), entry.mode == .tiling else { return false }
            return StateReducer.niriRestorePlacement(for: entry) != placement
                || entry.restoreIntent?.detachedNiriContainerSizingState != nil
        }
        guard !changedPlacements.isEmpty else { return }
        recordReconcileEvent(
            .niriPlacementsResolved(
                placements: changedPlacements,
                source: .workspaceManager
            )
        )
    }

    func managedReplacementMetadata(for token: WindowToken) -> ManagedReplacementMetadata? {
        windowQueries.managedReplacementMetadata(for: token)
    }

    @discardableResult
    func setManagedReplacementMetadata(
        _ metadata: ManagedReplacementMetadata?,
        for token: WindowToken,
        barsOnly: Bool = false
    ) -> Bool {
        guard let workspaceId = windowQueries.workspace(for: token) else {
            return false
        }
        let oldMetadata = windowQueries.managedReplacementMetadata(for: token)
        guard oldMetadata != metadata else {
            return false
        }
        let shortcutFactsChanged = onRuleShortcutFactsChanged != nil && shortcutMatchFactsChanged(
            from: oldMetadata, to: metadata
        )
        recordReconcileEvent(
            .managedReplacementMetadataChanged(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId(for: workspaceId),
                metadata: metadata,
                barsOnly: barsOnly,
                utilityChanged: (oldMetadata?.isUtilityWindow == true) != (metadata?.isUtilityWindow == true),
                source: .workspaceManager
            )
        )
        if shortcutFactsChanged { onRuleShortcutFactsChanged?(token) }
        return true
    }

    private func shortcutMatchFactsChanged(
        from old: ManagedReplacementMetadata?, to new: ManagedReplacementMetadata?
    ) -> Bool {
        old?.bundleId != new?.bundleId || old?.role != new?.role
            || old?.subrole != new?.subrole || old?.title != new?.title
    }

    @discardableResult
    func updateManagedReplacementTitle(
        _ title: String,
        for token: WindowToken,
        barsOnly: Bool = false
    ) -> Bool {
        guard var metadata = windowQueries.managedReplacementMetadata(for: token) else {
            return false
        }
        guard metadata.title != title else {
            return false
        }
        metadata.title = title
        return setManagedReplacementMetadata(metadata, for: token, barsOnly: barsOnly)
    }

    @discardableResult
    func setWindowMode(_ mode: TrackedWindowMode, for token: WindowToken) -> Bool {
        guard let entry = entry(for: token), entry.target.hostedMetadata?.role.parent == nil else { return false }
        let oldMode = entry.mode
        guard oldMode != mode else { return false }

        let workspaceId = entry.workspaceId
        let previousFocus = focusSessionSnapshot
        recordReconcileEvent(
            .windowModeChanged(
                token: token,
                workspaceId: workspaceId,
                monitorId: monitorId(for: workspaceId),
                mode: mode,
                source: .workspaceManager
            )
        )
        if auxiliaryFocusStateChanged(from: previousFocus) {
            notifySessionStateChanged()
        }
        return true
    }

    func floatingState(for token: WindowToken) -> FloatingState? {
        windowQueries.floatingState(for: token)
    }

    func setFloatingState(_ state: FloatingState?, for token: WindowToken) {
        guard let entry = windowQueries.entry(for: token) else { return }
        guard windowQueries.floatingState(for: token) != state else { return }
        recordReconcileEvent(
            .floatingStateChanged(
                token: token,
                workspaceId: entry.workspaceId,
                state: state,
                source: .workspaceManager
            )
        )
    }

    func manualLayoutOverride(for token: WindowToken) -> ManualWindowOverride? {
        windowQueries.manualLayoutOverride(for: token)
    }

    func setManualLayoutOverride(_ override: ManualWindowOverride?, for token: WindowToken) {
        guard let entry = windowQueries.entry(for: token) else { return }
        guard windowQueries.manualLayoutOverride(for: token) != override else { return }
        recordReconcileEvent(
            .manualLayoutOverrideChanged(
                token: token,
                workspaceId: entry.workspaceId,
                layoutOverride: override,
                source: .workspaceManager
            )
        )
    }

    @discardableResult
    func updateAdmissionHints(
        _ admissionHints: ManagedWindowAdmissionHints,
        for token: WindowToken
    ) -> Bool {
        guard let (workspaceId, currentHints) = windowQueries.withEntry(token, { ($0.workspaceId, $0.admissionHints) }),
              currentHints != admissionHints
        else { return false }
        recordReconcileEvent(
            .windowAdmissionHintsChanged(
                token: token,
                workspaceId: workspaceId,
                admissionHints: admissionHints,
                source: .workspaceManager
            )
        )
        return windowQueries.admissionHints(for: token) == admissionHints
    }

    @discardableResult
    func observeHostedWindowGeometry(frame: CGRect, for token: WindowToken) -> Bool {
        guard token.pid == getpid(), let entry = entry(for: token), entry.target.hostedMetadata != nil,
              frame.origin.x.isFinite, frame.origin.y.isFinite, frame.size.hasFinitePositiveDimensions(),
              entry.observedState.frame != frame else { return false }
        let reference = frame.center.monitorApproximation(in: monitors) ?? monitor(for: entry.workspaceId)
        recordReconcileEvent(.hostedWindowGeometryObserved(
            token: token, workspaceId: entry.workspaceId, monitorId: reference?.id, frame: frame,
            source: .workspaceManager
        ))
        return true
    }

    func updateFloatingGeometry(
        frame: CGRect,
        for token: WindowToken,
        referenceMonitor: Monitor? = nil,
        restoreToFloating: Bool = true
    ) {
        guard let entry = entry(for: token) else { return }

        let resolvedReferenceMonitor = referenceMonitor
            ?? frame.center.monitorApproximation(in: monitors)
            ?? monitor(for: entry.workspaceId)
        let referenceVisibleFrame = resolvedReferenceMonitor?.visibleFrame ?? frame
        let normalizedOrigin = normalizedFloatingOrigin(
            for: frame,
            in: referenceVisibleFrame
        )

        let state = FloatingState(
            lastFrame: frame,
            normalizedOrigin: normalizedOrigin,
            referenceMonitorId: resolvedReferenceMonitor?.id,
            restoreToFloating: restoreToFloating
        )
        guard entry.floatingState != state || entry.observedState.frame != frame else { return }

        recordReconcileEvent(
            .floatingGeometryUpdated(
                token: token,
                workspaceId: entry.workspaceId,
                referenceMonitorId: resolvedReferenceMonitor?.id,
                frame: frame,
                normalizedOrigin: normalizedOrigin,
                restoreToFloating: restoreToFloating,
                source: .workspaceManager
            )
        )
    }

    func resolvedFloatingFrame(
        for token: WindowToken,
        preferredMonitor: Monitor? = nil
    ) -> CGRect? {
        guard let entry = entry(for: token),
              let floatingState = floatingState(for: token)
        else {
            return nil
        }

        let targetMonitor = preferredMonitor
            ?? monitor(for: entry.workspaceId)
            ?? floatingState.referenceMonitorId.flatMap { monitor(byId: $0) }
        let visibleFrame = targetMonitor?.visibleFrame ?? floatingState.lastFrame

        if let targetMonitor,
           floatingState.referenceMonitorId == targetMonitor.id || floatingState.normalizedOrigin == nil
        {
            return FloatingFrameGeometry.clamped(floatingState.lastFrame, in: visibleFrame)
        }

        let origin = FloatingFrameGeometry.origin(
            from: floatingState.normalizedOrigin ?? .zero,
            windowSize: floatingState.lastFrame.size,
            in: visibleFrame
        )
        return FloatingFrameGeometry.clamped(
            CGRect(origin: origin, size: floatingState.lastFrame.size),
            in: visibleFrame
        )
    }

    func normalizedFloatingOrigin(
        for frame: CGRect,
        in visibleFrame: CGRect
    ) -> CGPoint {
        FloatingFrameGeometry.normalizedOrigin(for: frame, in: visibleFrame)
    }
}

extension WorkspaceManager {
    func isAppHidden(_ token: WindowToken) -> Bool {
        isAppHidden(pid: token.pid)
    }

    @discardableResult
    func setAppHidden(
        _ hidden: Bool,
        pid: pid_t,
        source: WMEventSource
    ) -> Set<WorkspaceDescriptor.ID> {
        var pids = hiddenAppPIDs
        if hidden {
            pids.insert(pid)
        } else {
            pids.remove(pid)
        }
        return replaceHiddenAppPIDs(pids, source: source)
    }

    @discardableResult
    func replaceHiddenAppPIDs(
        _ pids: Set<pid_t>,
        source: WMEventSource
    ) -> Set<WorkspaceDescriptor.ID> {
        let changedPIDs = hiddenAppPIDs.symmetricDifference(pids)
        guard !changedPIDs.isEmpty else { return [] }
        let entries = allEntries()
        let affectedWorkspaceIds = Set(
            entries.lazy
                .filter { changedPIDs.contains($0.pid) }
                .map(\.workspaceId)
        )
        let txn = recordReconcileEvent(
            .hiddenApplicationsChanged(
                pids: pids,
                affectedWorkspaceIds: affectedWorkspaceIds,
                source: source
            )
        )
        if txn.plan.focusSession != nil {
            notifySessionStateChanged()
        }
        drainPendingRuntimeMonitorOverrideClears()
        return affectedWorkspaceIds
    }

    @discardableResult
    func invalidateAppVisibility(
        for pid: pid_t,
        source: WMEventSource
    ) -> Set<WorkspaceDescriptor.ID> {
        let affectedWorkspaceIds = Set(
            allEntries().lazy
                .filter { $0.pid == pid }
                .map(\.workspaceId)
        )
        recordReconcileEvent(
            .appVisibilityInvalidated(
                pid: pid,
                affectedWorkspaceIds: affectedWorkspaceIds,
                source: source
            )
        )
        return affectedWorkspaceIds
    }
}
