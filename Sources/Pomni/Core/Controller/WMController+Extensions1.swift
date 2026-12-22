// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniIPC

struct WindowAdmission {
    let mode: TrackedWindowMode
    var geometry: WindowAdmissionGeometryEvidence?

    var readOnlyFrame: CGRect? {
        geometry?.isSizeSettable == false ? geometry?.frame : nil
    }
}

extension WMController {
    func shouldInheritTrackedParentWorkspace(for evaluation: WindowDecisionEvaluation) -> Bool {
        let facts = evaluation.facts
        guard let windowServer = facts.windowServer,
              windowServer.parentId != 0
        else {
            return false
        }

        let axFacts = facts.ax
        if axFacts.attributeFetchSucceeded {
            return AXWindowService.isSystemModalSurface(role: axFacts.role, subrole: axFacts.subrole)
        }

        if windowServer.hasDocumentTag {
            return false
        }

        return windowServer.hasModalTag || windowServer.hasTransientSurfaceEvidence
    }

    func allowsFloatingSpawnPlacement(
        for evaluation: WindowDecisionEvaluation,
        mode: TrackedWindowMode
    ) -> Bool {
        let ax = evaluation.facts.ax
        return mode == .floating
            && ax.attributeFetchSucceeded
            && AXWindowService.isFinderQuickLook(bundleId: ax.bundleId, role: ax.role, subrole: ax.subrole)
    }

    func trackedModeForLifecycle(
        decision: WindowDecision,
        existingEntry: WindowState?
    ) -> TrackedWindowMode? {
        if let trackedMode = decision.trackedMode {
            return trackedMode
        }
        if decision.disposition == .undecided {
            return existingEntry?.mode
        }
        return nil
    }

    func resolveWindowAdmission(
        evaluation: WindowDecisionEvaluation,
        axRef: AXWindowRef,
        requestedMode: TrackedWindowMode,
        existingMode: TrackedWindowMode? = nil
    ) -> WindowAdmission? {
        let requiresValidation = existingMode == nil || existingMode == .floating && requestedMode == .tiling
        guard requiresValidation else { return WindowAdmission(mode: requestedMode) }

        let sizeSettable: Bool? = if let geometry = evaluation.admissionGeometry {
            geometry.isSizeSettable
        } else if requestedMode == .tiling {
            AXWindowService.sizeSettable(axRef)
        } else {
            nil
        }
        if requestedMode == .tiling, sizeSettable == nil { return nil }

        let serverFrame = WindowAdmissionGeometryEvidence.usableAppKitFrame(
            fromWindowServer: evaluation.facts.windowServer?.frame
        )
        let frame: CGRect? = if let serverFrame {
            serverFrame
        } else if let geometry = evaluation.admissionGeometry {
            WindowAdmissionGeometryEvidence.usableFrame(geometry.frame)
        } else {
            WindowAdmissionGeometryEvidence.usableFrame(AXWindowService.framePreferFast(axRef))
                ?? WindowAdmissionGeometryEvidence.usableFrame(try? AXWindowService.frame(axRef))
        }
        guard let frame else { return nil }
        return WindowAdmission(
            mode: sizeSettable == false ? .floating : requestedMode,
            geometry: .init(isSizeSettable: sizeSettable, frame: frame)
        )
    }

    static func isMeaningfulAdmissionFrame(_ frame: CGRect) -> Bool {
        WindowAdmissionGeometryEvidence.usableFrame(frame) != nil
    }

    func trackedModePreservingAutomaticFallbackState(
        decision: WindowDecision,
        existingEntry: WindowState?,
        context: WindowRuleReevaluationContext
    ) -> TrackedWindowMode? {
        if context == .automatic,
           let existingEntry,
           decision.isUnprovenIndependentRootDecision
        {
            floatDemotionTracker.clearSample(for: existingEntry.token)
            return existingEntry.mode
        }

        guard let trackedMode = trackedModeForLifecycle(
            decision: decision,
            existingEntry: existingEntry
        ) else {
            return nil
        }

        guard context == .automatic,
              let existingEntry,
              decision.layoutDecisionKind == .fallbackLayout
        else {
            return trackedMode
        }

        if existingEntry.mode == .floating,
           trackedMode == .tiling,
           existingEntry.managedReplacementMetadata?.transientWindowServerEvidence == true
        {
            return .floating
        }

        if existingEntry.mode == .tiling,
           trackedMode == .floating
        {
            return floatDemotionTracker.mode(for: existingEntry.token, decision: decision)
        }

        floatDemotionTracker.clearSample(for: existingEntry.token)
        return trackedMode
    }
}

extension WMController {
    func invalidateOverviewDeferredActionsForServiceStop() {
        windowActionHandlerStorage?.invalidateOverviewDeferredActionsForServiceStop()
    }

    func setPreventSleepEnabled(_ enabled: Bool, manager: SleepPreventionManager = .shared) {
        guard enabled != manager.awake.indefinite else { return }
        manager.perform(enabled ? .on : .off)
    }

    func performKeepAwake(_ command: KeepAwakeCommand, manager: SleepPreventionManager = .shared) {
        manager.perform(command)
        if settings.preventSleepEnabled != manager.awake.indefinite {
            settings.preventSleepEnabled = manager.awake.indefinite
        }
    }

    @discardableResult
    func toggleHiddenBarPanel(
        on monitorId: Monitor.ID? = nil,
        attachment: PopupAttachment? = nil
    ) -> ExternalCommandResult {
        if hiddenBarController.isPanelVisible {
            hiddenBarController.dismissPanel()
            return .executed
        }
        guard settings.effectiveHiddenBarEnabled else { return .ignoredDisabled }
        guard hiddenBarController.isHidingAvailable,
              let placement = hiddenBarPanelPlacement(on: monitorId, attachment: attachment)
        else { return .noChange }
        statusBarController?.dismissPanel()
        hiddenBarController.togglePanel(placement: placement)
        return hiddenBarController.isPanelVisible ? .executed : .noChange
    }

    private func hiddenBarMonitor(on monitorId: Monitor.ID?) -> Monitor? {
        let monitors = workspaceManager.monitors
        return monitors.first(where: { $0.id == monitorId })
            ?? currentMouseLocation().monitorApproximation(in: monitors)
            ?? monitors.first(where: \.isMain) ?? monitors.first
    }

    private func hiddenBarPanelPlacement(
        on monitorId: Monitor.ID?,
        attachment: PopupAttachment?
    ) -> HiddenBarPanelPlacement? {
        guard let monitor = hiddenBarMonitor(on: monitorId) else { return nil }
        if let attachment {
            return HiddenBarPanelPlacement(attachment: attachment, visibleFrame: monitor.visibleFrame)
        }
        let resolved = settings.workspaceBar.resolved(for: monitor)
        if isWorkspaceBarVisible(on: monitor, resolved: resolved),
           let placement = workspaceBarManager.hiddenBarPanelPlacement(on: monitor.id)
        {
            return placement
        }
        return HiddenBarPanelPlacement(
            attachment: PopupAttachment(
                anchor: CGPoint(x: monitor.frame.midX, y: monitor.visibleFrame.maxY)
            ),
            visibleFrame: monitor.visibleFrame
        )
    }

    func updateHiddenBarSettings() {
        hiddenBarController.applySettings()
    }

    func hiddenBarSystemSettingsAllowance() -> [String: Bool] {
        hiddenBarController.systemSettingsAllowance()
    }

    func toggleSystemStats() -> ExternalCommandResult {
        if systemStatsPopupController.isVisible {
            systemStatsPopupController.dismiss()
            return .executed
        }
        guard settings.workspaceBar.enabled else { return .ignoredDisabled }
        let monitors = workspaceManager.monitors
        let target = SystemStatsPopupController.targetMonitor(
            pointer: NSEvent.mouseLocation.monitorApproximation(in: monitors),
            main: monitors.first(where: \.isMain),
            monitors: monitors
        ) { workspaceBarManager.statsAnchor(on: $0) != nil }
        guard let target else { return .noChange }
        toggleSystemStatsFromBar(on: target.id)
        return systemStatsPopupController.isVisible ? .executed : .noChange
    }

    func toggleSystemStatsFromBar(on monitorId: Monitor.ID) {
        guard let monitor = workspaceManager.monitors.first(where: { $0.id == monitorId }),
              let attachment = workspaceBarManager.popupAttachment(on: monitorId, forStats: true)
        else {
            return
        }
        systemStatsPopupController.toggle(
            attachment: attachment,
            monitorId: monitorId,
            screenVisibleFrame: monitor.visibleFrame
        )
    }

    func dismissSystemStatsPopup(anchoredTo monitorId: Monitor.ID) {
        systemStatsPopupController.dismissIfAnchored(to: monitorId)
    }

    func openSettings() {
        settingsWindowController.show(settings: settings, controller: self)
    }

    func toggleOverview() {
        windowActionHandler.toggleOverview()
    }

    func setOverviewEnabled(_ enabled: Bool) {
        if settings.overview.enabled != enabled {
            settings.overview.enabled = enabled
            guard settings.overview.enabled == enabled else { return }
        }
        if !enabled {
            windowActionHandlerStorage?.releaseOverviewController()
        }
        updateHotkeyBindings(settings.hotkeyBindings)
    }

    func handleOverviewHotkey(_ invocation: HotkeyInvocation) -> OverviewHotkeyDisposition {
        windowActionHandlerStorage?.handleOverviewHotkey(invocation) ?? .inactive
    }

    func updateOverviewSettings() {
        windowActionHandlerStorage?.updateOverviewSettings()
    }

    func isOverviewOpen() -> Bool {
        windowActionHandlerStorage?.isOverviewOpen() ?? false
    }
}

extension WMController {
    func configureInputRouting() {
        configureInputTapRecovery(hotkeys.tapRecovery)
        presentationShortcutCache.layoutObserver.observe { [weak self] in
            self?.presentationShortcutLayoutDidChange(KeyboardLayoutKeyCode.charactersByKeyCode())
        }
        axManager.isWindowParked = { [workspaceManager] windowId in
            workspaceManager.withEntry(forWindowId: windowId) { $0.hiddenState != nil } == true
        }
        axManager.onParkFrameApplyFailed = { [weak self] result in
            self?.layoutRefreshController.repairLayoutTransientPark(after: result)
        }
        intentLedger.seqProvider = { [eventIntake] in eventIntake.lastSeq }
        intentLedger.deadlineWheel = deadlineWheel
        focusPolicyEngine.intentLedger = intentLedger
        focusPolicyEngine.deadlineWheel = deadlineWheel
        hotkeys.isMouseButtonCaptured = { [weak self] button in
            self?.mouseEventHandler.tapInputs.capturedOtherMouseButton == button
        }
        hotkeys.onCommand = { [weak self] invocation in
            guard let self else { return }
            if !eventIntake.enqueue(.hotkeyInvocation(invocation)) {
                _ = CommandHandler.handleHotkeyInvocation(invocation, controller: self)
            }
        }
        settings.onDynamicHotkeysChanged = { [weak self] in
            guard let self else { return }
            updateHotkeyBindings(settings.hotkeyBindings)
        }
    }

    func configureMotionCallbacks() {
        settings.gestures.onWorkspaceSwipeEnabledChange = { [weak self] in
            self?.layoutRefreshController.workspaceSwipe.syncAvailability()
        }
        settings.onSlideWorkspaceSwitchesChanged = { [weak self] in
            self?.layoutRefreshController.workspaceSwipe.syncAvailability()
        }
        motionPolicy.onAnimationsEnabledChange = { [weak self] in
            guard let self else { return }
            layoutRefreshController.workspaceSwipe.syncAvailability()
        }
    }

    func configureSurfaceCallbacks() {
        tabRailManager.onDrag = { [weak self] drag in
            self?.mouseEventHandler.handleTabRailDrag(drag)
        }
        tabRailManager.acceptsDrags = { [weak self] info in
            guard let self else { return false }
            return isNiriStrip(info.workspaceId)
        }
        tabRailManager.onSelect = { [weak self] info, visualIndex, token in
            guard let self else { return }
            layoutRefreshController.selectTabInNiri(
                info: info,
                visualIndex: visualIndex,
                expectedToken: token
            )
        }
    }

    func configureWorldCallbacks() {
        workspaceManager.onHostedFamilyWorkspaceChanged = { [weak self] token, workspace in
            self?.retargetHostedChildFocus(afterMoving: token, to: workspace)
        }
        workspaceManager.onSessionStateChanged = { [weak self] surfaceScope in
            self?.handleSessionStateChanged(surfaceScope: surfaceScope)
        }
        workspaceManager.onRuntimeInvalidation = { [weak self] workspaceId, domains, surfaceScope in
            self?.handleRuntimeInvalidation(
                workspaceId: workspaceId,
                domains: domains,
                surfaceScope: surfaceScope
            )
        }
        workspaceManager.onWindowPresenceObserved = { [weak self] handle in
            self?.layoutRefreshController.recordWindowPresence(handle)
            self?.axEventHandler.probeUnresolvedNativeFocus(after: handle.token)
        }
        workspaceManager.onWindowRemoved = { [weak self] entry in
            self?.windowActionHandlerStorage?.handleOverviewWindowRemoved(entry)
            self?.layoutRefreshController.workspaceSwipe.windowRemoved(entry.token)
            PreviewCaptureCoordinator.shared.windowRemoved(entry.token)
        }
        workspaceManager.onDeferredWorkspaceMonitorMove = { [weak self] outcome in
            self?.layoutRefreshController.commitWorkspaceMonitorTransition(outcome)
        }
        workspaceManager.onAnimationMotionsWillBeRemoved = { [weak self] workspaceIds in
            guard let self else { return }
            for workspaceId in workspaceIds {
                self.niriLayoutHandler.terminateViewportGesture(
                    for: workspaceId,
                    disposition: .settleLiveOffset
                )
                let displayIds = self.niriLayoutHandler.scrollAnimationByDisplay.compactMap { displayId, registered in
                    registered == workspaceId ? displayId : nil
                }
                for displayId in displayIds {
                    self.layoutRefreshController.stopScrollAnimation(for: displayId)
                }
            }
        }
    }

    func configureFocusAndMenuCallbacks() {
        focusPolicyEngine.onLeaseChanged = { [weak self] lease in
            self?.workspaceManager.recordReconcileEvent(
                .focusLeaseChanged(
                    lease: lease,
                    source: .focusPolicy
                )
            )
        }
        self.hiddenBarController.onCursorWarp = { [weak self] point in
            self?.mouseWarpHandler.noteProgrammaticCursorMove(to: point)
        }
        hiddenBarController.configureMotion(motionPolicy)
        ownedWindowRegistry.onWindowWillClose = { [weak self] in
            self?.releaseStaleOwnedSurfaceFocus()
        }
    }

    func setHotkeyRecordingActive(_ active: Bool) {
        hotkeys.setCommandHotkeysSuspended(active)
        refreshHotkeyFailureSnapshots()
    }

    func presentSeparateSpacesAlert() {
        Task { @MainActor in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Enable “Displays have separate Spaces”"
            alert.informativeText = "Pomni requires the macOS setting “Displays have separate Spaces.” Turn it on in System Settings > Desktop & Dock > Mission Control, then log out and back in. Window management stays paused until it is enabled."
            alert.addButton(withTitle: "OK")
            _ = alert.runModal()
        }
    }

    func updateHotkeyBindings(
        _ bindings: [HotkeyBinding],
        force: Bool = false
    ) {
        if let mask = windowRuleEngine.shortcutYields.hyperMask, mask != settings.hyperKeyModifiers.carbonMask {
            reloadRuleShortcutYields()
        }
        let enabledBindings = bindings.filter {
            !$0.command.isPresentationLocal && settings.isCommandFeatureEnabled($0.command)
        }
        hotkeys.updateBindings(
            enabledBindings,
            force: force,
            preservingRegistrations: false
        )
        mouseEventHandler.syncTapFilterSnapshot()
        if presentationShortcutCache.updateBindings(settings.hotkeyBindings, effectiveBindings: enabledBindings) {
            refreshOpenPresentationShortcuts()
        }
        refreshHotkeyFailureSnapshots()
    }

    func presentationShortcuts() -> PresentationShortcuts {
        presentationShortcutCache.shortcuts
    }

    func presentationShortcutLayoutDidChange(_ layout: [UInt16: UInt16]) {
        guard presentationShortcutCache.updateLayout(layout) else { return }
        refreshOpenPresentationShortcuts()
    }

    private func refreshOpenPresentationShortcuts() {
        windowActionHandlerStorage?.refreshOverviewShortcutsIfActive()
    }
}

extension WMController {
    func performCrossDisplayDrop(_ drop: CrossDisplayDrop) {
        guard let plan = crossDisplayDropPlan(for: drop) else { return }
        performCrossDisplayDrop(plan)
    }

    @discardableResult
    func performCrossDisplayDrop(_ plan: CrossDisplayDropPlan) -> Bool {
        let drop = plan.drop
        let layoutStart = niriLayoutHandler.layoutChangeStartCoveringEveryNiriWorkspace(in: drop.sourceWorkspaceId)
        defer { niriLayoutHandler.recordLayoutChange(since: layoutStart) }
        let heldSelection = workspaceManager.selectedManagedToken.map(plan.unit.tokens.contains) == true
        workspaceManager.withBatchedCrossWorkspaceDrop(
            into: drop.workspaceId,
            niriWorkspaceIds: plan.niriWorkspaceIds
        ) { states in
            let arrivals = plan.unit.tokens
                .map { CrossWorkspaceDropAssignment(token: $0, workspaceId: drop.workspaceId) }
            switch plan.operation {
            case let .move(placement):
                applyCrossDisplayMove(plan, placement: placement, states: &states)
                return arrivals
            case let .swap(partner):
                applyCrossDisplaySwap(plan, partner: partner, states: &states)
                return arrivals + partner.tokens.map {
                    CrossWorkspaceDropAssignment(token: $0, workspaceId: drop.sourceWorkspaceId)
                }
            }
        }
        finishCrossDisplayDrop(plan, heldSelection: heldSelection)
        return true
    }

    func performLiveCrossDisplayDrop(_ plan: CrossDisplayDropPlan) -> Bool {
        if case .swap = plan.operation, plan.unit.isGroup { return false }
        var applied = false
        workspaceManager.withBatchedCrossWorkspaceDrop(
            into: plan.drop.workspaceId, niriWorkspaceIds: plan.niriWorkspaceIds
        ) { states in
            var assignments: [CrossWorkspaceDropAssignment] = []
            switch plan.operation {
            case let .move(placement):
                applyCrossDisplayMove(plan, placement: placement, states: &states)
            case let .swap(partner):
                applyCrossDisplaySwap(plan, partner: partner, states: &states)
                assignments = partner.tokens.map {
                    CrossWorkspaceDropAssignment(token: $0, workspaceId: plan.drop.sourceWorkspaceId)
                }
            }
            for token in plan.unit.tokens {
                guard niriEngine?.findNode(for: token, in: plan.drop.workspaceId) != nil else { return [] }
                assignments.append(CrossWorkspaceDropAssignment(token: token, workspaceId: plan.drop.workspaceId))
            }
            applied = true
            return assignments
        }
        guard applied else { return false }
        switch plan.operation {
        case .move:
            workspaceManager.recordLayoutOperation(
                .windowMovedToWorkspace(token: plan.unit.activeToken, to: plan.drop.workspaceId),
                in: plan.drop.sourceWorkspaceId, source: .mouse
            )
            workspaceManager.recordLayoutOperation(
                .windowInserted(token: plan.unit.activeToken),
                in: plan.drop.workspaceId,
                source: .mouse
            )
        case .swap:
            workspaceManager.recordLayoutOperation(.windowsSwapped, in: plan.drop.sourceWorkspaceId, source: .mouse)
            workspaceManager.recordLayoutOperation(.windowsSwapped, in: plan.drop.workspaceId, source: .mouse)
        }
        return true
    }

    private func applyCrossDisplayMove(
        _ plan: CrossDisplayDropPlan,
        placement: CrossDisplayDrop.Placement,
        states: inout [WorkspaceDescriptor.ID: ViewportState]
    ) {
        let drop = plan.drop
        guard let column = detachCrossDisplayUnit(plan, states: &states) else { return }
        var state = states[drop.workspaceId, default: niriViewportState(for: drop.workspaceId)]
        attachCrossDisplayColumn(column, placement: placement, plan: plan, state: &state)
        states[drop.workspaceId] = state
    }

    private func detachCrossDisplayUnit(
        _ plan: CrossDisplayDropPlan,
        states: inout [WorkspaceDescriptor.ID: ViewportState]
    ) -> NiriTransferredColumn? {
        let token = plan.unit.activeToken
        let source = plan.drop.sourceWorkspaceId
        guard let engine = niriEngine, let node = engine.findNode(for: token, in: source) else { return nil }
        if plan.unit.isGroup { return detachCrossDisplayNiriGroup(plan, node: node, states: &states) }
        let sizing = engine.detachWindowForTransfer(
            node,
            from: source,
            sourceState: &states[source, default: niriViewportState(for: source)]
        )
        return NiriTransferredColumn(windows: [node], activeIndex: 0, sizing: sizing)
    }

    private func detachCrossDisplayNiriGroup(
        _ plan: CrossDisplayDropPlan,
        node: NiriWindow,
        states: inout [WorkspaceDescriptor.ID: ViewportState]
    ) -> NiriTransferredColumn? {
        guard let engine = niriEngine,
              let column = engine.findColumn(containing: node, in: plan.drop.sourceWorkspaceId)
        else { return nil }
        return engine.detachColumnForTransfer(
            column, from: plan.drop.sourceWorkspaceId,
            sourceState: &states[
                plan.drop.sourceWorkspaceId,
                default: niriViewportState(for: plan.drop.sourceWorkspaceId)
            ]
        )
    }

    private func attachCrossDisplayColumn(
        _ column: NiriTransferredColumn,
        placement: CrossDisplayDrop.Placement,
        plan: CrossDisplayDropPlan,
        state: inout ViewportState
    ) {
        guard let engine = niriEngine else { return }
        let workspaceId = plan.drop.workspaceId
        for window in column.windows {
            window.constraints = plan.constraints[window.token] ?? .unconstrained
        }
        let window = column.activeWindow
        if case let .niriStack(target, after) = placement,
           column.windows.count == 1,
           let targetNode = engine.findNode(for: target, in: workspaceId)
        {
            engine.attachTransferredWindow(
                window,
                stackedWith: targetNode,
                after: after,
                in: workspaceId,
                state: &state
            )
        } else {
            let index: Int? = if case let .niriNewColumn(durableIndex) = placement { durableIndex } else { nil }
            engine.attachTransferredColumn(column, atDurableColumnIndex: index, in: workspaceId, state: &state)
        }
        prepareCrossDisplayNiriViewport(for: window, in: workspaceId, state: &state)
    }

    private func applyCrossDisplaySwap(
        _ plan: CrossDisplayDropPlan,
        partner: CrossDisplayDragUnit,
        states: inout [WorkspaceDescriptor.ID: ViewportState]
    ) {
        let source = plan.drop.sourceWorkspaceId
        let target = plan.drop.workspaceId
        var sourceState = states[source, default: niriViewportState(for: source)]
        var targetState = states[target, default: niriViewportState(for: target)]
        defer {
            states[source] = sourceState
            states[target] = targetState
        }

        guard let engine = niriEngine,
              let node = engine.findNode(for: plan.unit.activeToken, in: source),
              let partnerNode = engine.findNode(for: partner.activeToken, in: target)
        else { return }
        engine.swapWindowsAcrossWorkspaces(
            (node, source),
            (partnerNode, target),
            firstState: &sourceState,
            secondState: &targetState
        )
        node.constraints = plan.constraints[node.token] ?? .unconstrained
        partnerNode.constraints = plan.constraints[partnerNode.token] ?? .unconstrained
        prepareCrossDisplayNiriViewport(for: partnerNode, in: source, state: &sourceState)
        prepareCrossDisplayNiriViewport(for: node, in: target, state: &targetState)
    }

    private func prepareCrossDisplayNiriViewport(
        for node: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        guard let engine = niriEngine, let monitor = workspaceManager.monitor(for: workspaceId) else { return }
        state.selectedNodeId = node.id
        engine.activateWindow(node.id, in: workspaceId)
        if engine.singleWindowLayoutContext(in: workspaceId) != nil {
            niriLayoutHandler.resetViewportForSingleWindowFit(state: &state)
            return
        }
        let geometry = niriSizingGeometry(for: monitor)
        engine.ensureSelectionVisible(
            node: node,
            context: NiriInteractionContext(
                workspaceId: workspaceId,
                motion: motionPolicy.snapshot(),
                workingFrame: geometry.workingFrame,
                gaps: geometry.gaps,
                orientation: geometry.orientation
            ),
            state: &state
        )
    }

    private func finishCrossDisplayDrop(_ plan: CrossDisplayDropPlan, heldSelection: Bool) {
        let drop = plan.drop
        let source = drop.sourceWorkspaceId
        let target = drop.workspaceId
        let token = plan.unit.activeToken
        switch plan.operation {
        case .move:
            workspaceManager.recordLayoutOperation(
                .windowMovedToWorkspace(token: token, to: target), in: source, source: .mouse
            )
            workspaceManager.recordLayoutOperation(.windowInserted(token: token), in: target, source: .mouse)
            recoverSourceFocusAfterMove(
                in: source,
                preferredNodeId: niriViewportState(for: source).selectedNodeId
            )
        case let .swap(partner):
            workspaceManager.recordLayoutOperation(.windowsSwapped, in: source, source: .mouse)
            workspaceManager.recordLayoutOperation(.windowsSwapped, in: target, source: .mouse)
            recoverSourceFocusAfterMove(in: source, preferredToken: partner.activeToken)
        }
        workspaceNavigationHandler.applySessionPatch(workspaceId: target, rememberedFocusToken: token)
        guard let handle = workspaceManager.handle(for: token) else { return }
        let mutation = StructuralMutation(
            sourceWorkspaceId: source,
            destinationWorkspaceId: target,
            selectedHandle: handle,
            scrollWorkspaceId: target
        )
        let follows = heldSelection || settings.focus.followsWindowToMonitor
        workspaceNavigationHandler.finishWorkspaceMove(
            mutation,
            focusPolicy: follows ? .configured : .retainCurrent,
            focusOrigin: .pointerSelection
        )
        if mutation.scrollWorkspaceId != nil, let engine = niriEngine {
            niriLayoutHandler.startScrollAnimationIfNeeded(
                for: target,
                state: niriViewportState(for: target),
                engine: engine
            )
        }
    }

    func admittedNiriContainerSizing(for token: WindowToken) -> NiriContainerSizingState? {
        if let detached = workspaceManager.restoreIntent(for: token)?.detachedNiriContainerSizingState {
            return detached
        }
        return workspaceManager.admissionHints(for: token)?.initialNiriContainerPrimarySpan.flatMap { span in
            niriEngine?.initialContainerSizingState(for: CGFloat(span))
        }
    }

    private func niriViewportState(for workspaceId: WorkspaceDescriptor.ID) -> ViewportState {
        workspaceManager.niriViewportState(for: workspaceId)
    }
}

struct CrossDisplayDragUnit: Equatable {
    let tokens: [WindowToken]
    let activeIndex: Int

    var activeToken: WindowToken {
        tokens[activeIndex]
    }

    var isGroup: Bool {
        tokens.count > 1
    }
}

struct CrossDisplayDropPlan {
    enum Operation: Equatable {
        case move(CrossDisplayDrop.Placement)
        case swap(partner: CrossDisplayDragUnit)
    }

    let drop: CrossDisplayDrop
    let unit: CrossDisplayDragUnit
    let operation: Operation
    let constraints: [WindowToken: WindowSizeConstraints]

    var niriWorkspaceIds: [WorkspaceDescriptor.ID] {
        [drop.sourceWorkspaceId, drop.workspaceId]
    }
}

extension WMController {
    func crossDisplayDropPlan(
        for drop: CrossDisplayDrop,
        unit override: CrossDisplayDragUnit? = nil
    ) -> CrossDisplayDropPlan? {
        let manager = workspaceManager
        guard drop.sourceWorkspaceId != drop.workspaceId,
              isCrossDisplayTransferable(drop.sourceToken, in: drop.sourceWorkspaceId),
              let sourceMonitor = manager.monitor(for: drop.sourceWorkspaceId)
        else {
            return nil
        }
        let unit = override ?? crossDisplayDragUnit(for: drop.sourceToken, in: drop.sourceWorkspaceId)
        if case .some = override {
            guard unit.tokens.indices.contains(unit.activeIndex), unit.activeToken == drop.sourceToken,
                  liveCrossDisplayUnitIsCurrent(unit, in: drop.sourceWorkspaceId)
            else { return nil }
        }
        var constraints = niriConstraints(for: unit, entering: drop.workspaceId, on: drop.monitor)

        let operation: CrossDisplayDropPlan.Operation
        if case let .swap(target) = drop.placement {
            guard isCrossDisplayTransferable(target, in: drop.workspaceId) else { return nil }
            let partner = crossDisplayDragUnit(for: target, in: drop.workspaceId)
            constraints.merge(niriConstraints(for: partner, entering: drop.sourceWorkspaceId, on: sourceMonitor)) {
                $1
            }
            guard slotAccepts(unit, replacing: partner, in: drop.workspaceId, on: drop.monitor, constraints),
                  slotAccepts(partner, replacing: unit, in: drop.sourceWorkspaceId, on: sourceMonitor, constraints)
            else {
                return nil
            }
            operation = .swap(partner: partner)
        } else {
            operation = .move(validatedCrossDisplayPlacement(drop, unit: unit, constraints: constraints))
        }
        return CrossDisplayDropPlan(
            drop: drop,
            unit: unit,
            operation: operation,
            constraints: constraints
        )
    }

    private func liveCrossDisplayUnitIsCurrent(
        _ unit: CrossDisplayDragUnit,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        for token in unit.tokens where workspaceManager.workspace(for: token) != workspaceId { return false }
        guard unit.isGroup else { return true }
        guard let engine = niriEngine,
              let active = engine.findNode(for: unit.activeToken, in: workspaceId),
              let column = engine.findColumn(containing: active, in: workspaceId),
              column.windowNodes.count == unit.tokens.count
        else { return false }
        for token in unit.tokens where engine.findNode(for: token, in: workspaceId)?.parent !== column {
            return false
        }
        return true
    }

    func crossDisplayDragGroup(for _: WindowToken, in _: WorkspaceDescriptor.ID) -> Any? {
        nil
    }

    func crossDisplayDragUnit(for token: WindowToken, in _: WorkspaceDescriptor.ID) -> CrossDisplayDragUnit {
        CrossDisplayDragUnit(tokens: [token], activeIndex: 0)
    }

    private func isCrossDisplayTransferable(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let entry = workspaceManager.entry(for: token),
              entry.workspaceId == workspaceId,
              entry.mode == .tiling,
              !workspaceManager.isWindowSuppressedByMacOS(token),
              let engine = niriEngine, let node = engine.findNode(for: token, in: workspaceId)
        else {
            return false
        }
        return !node.isFullscreen && !engine.projectionExclusions(in: workspaceId).contains(token)
    }

    private func niriConstraints(
        for unit: CrossDisplayDragUnit,
        entering _: WorkspaceDescriptor.ID,
        on monitor: Monitor
    ) -> [WindowToken: WindowSizeConstraints] {
        Dictionary(uniqueKeysWithValues: unit.tokens.map { token in
            (token, layoutRefreshController.destinationConstraints(for: token, on: monitor))
        })
    }

    private func slotAccepts(
        _ incoming: CrossDisplayDragUnit,
        replacing partner: CrossDisplayDragUnit,
        in workspaceId: WorkspaceDescriptor.ID,
        on monitor: Monitor,
        _ constraints: [WindowToken: WindowSizeConstraints]
    ) -> Bool {
        guard let engine = niriEngine,
              let partnerNode = engine.findNode(for: partner.activeToken, in: workspaceId),
              let column = engine.findColumn(containing: partnerNode, in: workspaceId)
        else {
            return false
        }
        guard !incoming.isGroup else { return column.windowNodes.count == 1 }
        return engine.columnCanAcceptTransfer(
            column,
            adding: NiriWindow(token: incoming.activeToken),
            addingConstraints: constraints[incoming.activeToken],
            removing: partnerNode,
            in: workspaceId,
            geometry: niriSizingGeometry(for: monitor)
        )
    }

    private func validatedCrossDisplayPlacement(
        _ drop: CrossDisplayDrop,
        unit: CrossDisplayDragUnit,
        constraints: [WindowToken: WindowSizeConstraints]
    ) -> CrossDisplayDrop.Placement {
        let workspaceId = drop.workspaceId
        switch drop.placement {
        case let .niriStack(target, _):
            guard !unit.isGroup,
                  let engine = niriEngine,
                  let targetNode = engine.findNode(for: target, in: workspaceId),
                  !targetNode.isFullscreen,
                  let column = engine.findColumn(containing: targetNode, in: workspaceId),
                  engine.columnCanAcceptTransfer(
                      column,
                      adding: NiriWindow(token: unit.activeToken),
                      addingConstraints: constraints[unit.activeToken],
                      in: workspaceId,
                      geometry: niriSizingGeometry(for: drop.monitor)
                  )
            else {
                return .workspace
            }
            return drop.placement
        case .niriNewColumn,
             .swap,
             .workspace:
            return drop.placement
        }
    }

    func niriSizingGeometry(for monitor: Monitor) -> NiriSizingGeometry {
        NiriSizingGeometry(
            workingFrame: niriWorkingFrame(for: monitor),
            gaps: innerGap(for: monitor),
            orientation: settings.monitors.effectiveOrientation(for: monitor)
        )
    }
}

extension WMController {
    @discardableResult
    func placeFloatingWindow(_ handle: WindowHandle, frame: CGRect) -> Bool {
        guard workspaceManager.handle(for: handle.id) === handle,
              let entry = workspaceManager.entry(for: handle), entry.mode == .floating,
              entry.layoutReason == .standard,
              let monitor = workspaceManager.monitorForWorkspace(entry.workspaceId)
        else { return false }
        let targetFrame = FloatingFrameGeometry.clamped(frame, in: monitor.visibleFrame)
        withRuntimeFrameJobCancellationSuppressed {
            workspaceManager.updateFloatingGeometry(
                frame: targetFrame, for: entry.token, referenceMonitor: monitor, restoreToFloating: true
            )
        }
        guard !workspaceManager.isHiddenInCorner(entry.token),
              shouldApplyFloatingFrameImmediately(for: entry.workspaceId)
        else { return true }
        applyFloatingWindowFrame(targetFrame, to: entry)
        return true
    }

    private func applyFloatingWindowFrame(_ frame: CGRect, to entry: WindowState) {
        guard let axRef = entry.axRef else {
            _ = hostedWindowManager.setFloatingFrame(frame, for: entry.token)
            return
        }
        axManager.forceApplyNextFrame(for: entry.windowId)
        axManager.applyFramesParallel([
            .init(pid: entry.pid, window: axRef, frame: frame)
        ])
    }

    func liveFrame(for entry: WindowState) -> CGRect? {
        guard let axRef = entry.axRef else { return hostedWindowManager.frame(for: entry.token) }
        return AXWindowService.framePreferFast(axRef)
            ?? axManager.lastAppliedFrame(for: entry.windowId)
            ?? (try? AXWindowService.frame(axRef))
    }

    func floatingPlacementMonitor(
        for entry: WindowState,
        preferredMonitor: Monitor? = nil,
        frame: CGRect? = nil
    ) -> Monitor? {
        if let preferredMonitor {
            return preferredMonitor
        }
        if let interactionMonitor = monitorForInteraction() {
            return interactionMonitor
        }
        if let workspaceMonitor = workspaceManager.monitor(for: entry.workspaceId) {
            return workspaceMonitor
        }
        if let frame,
           let approximatedMonitor = frame.center.monitorApproximation(in: workspaceManager.monitors)
        {
            return approximatedMonitor
        }
        return workspaceManager.monitors.first
    }

    private func initialFloatingFrame(
        for entry: WindowState,
        preferredMonitor: Monitor?,
        sourceFrame: CGRect? = nil,
        allowLiveFrameFallback: Bool = true
    ) -> CGRect? {
        guard let frame = sourceFrame ?? (allowLiveFrameFallback ? liveFrame(for: entry) : nil) else { return nil }
        let offsetFrame = frame.offsetBy(dx: 50, dy: 50)
        guard let monitor = floatingPlacementMonitor(
            for: entry,
            preferredMonitor: preferredMonitor,
            frame: frame
        ) else {
            return offsetFrame
        }
        let workingFrame = layoutFrames(for: monitor, scale: backingScaleFactor(for: monitor)).workingFrame
        var placed = FloatingFrameGeometry.clamped(offsetFrame, in: workingFrame)
        placed.origin.y = min(placed.origin.y, workingFrame.maxY - placed.height)
        return placed
    }

    private func shouldApplyFloatingFrameImmediately(
        for workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let monitor = workspaceManager.monitor(for: workspaceId) else { return false }
        return workspaceManager.activeWorkspace(on: monitor.id)?.id == workspaceId
    }

    func seedFloatingGeometryIfNeeded(
        for token: WindowToken,
        preferredMonitor: Monitor? = nil,
        observedFrame: CGRect? = nil,
        allowLiveFrameFallback: Bool = true
    ) {
        guard workspaceManager.floatingState(for: token) == nil,
              let entry = workspaceManager.entry(for: token),
              let frame = observedFrame ?? (allowLiveFrameFallback ? liveFrame(for: entry) : nil)
        else {
            return
        }

        let referenceMonitor = floatingPlacementMonitor(
            for: entry,
            preferredMonitor: preferredMonitor,
            frame: frame
        )
        workspaceManager.updateFloatingGeometry(
            frame: frame,
            for: token,
            referenceMonitor: referenceMonitor,
            restoreToFloating: true
        )
    }

    @discardableResult
    func captureVisibleFloatingGeometry(
        for token: WindowToken,
        preferredMonitor: Monitor? = nil
    ) -> CGRect? {
        guard !workspaceManager.isHiddenInCorner(token),
              let entry = workspaceManager.entry(for: token),
              let frame = liveFrame(for: entry)
        else {
            return nil
        }

        let referenceMonitor = floatingPlacementMonitor(
            for: entry,
            preferredMonitor: preferredMonitor,
            frame: frame
        )
        workspaceManager.updateFloatingGeometry(
            frame: frame,
            for: token,
            referenceMonitor: referenceMonitor,
            restoreToFloating: true
        )
        return frame
    }

    @discardableResult
    func transitionWindowMode(
        for token: WindowToken,
        to targetMode: TrackedWindowMode,
        preferredMonitor: Monitor? = nil,
        applyFloatingFrame: Bool? = nil,
        observedFrame: CGRect? = nil,
        allowLiveFrameFallback: Bool = true
    ) -> Bool {
        guard let entry = workspaceManager.entry(for: token) else { return false }
        guard entry.target.hostedMetadata?.role.parent == nil else { return false }
        let currentMode = entry.mode
        guard currentMode != targetMode else { return false }

        let currentFrame = observedFrame ?? (allowLiveFrameFallback ? liveFrame(for: entry) : nil)
        let referenceMonitor = floatingPlacementMonitor(
            for: entry,
            preferredMonitor: preferredMonitor,
            frame: currentFrame
        )

        switch (currentMode, targetMode) {
        case (.tiling, .floating):
            return promoteWindowToFloating(
                entry,
                currentFrame: currentFrame,
                referenceMonitor: referenceMonitor,
                allowLiveFrameFallback: allowLiveFrameFallback,
                applyFloatingFrame: applyFloatingFrame
            )
        case (.floating, .tiling):
            return restoreWindowToTiling(entry, currentFrame: currentFrame, referenceMonitor: referenceMonitor)
        case (.tiling, .tiling),
             (.floating, .floating):
            return false
        }
    }

    private func promoteWindowToFloating(
        _ entry: WindowState,
        currentFrame: CGRect?,
        referenceMonitor: Monitor?,
        allowLiveFrameFallback: Bool,
        applyFloatingFrame: Bool?
    ) -> Bool {
        let token = entry.token
        let targetFrame = initialFloatingFrame(
            for: entry,
            preferredMonitor: referenceMonitor,
            sourceFrame: currentFrame,
            allowLiveFrameFallback: allowLiveFrameFallback
        )
        _ = workspaceManager.setWindowMode(.floating, for: token)
        mouseEventHandler.discardNativeTitleBarDrag(for: token)
        if let targetFrame {
            workspaceManager.updateFloatingGeometry(
                frame: targetFrame,
                for: token,
                referenceMonitor: referenceMonitor,
                restoreToFloating: true
            )
            let isActive = shouldApplyFloatingFrameImmediately(for: entry.workspaceId)
            guard applyFloatingFrame ?? isActive else { return true }
            if let hidden = entry.hiddenState, hidden.offscreenSide != nil {
                guard isActive, let referenceMonitor, entry.layoutReason == .standard,
                      !workspaceManager.isWindowSuppressedByMacOS(entry) else { return true }
                _ = layoutRefreshController.executeHiddenReveal(
                    entry, monitor: referenceMonitor, hiddenState: hidden
                )
            } else {
                applyFloatingWindowFrame(targetFrame, to: entry)
            }
        }
        return true
    }

    private func restoreWindowToTiling(
        _ entry: WindowState,
        currentFrame: CGRect?,
        referenceMonitor: Monitor?
    ) -> Bool {
        let token = entry.token
        if let currentFrame, isNiriStrip(entry.workspaceId) {
            niriEngine?.noteStripGlide(for: token, from: currentFrame)
        }
        if let currentFrame {
            workspaceManager.updateFloatingGeometry(
                frame: currentFrame,
                for: token,
                referenceMonitor: referenceMonitor,
                restoreToFloating: true
            )
        } else if var floatingState = workspaceManager.floatingState(for: token) {
            floatingState.restoreToFloating = true
            workspaceManager.setFloatingState(floatingState, for: token)
        }
        _ = workspaceManager.setWindowMode(.tiling, for: token)
        return true
    }
}
