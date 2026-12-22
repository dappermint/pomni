// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension ServiceLifecycleManager {
    enum UserStopPhase {
        case idle
        case restoring
        case tearingDown
    }

    func stopRestoringWindows(forQuit: Bool = false, completion: (@MainActor @Sendable () -> Void)? = nil) {
        quitRequested = quitRequested || forQuit
        if let completion { stopCompletions.append(completion) }
        if userStopPhase == .tearingDown, stopDeadlineTask == nil {
            finishStopCompletions()
            return
        }
        guard userStopPhase == .idle else { return }
        userStopPhase = .restoring
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        let targets = stopWindowTargets()
        stopServices(retainingAXWorkers: true)
        Task {
            await recoverStopWindows(targets, deadline: deadline)
            finishStopRestoration(deadline: deadline)
        }
    }

    func finishStopRestoration(deadline: TimeInterval) {
        guard userStopPhase == .restoring else { return }
        userStopPhase = .tearingDown
        stopDeadlineTask = Task {
            do { try await Task.sleep(for: .seconds(max(0, deadline - ProcessInfo.processInfo.systemUptime))) }
            catch { return }
            stopDeadlineTask = nil
            Log.ax.error("Stop worker teardown is still pending at the restoration deadline")
            finishStopCompletions()
        }
        if let controller {
            controller.axManager.cleanup { self.finishStopTeardown() }
        } else {
            finishStopTeardown()
        }
    }

    func finishStopTeardown() {
        guard userStopPhase == .tearingDown else { return }
        stopDeadlineTask?.cancel()
        stopDeadlineTask = nil
        userStopPhase = .idle
        finishStopCompletions()
        controller?.reconcileEnabledAndHotkeysState()
        if controller?.desiredEnabled == true, !quitRequested { start() }
    }

    private func finishStopCompletions() {
        let completions = stopCompletions
        stopCompletions.removeAll()
        for completion in completions { completion() }
    }
}

@MainActor
struct StopRecoveryOperations {
    var hasContext: @MainActor @Sendable (pid_t) -> Bool = { AppAXContextRegistry.contexts[$0] != nil }
    var reveal: @MainActor @Sendable (pid_t, TimeInterval) async -> Bool = { pid, deadline in
        await StopApplicationReveal(pid: pid).reveal(deadline: deadline)
    }

    var restore: @MainActor @Sendable (StopWindowTarget, TimeInterval) async
        -> StopWindowOutcome = { target, deadline in
            guard let context = AppAXContextRegistry.contexts[target.token.pid] else {
                return StopWindowOutcome(target: target, failure: "AX context unavailable")
            }
            return await context.restoreForStop(target, deadline: deadline)
        }
}

extension ServiceLifecycleManager {
    func stopWindowTargets() -> [StopWindowTarget] {
        guard let controller else { return [] }
        let manager = controller.workspaceManager
        return manager.allEntries().compactMap { entry in
            guard let axRef = entry.axRef,
                  entry.layoutReason != .nativeFullscreen,
                  manager.nativeFullscreenRecord(for: entry.token) == nil,
                  !manager.spaceTopology.isWindowOnFullscreenSpace(entry.windowId),
                  !manager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId)
            else { return nil }
            let reveal = controller.layoutRefreshController.pendingRevealTransaction(for: entry.windowId)
            let hidden = entry.hiddenState ?? reveal?.hiddenState
            let frame = controller.layoutRefreshController.fastFrame(for: entry.token, axRef: axRef)
            let offscreen = frame.map { !StopWindowGeometry.isOnscreen($0, monitors: manager.monitors) } ?? false
            let parkedByPomni = hidden != nil || reveal != nil
                || controller.axManager.pendingParkWindowIds.contains(entry.windowId)
                || controller.axManager.verifiedParkFrame(for: entry.windowId) != nil
            guard parkedByPomni || offscreen && !entry.observedState.isNativeWithdrawn else { return nil }
            let monitor = manager.monitor(for: entry.workspaceId)
                ?? (hidden?.referenceMonitorId ?? entry.floatingState?.referenceMonitorId)
                .flatMap { manager.monitor(byId: $0) }
                ?? manager.monitors.first(where: \.isMain) ?? manager.monitors.first
            let placement = StopWindowGeometry.placement(
                floating: entry.mode == .floating ? entry.floatingState : nil,
                hidden: hidden, monitor: monitor, fallbackFrame: reveal?.targetFrame
            )
            return StopWindowTarget(
                token: entry.token,
                window: axRef,
                visibleFrame: monitor?.visibleFrame,
                placement: placement
            )
        }
    }

    func recoverStopWindows(
        _ targets: [StopWindowTarget],
        deadline: TimeInterval,
        operations: StopRecoveryOperations = StopRecoveryOperations()
    ) async {
        let applications = Dictionary(grouping: targets, by: { $0.token.pid })
        let failures = await withTaskGroup(of: Int.self, returning: Int.self) { group in
            for (pid, windows) in applications {
                group.addTask {
                    await self.recoverStopApplication(pid, windows: windows, deadline: deadline, operations: operations)
                }
            }
            var failures = 0
            for await count in group { failures += count }
            return failures
        }
        Log.ax
            .notice(
                "Stop restoration: candidates=\(targets.count) restored=\(targets.count - failures) failed=\(failures)"
            )
    }

    private func recoverStopApplication(
        _ pid: pid_t, windows: [StopWindowTarget], deadline: TimeInterval, operations: StopRecoveryOperations
    ) async -> Int {
        guard await operations.reveal(pid, deadline) else {
            return recordStopFailures(windows, reason: "native app unhide refused, unavailable, or deadline exceeded")
        }
        controller?.workspaceManager.setAppHidden(false, pid: pid, source: .service)
        guard operations.hasContext(pid) else {
            return recordStopFailures(windows, reason: "AX context unavailable")
        }
        var failures = 0
        for target in windows {
            let outcome = await operations.restore(target, deadline)
            reconcileStopOutcome(outcome)
            if let failure = outcome.failure { failures += recordStopFailures([target], reason: failure) }
        }
        return failures
    }

    func reconcileStopOutcome(_ outcome: StopWindowOutcome) {
        guard let controller, let entry = controller.workspaceManager.entry(for: outcome.target.token),
              let axRef = entry.axRef,
              sameAXWindowIdentity(axRef, outcome.target.window)
        else { return }
        if let minimized = outcome.confirmedMinimized {
            controller.workspaceManager.setWindowMinimized(minimized, token: entry.token, source: .service)
        }
        if outcome.failure == nil, outcome.frame != nil {
            controller.workspaceManager.setHiddenState(nil, for: entry.token)
            controller.axManager.markWindowActive(entry.windowId)
        }
    }

    private func recordStopFailures(_ targets: [StopWindowTarget], reason: String) -> Int {
        for target in targets {
            Log.ax
                .error(
                    "Stop restoration failed: pid=\(target.token.pid) window=\(target.token.windowId) reason=\(reason)"
                )
        }
        return targets.count
    }
}

enum ActivationEventSource: String, Sendable {
    case focusedWindowChanged
    case workspaceDidActivateApplication
    case workspaceDidUnhideApplication
    case cgsFrontAppChanged

    var isAuthoritative: Bool {
        self == .focusedWindowChanged
    }
}

@MainActor
final class ServiceLifecycleManager {
    weak var controller: WMController?
    let topologyInventory: NativeSpaceInventoryController
    var monitorConfiguration: MonitorConfigurationHandler

    private var workspaceObservation = WorkspaceEventObservation()
    private var displaySleepObservation: DisplaySleepObservation?
    private var screenParametersObserver: NSObjectProtocol?
    private var permissionCheckerTask: Task<Void, Never>?

    var userStopPhase = UserStopPhase.idle
    var quitRequested = false
    var stopCompletions: [@MainActor @Sendable () -> Void] = []
    var stopDeadlineTask: Task<Void, Never>?

    var isStoppingForUser: Bool {
        userStopPhase != .idle
    }

    init(controller: WMController) {
        self.controller = controller
        let topologyInventory = NativeSpaceInventoryController(controller: controller)
        self.topologyInventory = topologyInventory
        monitorConfiguration = MonitorConfigurationHandler(controller: controller, inventory: topologyInventory)
    }

    func start() {
        guard let controller, !isStoppingForUser, !quitRequested else { return }
        if displaySleepObservation == nil {
            displaySleepObservation = DisplaySleepObservation { [weak controller] asleep in
                guard let controller else { return }
                controller.displaysAsleep = asleep
            }
        }
        let initialPermissionGranted = AccessibilityPermissionMonitor.shared.isGranted
        controller.updateAccessibilityPermissionGranted(initialPermissionGranted)
        setupSeparateSpacesObserver()
        maybeStartServices()
        startPermissionMonitoring()
    }

    func restart() {
        stop()
        start()
    }

    private func startPermissionMonitoring() {
        permissionCheckerTask?.cancel()
        permissionCheckerTask = Task { @MainActor [weak self, weak controller] in
            guard let self else { return }
            for await granted in AccessibilityPermissionMonitor.shared.stream(initial: true) {
                guard let controller, !Task.isCancelled else { return }

                if granted {
                    controller.updateAccessibilityPermissionGranted(true)
                    self.maybeStartServices()
                } else {
                    controller.updateAccessibilityPermissionGranted(false)
                    if controller.hasStartedServices {
                        self.stopServices(retainingAXWorkers: false)
                        self.startPermissionMonitoring()
                        return
                    }
                    _ = self.controller?.axManager.requestPermission() ?? false
                }
            }
        }
    }

    private func maybeStartServices() {
        guard let controller, !isStoppingForUser, !quitRequested else { return }
        controller.updateDisplaySpacesMode(SkyLight.shared.displaysHaveSeparateSpaces)
        if controller.displaySpacesMode == .disabled {
            if controller.hasStartedServices {
                stop()
                startPermissionMonitoring()
            }
            return
        }
        guard !controller.hasStartedServices,
              controller.desiredEnabled,
              AccessibilityPermissionMonitor.shared.isGranted
        else { return }
        startServices()
    }

    private func setupSeparateSpacesObserver() {
        guard screenParametersObserver == nil else { return }
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            ScreenCoordinateSpace.invalidateCache()
            Task { @MainActor in self?.maybeStartServices() }
        }
    }

    private func startServices() {
        guard let controller, !controller.hasStartedServices else { return }
        if monitorConfiguration
            .refreshForServiceStart(currentMonitors: monitorConfiguration.currentMonitorsProvider())
        {
            controller.syncMonitorsToNiriEngine()
        }
        controller.hasStartedServices = true
        controller.reconcileEnabledAndHotkeysState()
        controller.eventIntake.open(sink: controller.eventInterpreter)
        controller.layoutRefreshController.setup()
        controller.axManager.onAppLaunched = { _, intake in
            EventIntake.post(intake)
        }
        controller.axManager.installWorkspaceObservers()
        let runningApplications = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        reconcileStoppedApplicationTerminationsAndResumeTimeouts(
            liveApplicationPIDs: Set(runningApplications.lazy.map(\.processIdentifier))
        )
        controller.axEventHandler.setup()
        connectAXFrameCallbacks(controller)
        workspaceObservation.setupWorkspaceObservation()
        controller.mouseEventHandler.setup()
        controller.syncMouseWarpPolicy()
        controller.syncWorkspaceBarRevealMonitor()
        monitorConfiguration.startObserving()
        workspaceObservation.setupAppActivationObserver()
        workspaceObservation.setupAppDeactivationObserver()
        workspaceObservation.setupAppHideObservers()
        controller.axEventHandler.reconcileHiddenApplications()
        workspaceObservation.setupSleepWakeObservation()
        controller.workspaceManager.onGapsChanged = { [weak self] in
            self?.handleGapsChanged()
        }

        controller.spaceTracker.start()
        startLockScreenObserver()
        controller.hostedWindowManager.reconcileManagementResume()
        controller.hostedWindowManager.admitPendingSettingsWindow()
        performStartupRefresh()
        startSecureInputMonitor()
    }

    private func disconnectAXCallbacks(_ controller: WMController) {
        controller.axManager.onAppLaunched = nil
        controller.axManager.onTerminalFrameRefusal = nil
        controller.axManager.onFrameApplyTerminated = nil
        controller.axManager.onFrameApplySucceeded = nil
        controller.axManager.onStableSizeClamp = nil
        controller.axManager.onManagedWindowBindingFailed = nil
    }

    func startLockScreenObserver() {
        guard let controller else { return }
        controller.lockScreenObserver.onLockDetected = { [weak controller] in
            controller?.isLockScreenActive = true
        }
        controller.lockScreenObserver.onUnlockDetected = { [weak controller] in
            guard let controller else { return }
            controller.isLockScreenActive = false
            controller.serviceLifecycleManager.handleUnlockDetected()
        }
        controller.lockScreenObserver.start()
        let isLockScreenActive = controller.lockScreenObserver.isFrontmostAppLockScreen()
        if isLockScreenActive {
            controller.isLockScreenActive = true
            controller.layoutRefreshController.suspendForLockScreen()
            return
        }
        guard controller.isLockScreenActive != isLockScreenActive else { return }
        controller.isLockScreenActive = isLockScreenActive
        handleUnlockDetected()
    }

    func startSecureInputMonitor() {
        guard let controller else { return }
        controller.secureInputMonitor.start { [weak self] isSecure in
            self?.handleSecureInputChange(isSecure)
        }
    }

    private func handleSecureInputChange(_ isSecure: Bool) {
        guard let controller else { return }
        if isSecure {
            controller.resetWorkspaceBarReveal()
        }
        controller.refreshSecureInputPresentation()
    }

    func reconcileStoppedApplicationTerminationsAndResumeTimeouts(liveApplicationPIDs: Set<pid_t>) {
        guard let controller else { return }
        let trackedPIDs = Set(controller.workspaceManager.allEntries().lazy.map(\.pid))
        let terminatedPIDs = trackedPIDs.subtracting(liveApplicationPIDs).sorted()
        if !terminatedPIDs.isEmpty {
            for pid in terminatedPIDs {
                _ = controller.eventIntake.enqueue(
                    .application(.terminated(pid: pid, frontmostPID: nil))
                )
            }
            controller.eventIntake.drainNow()
        }
        controller.workspaceManager.resumeNativeFullscreenTransitionTimeouts()
    }

    func handleGapsChanged() {
        controller?.layoutRefreshController.requestRelayout(reason: .gapsChanged)
    }

    func handleUnlockDetected() {
        guard let controller else { return }
        controller.retryInputTaps()
        controller.axEventHandler.reconcileHiddenApplications()
        topologyInventory.schedule(reason: .unlock)
        controller.mouseEventHandler.requestMultitouchRevalidation(.unlock)
    }

    func handleSystemWake() {
        guard let controller else { return }
        controller.retryInputTaps()
        _ = controller.workspaceManager.recordReconcileEvent(.systemWake(source: .service))
        controller.axEventHandler.reconcileHiddenApplications()
        controller.workspaceBarManager.cleanup()
        topologyInventory.schedule(reason: .unlock)
        controller.mouseEventHandler.requestMultitouchRevalidation(.wake)
    }

    func performStartupRefresh() {
        guard let controller else { return }
        controller.surfaceReconciler.noteWorldChanged()
        controller.layoutRefreshController.requestFullRescan(reason: .startup)
    }

    func handleActiveSpaceDidChange() {
        guard let controller else { return }
        controller.axEventHandler.frameObservations.parkedWindowGeometryRevision &+= 1
        topologyInventory.schedule(
            reason: .activeSpaceChanged,
            baseline: controller.workspaceManager.spaceTopology
        )
    }

    func stop() {
        guard !isStoppingForUser else { return }
        stopServices(retainingAXWorkers: false)
    }

    func stopServices(retainingAXWorkers: Bool) {
        guard let controller else { return }
        controller.deferredNativeFullscreenFocus = nil
        controller.reconcileEnabledAndHotkeysState()
        if !retainingAXWorkers, let request = controller.intentLedger.activeManagedRequest,
           case .awaitingSameAppActivation = request.phase
        {
            controller.cancelManagedFocusRequestAndRestoreSource(request)
        }
        controller.hasStartedServices = false
        let hostedRestorations = controller.hostedWindowManager.prepareManagementStop()
        controller.invalidateOverviewDeferredActionsForServiceStop()
        topologyInventory.cancel()

        if !retainingAXWorkers { clearStoppedVisibility(controller) }

        controller.eventIntake.close()
        controller.factResolver.stop()
        controller.deadlineWheel.stop()
        controller.workspaceManager.cancelNativeFullscreenTransitionTimeouts()
        controller.intentLedger.reset()
        clearPendingManagedFocus(controller)
        disconnectAXCallbacks(controller)
        controller.workspaceManager.onGapsChanged = nil

        controller.mouseEventHandler.cleanup()
        controller.layoutRefreshController.resetState()
        controller.hostedWindowManager.restoreForManagementStop(hostedRestorations)
        controller.resetMouseWarpPolicy()
        controller.axEventHandler.cleanup()

        controller.tabRailManager.removeAll()
        controller.nativeFullscreenPlaceholderManager.removeAll()
        controller.surfaceReconciler.cleanup()
        controller.cleanupUIOnStop()

        if retainingAXWorkers {
            controller.axManager.prepareForStopRestoration()
        } else {
            controller.axManager.cleanup()
        }

        SkyLight.shared.stopWindowInfoQueries()

        monitorConfiguration.stopObserving()

        workspaceObservation.stop()

        controller.secureInputMonitor.stop()
        controller.lockScreenObserver.stop()
        permissionCheckerTask?.cancel()
        permissionCheckerTask = nil
        controller.reconcileEnabledAndHotkeysState()
    }
}

extension ServiceLifecycleManager {
    private func clearStoppedVisibility(_ controller: WMController) {
        let hiddenPIDs = controller.workspaceManager.hiddenAppPIDs
        let trackedPIDs = Set(controller.workspaceManager.allEntries().map(\.pid))
        for pid in trackedPIDs.subtracting(hiddenPIDs) {
            controller.workspaceManager.invalidateAppVisibility(for: pid, source: .service)
        }
        for pid in hiddenPIDs {
            let entries = controller.workspaceManager.entries(forPid: pid)
            controller.axManager.setMacOSAppHidden(
                false, pid: pid, entries: entries.map { (pid: $0.pid, windowId: $0.windowId) }
            )
        }
        controller.workspaceManager.replaceHiddenAppPIDs([], source: .service)
    }

    private func clearPendingManagedFocus(_ controller: WMController) {
        let pendingManagedFocus = controller.workspaceManager.reconcileSnapshot().focusSession.pendingManagedFocus
        guard pendingManagedFocus != .empty else { return }
        controller.workspaceManager.recordReconcileEvent(
            .managedFocusCancelled(
                token: nil,
                workspaceId: nil,
                requestId: pendingManagedFocus.requestId,
                source: .service
            )
        )
    }
}

extension ServiceLifecycleManager {
    func connectAXFrameCallbacks(_ controller: WMController) {
        controller.axManager.onTerminalFrameRefusal = { [weak controller] refusal in
            controller?.axEventHandler.handleTerminalFrameRefusal(refusal)
            controller?.niriLayoutHandler.reportSizeTaken(
                pid: refusal.pid,
                windowId: refusal.windowId,
                asked: refusal.targetFrame,
                taken: refusal.observedFrame
            )
            controller?.axEventHandler.releaseFocusLossRescan(windowId: refusal.windowId)
        }
        controller.axManager.onFrameApplyTerminated = { [weak controller] result in
            controller?.mouseEventHandler.handleNativeTitleBarDragFrameApplyTerminated(result)
            controller?.axEventHandler.releaseFocusLossRescan(windowId: result.windowId)
        }
        controller.axManager.onFrameApplySucceeded = { [weak self] result in
            self?.handleFrameApplySucceeded(result)
        }
        controller.axManager.onStableSizeClamp = { [weak controller] result in
            controller?.adoptObservedMinimumAfterStableSizeClamp(result)
            if let taken = result.writeResult.observedFrame {
                controller?.niriLayoutHandler.reportSizeTaken(
                    pid: result.pid,
                    windowId: result.windowId,
                    asked: result.targetFrame,
                    taken: taken,
                    expectedWindow: result.expectedWindow
                )
            }
        }
        controller.axManager.onManagedWindowBindingFailed = { [weak controller] pid in
            controller?.layoutRefreshController.requestFullRescan(
                reason: .staleFullRescan,
                scope: .targeted(appPIDs: [pid], nativeSpaceIds: [])
            )
        }
    }

    func handleFrameApplySucceeded(_ result: AXFrameApplyResult) {
        guard let controller else { return }
        let confirmedFrame = result.writeResult.observedFrame == nil ? nil : result.confirmedFrame
        controller.axEventHandler.releaseFocusLossRescan(windowId: result.windowId)
        controller.axEventHandler.clearTerminalFrameFailure(windowId: result.windowId)
        controller.mouseEventHandler.handleNativeTitleBarDragFrameApplySucceeded(result)
        guard confirmedFrame != nil else { return }
        controller.relaxObservedSizeEvidence(afterVerifiedWrite: result)
    }
}
