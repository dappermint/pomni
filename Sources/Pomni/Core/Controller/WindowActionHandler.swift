// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniAutomation
import PomniIPC

enum WindowDisplayTarget: Equatable, Sendable {
    case display(Monitor.ID)
    case neighbor(Direction, of: Monitor.ID?, fallback: Direction? = nil)
}

enum WindowAction: Equatable, Sendable {
    case focus
    case navigate
    case close
    case moveToWorkspace(WorkspaceTarget)
    case moveToDisplay(WindowDisplayTarget, column: Int?)
    case moveColumn(NiriColumnMoveTarget)
    case placeInOwnColumn(Int)
    case toggleContainerFullPrimarySpan
    case setContainerPrimarySpan(NiriSizeChange)
    case setWindowPrimarySpan(NiriSizeChange)
    case cycleWindowPrimarySpan(forward: Bool)
    case setWindowSecondarySpan(NiriSizeChange)
    case resetWindowSecondarySpan
    case cycleWindowSecondarySpan(forward: Bool)
    case toggleColumnTabbed
    case toggleFloating

    fileprivate var refusesAttachedWindow: Bool {
        switch self {
        case .moveToWorkspace,
             .moveToDisplay,
             .toggleFloating: true
        default: false
        }
    }
}

@MainActor
extension WMController {
    var automationRefusal: ExternalCommandResult? {
        guard isEnabled else { return .ignoredDisabled }
        guard !isOverviewOpen() else { return .ignoredOverview }
        return nil
    }

    func matchesAutomationFocus(_ token: WindowToken?, workspaceId: WorkspaceDescriptor.ID?) -> Bool {
        let manager = workspaceManager
        return activeWorkspace()?.id == workspaceId && manager.nativeManagedFocusToken == token
            && (manager.pendingFocusedToken == nil || manager.pendingFocusedToken == token)
    }

    func resolveWorkspace(_ target: WorkspaceTarget) -> Result<String, ExternalCommandResult> {
        switch WorkspaceTargetResolver(settings: settings, workspaceManager: workspaceManager).resolve(target) {
        case let .success(rawWorkspaceID):
            .success(rawWorkspaceID)
        case .failure(.notFound):
            .failure(.notFound)
        case .failure(.invalidTarget),
             .failure(.ambiguousDisplayName):
            .failure(.invalidArguments)
        }
    }

    func performWindowAction(
        _ action: WindowAction,
        on token: WindowToken,
        edgeOf anchor: WorkspaceDescriptor.ID? = nil
    ) -> ExternalCommandResult {
        if action.refusesAttachedWindow, isAttachedWindow(token) { return .attachedWindow }
        switch action {
        case .focus:
            return windowActionHandler.focusWindowFromBar(token: token) ? .executed : .notFound
        case .navigate:
            guard let handle = workspaceManager.handle(for: token) else { return .notFound }
            return windowActionHandler.navigateToWindow(handle: handle) ? .executed : .notFound
        case .close:
            guard let handle = workspaceManager.handle(for: token) else { return .notFound }
            return windowActionHandler.closeWindow(handle: handle) ? .executed : .windowActionFailed
        case let .moveToWorkspace(target):
            guard let handle = workspaceManager.handle(for: token) else { return .notFound }
            return moveWindow(handle, to: target)
        case let .moveToDisplay(target, column):
            guard let handle = workspaceManager.handle(for: token) else { return .notFound }
            return moveWindow(handle, to: target, column: column, edgeOf: anchor)
        case let .moveColumn(target):
            return performNiriWindowAction(token) { $0.moveColumnPreservingFocus(containing: $1, target: target) }
        case let .placeInOwnColumn(slot):
            return performNiriWindowAction(token) { $0.placeWindowInOwnColumn(containing: $1, at: slot) }
        case .toggleContainerFullPrimarySpan:
            return performNiriWindowAction(token) { $0.toggleContainerFullPrimarySpan(target: .window($1)) }
        case let .setContainerPrimarySpan(change):
            return performNiriWindowAction(token) { $0.setContainerPrimarySpan(change, target: .window($1)) }
        case let .setWindowPrimarySpan(change):
            return performNiriWindowAction(token) { $0.setWindowPrimarySpan(change, target: .window($1)) }
        case let .cycleWindowPrimarySpan(forward):
            return performNiriWindowAction(token) { $0.cycleWindowPrimarySpan(forward: forward, target: .window($1)) }
        case let .setWindowSecondarySpan(change):
            return performNiriWindowAction(token) { $0.setWindowSecondarySpan(change, target: .window($1)) }
        case .resetWindowSecondarySpan:
            return performNiriWindowAction(token) { $0.resetWindowSecondarySpan(target: .window($1)) }
        case let .cycleWindowSecondarySpan(forward):
            return performNiriWindowAction(token) {
                $0.cycleWindowSecondarySpan(forward: forward, target: .window($1))
            }
        case .toggleColumnTabbed:
            return performNiriWindowAction(token) { $0.toggleColumnTabbed(target: .window($1)) }
        case .toggleFloating:
            return toggleFloating(token)
        }
    }

    private func isAttachedWindow(_ token: WindowToken) -> Bool {
        workspaceManager.withEntry(token) { $0.target.hostedMetadata?.role.parent != nil } == true
    }

    private func toggleFloating(_ token: WindowToken) -> ExternalCommandResult {
        guard workspaceManager.entry(for: token) != nil else { return .notFound }
        return niriLayoutHandler.preservingFocusedColumnAnchor(for: token) {
            toggleWindowFloating(
                token,
                preferredMonitor: monitor(of: token),
                arrivesQuietly: token != focusedManagedTokenForCommand()
            )
        }
    }

    private func performNiriWindowAction(
        _ token: WindowToken,
        _ action: (NiriLayoutHandler, WindowHandle) -> Bool
    ) -> ExternalCommandResult {
        let manager = workspaceManager
        guard let handle = manager.handle(for: token), let entry = manager.entry(for: token) else { return .notFound }
        guard entry.mode == .tiling,
              !manager.isWindowSuppressedByMacOS(token),
              let engine = niriEngine,
              !engine.isExcludedFromProjection(token, in: entry.workspaceId),
              engine.findNode(for: handle, in: entry.workspaceId) != nil
        else { return .noChange }
        return action(niriLayoutHandler, handle) ? .executed : .noChange
    }

    private func monitor(of token: WindowToken) -> Monitor? {
        workspaceManager.workspace(for: token).flatMap { workspaceManager.monitor(for: $0) }
    }

    private func moveWindow(_ handle: WindowHandle, to target: WorkspaceTarget) -> ExternalCommandResult {
        let rawWorkspaceID: String
        switch resolveWorkspace(target) {
        case let .failure(result): return result
        case let .success(resolved): rawWorkspaceID = resolved
        }
        guard let workspaceId = workspaceManager.workspaceId(for: rawWorkspaceID, createIfMissing: false)
        else { return .notFound }
        return commitMove(handle, to: workspaceId, placement: nil)
    }

    private func moveWindow(
        _ handle: WindowHandle,
        to target: WindowDisplayTarget,
        column: Int?,
        edgeOf anchor: WorkspaceDescriptor.ID?
    ) -> ExternalCommandResult {
        let manager = workspaceManager
        let display: Monitor.ID
        switch target {
        case let .display(id):
            guard manager.monitor(byId: id) != nil else { return .notFound }
            display = id
        case let .neighbor(direction, of, fallback):
            guard let source = of ?? manager.workspace(for: handle.id).flatMap(manager.monitorId(for:)) else {
                return .notFound
            }
            if let anchor, !isWindow(handle.id, onEdge: direction, of: anchor, display: source) { return .noChange }
            let grid = manager.monitorRoutingGrid()
            let neighbor = manager.adjacentMonitor(from: source, direction: direction, grid: grid)
                ?? fallback.flatMap { manager.adjacentMonitor(from: source, direction: $0, grid: grid) }
            guard let neighbor else { return .noChange }
            display = neighbor.id
        }
        guard let workspace = manager.activeWorkspaceOrFirst(on: display) else { return .noChange }
        return commitMove(handle, to: workspace.id, placement: column.map { .position($0 - 1) } ?? .append)
    }

    private func commitMove(
        _ handle: WindowHandle,
        to workspaceId: WorkspaceDescriptor.ID,
        placement: NiriColumnPlacement?
    ) -> ExternalCommandResult {
        guard workspaceManager.workspace(for: handle.id) != workspaceId else { return .noChange }
        if case .changed = workspaceNavigationHandler.commitWindowMove(
            handle: handle,
            toWorkspaceId: workspaceId,
            placement: placement
        ) {
            return .executed
        }
        return .workspaceStateConflict
    }

    private func isWindow(
        _ token: WindowToken,
        onEdge direction: Direction,
        of workspaceId: WorkspaceDescriptor.ID,
        display: Monitor.ID
    ) -> Bool {
        let manager = workspaceManager
        guard let entry = manager.entry(for: token), entry.workspaceId == workspaceId, entry.mode == .tiling,
              !manager.isWindowSuppressedByMacOS(entry), manager.monitorId(for: workspaceId) == display,
              let engine = niriEngine, let monitor = manager.monitor(byId: display),
              let node = engine.findNode(for: token, in: workspaceId), let column = engine.column(of: node)
        else { return false }
        let orientation = niriLayoutHandler.resolvedOrientation(for: workspaceId, monitor: monitor, engine: engine)
        if let step = direction.primaryStep(for: orientation) {
            let columns = engine.projectedColumns(in: workspaceId)
            guard let index = columns.firstIndex(where: { $0.column === column }),
                  columns[index].windows.contains(where: { $0 === node })
            else { return false }
            return !columns.indices.contains(index + step)
        }
        guard let step = direction.secondaryStep(for: orientation) else { return false }
        let windows = engine.projectedWindows(in: column, workspaceId: workspaceId)
        guard let member = windows.firstIndex(where: { $0 === node }) else { return false }
        return !windows.indices.contains(member + step)
    }
}

extension WindowActionHandler {
    @discardableResult
    func navigateToWindowInternal(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = [],
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> Bool {
        guard let controller,
              let handle = prepareWindowNavigation(token: token, workspaceId: workspaceId)
        else {
            return false
        }
        commitWindowNavigation(
            handle: handle, workspaceId: workspaceId,
            affectedWorkspaces: affectedWorkspaces, focusOrigin: focusOrigin, controller: controller
        )
        return true
    }

    func prepareOverviewSelection(handle: WindowHandle, workspaceId: WorkspaceDescriptor.ID) {
        guard let controller else { return }
        let workspaceManager = controller.workspaceManager
        guard workspaceManager.entry(for: handle)?.layoutReason == .standard else { return }
        let previousWorkspaceId = workspaceManager.monitorForWorkspace(workspaceId)
            .flatMap { workspaceManager.activeWorkspace(on: $0.id)?.id }
        guard prepareWindowNavigation(token: handle.id, workspaceId: workspaceId, settlesMotion: true) != nil else {
            return
        }
        controller.layoutRefreshController.requestImmediateRelayout(
            reason: .overviewMutation,
            affectedWorkspaceIds: Set([previousWorkspaceId, workspaceId].compactMap { $0 })
        )
    }

    private func prepareWindowNavigation(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        settlesMotion: Bool = false
    ) -> WindowHandle? {
        guard let controller,
              let handle = controller.workspaceManager.handle(for: token),
              let entry = controller.workspaceManager.entry(for: token),
              entry.workspaceId == workspaceId,
              let navigationToken = navigationRoot(for: entry, controller: controller),
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token)
        else {
            return nil
        }
        if controller.niriEngine == nil {
            return nil
        }

        let currentWsId = controller.activeWorkspace()?.id

        if workspaceId != currentWsId {
            let wsName = controller.workspaceManager.descriptor(for: workspaceId)?.name ?? ""
            if let result = controller.workspaceManager.focusWorkspace(named: wsName) {
                _ = controller.workspaceManager.setInteractionMonitor(result.monitor.id)
                controller.syncMonitorsToNiriEngine()
            }
        }

        guard let engine = controller.niriEngine else { return nil }
        if settlesMotion {
            settleNavigationMotion(in: workspaceId, controller: controller)
        }
        prepareNiriNavigationTarget(
            navigationToken,
            workspaceId: workspaceId,
            engine: engine,
            controller: controller
        )
        return handle
    }

    private func settleNavigationMotion(in workspaceId: WorkspaceDescriptor.ID, controller: WMController) {
        controller.niriLayoutHandler.cancelAnimationMotion(for: workspaceId)
        for (displayId, animatedWorkspaceId) in controller.niriLayoutHandler.scrollAnimationByDisplay
            where animatedWorkspaceId == workspaceId
        {
            controller.layoutRefreshController.stopScrollAnimation(for: displayId)
        }
    }

    private func navigationRoot(for entry: WindowState, controller: WMController) -> WindowToken? {
        guard entry.target.hostedMetadata != nil else { return entry.token }
        guard let root = controller.workspaceManager.hostedFamilyRoot(for: entry.token),
              controller.workspaceManager.entry(for: root)?.workspaceId == entry.workspaceId,
              controller.hostedWindowManager.restoreFamilyIfMinimized(for: entry.token)
        else { return nil }
        return root
    }

    private func prepareNiriNavigationTarget(
        _ token: WindowToken, workspaceId: WorkspaceDescriptor.ID, engine: NiriLayoutEngine, controller: WMController
    ) {
        var targetState = controller.workspaceManager.niriViewportState(for: workspaceId)
        if let niriWindow = engine.findNode(for: token, in: workspaceId) {
            targetState.selectedNodeId = niriWindow.id

            if engine.findColumn(containing: niriWindow, in: workspaceId) != nil,
               let monitor = controller.workspaceManager.monitor(for: workspaceId)
            {
                let gap = controller.innerGap(for: monitor)
                let workingFrame = controller.niriWorkingFrame(for: monitor)
                let orientation = controller.settings.monitors.effectiveOrientation(for: monitor)
                controller.workspaceManager.withEngineMutationScope {
                    engine.activateWindow(niriWindow.id, in: workspaceId)
                    engine.resolvePrimaryContainerSpans(
                        in: workspaceId,
                        workingFrame: workingFrame,
                        gaps: gap,
                        orientation: orientation
                    )
                    engine.ensureProjectedSelectionVisible(
                        node: niriWindow,
                        context: .init(
                            workspaceId: workspaceId,
                            motion: .disabled,
                            workingFrame: workingFrame,
                            gaps: gap,
                            orientation: orientation
                        ),
                        state: &targetState,
                        animationConfig: nil,
                        fromContainerIndex: nil
                    )
                }
            }
        }

        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: targetState,
                rememberedFocusToken: token,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
    }

    private func commitWindowNavigation(
        handle: WindowHandle,
        workspaceId: WorkspaceDescriptor.ID,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID>,
        focusOrigin: ManagedFocusOrigin,
        controller: WMController
    ) {
        let newestFocusIntentId = controller.intentLedger.newestFocusIntentId()
        let focusTarget: LayoutRefreshController.PostLayoutAction = { [weak controller] in
            guard let controller,
                  controller.activeWorkspace()?.id == workspaceId,
                  controller.workspaceManager.handle(for: handle.id) === handle,
                  controller.workspaceManager.entry(for: handle)?.workspaceId == workspaceId
            else {
                return
            }
            controller.focusWindow(handle.id, origin: focusOrigin)
        }
        let focusTargetIfStillCurrent: LayoutRefreshController.PostLayoutAction = { [weak controller] in
            guard let controller,
                  controller.intentLedger.newestFocusIntentId() == newestFocusIntentId
            else {
                return
            }
            focusTarget()
        }
        controller.layoutRefreshController.commitWorkspaceTransition(
            affectedWorkspaces: affectedWorkspaces,
            reason: .workspaceTransition,
            postLayoutGateWorkspaceIds: [workspaceId],
            postLayout: focusTarget,
            postLayoutInvalidated: focusTargetIfStillCurrent
        )
    }
}

@MainActor
final class WindowActionHandler {
    enum AppUnhideRequestResult {
        case applicationUnavailable
        case requestReportedSent
        case requestReportedNotSent
    }

    weak var controller: WMController?
    private let floatingWindows: FloatingWindowRaiser
    private let appReveal: AppRevealActions
    private let unminimizeWindow: (AXWindowRef) -> Bool

    @ObservationIgnored
    private var overviewControllerStorage: OverviewController?
    private var overviewController: OverviewController {
        if let overviewControllerStorage {
            return overviewControllerStorage
        }
        guard let controller else { fatal("WindowActionHandler requires controller") }
        let oc = OverviewController(wmController: controller, motionPolicy: controller.motionPolicy)
        oc.onPrepareActivation = { [weak self] handle, workspaceId in
            self?.prepareOverviewSelection(handle: handle, workspaceId: workspaceId)
        }
        oc.onActivateWindow = { [weak self] handle, workspaceId in
            self?.activateWindowFromOverview(handle: handle, workspaceId: workspaceId)
        }
        oc.onActivateWorkspace = { [weak self] workspaceId in
            self?.controller?.workspaceNavigationHandler.activateOverviewWorkspace(workspaceId) ?? false
        }
        oc.onCloseWindow = { [weak self] handle in
            self?.closeWindow(handle: handle) ?? false
        }
        overviewControllerStorage = oc
        return oc
    }

    init(
        controller: WMController,
        visibleOwnedWindowsProvider: @escaping () -> [NSWindow] = {
            OwnedWindowRegistry.shared.visibleWindows(kind: .utility)
        },
        frontOwnedWindow: @escaping (NSWindow) -> Void = { window in
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        },
        requestApplicationUnhide: @escaping (pid_t) -> AppUnhideRequestResult = { pid in
            guard let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated
            else {
                return .applicationUnavailable
            }
            return app.unhide() ? .requestReportedSent : .requestReportedNotSent
        },
        unminimizeWindow: @escaping (AXWindowRef) -> Bool = AXWindowService.unminimize
    ) {
        self.controller = controller
        self.unminimizeWindow = unminimizeWindow
        floatingWindows = FloatingWindowRaiser(
            controller: controller,
            visibleOwnedWindowsProvider: visibleOwnedWindowsProvider,
            frontOwnedWindow: frontOwnedWindow
        )
        appReveal = AppRevealActions(controller: controller, requestApplicationUnhide: requestApplicationUnhide)
    }

    @discardableResult
    func raiseAllFloatingWindows() -> ExternalCommandResult {
        floatingWindows.raiseAllFloatingWindows()
    }

    func toggleFloatingFocus() -> ExternalCommandResult {
        floatingWindows.toggleFloatingFocus()
    }

    @discardableResult
    func completeAppRevealFocus(intentId: IntentID) -> Bool {
        appReveal.completeAppRevealFocus(intentId: intentId)
    }

    func toggleOverview() {
        guard controller?.settings.overview.enabled == true else { return }
        controller?.layoutRefreshController.workspaceSwipe.cancelAll(reason: "overview")
        overviewController.toggle()
    }

    func openOverview() {
        guard controller?.settings.overview.enabled == true else { return }
        controller?.layoutRefreshController.workspaceSwipe.cancelAll(reason: "overview")
        overviewController.input.beginGestureScrollSuppression()
        overviewController.open()
    }

    func dismissOverview() {
        overviewControllerStorage?.input.dismissToSelection(animated: true)
    }

    var overviewState: OverviewState {
        overviewControllerStorage?.state ?? .closed
    }

    var isOverviewGestureActive: Bool {
        overviewControllerStorage?.isInteractiveTransitionActive == true
    }

    var overviewTransitionProgress: Double {
        overviewControllerStorage?.transitionProgress ?? 0
    }

    func beginOverviewGesture() -> Bool {
        guard controller?.settings.overview.enabled == true else { return false }
        controller?.layoutRefreshController.workspaceSwipe.cancelAll(reason: "overview")
        return overviewController.beginInteractiveTransition()
    }

    func updateOverviewGesture(
        cumulativeUnits: Double, timestamp: TimeInterval, recognitionMovement: SwipeEvent? = nil
    ) {
        overviewControllerStorage?.updateInteractiveTransition(
            cumulativeUnits: cumulativeUnits, timestamp: timestamp, recognitionMovement: recognitionMovement
        )
    }

    func endOverviewGesture(timestamp: TimeInterval?) {
        overviewControllerStorage?.endInteractiveTransition(timestamp: timestamp)
    }

    func handleOverviewHotkey(_ invocation: HotkeyInvocation) -> OverviewHotkeyDisposition {
        overviewControllerStorage?.input.handleHotkeyInvocation(invocation) ?? .inactive
    }

    func updateOverviewSettings() {
        overviewControllerStorage?.updateSettings()
    }

    func refreshOverviewShortcutsIfActive() {
        overviewControllerStorage?.refreshOverviewShortcutsIfActive()
    }

    func invalidateOverviewDeferredActionsForServiceStop() {
        overviewControllerStorage?.invalidateDeferredActionsForServiceStop()
    }

    func releaseOverviewController() {
        overviewControllerStorage?.invalidateDeferredActionsForServiceStop()
        overviewControllerStorage = nil
    }

    func handleOverviewWindowRemoved(_ entry: WindowState) {
        overviewControllerStorage?.handleManagedWindowRemoved(entry)
    }

    func refreshOverviewProjection(
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        selectedToken: WindowToken? = nil
    ) {
        let selectedHandle = selectedToken.flatMap { controller?.workspaceManager.handle(for: $0) }
        overviewControllerStorage?.refreshCachedOverviewProjection(
            affectedWorkspaceIds: affectedWorkspaceIds,
            selectedHandle: selectedHandle
        )
    }

    func isOverviewOpen() -> Bool {
        overviewState.isOpen
    }

    private func activateWindowFromOverview(handle: WindowHandle, workspaceId: WorkspaceDescriptor.ID) {
        guard let controller else { return }
        guard let entry = controller.workspaceManager.entry(for: handle) else { return }
        if entry.layoutReason == .nativeFullscreen {
            guard let record = controller.workspaceManager.nativeFullscreenRecord(for: entry.token) else { return }
            controller.activateNativeFullscreenPlaceholder(record.originalToken)
            return
        }
        navigateToWindowInternal(
            token: handle.id, workspaceId: workspaceId, affectedWorkspaces: [workspaceId]
        )
    }

    func closeWindow(handle: WindowHandle) -> Bool {
        guard let controller else { return false }
        guard let entry = controller.workspaceManager.entry(for: handle) else { return false }

        guard let axRef = entry.axRef else {
            return controller.hostedWindowManager.close(entry.token)
        }
        let element = axRef.element
        return {
            var closeButton: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &closeButton) == .success,
               let closeButton = AXUIElement.from(closeButton)
            {
                return performAXAction(
                    closeButton,
                    kAXPressAction as CFString,
                    noteKey: "performPressFailed"
                ) == .success
            }
            return false
        }()
    }

    @discardableResult
    func navigateToWindow(handle: WindowHandle) -> Bool {
        guard let controller else { return false }
        guard let entry = controller.workspaceManager.entry(for: handle) else { return false }
        return navigateToWindowInternal(token: handle.id, workspaceId: entry.workspaceId)
    }

    @discardableResult
    func navigateToExplicitlySelectedWindow(
        handle: WindowHandle,
        restoringMinimizedWindow: Bool = false,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> Bool {
        guard controller != nil else { return false }
        return appReveal.requestIfNeeded(
            handle: handle, destination: .window,
            restoringMinimizedWindow: restoringMinimizedWindow, focusOrigin: focusOrigin
        )
    }

    @discardableResult
    func focusWorkspaceFromBar(named name: String) -> Bool {
        guard let controller else { return false }
        if let currentWorkspace = controller.activeWorkspace() {
            controller.workspaceNavigationHandler.saveNiriViewportState(for: currentWorkspace.id)
        }

        guard let result = controller.workspaceManager.focusWorkspace(named: name) else { return false }
        return completeWorkspaceFocusFromBar(result, focusOrigin: .keyboardOrProgrammatic)
    }

    @discardableResult
    func focusWorkspaceFromBar(
        id workspaceId: WorkspaceDescriptor.ID,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> Bool {
        guard let controller else { return false }
        if let currentWorkspace = controller.activeWorkspace() {
            controller.workspaceNavigationHandler.saveNiriViewportState(for: currentWorkspace.id)
        }

        guard let result = controller.workspaceManager.focusWorkspace(id: workspaceId) else { return false }
        return completeWorkspaceFocusFromBar(result, focusOrigin: focusOrigin)
    }

    private func completeWorkspaceFocusFromBar(
        _ result: (workspace: WorkspaceDescriptor, monitor: Monitor),
        focusOrigin: ManagedFocusOrigin
    ) -> Bool {
        guard let controller else { return false }
        let focusedToken = controller.resolveAndSetWorkspaceFocusToken(for: result.workspace.id)
        controller.layoutRefreshController
            .commitWorkspaceTransition(reason: .workspaceTransition) { [weak controller] in
                if let focusedToken {
                    controller?.focusWindow(focusedToken, origin: focusOrigin)
                }
            }
        return true
    }

    @discardableResult
    func focusWindowFromBar(token: WindowToken) -> Bool {
        guard let controller else { return false }
        guard let handle = controller.workspaceManager.handle(for: token) else { return false }
        return focusWindowFromBar(handle: handle)
    }

    @discardableResult
    func focusWindowFromBar(
        handle: WindowHandle,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> Bool {
        guard let controller, let entry = controller.workspaceManager.entry(for: handle),
              restoreMinimizedWindowIfNeeded(entry, controller: controller)
        else { return false }
        let navigated = navigateToExplicitlySelectedWindow(
            handle: handle, restoringMinimizedWindow: entry.observedState.isMinimized, focusOrigin: focusOrigin
        )
        if navigated,
           let originalToken = AppRevealActions.suspendedNativeFullscreenOriginalToken(
               for: handle.id,
               controller: controller
           )
        {
            controller.activateNativeFullscreenPlaceholder(originalToken)
        }
        return navigated
    }
}

extension WindowActionHandler {
    func runningAppsWithWindows() -> [RunningAppInfo] {
        guard let controller else { return [] }
        let windows = controller.workspaceManager.windowQueries
        var groups = TrackedAppGroups()
        var icons: [WindowToken: NSImage] = [:]
        groups.collect(windows: windows, cache: controller.appInfoCache) { token, icon in
            icons[token] = icon
        }
        return groups.order.map { index in
            let app = groups.apps[index]
            let frame = windows.entry(for: app.token)?.axRef.flatMap(AXWindowService.framePreferFast)
                ?? controller.hostedWindowManager.frame(for: app.token) ?? .zero
            return RunningAppInfo(
                id: TrackedAppGroups.key(bundleId: app.bundleId, pid: app.token.pid),
                pid: app.token.pid,
                bundleId: app.bundleId,
                appName: app.displayName,
                icon: icons[app.token],
                windowSize: frame.size
            )
        }
    }

    private func restoreMinimizedWindowIfNeeded(_ entry: WindowState, controller: WMController) -> Bool {
        if entry.target.hostedMetadata != nil {
            return controller.hostedWindowManager.restoreFamilyIfMinimized(for: entry.token)
        }
        guard entry.observedState.isMinimized, let axRef = entry.axRef else { return true }
        guard unminimizeWindow(axRef) else { return false }
        controller.axEventHandler.updateWindowMinimizedState(false, token: entry.token)
        return true
    }
}
