// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniIPC

extension WMController {
    func resolvedAppInfo(for pid: pid_t) -> AppInfoCache.AppInfo? {
        appInfoCache.info(for: pid) ?? NSRunningApplication(processIdentifier: pid).map {
            AppInfoCache.AppInfo(
                name: $0.localizedName,
                bundleId: $0.bundleIdentifier,
                icon: $0.icon,
                activationPolicy: $0.activationPolicy
            )
        }
    }

    func evaluateWindowDisposition(
        axRef: AXWindowRef,
        pid: pid_t,
        appFullscreen: Bool? = nil,
        applyingManualOverride: Bool = true,
        windowInfo: WindowServerInfo? = nil,
        windowServerLookupAttempted: Bool = false,
        preparedFacts: AXWindowService.CollectedFacts? = nil,
        admissionGeometry: WindowAdmissionGeometryEvidence? = nil
    ) -> WindowDecisionEvaluation {
        let token = WindowToken(pid: pid, windowId: axRef.windowId)
        if pid == ProcessInfo.processInfo.processIdentifier || isOwnedWindow(windowNumber: axRef.windowId) {
            return Self.ownedWindowDispositionEvaluation(token: token)
        }
        if let evaluation = windowDispositionEvaluationForTests?(token) {
            return evaluation
        }
        let collected = collectDispositionRuleFacts(
            for: token, axRef: axRef, preparedFacts: preparedFacts, admissionGeometry: admissionGeometry
        )
        let baseFacts = collected.facts
        let fullscreen = appFullscreen ?? collected.fullscreenAttribute.map {
            AXWindowService.isFullscreen(
                axRef,
                subrole: baseFacts.ax.subrole,
                fullscreenAttribute: $0,
                fullscreenAttributeWasRead: true
            )
        } ?? AXWindowService.isFullscreen(axRef)
        let lookupAttempted = windowServerLookupAttempted || windowInfo != nil
        var resolvedWindowInfo = Self.exactWindowServerInfo(windowInfo, for: token)

        func evaluate(with windowServer: WindowServerInfo?) -> WindowDecisionEvaluation {
            makeWindowDispositionEvaluation(
                token: token,
                facts: WindowRuleFacts(
                    appName: baseFacts.appName,
                    ax: baseFacts.ax,
                    sizeConstraints: baseFacts.sizeConstraints,
                    windowServer: windowServer
                ),
                appFullscreen: fullscreen,
                applyingManualOverride: applyingManualOverride,
                admissionGeometry: admissionGeometry
            )
        }

        var evaluation = evaluate(with: resolvedWindowInfo)
        if evaluation.decision.deferredReason == .windowServerEvidenceMissing,
           !lookupAttempted
        {
            resolvedWindowInfo = resolveWindowServerInfoForDisposition(
                token: token,
                axFacts: baseFacts.ax,
                preferredWindowInfo: nil
            )
            evaluation = evaluate(with: resolvedWindowInfo)
        }
        return evaluation
    }

    func evaluateWindowDisposition(
        token: WindowToken,
        evidence: AXWindowDecisionEvidence,
        appFullscreen: Bool,
        applyingManualOverride: Bool = true,
        windowInfo: WindowServerInfo?,
        admissionGeometry: WindowAdmissionGeometryEvidence
    ) -> WindowDecisionEvaluation {
        if token.pid == ProcessInfo.processInfo.processIdentifier || isOwnedWindow(windowNumber: token.windowId) {
            return Self.ownedWindowDispositionEvaluation(token: token)
        }
        let appInfo = resolvedAppInfo(for: token.pid)
        let captured = evidence.facts
        let axFacts = AXWindowFacts(
            role: captured.role,
            subrole: captured.subrole,
            title: captured.title,
            hasCloseButton: captured.hasCloseButton,
            hasFullscreenButton: captured.hasFullscreenButton,
            fullscreenButtonEnabled: captured.fullscreenButtonEnabled,
            hasZoomButton: captured.hasZoomButton,
            hasMinimizeButton: captured.hasMinimizeButton,
            appPolicy: captured.appPolicy ?? appInfo?.activationPolicy,
            bundleId: captured.bundleId ?? appInfo?.bundleId,
            attributeFetchSucceeded: captured.attributeFetchSucceeded,
            isMain: captured.isMain,
            isModal: captured.isModal
        )
        return makeWindowDispositionEvaluation(
            token: token,
            facts: WindowRuleFacts(
                appName: appInfo?.name,
                ax: axFacts,
                sizeConstraints: evidence.sizeConstraints,
                windowServer: Self.exactWindowServerInfo(windowInfo, for: token)
            ),
            appFullscreen: appFullscreen,
            applyingManualOverride: applyingManualOverride,
            admissionGeometry: admissionGeometry
        )
    }

    private func makeWindowDispositionEvaluation(
        token: WindowToken,
        facts: WindowRuleFacts,
        appFullscreen: Bool,
        applyingManualOverride: Bool,
        admissionGeometry: WindowAdmissionGeometryEvidence?
    ) -> WindowDecisionEvaluation {
        let manualOverride = workspaceManager.manualLayoutOverride(for: token)
        let baseDecision = windowRuleEngine.decision(
            for: facts,
            token: token,
            appFullscreen: appFullscreen
        )
        let decision = applyingManualOverride
            ? WindowRuleEngine.applyingManualOverride(baseDecision, manualOverride: manualOverride)
            : baseDecision
        return WindowDecisionEvaluation(
            token: token,
            facts: facts,
            decision: decision,
            appFullscreen: appFullscreen,
            manualOverride: manualOverride,
            admissionGeometry: admissionGeometry
        )
    }

    func suppressedRuleLayout(for evaluation: borrowing WindowDecisionEvaluation) -> ManualWindowOverride? {
        guard evaluation.decision.source == .manualOverride,
              let manualOverride = evaluation.manualOverride,
              let entry = workspaceManager.entry(for: evaluation.token),
              entry.manualLayoutOverride == manualOverride,
              entry.mode == evaluation.decision.trackedMode
        else { return nil }
        let rule = windowRuleEngine.decision(
            for: evaluation.facts, token: evaluation.token, appFullscreen: evaluation.appFullscreen
        )
        guard rule.layoutDecisionKind == .explicitLayout,
              let ruleMode = rule.trackedMode, ruleMode != entry.mode
        else { return nil }
        return manualOverride
    }

    private static func ownedWindowDispositionEvaluation(token: WindowToken) -> WindowDecisionEvaluation {
        WindowDecisionEvaluation(
            token: token,
            facts: WindowRuleFacts(
                appName: nil,
                ax: AXWindowFacts(
                    role: nil,
                    subrole: nil,
                    title: nil,
                    hasCloseButton: false,
                    hasFullscreenButton: false,
                    fullscreenButtonEnabled: nil,
                    hasZoomButton: false,
                    hasMinimizeButton: false,
                    appPolicy: nil,
                    bundleId: nil,
                    attributeFetchSucceeded: true
                ),
                sizeConstraints: nil,
                windowServer: nil
            ),
            decision: WindowDecision(
                disposition: .unmanaged,
                source: .builtInRule(WindowRuleEngine.ownedWindowRuleName),
                layoutDecisionKind: .explicitLayout,
                workspaceName: nil,
                ruleEffects: .none,
                admissionHints: .none,
                ruleProvenance: .none,
                heuristicReasons: [],
                deferredReason: nil
            ),
            appFullscreen: false,
            manualOverride: nil,
            admissionGeometry: nil
        )
    }

    private func collectDispositionRuleFacts(
        for token: WindowToken,
        axRef: AXWindowRef,
        preparedFacts: AXWindowService.CollectedFacts?,
        admissionGeometry: WindowAdmissionGeometryEvidence?
    ) -> (facts: WindowRuleFacts, fullscreenAttribute: Bool??) {
        let pid = token.pid
        let sizeConstraints = evaluateSizeConstraints(
            for: token,
            axRef: axRef,
            admissionGeometry: admissionGeometry
        )
        let appInfo = resolvedAppInfo(for: pid)
        let collected = preparedFacts ?? AXWindowService.collectWindowFacts(
            axRef,
            appPolicy: appInfo?.activationPolicy,
            bundleId: appInfo?.bundleId,
            includeTitle: windowRuleEngine.requiresTitle(
                for: appInfo?.bundleId,
                appName: appInfo?.name
            )
        )
        return (
            WindowRuleFacts(
                appName: appInfo?.name,
                ax: collected.facts,
                sizeConstraints: sizeConstraints,
                windowServer: nil
            ),
            collected.fullscreenAttribute
        )
    }
}

extension WMController {
    func isFrontmostAppLockScreen() -> Bool {
        lockScreenObserver.isFrontmostAppLockScreen()
    }

    func isPointInOwnWindow(_ point: CGPoint, excludingWindow: NSWindow? = nil) -> Bool {
        ownedWindowRegistry.contains(point: point, excludingWindow: excludingWindow)
    }

    var hasFrontmostOwnedWindow: Bool {
        ownedWindowRegistry.hasFrontmostWindow
    }

    var hasVisibleOwnedWindow: Bool {
        ownedWindowRegistry.hasVisibleWindow
    }

    func releaseStaleOwnedSurfaceFocus() {
        guard workspaceManager.nativeFocusOwner == .ownedSurface, !hasVisibleOwnedWindow else { return }
        workspaceManager.clearNativeFocusOwner()
    }

    func isOwnedWindow(windowNumber: Int) -> Bool {
        ownedWindowRegistry.contains(windowNumber: windowNumber)
    }

    var isSystemModalFocusActive: Bool {
        guard let systemModalFocusToken = workspaceManager.systemModalFocusToken else { return false }
        return systemModalFocusToken == workspaceManager.nativeManagedFocusToken
    }

    var shouldSuppressManagedFocusRecovery: Bool {
        guard focusPolicyEngine.evaluate(.managedFocusRecovery).allowsFocusChange else { return true }
        if isSystemModalFocusActive { return true }
        switch workspaceManager.nativeFocusOwner {
        case .external,
             .ownedSurface:
            return true
        case .managed,
             .none:
            return false
        }
    }

    func canFocusWindow(
        pid: pid_t,
        windowId: Int
    ) -> Bool {
        guard !isLockScreenActive else { return false }
        if hasStartedServices, isFrontmostAppLockScreen() {
            return false
        }
        guard !workspaceManager.isAppHidden(pid: pid) else { return false }
        if let entry = workspaceManager.entry(forWindowId: windowId),
           workspaceManager.isWindowSuppressedByMacOS(entry.token)
        {
            return false
        }
        return focusPolicyEngine.evaluate(.windowFronting).allowsFocusChange
    }

    @discardableResult
    func performWindowFronting(_ entry: borrowing WindowState) -> Bool {
        if let axRef = entry.axRef {
            return performWindowFronting(pid: entry.pid, windowId: entry.windowId, axRef: axRef)
        }
        guard canFocusWindow(pid: entry.pid, windowId: entry.windowId) else { return false }
        return hostedWindowManager.focus(entry.token)
    }

    @discardableResult
    func performWindowFronting(
        pid: pid_t,
        windowId: Int,
        axRef: AXWindowRef
    ) -> Bool {
        guard canFocusWindow(pid: pid, windowId: windowId) else { return false }
        ({
            windowFocusOperations.focusSpecificWindow(pid, UInt32(windowId), axRef.element)
            windowFocusOperations.raiseWindow(axRef.element)
        })()
        return true
    }

    @discardableResult
    func submitWindowFocus(pid: pid_t, windowId: Int, axRef: AXWindowRef) -> Bool {
        guard canFocusWindow(pid: pid, windowId: windowId) else { return false }
        windowFocusOperations.submitFocusSpecificWindow(pid, UInt32(windowId), axRef.element)
        return true
    }

    @discardableResult
    func performWindowFocusOnly(
        pid: pid_t,
        windowId: Int,
        axRef: AXWindowRef
    ) -> Bool {
        guard canFocusWindow(pid: pid, windowId: windowId) else { return false }
        windowFocusOperations.focusSpecificWindow(pid, UInt32(windowId), axRef.element)
        return true
    }

    func performWindowOrdering(windowId: Int) {
        if let entry = workspaceManager.entry(forWindowId: windowId) {
            guard !workspaceManager.isWindowSuppressedByMacOS(entry.token) else { return }
            if entry.axRef == nil {
                _ = hostedWindowManager.orderFront(entry.token)
                return
            }
        }
        windowFocusOperations.orderWindow(UInt32(windowId))
    }

    func preferredKeyboardFocusFrame(for token: WindowToken) -> CGRect? {
        if let workspaceId = workspaceManager.entry(for: token)?.workspaceId,
           let node = niriEngine?.findNode(for: token, in: workspaceId)
        {
            return node.renderedFrame ?? node.frame
        }
        if let floatingState = workspaceManager.floatingState(for: token) {
            return floatingState.lastFrame
        }
        return nil
    }

    var isDiscoveryInProgress: Bool {
        layoutRefreshController.isDiscoveryInProgress
    }

    var isInteractiveGestureActive: Bool {
        mouseEventHandler.isInteractiveGestureActive
    }
}

extension WMController {
    func isManagedWindowDisplayable(_ token: WindowToken) -> Bool {
        guard let entry = workspaceManager.entry(for: token) else { return false }
        return isManagedWindowDisplayable(entry)
    }

    func isManagedWindowDisplayable(_ entry: borrowing WindowState) -> Bool {
        guard !workspaceManager.isWindowSuppressedByMacOS(entry), entry.layoutReason == .standard else { return false }
        return entry.hiddenState == nil
    }

    func isManagedWindowSuppressedByMacOS(_ token: WindowToken) -> Bool {
        workspaceManager.isWindowSuppressedByMacOS(token)
    }

    func isManagedWindowSuspendedForNativeFullscreen(_ token: WindowToken) -> Bool {
        workspaceManager.isNativeFullscreenSuspended(token)
    }

    func monitorForInteraction() -> Monitor? {
        placementResolver.monitorForInteraction()
    }

    func interactionWorkspaceProjection() -> (monitor: Monitor?, workspace: WorkspaceDescriptor?) {
        let monitor = monitorForInteraction()
        return (monitor, monitor.flatMap { workspaceManager.activeWorkspace(on: $0.id) })
    }

    func activeWorkspace() -> WorkspaceDescriptor? {
        guard let monitor = monitorForInteraction() else { return nil }
        return workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
    }

    func focusedOrFrontmostWindowTokenForAutomation(
        preferFrontmostWhenExternalOrOwnedFocusActive: Bool = false
    ) -> WindowToken? {
        let selectedManagedToken = workspaceManager.selectedManagedToken
        if let selectedManagedToken,
           workspaceManager.entry(for: selectedManagedToken)?.target.hostedMetadata != nil
        {
            if !preferFrontmostWhenExternalOrOwnedFocusActive { return selectedManagedToken }
            switch workspaceManager.nativeFocusOwner {
            case .managed,
                 .none:
                return selectedManagedToken
            case .external,
                 .ownedSurface:
                break
            }
        }
        let frontmostPid = commandHandler.frontmostAppPidProvider?()
            ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        let frontmostToken = commandHandler.frontmostFocusedWindowTokenProvider?()
            ?? frontmostPid.flatMap { axEventHandler.focusedWindowToken(for: $0) }
        if preferFrontmostWhenExternalOrOwnedFocusActive {
            switch workspaceManager.nativeFocusOwner {
            case .external,
                 .ownedSurface:
                return frontmostToken ?? selectedManagedToken
            case .managed,
                 .none:
                break
            }
        }
        return selectedManagedToken ?? frontmostToken
    }

    func focusedManagedTokenForCommand() -> WindowToken? {
        let token = focusedOrFrontmostWindowTokenForAutomation()
        guard let token,
              workspaceManager.entry(for: token) != nil,
              !workspaceManager.isWindowSuppressedByMacOS(token)
        else {
            return nil
        }
        return token
    }

    func runningAppsWithWindows() -> [RunningAppInfo] {
        windowActionHandler.runningAppsWithWindows()
    }

    func runningAppsForRulePicker() -> [RunningAppInfo] {
        RunningAppInventory.rulePickerCandidates(trackedApplications: runningAppsWithWindows())
    }
}

extension WMController {
    @discardableResult
    func toggleWorkspaceBarVisibility() -> Bool {
        pruneHiddenWorkspaceBarMonitorIds()

        guard let monitor = monitorForInteraction() else { return false }
        let resolved = settings.workspaceBar.resolved(for: monitor)
        guard resolved.enabled else { return false }

        if hiddenWorkspaceBarMonitorIds.contains(monitor.id) {
            hiddenWorkspaceBarMonitorIds.remove(monitor.id)
        } else {
            hiddenWorkspaceBarMonitorIds.insert(monitor.id)
        }

        cachedMonitorLayout = nil
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        surfaceReconciler.noteWorldChanged()
        hiddenBarController.dismissPanel()
        return true
    }

    func syncWorkspaceBarRevealMonitor() {
        guard hasStartedServices,
              settings.workspaceBar.revealModifier != .off,
              workspaceBarRefreshIsEnabled
        else {
            workspaceBarRevealMonitor.stop()
            return
        }

        workspaceBarRevealMonitor.start(
            modifier: settings.workspaceBar.revealModifier,
            holdMilliseconds: settings.workspaceBar.revealHoldMilliseconds
        )
    }

    func setWorkspaceBarRevealHeld(_ revealed: Bool) {
        guard isWorkspaceBarRevealHeld != revealed else { return }
        workspaceBarManager.refreshAutoHide()
        isWorkspaceBarRevealHeld = revealed
        surfaceReconciler.noteWorldChanged()
    }

    func resetWorkspaceBarReveal() {
        workspaceBarRevealMonitor.resetReveal()
    }

    func pruneHiddenWorkspaceBarMonitorIds() {
        cachedMonitorLayout = nil
        hiddenWorkspaceBarMonitorIds = hiddenWorkspaceBarMonitorIds.filter { monitorId in
            guard let monitor = workspaceManager.monitor(byId: monitorId) else { return false }
            return settings.workspaceBar.resolved(for: monitor).enabled
        }
    }

    func cleanupUIOnStop() {
        workspaceBarRevealMonitor.stop()
        workspaceBarManager.cleanup()
    }

    var workspaceBarRefreshIsEnabled: Bool {
        settings.workspaceBar.enabled
    }

    var statusBarRefreshIsEnabled: Bool {
        statusBarController != nil && settings.statusBar.enabled
            && (settings.statusBar.showsWorkspace || settings.statusBar.showLayout)
    }

    var hasWindowOrLayoutEventSubscribers: Bool {
        false
    }

    var hasNiriColumnSummaryConsumers: Bool {
        false
    }

    var hasWorkspaceBarDataConsumers: Bool {
        workspaceBarRefreshIsEnabled
    }

    func setWorkspaceBarEnabled(_ enabled: Bool) {
        if settings.workspaceBar.enabled != enabled {
            settings.workspaceBar.enabled = enabled
        }
        pruneHiddenWorkspaceBarMonitorIds()
        workspaceBarManager.setup(controller: self, settings: settings)
        if !enabled {
            workspaceBarManager.cleanup()
        }
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        surfaceReconciler.noteWorldChanged()
        syncWorkspaceBarRevealMonitor()
        hiddenBarController.dismissPanel()
        updateHiddenBarSettings()
    }

    func requestWorkspaceBarRefresh() {
        surfaceReconciler.noteWorldChanged()
    }

    func refreshStatusBar() {
        statusBarController?.refreshWorkspaces()
    }

    func activeStatusBarWorkspaceSummary() -> StatusBarWorkspaceSummary? {
        guard let monitor = monitorForInteraction(),
              let workspace = workspaceManager.activeWorkspace(on: monitor.id)
        else {
            return nil
        }

        let focusedAppName: String? = if settings.statusBar.showsWorkspace, settings.statusBar.showAppNames,
                                         let focusedToken = workspaceManager.selectedManagedToken,
                                         workspaceManager.workspace(for: focusedToken) == workspace.id
        {
            resolvedAppInfo(for: focusedToken.pid)?.name
        } else {
            nil
        }

        return StatusBarWorkspaceSummary(
            monitorId: monitor.id,
            workspaceLabel: settings.workspaces.displayName(for: workspace.name),
            workspaceRawName: workspace.name,
            focusedAppName: focusedAppName
        )
    }

    func updateWorkspaceBarSettings() {
        pruneHiddenWorkspaceBarMonitorIds()
        workspaceManager.invalidateNiriCachedPrimarySpans()
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        surfaceReconciler.noteWorldChanged()
        windowActionHandlerStorage?.refreshOverviewProjection(affectedWorkspaceIds: [])
        syncWorkspaceBarRevealMonitor()
        hiddenBarController.dismissPanel()
    }

    func updateWorkspaceBarAppearance() {
        workspaceBarManager.updateAppearance()
    }

    func workspaceBarProjection(
        for monitor: Monitor,
        projection options: WorkspaceBarProjectionOptions
    ) -> WorkspaceBarProjection {
        WorkspaceBarDataSource(
            workspaceManager: workspaceManager,
            appInfoCache: appInfoCache,
            settings: settings
        ).workspaceBarProjection(
            for: monitor,
            options: options,
            focusedToken: workspaceManager.selectedManagedToken
        )
    }

    func focusWorkspaceFromBar(id workspaceId: WorkspaceDescriptor.ID) {
        windowActionHandler.focusWorkspaceFromBar(id: workspaceId, focusOrigin: .pointerSelection)
    }

    func focusWindowFromBar(handle: WindowHandle) {
        windowActionHandler.focusWindowFromBar(handle: handle, focusOrigin: .pointerSelection)
    }

    func publishWorkspaceDataChanges(from previous: DesiredSurfaceScene, to desired: DesiredSurfaceScene) {
        let shouldRefresh = desired.bars != previous.bars || (desired.bars.isEmpty && hasStartedServices)
        if shouldRefresh, statusBarRefreshIsEnabled {
            statusBarController?.refreshWorkspaces(onlyIfWorkspaceChanged: desired.bars.isEmpty)
        }
    }

    func publishWorkspaceBarDataChanges(
        from previous: borrowing [DesiredBarSurface], to desired: borrowing [DesiredBarSurface]
    ) {
        let shouldRefresh = desired != previous || (desired.isEmpty && hasStartedServices)
        if shouldRefresh, statusBarRefreshIsEnabled {
            statusBarController?.refreshWorkspaces(onlyIfWorkspaceChanged: desired.isEmpty)
        }
    }

    func publishManagedFullscreenChange() {}

    func isWorkspaceBarEnabled(on monitor: Monitor, resolved: ResolvedBarSettings) -> Bool {
        resolved.enabled && !hiddenWorkspaceBarMonitorIds.contains(monitor.id)
    }

    func isWorkspaceBarConfiguredVisible(on monitor: Monitor, resolved: ResolvedBarSettings) -> Bool {
        guard isWorkspaceBarEnabled(on: monitor, resolved: resolved) else { return false }
        return !resolved.autoHide || isWorkspaceBarRevealHeld
            || resolved.edgeReveal && workspaceBarManager.isPointerRevealed(on: monitor.id)
    }

    func isWorkspaceBarVisible(on monitor: Monitor, resolved: ResolvedBarSettings? = nil) -> Bool {
        let effective = resolved ?? settings.workspaceBar.resolved(for: monitor)
        guard isWorkspaceBarConfiguredVisible(on: monitor, resolved: effective) else { return false }
        return !isWorkspaceBarSuppressedByNativeFullscreen(on: monitor, resolved: effective)
    }

    func canAutoHideWorkspaceBar(on monitor: Monitor, resolved: ResolvedBarSettings) -> Bool {
        resolved.autoHide && isWorkspaceBarEnabled(on: monitor, resolved: resolved)
            && !isWorkspaceBarSuppressedByNativeFullscreen(on: monitor, resolved: resolved)
    }

    private func isWorkspaceBarSuppressedByNativeFullscreen(
        on monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> Bool {
        guard settings.workspaceBar.hideInNativeFullscreen || resolved.notchMode == .fillLeftOfNotch else {
            return false
        }
        let topology = workspaceManager.spaceTopology
        guard topology.isPopulated else { return false }
        return topology.isDisplayShowingFullscreenSpace(on: monitor) == true
    }
}

extension WMController {
    func renameActiveWorkspace(on monitorId: Monitor.ID? = nil) -> ExternalCommandResult {
        let workspace = if let monitorId { workspaceManager.activeWorkspaceOrFirst(on: monitorId) }
        else { activeWorkspace() }
        guard let workspace,
              settings.workspaces.configurations.contains(where: { $0.name == workspace.name })
        else { return .notFound }
        return .noChange
    }

    func setWorkspaceDisplayName(
        _ displayName: String,
        forWorkspaceNamed rawWorkspaceID: String
    ) -> ExternalCommandResult {
        var configs = settings.workspaces.configurations
        guard let index = configs.firstIndex(where: { $0.name == rawWorkspaceID }) else { return .notFound }
        let normalized: String? = displayName.isEmpty || displayName == rawWorkspaceID ? nil : displayName
        guard configs[index].displayName != normalized else { return .noChange }

        configs[index].displayName = normalized
        settings.workspaces.configurations = configs
        requestWorkspaceBarRefresh()
        return .executed
    }

    func workspaceBarMenuFacts() -> WorkspaceBarMenuFacts {
        WorkspaceBarMenuFacts(
            displays: workspaceManager.sortedMonitors().map { monitor in
                WorkspaceBarMenuFacts.Display(
                    id: monitor.id,
                    name: monitor.name,
                    workspaces: workspaceManager.workspaces(on: monitor.id).map {
                        .init(id: $0.id, name: settings.workspaces.displayName(for: $0.name))
                    }
                )
            },
            focusedWindowWorkspaceId: workspaceManager.selectedManagedToken
                .flatMap { workspaceManager.workspace(for: $0) }
        )
    }

    func workspaceBarWorkspaceMenuTarget(for workspaceId: WorkspaceDescriptor.ID) -> WorkspaceBarWorkspaceMenuTarget? {
        guard let descriptor = workspaceManager.descriptor(for: workspaceId),
              let monitorId = workspaceManager.monitorId(for: workspaceId)
        else {
            return nil
        }
        return WorkspaceBarWorkspaceMenuTarget(
            id: workspaceId,
            monitorId: monitorId,
            isConfigured: settings.workspaces.configurations.contains { $0.name == descriptor.name }
        )
    }

    func workspaceBarWindowMenuTarget(for token: WindowToken, title: String) -> WorkspaceBarWindowMenuTarget? {
        guard let entry = workspaceManager.entry(for: token),
              let monitorId = workspaceManager.monitorId(for: entry.workspaceId)
        else {
            return nil
        }
        let canMove = entry.layoutReason == .standard
            && !workspaceManager.isWindowSuppressedByMacOS(token)
            && !isManagedWindowSuspendedForNativeFullscreen(token)
        return WorkspaceBarWindowMenuTarget(
            token: token,
            title: title,
            workspaceId: entry.workspaceId,
            monitorId: monitorId,
            isFloating: entry.mode == .floating,
            canMove: canMove
        )
    }

    func performWorkspaceBarMenuAction(_ action: WorkspaceBarMenuAction, barMonitorId: Monitor.ID) {
        switch action {
        case let .focusWorkspace(workspaceId):
            focusWorkspaceFromBar(id: workspaceId)
        case let .moveFocusedWindow(workspaceId):
            workspaceNavigationHandler.moveFocusedWindowFromBar(toWorkspaceId: workspaceId)
        case let .setLayout(workspaceId, layout):
            guard let name = workspaceManager.descriptor(for: workspaceId)?.name else { return }
            _ = commandHandler.setWorkspaceLayout(layout, forWorkspaceNamed: name)
        case let .moveWorkspaceToMonitor(workspaceId, monitorId):
            _ = workspaceNavigationHandler.moveWorkspaceToMonitor(workspaceId, to: monitorId, force: true)
        case let .moveWindowsToWorkspace(tokens, workspaceId):
            workspaceNavigationHandler.moveWindowsFromBar(tokens, toWorkspaceId: workspaceId)
        case let .moveWindowsToMonitor(tokens, monitorId):
            guard let workspaceId = workspaceManager.activeWorkspaceOrFirst(on: monitorId)?.id else { return }
            workspaceNavigationHandler.moveWindowsFromBar(tokens, toWorkspaceId: workspaceId)
        case let .toggleFloating(token):
            toggleWindowFloating(
                token,
                preferredMonitor: monitorOfWindow(token),
                arrivesQuietly: token != focusedManagedTokenForCommand()
            )
        case let .createAppRule(token):
            AppRulesWindowController.shared.show(
                settings: settings,
                controller: self,
                draft: windowDecisionDebugSnapshot(for: token).flatMap(AppRuleDraft.guided(from:))
            )
        case let .closeWindow(token):
            guard let handle = workspaceManager.handle(for: token) else { return }
            _ = windowActionHandler.closeWindow(handle: handle)
        }
    }

    private func monitorOfWindow(_ token: WindowToken) -> Monitor? {
        workspaceManager.workspace(for: token).flatMap { workspaceManager.monitor(for: $0) }
    }
}

extension WMController {
    @discardableResult
    func resolveAndSetWorkspaceFocusToken(for workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        workspaceManager.resolveAndSetWorkspaceFocusToken(
            in: workspaceId,
            onMonitor: workspaceManager.monitorId(for: workspaceId)
        )
    }

    func reassignManagedWindow(
        _ token: WindowToken,
        to workspaceId: WorkspaceDescriptor.ID
    ) {
        workspaceManager.setWorkspace(for: token, to: workspaceId)
    }

    func recoverSourceFocusAfterMove(
        in workspaceId: WorkspaceDescriptor.ID,
        preferredNodeId: NodeId? = nil,
        preferredToken: WindowToken? = nil
    ) {
        let monitorId = workspaceManager.monitorId(for: workspaceId)

        if let engine = niriEngine {
            let preferredTokenNode: NiriWindow? = preferredToken.flatMap { token in
                guard !isManagedWindowSuppressedByMacOS(token) else { return nil }
                return engine.findNode(for: token, in: workspaceId)
            }
            let preferredNode = preferredNodeId
                .flatMap { engine.findNode(by: $0, in: workspaceId) as? NiriWindow }
                .flatMap { node in
                    isManagedWindowSuppressedByMacOS(node.token) ? nil : node
                }
            if let node = preferredTokenNode ?? preferredNode {
                _ = workspaceManager.commitWorkspaceSelection(
                    nodeId: node.id,
                    focusedToken: node.token,
                    in: workspaceId,
                    onMonitor: monitorId
                )
                return
            }
        }

        _ = workspaceManager.resolveAndSetWorkspaceFocusToken(in: workspaceId, onMonitor: monitorId)
    }

    @discardableResult
    func commitWorkspaceFocusCandidate(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        if let engine = niriEngine,
           let node = engine.findNode(for: token, in: workspaceId)
        {
            _ = workspaceManager.commitWorkspaceSelection(
                nodeId: node.id,
                focusedToken: token,
                in: workspaceId
            )
            return false
        }

        _ = workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: nil,
                rememberedFocusToken: token,
                plannedSeq: workspaceManager.worldSeq
            )
        )
        return false
    }

    func ensureFocusedTokenValid(
        in workspaceId: WorkspaceDescriptor.ID,
        preferredRecoveryToken: WindowToken? = nil
    ) {
        guard !shouldSuppressManagedFocusRecovery else { return }
        guard !workspaceManager.hasPendingNativeFullscreenTransition(in: workspaceId) else { return }
        if intentLedger.lastIntent(where: { intent in
            guard intent.phase == .pending, case let .appRevealFocus(payload) = intent.kind else { return false }
            return payload.workspaceId == workspaceId
        }) != nil {
            return
        }

        if let pendingFocusedToken = workspaceManager.pendingFocusedToken,
           workspaceManager.pendingFocusedWorkspaceId == workspaceId,
           !isManagedWindowSuppressedByMacOS(pendingFocusedToken)
        {
            commitWorkspaceFocusCandidate(pendingFocusedToken, in: workspaceId)
            return
        }

        if let preferredRecoveryToken {
            if let entry = workspaceManager.entry(for: preferredRecoveryToken),
               entry.workspaceId == workspaceId,
               !isManagedWindowSuppressedByMacOS(preferredRecoveryToken)
            {
                commitWorkspaceFocusCandidate(preferredRecoveryToken, in: workspaceId)
                focusWindow(preferredRecoveryToken)
                return
            }
        }

        if let focusedToken = workspaceManager.selectedManagedToken,
           workspaceManager.entry(for: focusedToken)?.workspaceId == workspaceId,
           !isManagedWindowSuppressedByMacOS(focusedToken)
        {
            commitWorkspaceFocusCandidate(focusedToken, in: workspaceId)
            return
        }

        guard let nextFocusToken = workspaceManager.resolveAndSetWorkspaceFocusToken(
            in: workspaceId,
            onMonitor: workspaceManager.monitorId(for: workspaceId)
        ) else {
            return
        }

        commitWorkspaceFocusCandidate(nextFocusToken, in: workspaceId)
        focusWindow(nextFocusToken)
    }
}

extension WMController {
    func handleSessionStateChanged(surfaceScope: SessionSurfaceInvalidationScope) {
        intentLedger.cancelConfirmedWorkerRaise(unlessFocused: workspaceManager.nativeManagedFocusToken)
        retryDeferredNiriFocusWarp()
        axEventHandler.recheckVisibilityAfterFocusLoss()
        surfaceReconciler.noteInvalidation(surfaceScope)
        let changeSet = focusNotificationDispatcher.notifyFocusChangesIfNeeded()
        let selectionChanged = changeSet.workspaceChanged || changeSet.monitorChanged
        if selectionChanged {
            mouseEventHandler.cancelModifierMouseResize(settles: false)
            deferredNativeFullscreenFocus = nil
        }
        if statusBarRefreshIsEnabled {
            refreshStatusBar()
        }
    }

    func cancelPendingFrameJobsForInvalidation(workspaceId: WorkspaceDescriptor.ID?) {
        var windows: [(pid: pid_t, windowId: Int)] = []
        if let workspaceId {
            workspaceManager.windowQueries.forEachToken(in: workspaceId) { windows.append(($0.pid, $0.windowId)) }
        } else {
            workspaceManager.windowQueries.forEachToken { windows.append(($0.pid, $0.windowId)) }
        }
        guard !windows.isEmpty else { return }
        axManager.cancelPendingFrameJobs(windows, reason: "invalidation")
    }
}
