// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniIPC

extension WMController {
    func finishLiveDragAcrossDisplays(
        token: WindowToken,
        carrying tokens: [WindowToken],
        from source: WorkspaceDescriptor.ID,
        to target: WorkspaceDescriptor.ID
    ) {
        for carried in tokens {
            workspaceManager.recordLayoutOperation(
                .windowMovedToWorkspace(token: carried, to: target),
                in: source,
                source: .mouse
            )
            workspaceManager.recordLayoutOperation(.windowInserted(token: carried), in: target, source: .mouse)
        }
        recoverSourceFocusAfterMove(
            in: source,
            preferredNodeId: workspaceManager.niriViewportState(for: source).selectedNodeId
        )
        workspaceNavigationHandler.applySessionPatch(workspaceId: target, rememberedFocusToken: token)
        guard let handle = workspaceManager.handle(for: token) else { return }
        workspaceNavigationHandler.finishWorkspaceMove(
            StructuralMutation(
                sourceWorkspaceId: source,
                destinationWorkspaceId: target,
                selectedHandle: handle,
                scrollWorkspaceId: nil
            ),
            focusPolicy: .configured,
            focusOrigin: .pointerSelection
        )
    }
}

extension WMController {
    struct StatusBarWorkspaceSummary: Equatable {
        let monitorId: Monitor.ID
        let workspaceLabel: String
        let workspaceRawName: String
        let focusedAppName: String?
    }

    struct WindowDecisionEvaluation {
        let token: WindowToken
        let facts: WindowRuleFacts
        let decision: WindowDecision
        let appFullscreen: Bool
        let manualOverride: ManualWindowOverride?
        let admissionGeometry: WindowAdmissionGeometryEvidence?
    }
}

struct DeferredNativeFullscreenFocus {
    let record: WorkspaceNativeFullscreenRecord
    let source: WindowToken
    let sourceIntent: IntentID
    let space: UInt64
    var hasResumed = false
}

extension WMController {
    func activateNativeFullscreenPlaceholder(_ originalToken: WindowToken) {
        deferredNativeFullscreenFocus = nil
        frontNativeFullscreenPlaceholder(originalToken)
    }

    func deferNativeFullscreenFocus(_ token: WindowToken, leaving source: WindowToken) -> Bool {
        let manager = workspaceManager
        let topology = manager.spaceTopology
        guard !isLockScreenActive,
              let record = manager.nativeFullscreenRecord(for: token),
              record.transition == .suspended,
              let entry = manager.entry(for: token),
              let sourceWorkspace = manager.workspace(for: source), sourceWorkspace != record.workspaceId,
              manager.monitorId(for: sourceWorkspace) == manager.monitorId(for: record.workspaceId),
              let space = topology.spaceForWindow(token.windowId), topology.isCurrentSpace(space),
              topology.isFullscreenSpace(space),
              let sourceSpace = topology.spaceForWindow(source.windowId), !topology.isFullscreenSpace(sourceSpace),
              case let .lateEcho(intent) = intentLedger.classifyFocusObservation(token: source),
              intentLedger.newestFocusIntentId() == intent.id
        else { return false }

        selectNativeFullscreenPlaceholder(entry)
        deferredNativeFullscreenFocus = DeferredNativeFullscreenFocus(
            record: record, source: source, sourceIntent: intent.id, space: space
        )
        return true
    }

    func resumeDeferredNativeFullscreenFocus() {
        guard var pending = currentDeferredNativeFullscreenFocus() else { return }
        let isCurrent = workspaceManager.spaceTopology.isCurrentSpace(pending.space)
        if pending.hasResumed {
            if isCurrent { deferredNativeFullscreenFocus = nil }
            return
        }
        guard !isCurrent else { return }
        pending.hasResumed = true
        deferredNativeFullscreenFocus = pending
        frontNativeFullscreenPlaceholder(pending.record.originalToken)
    }

    func deferFullscreenDepartureEcho(_ token: WindowToken) -> Bool {
        guard let pending = currentDeferredNativeFullscreenFocus(), pending.source == token else { return false }
        resumeDeferredNativeFullscreenFocus()
        return true
    }

    private func currentDeferredNativeFullscreenFocus() -> DeferredNativeFullscreenFocus? {
        guard let pending = deferredNativeFullscreenFocus else { return nil }
        let manager = workspaceManager
        let record = pending.record
        guard !isLockScreenActive, automationRefusal == nil,
              let monitor = manager.monitorId(for: record.workspaceId),
              manager.activeWorkspace(on: monitor)?.id == record.workspaceId,
              manager.selectedManagedToken == record.currentToken,
              manager.externalFocusToken == record.currentToken,
              manager.nativeFullscreenRecord(originalToken: record.originalToken) == record,
              intentLedger.newestFocusIntentId() == pending.sourceIntent
        else {
            deferredNativeFullscreenFocus = nil
            return nil
        }
        return pending
    }

    private func frontNativeFullscreenPlaceholder(_ originalToken: WindowToken) {
        guard let record = suspendedNativeFullscreenRecord(originalToken) else { return }
        let currentToken = record.currentToken
        guard let entry = workspaceManager.entry(for: currentToken) else {
            return
        }
        guard !isManagedWindowSuppressedByMacOS(currentToken) else {
            return
        }
        guard workspaceManager.showsNativeFullscreenPlaceholder(for: currentToken) else {
            return
        }
        guard !isLockScreenActive else {
            return
        }
        if hasStartedServices {
            guard !isFrontmostAppLockScreen() else {
                return
            }
        }
        selectNativeFullscreenPlaceholder(entry)
        if let axRef = entry.axRef {
            performWindowFronting(pid: entry.pid, windowId: entry.windowId, axRef: axRef)
        }
    }

    @discardableResult
    func selectNativeFullscreenPlaceholder(_ entry: WindowState) -> Bool {
        let token = entry.token
        let changed = workspaceManager.selectNativeFullscreenPlaceholder(
            token,
            in: entry.workspaceId,
            onMonitor: workspaceManager.monitorId(for: entry.workspaceId)
        )
        let workspaceId = workspaceManager.workspace(for: token) ?? entry.workspaceId
        if let activeRequest = intentLedger.activeManagedRequest {
            _ = cancelManagedFocusRequest(activeRequest)
        } else {
            _ = workspaceManager.cancelCurrentManagedFocusRequest(
                matching: token,
                workspaceId: workspaceId
            )
        }
        intentLedger.discardPendingFocus(token)
        if changed {
            layoutRefreshController.requestImmediateRelayout(
                reason: .appActivationTransition,
                affectedWorkspaceIds: [workspaceId]
            )
        }
        return changed
    }

    private func suspendedNativeFullscreenRecord(_ originalToken: WindowToken) -> WorkspaceManager
        .NativeFullscreenRecord?
    {
        guard let record = workspaceManager.nativeFullscreenRecord(originalToken: originalToken) else {
            return nil
        }
        guard record.transition == .suspended else {
            return nil
        }
        return record
    }
}

extension WMController {
    func adoptObservedMinimumAfterStableSizeClamp(_ result: AXFrameApplyResult) {
        guard let entry = workspaceManager.entry(forPid: result.pid, windowId: result.windowId),
              let axRef = entry.axRef,
              sameAXWindowIdentity(axRef, result.expectedWindow),
              entry.mode == .tiling,
              entry.layoutReason == .standard,
              entry.hiddenState == nil,
              !workspaceManager.isWindowSuppressedByMacOS(entry.token),
              let observed = result.writeResult.observedFrame?.size
        else {
            return
        }
        let target = result.targetFrame.size
        var evidence = workspaceManager.observedSizeEvidence(for: entry.token) ?? ObservedSizeEvidence()
        if acceptsObservedWidth(from: result.widthPresetGeneration, for: entry.token, in: entry.workspaceId) {
            if result.widthPresetGeneration != .none {
                Self.relaxContradictedAxis(
                    minimum: &evidence.minSize.width,
                    hint: &evidence.hints.width,
                    accepted: observed.width
                )
            }
            Self.learnStableGrowth(
                minimum: &evidence.minSize.width,
                hint: &evidence.hints.width,
                requested: target.width,
                observed: observed.width
            )
        }
        Self.learnStableGrowth(
            minimum: &evidence.minSize.height,
            hint: &evidence.hints.height,
            requested: target.height,
            observed: observed.height
        )
        adoptObservedSizeEvidence(evidence, for: entry.token, in: entry.workspaceId)
    }

    func adoptObservedMinimumAfterTerminalSizeWriteFailure(_ refusal: AXFrameTerminalRefusal) {
        guard case .sizeWriteFailed = refusal.failureReason,
              let entry = workspaceManager.entry(forWindowId: refusal.windowId),
              entry.axRef != nil,
              entry.mode == .tiling,
              entry.layoutReason == .standard,
              entry.hiddenState == nil,
              !workspaceManager.matchesDisplayFrame(refusal.observedFrame)
        else {
            return
        }
        let target = refusal.targetFrame.size
        let observed = refusal.observedFrame.size
        var evidence = workspaceManager.observedSizeEvidence(for: entry.token) ?? ObservedSizeEvidence()
        let width = refusal.rechecksObservedWidth ? evidence.minSize.width : Self.updatedObservedMinimumAxis(
            existing: evidence.minSize.width, target: target.width, observed: observed.width
        )
        let observedMin = CGSize(
            width: width,
            height: Self.updatedObservedMinimumAxis(
                existing: evidence.minSize.height,
                target: target.height,
                observed: observed.height
            )
        )
        guard observedMin.width > 1 || observedMin.height > 1 else { return }
        evidence.minSize = observedMin
        adoptObservedSizeEvidence(evidence, for: entry.token, in: entry.workspaceId)
    }

    func relaxObservedSizeEvidence(afterVerifiedWrite result: AXFrameApplyResult) {
        let token = WindowToken(pid: result.pid, windowId: result.windowId)
        guard result.writeResult.components == .all,
              result.writeResult.observedFrame != nil,
              let accepted = result.confirmedFrame?.size,
              let window = workspaceManager.withEntry(token, { (axRef: $0.axRef, workspaceId: $0.workspaceId) }),
              let axRef = window.axRef,
              sameAXWindowIdentity(axRef, result.expectedWindow),
              var evidence = workspaceManager.observedSizeEvidence(for: token)
        else {
            return
        }
        if acceptsObservedWidth(from: result.widthPresetGeneration, for: token, in: window.workspaceId) {
            Self.relaxContradictedAxis(
                minimum: &evidence.minSize.width,
                hint: &evidence.hints.width,
                accepted: accepted.width
            )
        }
        Self.relaxContradictedAxis(
            minimum: &evidence.minSize.height,
            hint: &evidence.hints.height,
            accepted: accepted.height
        )
        adoptObservedSizeEvidence(evidence, for: token, in: window.workspaceId)
    }

    private func acceptsObservedWidth(
        from generation: WidthPresetGeneration,
        for token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        if generation == .none { return true }
        guard let column = niriEngine?.findNode(for: token, in: workspaceId)?.parent as? NiriContainer
        else { return false }
        return column.widthPresetRecheck?.generation == generation
            && column.widthPresetRecheck?.workspaceId == workspaceId
    }

    func isSizeAnimating(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let window = niriEngine?.findNode(for: token, in: workspaceId) else { return false }
        if window.transferResize != nil || window.heightAnimation != nil { return true }
        guard let column = window.parent as? NiriContainer else { return false }
        return column.hasWidthAnimationRunning || column.hasHeightAnimationRunning
    }

    private func adoptObservedSizeEvidence(
        _ evidence: ObservedSizeEvidence,
        for token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        guard workspaceManager.setObservedSizeEvidence(evidence, for: token) else { return }
        workspaceManager.invalidateLayout(for: [workspaceId])
        layoutRefreshController.requestRelayout(
            reason: .observedConstraintsChanged,
            affectedWorkspaceIds: [workspaceId]
        )
    }

    private static func learnStableGrowth(
        minimum: inout CGFloat,
        hint: inout ObservedAxisHint?,
        requested: CGFloat,
        observed: CGFloat
    ) {
        guard observed > requested + FrameTolerance.frameWrite else { return }
        if observed - requested <= AXRecentFrameWriteFailure.maxAcceptedSizeSnap {
            hint = ObservedAxisHint(requested: requested, observed: observed)
        } else {
            minimum = max(minimum, observed)
        }
    }

    private static func relaxContradictedAxis(
        minimum: inout CGFloat,
        hint: inout ObservedAxisHint?,
        accepted: CGFloat
    ) {
        if accepted < minimum - FrameTolerance.frameWrite {
            minimum = 1
        }
        if let observed = hint?.observed, accepted < observed - FrameTolerance.frameWrite {
            hint = nil
        }
    }

    private static func updatedObservedMinimumAxis(
        existing: CGFloat,
        target: CGFloat,
        observed: CGFloat
    ) -> CGFloat {
        if observed > target + FrameTolerance.frameWrite { return observed }
        if target < existing - FrameTolerance.frameWrite { return 1 }
        return existing
    }

    func evaluateSizeConstraints(
        for token: WindowToken,
        axRef: AXWindowRef,
        admissionGeometry: WindowAdmissionGeometryEvidence? = nil
    ) -> WindowSizeConstraints {
        if let cached = workspaceManager.cachedConstraints(for: token) {
            return cached
        }

        let currentSize = admissionGeometry?.frame?.size
            ?? AXWindowService.framePreferFast(axRef)?.size
            ?? axManager.lastAppliedFrame(for: token.windowId)?.size
        let resolved = AXWindowService.sizeConstraints(axRef, currentSize: currentSize)
        workspaceManager.setCachedConstraints(resolved, for: token)
        return resolved
    }
}

extension WMController {
    #if DEBUG
        func testFloatingSpawnMonitorId(pid: pid_t) -> Monitor.ID? {
            placementResolver.floatingSpawnMonitorId(pid: pid)
        }
    #endif

    func resolveWorkspaceForNewWindow(
        workspaceName: String? = nil,
        assignToWorkspaceForAllWindows: Bool = false,
        axRef: AXWindowRef?,
        pid: pid_t,
        parentWindowId: UInt32? = nil,
        inheritTrackedParentWorkspace: Bool = false,
        structuralReplacementWorkspaceId: WorkspaceDescriptor.ID? = nil,
        placementMode: TrackedWindowMode,
        allowsFloatingSpawnPlacement: Bool = false,
        placementOrigin: WorkspacePlacementOrigin = .liveCreate,
        createPlacementContext: WindowCreatePlacementContext? = nil,
        appKitFrame: CGRect? = nil,
        fallbackWorkspaceId: WorkspaceDescriptor.ID?
    ) -> WorkspacePlacementResolution {
        placementResolver.resolveWorkspacePlacement(
            window: WorkspacePlacementWindow(
                axRef: axRef,
                pid: pid,
                parentWindowId: parentWindowId,
                placementMode: placementMode,
                appKitFrame: appKitFrame,
                existingEntry: nil
            ),
            rules: WorkspacePlacementRules(
                workspaceName: workspaceName,
                assignToWorkspaceForAllWindows: assignToWorkspaceForAllWindows,
                inheritTrackedParentWorkspace: inheritTrackedParentWorkspace,
                structuralReplacementWorkspaceId: structuralReplacementWorkspaceId,
                allowsFloatingSpawnPlacement: allowsFloatingSpawnPlacement
            ),
            context: WorkspacePlacementContext(
                origin: placementOrigin,
                createPlacementContext: createPlacementContext,
                fallbackWorkspaceId: fallbackWorkspaceId,
                reevaluation: .automatic
            )
        )
    }

    func resolvedWorkspacePlacement(
        for evaluation: WindowDecisionEvaluation,
        axRef: AXWindowRef?,
        existingEntry: WindowState?,
        structuralReplacementWorkspaceId: WorkspaceDescriptor.ID? = nil,
        placementMode: TrackedWindowMode,
        placementContext: WorkspacePlacementContext,
        appKitFrame: CGRect? = nil
    ) -> WorkspacePlacementResolution {
        let inheritTrackedParentWorkspace = shouldInheritTrackedParentWorkspace(for: evaluation)
        let placementFrame = appKitFrame ?? WindowAdmissionGeometryEvidence.usableAppKitFrame(
            fromWindowServer: evaluation.facts.windowServer?.frame
        )
        return placementResolver.resolveWorkspacePlacement(
            window: WorkspacePlacementWindow(
                axRef: axRef,
                pid: evaluation.token.pid,
                parentWindowId: evaluation.facts.windowServer?.parentId,
                placementMode: placementMode,
                appKitFrame: placementFrame,
                existingEntry: existingEntry
            ),
            rules: WorkspacePlacementRules(
                workspaceName: evaluation.decision.workspaceName,
                assignToWorkspaceForAllWindows: evaluation.decision.assignToWorkspaceForAllWindows,
                inheritTrackedParentWorkspace: inheritTrackedParentWorkspace,
                structuralReplacementWorkspaceId: structuralReplacementWorkspaceId,
                allowsFloatingSpawnPlacement: allowsFloatingSpawnPlacement(
                    for: evaluation,
                    mode: placementMode
                )
            ),
            context: placementContext
        )
    }
}

extension WMController {
    func shouldUseMouseWarp(for monitors: [Monitor]? = nil) -> Bool {
        let effectiveMonitors = monitors ?? workspaceManager.monitors
        return effectiveMonitors.count > 1
    }

    func resetMouseWarpTransientState() {
        mouseWarpHandler.resetTransientState()
    }

    func syncLiveDragPointerHold(active _: Bool) {}

    var mouseWarpOwnsPointerEdgeTap: Bool {
        false
    }

    func screen(for monitorId: Monitor.ID) -> NSScreen? {
        guard let monitor = workspaceManager.monitor(byId: monitorId) else { return nil }
        return NSScreen.screens.first(where: { $0.displayId == monitor.displayId })
    }

    func retryDeferredNiriFocusWarp() {
        guard let warp = deferredNiriFocusWarp else { return }
        guard workspaceManager.nativeManagedFocusToken == warp.token,
              workspaceManager.workspace(for: warp.token) == warp.workspaceId,
              workspaceManager.monitorIdShowingWorkspace(warp.workspaceId) != nil
        else {
            deferredNiriFocusWarp = nil
            return
        }
        guard !niriLayoutHandler.hasScrollAnimation(for: warp.workspaceId) else { return }
        finishNiriFocusWarp(in: warp.workspaceId)
    }

    func finishNiriFocusWarp(in workspaceId: WorkspaceDescriptor.ID) {
        guard moveMouseToFocusedWindowEnabled,
              workspaceManager.pendingFocusedToken == nil,
              let token = workspaceManager.nativeManagedFocusToken,
              workspaceManager.workspace(for: token) == workspaceId
        else { return }

        deferredNiriFocusWarp = nil
        guard isManagedWindowDisplayable(token), intentLedger.allowsMouseToFocusedWarp(for: token) else { return }
        moveMouseToWindow(token, preferredFrame: preferredKeyboardFocusFrame(for: token))
    }

    func moveMouseToWindow(_ handle: WindowHandle, preferredFrame: CGRect? = nil) {
        moveMouseToWindow(handle.id, preferredFrame: preferredFrame)
    }

    func moveMouseToWindow(_ token: WindowToken, preferredFrame: CGRect? = nil) {
        guard !axEventHandler.suppressesMouseWarp(for: token) else {
            return
        }
        guard let entry = workspaceManager.entry(for: token) else { return }
        guard let frame = preferredFrame ?? entry.axRef.flatMap(AXWindowService.framePreferFast)
            ?? hostedWindowManager.frame(for: token)
        else { return }

        let center = frame.center

        guard NSScreen.screens.contains(where: { $0.frame.contains(center) }) else {
            return
        }

        let mouse = currentMouseLocation()
        guard !frame.contains(mouse) else {
            return
        }

        warpMouseCursorPosition(ScreenCoordinateSpace.toWindowServer(point: center))
        mouseWarpHandler.noteProgrammaticCursorMove(to: center)
    }
}

extension WMController {
    static func ruleReevaluationLifetimeAuthority(
        existing: ManagedWindowLifetimeAuthority?,
        observedInTopLevelInventory: Bool
    ) -> ManagedWindowLifetimeAuthority {
        if observedInTopLevelInventory {
            return .axTopLevelInventory
        }
        return existing ?? .directLifecycle
    }

    @discardableResult
    func reevaluateWindowRules(
        for targets: Set<WindowRuleReevaluationTarget>,
        context: WindowRuleReevaluationContext = .automatic,
        stillWantsExplicitApply: (() -> Bool)? = nil,
        didApply: (borrowing WindowDecisionEvaluation) -> Void = { _ in }
    ) async -> WindowRuleReevaluationOutcome {
        guard !targets.isEmpty else { return .none }
        var reevaluation = WindowRuleReevaluation(
            controller: self,
            context: context,
            stillWantsExplicitApply: stillWantsExplicitApply
        )
        return await reevaluation.run(for: targets, didApply: didApply)
    }
}

extension WMController {
    func reloadRuleShortcutYields() {
        let hadRules = !windowRuleEngine.shortcutYields.isEmpty
        let capacity = windowRuleEngine.shortcutYields.rebuild(
            from: windowRuleEngine.shortcutMatchers,
            hyperMask: settings.hyperKeyModifiers.carbonMask
        )
        guard capacity != 0 else {
            if hadRules {
                workspaceManager.onRuleShortcutFactsChanged = nil
                hotkeys.setRuleShortcutChords([])
            }
            return
        }

        hotkeys.reserveRuleShortcutChords(capacity)
        if workspaceManager.onRuleShortcutFactsChanged == nil {
            workspaceManager.onRuleShortcutFactsChanged = { [weak self] token in
                guard let self, updateRuleShortcutYields(for: token),
                      token == workspaceManager.nativeManagedFocusToken else { return }
                refreshFocusedRuleShortcutYield(for: token)
            }
        }
        workspaceManager.windowQueries.forEachToken { token in
            let name = ruleShortcutNameForReload(token)
            _ = updateRuleShortcutYields(for: token, reloadName: name)
        }
        refreshFocusedRuleShortcutYield(for: workspaceManager.nativeManagedFocusToken)
    }

    func refreshFocusedRuleShortcutYield(for token: WindowToken?) {
        guard !windowRuleEngine.shortcutYields.isEmpty else { return }
        windowRuleEngine.shortcutYields.apply(for: token, to: hotkeys)
    }

    private func ruleShortcutNameForReload(_ token: WindowToken) -> String? {
        guard windowRuleEngine.shortcutYields.needsAppNames,
              !windowRuleEngine.shortcutYields.hasAppName(for: token),
              !appInfoCache.hasCachedInfo(for: token.pid),
              workspaceManager.withEntry(token, { $0.target.hostedMetadata == nil }) == true else { return nil }
        return NSRunningApplication(processIdentifier: token.pid)?.localizedName
    }

    private func updateRuleShortcutYields(for token: WindowToken, reloadName: String? = nil) -> Bool {
        let changed = workspaceManager.withEntry(token) { entry -> Bool in
            guard entry.target.hostedMetadata == nil else { return false }
            let metadata = entry.managedReplacementMetadata
            let title = metadata?.title ?? UInt32(exactly: token.windowId).flatMap(AXWindowService.cachedTitle)
            var changed = false
            appInfoCache.withCachedIdentity(for: token.pid) { bundleId, appName in
                changed = windowRuleEngine.shortcutYields.update(
                    for: token, app: (metadata?.bundleId ?? bundleId, appName ?? reloadName), title: title,
                    role: metadata?.role, subrole: metadata?.subrole
                )
            }
            return changed
        }
        return changed ?? windowRuleEngine.shortcutYields.remove(token)
    }
}

extension WMController {
    var isSecureInputIndicated: Bool {
        hotkeysEnabled && secureInputMonitor.isSecureInputActive
    }

    func refreshHotkeyPresentation() {
        refreshHotkeyFailureSnapshots()
        refreshSecureInputPresentation()
    }

    func refreshSecureInputPresentation() {
        refreshStatusBar()
        requestWorkspaceBarRefresh()
    }

    func showSecureInputExplanation() {}
}

extension WMController {
    var isHiddenBarHidingAvailable: Bool {
        hiddenBarController.isHidingAvailable
    }

    func observeConfirmedSettingsEdits() {
        settings.onConfirmedSettingsEdit = { [weak self] in
            guard let self else { return }
            applyPersistedSettings(settings, startServices: false)
        }
    }

    func applyPersistedSettings(_ settings: SettingsStore, startServices: Bool = true) {
        setAnimationsEnabled(settings.animationsEnabled, persist: false)
        setAnimationSpeed(settings.animationSpeed, persist: false)
        applyCurrentAppearance()

        updateAppRules()
        updateHotkeyBindings(settings.hotkeyBindings)
        setHotkeysEnabled(settings.hotkeysEnabled)

        setGapSize(settings.gaps.size, publishChange: false)

        applyPersistedLayoutSettings(settings)
        applyTabRailWidth(settings.tabRailMode.reservedWidth(for: TabRailStyle(appIcons: settings.tabRailAppIcons)))

        updateWorkspaceConfig()
        updateMonitorOrientations()
        updateMonitorNiriSettings()
        updateMonitorGapSettings()

        setOverviewEnabled(settings.overview.enabled)
        updateOverviewSettings()

        setMoveMouseToFocusedWindow(settings.focus.moveMouseToFocusedWindow)

        setWorkspaceBarEnabled(settings.workspaceBar.enabled)
        setPreventSleepEnabled(settings.preventSleepEnabled)

        updateWorkspaceBarSettings()
        updateHiddenBarSettings()
        _ = syncMouseWarpPolicy()

        if startServices {
            setEnabled(true)
        }
        statusBarController?.applyStatusItemVisibility()
        refreshStatusBar()
    }

    func setAnimationsEnabled(_ enabled: Bool, persist: Bool = true) {
        if persist, settings.animationsEnabled != enabled {
            settings.animationsEnabled = enabled
            guard settings.animationsEnabled == enabled else { return }
        }

        guard motionPolicy.userAnimationsEnabled != enabled else { return }

        motionPolicy.userAnimationsEnabled = enabled
    }

    func setAnimationSpeed(_ speed: Double, persist: Bool = true) {
        let speed = AnimationSpeed.normalized(speed)
        if persist, settings.animationSpeed != speed {
            settings.animationSpeed = speed
            guard settings.animationSpeed == speed else { return }
        }
        if motionPolicy.animationSpeed != speed {
            motionPolicy.animationSpeed = speed
        }
    }

    var tabRailStyle: TabRailStyle {
        TabRailStyle(appIcons: settings.tabRailAppIcons)
    }

    var tabRailReservedWidth: CGFloat {
        settings.tabRailModeUntracked.reservedWidth(for: tabRailStyle)
    }

    func setTabRailAppIcons(_ enabled: Bool, persist: Bool = true) {
        if persist, settings.tabRailAppIcons != enabled {
            settings.tabRailAppIcons = enabled
            guard settings.tabRailAppIcons == enabled else { return }
        }
        applyTabRailWidth(settings.tabRailMode.reservedWidth(for: TabRailStyle(appIcons: enabled)))
    }

    func setTabRailMode(_ mode: TabRailMode, persist: Bool = true) {
        if persist, settings.tabRailMode != mode {
            settings.tabRailMode = mode
            guard settings.tabRailMode == mode else { return }
        }
        applyTabRailWidth(mode.reservedWidth(for: tabRailStyle))
    }

    private func applyTabRailWidth(_ width: CGFloat) {
        workspaceManager.withEngineMutationScope {
            niriEngine?.updateTabIndicatorWidth(width, motion: motionPolicy.snapshot())
        }
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .layoutConfigChanged)
    }

    func applyCurrentAppearance() {
        workspaceBarManager.updateAppearance()
        surfaceReconciler.noteWorldChanged()
    }

    static var effectiveAppearanceUsesDarkAqua: Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func installEffectiveAppearanceObserver() {
        guard effectiveAppearanceObserver == nil else { return }
        effectiveAppearanceObserver = NSApplication.shared.observe(
            \.effectiveAppearance,
            options: [.new]
        ) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshEffectiveAppearance()
            }
        }
    }

    func refreshEffectiveAppearance() {
        workspaceBarManager.updateAppearance()
        statusBarController?.updateMenuBarAppearance()
    }

    func setGapSize(_ size: Double, publishChange: Bool = true) {
        workspaceManager.setGaps(to: size)
        if publishChange {
            publishDisplayChanged()
        }
    }

    var niriStripPolicies: NiriStripPolicies {
        NiriStripPolicies(
            fitsVisibleContainerCount: settings.niri.fitToVisibleContainerCount,
            opensNewWindowsAtAppWidth: settings.niri.opensNewWindowsAtAppWidth,
            keepsSizeOnUnstack: settings.niri.keepSizeOnUnstack,
            keepsSizesOnDisplayMove: settings.niri.keepSizesOnDisplayMove,
            keepsStripEndsOnScreen: settings.niri.keepStripEndsOnScreen
        )
    }

    func applyNiriStripPolicies() {
        niriLayoutHandler.updateNiriStripPolicies(niriStripPolicies)
    }

    func applyNiriDefaultSpanSettings() {
        updateNiriConfig(defaultContainerPrimarySpan: settings.niri.defaultContainerPrimarySpan)
        applyNiriStripPolicies()
    }

    func applyNiriVisibleContainerSettings() {
        updateNiriConfig(visibleContainerCount: settings.niri.visibleContainerCount)
        applyNiriStripPolicies()
        if settings.niri.fitToVisibleContainerCount {
            rebalanceNiriSizesForVisibleContainerCountChange()
        }
        noteVisibleContainersChanged()
    }

    func noteVisibleContainersChanged() {
        guard visibleContainersDemanded else { return }
        surfaceReconciler.noteWorldChanged()
    }

    private func applyPersistedLayoutSettings(_ settings: SettingsStore) {
        if niriEngine == nil {
            enableNiriLayout(
                centerFocusedColumn: settings.niri.centerFocusedColumn,
                alwaysCenterSingleColumn: settings.niri.alwaysCenterSingleColumn
            )
        }
        updateNiriConfig(
            visibleContainerCount: settings.niri.visibleContainerCount,
            infiniteLoop: settings.niri.infiniteLoop,
            centerFocusedColumn: settings.niri.centerFocusedColumn,
            alwaysCenterSingleColumn: settings.niri.alwaysCenterSingleColumn,
            singleWindowFit: settings.niri.singleWindowFit,
            edgeOverscroll: settings.niri.edgeOverscroll,
            containerPrimarySpanPresets: settings.niri.containerPrimarySpanPresets,
            defaultContainerPrimarySpan: settings.niri.defaultContainerPrimarySpan,
            shrinkToFit: settings.niri.shrinkToFit
        )
        applyNiriStripPolicies()
    }
}

extension WMController {
    func closeFocusedWindow() -> ExternalCommandResult {
        guard let token = focusedManagedTokenForCommand(),
              let handle = workspaceManager.handle(for: token)
        else { return .notFound }
        return windowActionHandler.closeWindow(handle: handle) ? .executed : .windowActionFailed
    }

    func toggleFocusedWindowFloating() -> ExternalCommandResult {
        guard let token = focusedManagedTokenForCommand() else { return .notFound }
        return toggleWindowFloating(token)
    }

    @discardableResult
    func toggleWindowFloating(
        _ token: WindowToken,
        preferredMonitor: Monitor? = nil,
        arrivesQuietly: Bool = false
    ) -> ExternalCommandResult {
        guard let entry = workspaceManager.entry(for: token) else { return .notFound }
        guard entry.target.hostedMetadata?.role.parent == nil else { return .attachedWindow }

        let nextOverride: ManualWindowOverride?
        if workspaceManager.manualLayoutOverride(for: token) != nil {
            nextOverride = nil
        } else {
            nextOverride = entry.mode == .tiling ? .forceFloat : .forceTile
        }

        applyManagedWindowOverride(
            nextOverride,
            for: token,
            entry: entry,
            preferredMonitor: preferredMonitor,
            arrivesQuietly: arrivesQuietly
        )
        return .executed
    }

    func applyManagedWindowOverride(
        _ override: ManualWindowOverride?,
        for token: WindowToken,
        entry: WindowState,
        preferredMonitor: Monitor? = nil,
        arrivesQuietly: Bool = false
    ) {
        guard entry.target.hostedMetadata?.role.parent == nil else { return }
        workspaceManager.setManualLayoutOverride(override, for: token)
        let entry = workspaceManager.entry(for: token) ?? entry
        guard let axRef = entry.axRef else {
            applyHostedWindowOverride(override, entry: entry, preferredMonitor: preferredMonitor)
            return
        }
        let evaluation = evaluateWindowDisposition(
            axRef: axRef,
            pid: token.pid
        )
        guard let requestedMode = trackedModeForLifecycle(
            decision: evaluation.decision,
            existingEntry: entry
        ) else {
            workspaceManager.quietArrivalTokens.remove(token)
            axEventHandler.cancelTrackedTilingPromotionRetry(windowId: token.windowId)
            axEventHandler.retireManagedWindowAfterDecisionRejection(entry)
            return
        }
        let admission = resolveWindowAdmission(
            evaluation: evaluation,
            axRef: axRef,
            requestedMode: requestedMode,
            existingMode: entry.mode
        )
        let isNiriWorkspace = true
        if (admission?.mode ?? requestedMode) == .tiling, arrivesQuietly, entry.mode != .tiling, isNiriWorkspace {
            workspaceManager.quietArrivalTokens.insert(token)
        } else {
            workspaceManager.quietArrivalTokens.remove(token)
        }
        guard let admission else {
            axEventHandler.scheduleTrackedTilingPromotionRetry(token: token, axRef: axRef, reason: .degenerateGeometry)
            return
        }

        _ = transitionWindowMode(
            for: token,
            to: admission.mode,
            preferredMonitor: preferredMonitor ?? monitorForInteraction(),
            applyFloatingFrame: true,
            observedFrame: admission.geometry?.frame
        )
        finishWindowOverrideTracking(token)
        layoutRefreshController.requestRelayout(
            reason: .windowRuleReevaluation,
            affectedWorkspaceIds: [entry.workspaceId],
            suppressWindowActivation: arrivesQuietly && !isNiriWorkspace
        )
    }

    private func finishWindowOverrideTracking(_ token: WindowToken) {
        if let windowId = UInt32(exactly: token.windowId) {
            axEventHandler.finishAdmissionRetryAfterTracking(windowId: windowId)
        }
    }

    private func applyHostedWindowOverride(
        _ override: ManualWindowOverride?,
        entry: WindowState,
        preferredMonitor: Monitor?
    ) {
        _ = transitionWindowMode(
            for: entry.token,
            to: override == .forceFloat ? .floating : .tiling,
            preferredMonitor: preferredMonitor ?? monitorForInteraction(),
            applyFloatingFrame: true
        )
        layoutRefreshController.requestRelayout(
            reason: .windowRuleReevaluation,
            affectedWorkspaceIds: [entry.workspaceId]
        )
    }

    @discardableResult
    func raiseAllFloatingWindows() -> ExternalCommandResult {
        windowActionHandler.raiseAllFloatingWindows()
    }

    func toggleFloatingFocus() -> ExternalCommandResult {
        windowActionHandler.toggleFloatingFocus()
    }

    @discardableResult
    func restoreVisibleWorkspaceInactiveFloatingWindows() -> Int {
        layoutRefreshController.restoreWorkspaceInactiveFloatingWindows(
            activeWorkspaceIds: workspaceManager.visibleWorkspaceIds()
        )
    }

    @discardableResult
    func rescueOffscreenWindows() -> Int {
        guard !isLockScreenActive else { return 0 }

        let candidates = floatingRescueCandidates()
        let rescuePlan = RestorePlanner().planFloatingRescue(candidates)
        var frameUpdates: [AXFrameApplicationTarget] = []
        var visibleJobs: [(pid: pid_t, windowId: Int)] = []
        var rescuedEntries: [WindowState] = []

        for operation in rescuePlan.operations {
            guard let entry = workspaceManager.entry(for: operation.token) else { continue }
            let wasWorkspaceInactiveHidden = workspaceManager.hiddenState(for: operation.token)?
                .workspaceInactive == true
            if !wasWorkspaceInactiveHidden {
                workspaceManager.updateFloatingGeometry(
                    frame: operation.targetFrame,
                    for: operation.token,
                    referenceMonitor: operation.targetMonitor,
                    restoreToFloating: true
                )
            }
            guard let axRef = entry.axRef else {
                workspaceManager.setHiddenState(nil, for: operation.token)
                _ = hostedWindowManager.setFrame(operation.targetFrame, for: operation.token)
                _ = hostedWindowManager.orderFront(operation.token)
                continue
            }
            if wasWorkspaceInactiveHidden {
                workspaceManager.setHiddenState(nil, for: operation.token)
                visibleJobs.append((operation.pid, operation.windowId))
                axManager.markWindowActive(operation.windowId)
            }
            axManager.forceApplyNextFrame(for: operation.windowId)
            frameUpdates.append(
                .init(pid: entry.pid, window: axRef, frame: operation.targetFrame)
            )
            rescuedEntries.append(entry)
        }

        if !frameUpdates.isEmpty {
            if !visibleJobs.isEmpty {
                axManager.unsuppressFrameWrites(visibleJobs)
            }
            axManager.applyFramesParallel(frameUpdates)
            for entry in rescuedEntries {
                if let axRef = entry.axRef {
                    windowFocusOperations.raiseWindow(axRef.element)
                }
            }
        }

        return rescuePlan.rescuedCount
    }

    private func floatingRescueCandidates() -> [RestorePlanner.FloatingRescueCandidate] {
        var candidates: [RestorePlanner.FloatingRescueCandidate] = []
        let visibleWorkspaceIds = workspaceManager.visibleWorkspaceIds()

        for entry in workspaceManager.allFloatingEntries() {
            guard entry.layoutReason == .standard else { continue }
            guard !workspaceManager.isWindowSuppressedByMacOS(entry.token) else { continue }
            guard visibleWorkspaceIds.contains(entry.workspaceId) else { continue }
            guard let targetMonitor = workspaceManager.monitor(for: entry.workspaceId)
                ?? monitorForInteraction()
                ?? workspaceManager.monitors.first
            else {
                continue
            }

            guard let targetFrame = workspaceManager.resolvedFloatingFrame(
                for: entry.token,
                preferredMonitor: targetMonitor
            ) else {
                continue
            }

            candidates.append(
                .init(
                    token: entry.token,
                    pid: entry.pid,
                    windowId: entry.windowId,
                    workspaceId: entry.workspaceId,
                    targetMonitor: targetMonitor,
                    currentFrame: liveFrame(for: entry),
                    targetFrame: targetFrame,
                    isWorkspaceInactiveHidden: workspaceManager.hiddenState(for: entry.token)?.workspaceInactive == true
                )
            )
        }

        return candidates
    }
}

extension WMController {
    static func exactWindowServerInfo(
        _ windowInfo: WindowServerInfo?,
        for token: WindowToken
    ) -> WindowServerInfo? {
        guard let windowInfo,
              let windowId = UInt32(exactly: token.windowId),
              windowInfo.id == windowId,
              pid_t(windowInfo.pid) == token.pid
        else {
            return nil
        }
        return windowInfo
    }

    func resolveWindowServerInfoForDisposition(
        token: WindowToken,
        axFacts: AXWindowFacts,
        preferredWindowInfo: WindowServerInfo?
    ) -> WindowServerInfo? {
        if preferredWindowInfo != nil {
            return Self.exactWindowServerInfo(preferredWindowInfo, for: token)
        }

        guard axFacts.role != (kAXHelpTagRole as String),
              let windowId = UInt32(exactly: token.windowId)
        else {
            return nil
        }

        return Self.exactWindowServerInfo(
            axEventHandler.resolveWindowInfo(windowId),
            for: token
        )
    }

    func makeWindowDecisionDebugSnapshot(
        from evaluation: WindowDecisionEvaluation
    ) -> WindowDecisionDebugSnapshot {
        WindowDecisionDebugSnapshot(
            token: evaluation.token,
            appName: evaluation.facts.appName,
            bundleId: evaluation.facts.ax.bundleId,
            title: evaluation.facts.ax.title,
            axRole: evaluation.facts.ax.role,
            axSubrole: evaluation.facts.ax.subrole,
            appFullscreen: evaluation.appFullscreen,
            manualOverride: evaluation.manualOverride,
            disposition: evaluation.decision.disposition,
            source: evaluation.decision.source,
            layoutDecisionKind: evaluation.decision.layoutDecisionKind,
            deferredReason: evaluation.decision.deferredReason,
            admissionOutcome: evaluation.decision.admissionOutcome,
            workspaceName: evaluation.decision.workspaceName,
            minWidth: evaluation.decision.ruleEffects.minWidth,
            minHeight: evaluation.decision.ruleEffects.minHeight,
            initialNiriContainerPrimarySpan: evaluation.decision.admissionHints.initialNiriContainerPrimarySpan,
            ruleProvenance: evaluation.decision.ruleProvenance,
            heuristicReasons: evaluation.decision.heuristicReasons,
            attributeFetchSucceeded: evaluation.facts.ax.attributeFetchSucceeded
        )
    }

    func windowDecisionDebugSnapshot(for token: WindowToken) -> WindowDecisionDebugSnapshot? {
        let axRef = workspaceManager.entry(for: token)?.axRef
            ?? AXWindowService.axWindowRef(for: UInt32(token.windowId), pid: token.pid)
        guard let axRef else { return nil }
        let evaluation = evaluateWindowDisposition(axRef: axRef, pid: token.pid)
        return makeWindowDecisionDebugSnapshot(from: evaluation)
    }

    func focusedWindowDecisionDebugSnapshot() -> WindowDecisionDebugSnapshot? {
        let token = focusedOrFrontmostWindowTokenForAutomation()
        guard let token else { return nil }
        return windowDecisionDebugSnapshot(for: token)
    }

    func copyDebugDump(_ snapshot: WindowDecisionDebugSnapshot) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snapshot.formattedDump(), forType: .string)
    }

    func clearManualWindowOverride(for token: WindowToken) {
        workspaceManager.setManualLayoutOverride(nil, for: token)
    }

    func workspaceAssignment(pid: pid_t, windowId: Int) -> WorkspaceDescriptor.ID? {
        workspaceManager.workspace(for: WindowToken(pid: pid, windowId: windowId))
    }
}
