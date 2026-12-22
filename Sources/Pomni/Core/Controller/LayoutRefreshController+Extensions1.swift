// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Dispatch
import Foundation
import QuartzCore

extension LayoutRefreshController {
    func applyAnimationDirectives(
        _ directives: [AnimationDirective],
        workspaceId: WorkspaceDescriptor.ID,
        focusSeqAccepted: Bool,
        suppressWindowActivation: Bool,
        controller: WMController
    ) {
        for directive in directives {
            switch directive {
            case .none:
                continue
            case let .startNiriScroll(workspaceId):
                startScrollAnimation(for: workspaceId)
            case let .activateWindow(token):
                guard !suppressWindowActivation,
                      !controller.shouldSuppressManagedFocusRecovery,
                      !controller.workspaceManager.hasPendingNativeFullscreenTransition(in: workspaceId),
                      focusSeqAccepted
                else { continue }
                if controller.workspaceManager.nativeManagedFocusToken == token,
                   controller.workspaceManager.pendingFocusedToken == nil,
                   controller.intentLedger.activeManagedRequest == nil
                {
                    continue
                }
                controller.focusWindow(token)
            }
        }
    }

    func cancelActiveAnimations(for workspaceId: WorkspaceDescriptor.ID) {
        niriHandler.cancelActiveAnimations(for: workspaceId)
    }
}

extension LayoutRefreshController {
    struct CarriedWindowDrawStamp: Equatable {
        let workspaceId: WorkspaceDescriptor.ID
        let worldSeq: UInt64
        let displayId: CGDirectDisplayID
        let workingFrame: CGRect
    }

    func renderCarriedWindow(
        _ token: WindowToken, frame: CGRect, engine: NiriLayoutEngine, monitor: Monitor, context: NiriInteractionContext
    ) {
        guard let controller else { return }
        let workspaceId = context.workspaceId
        let manager = controller.workspaceManager
        let state = manager.niriViewportState(for: workspaceId)
        func drawOwner() -> CarriedWindowRefresh {
            carriedWindowDrawOwner(
                for: token, in: (workspaceId, monitor.id), state: state, engine: engine, controller: controller
            )
        }
        let owner = drawOwner()
        if owner == .ownsFrame {
            carriedWindowDrawStamp = nil
            return
        }

        let stamp = CarriedWindowDrawStamp(
            workspaceId: workspaceId, worldSeq: manager.worldSeq,
            displayId: monitor.displayId, workingFrame: context.workingFrame
        )
        let idle = owner == .idle
        if idle, carriedWindowDrawStamp == stamp {
            let change = niriHandler.settledFrameChange(
                token: token, frame: frame, node: engine.states[workspaceId]?.nodesByToken[token],
                workspace: (workspaceId, engine),
                horizontalEdge: context.orientation == .horizontal ? (monitor.frame, state) : nil
            )
            applyCarriedWindowFrame(
                change,
                in: workspaceId,
                controller: controller
            )
            return
        }

        carriedWindowDrawStamp = nil
        let applied = niriHandler.applyFramesOnDemand(
            wsId: workspaceId, state: state, engine: engine, monitor: monitor, isInteractiveMove: true,
            requiringSettledFrameFor: idle ? token : nil
        )
        if applied, idle, stamp.worldSeq == manager.worldSeq, drawOwner() == .idle {
            carriedWindowDrawStamp = stamp
        }
    }

    fileprivate enum CarriedWindowRefresh {
        case idle, otherWork, ownsFrame
    }

    private func carriedWindowRefresh(
        for workspaceId: WorkspaceDescriptor.ID, on monitorId: Monitor.ID, manager: WorkspaceManager
    ) -> CarriedWindowRefresh {
        let queued = layoutState.pendingRefresh?.carriedWindowRefresh(for: workspaceId, on: monitorId, manager: manager)
            ?? .idle
        guard queued != .ownsFrame, !layoutState.didExecuteEffectPlan else { return queued }
        let active = layoutState.activeRefresh?.carriedWindowRefresh(for: workspaceId, on: monitorId, manager: manager)
            ?? .idle
        return active == .idle ? queued : active
    }

    private func carriedWindowDrawOwner(
        for token: WindowToken, in workspace: (id: WorkspaceDescriptor.ID, monitor: Monitor.ID),
        state: ViewportState, engine: NiriLayoutEngine, controller: WMController
    ) -> CarriedWindowRefresh {
        let workspaceId = workspace.id
        let manager = controller.workspaceManager
        let refresh = carriedWindowRefresh(for: workspaceId, on: workspace.monitor, manager: manager)
        if niriHandler.hasScrollAnimation(for: workspaceId) { return .ownsFrame }
        guard refresh == .idle else { return refresh }
        let ax = controller.axManager
        func isInWorkspace(_ windowId: Int) -> Bool {
            manager.withEntry(forWindowId: windowId) { $0.workspaceId == workspaceId } == true
        }
        if ax.pendingParkWindowIds.contains(where: isInWorkspace)
            || ax.frameLedger.forceApplyWindowIds.contains(where: { $0 != token.windowId && isInWorkspace($0) })
            || nativeFullscreenRestoredFrameApplyTokens.contains(where: { manager.workspace(for: $0) == workspaceId })
            || hasPendingNiriAnimationWork(
                state: state, driver: manager.animationDriver, engine: engine, workspaceId: workspaceId
            )
        {
            return .otherWork
        }
        return .idle
    }

    private func applyCarriedWindowFrame(
        _ change: LayoutFrameChange, in workspaceId: WorkspaceDescriptor.ID, controller: WMController
    ) {
        controller.withRuntimeFrameJobCancellationSuppressed {
            let enforced = controller.axManager.enforcedSizeFrameChange(change)
            let prepared = diffExecutor.prepareFrameOnlyUpdates([enforced], controller: controller)
            LayoutDiffExecutor.applyFrameUpdates(prepared.frameUpdates, isAnimationTick: false, controller: controller)
            if !controller.hostedWindowManager.windows.isEmpty {
                controller.hostedWindowManager.reconcileAttachedGeometry(in: workspaceId)
            }
        }
        niriHandler.scheduleOverflowCheck()
        controller.surfaceReconciler.noteLayoutEdgeChanged(refreshBadges: false)
    }
}

extension LayoutRefreshController.ScheduledRefresh {
    @MainActor fileprivate func carriedWindowRefresh(
        for workspaceId: WorkspaceDescriptor.ID, on monitorId: Monitor.ID, manager: WorkspaceManager
    ) -> LayoutRefreshController.CarriedWindowRefresh {
        guard affectedWorkspaceIds.contains(workspaceId) || additionalAffectedWorkspaceIds.contains(workspaceId)
            || (affectedWorkspaceIds.isEmpty && manager.activeWorkspaceOrFirst(on: monitorId)?.id == workspaceId)
        else { return .idle }
        switch kind {
        case .immediateRelayout,
             .relayout: return .ownsFrame
        default: return .otherWork
        }
    }
}

extension LayoutRefreshController {
    func startWindowCloseAnimation(entry: WindowState, monitor: Monitor) {
        guard controller?.motionPolicy.animationsEnabled != false else { return }
        guard let controller, let axRef = entry.axRef else { return }
        guard !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token) else { return }
        guard let frame = fastFrame(for: entry.token, axRef: entry.axRef) else { return }

        let displacement = CGPoint(x: 0, y: -12)
        let animation = SpringAnimation(
            from: 0,
            to: 1,
            startTime: CACurrentMediaTime(),
            config: controller.motionPolicy.snapshot().scaled(.balanced.with(epsilon: 0.01, velocityEpsilon: 0.1)),
            displayRefreshRate: layoutState.refreshRateByDisplay[monitor.displayId] ?? 60.0
        )

        var animations = layoutState.closingAnimationsByDisplay[monitor.displayId] ?? [:]
        guard animations[entry.windowId] == nil else { return }
        animations[entry.windowId] = LayoutRefreshState.ClosingAnimation(
            pid: entry.pid,
            windowId: entry.windowId,
            axRef: axRef,
            fromFrame: frame,
            displacement: displacement,
            animation: animation
        )
        _ = closingAnimationId(for: animation)
        layoutState.closingAnimationsByDisplay[monitor.displayId] = animations

        guard let displayLink = getOrCreateDisplayLink(for: monitor.displayId) else {
            rollbackClosingAnimationRegistration(windowId: entry.windowId, displayId: monitor.displayId)
            return
        }
        displayLink.add(to: .main, forMode: .common)
    }

    private func rollbackClosingAnimationRegistration(windowId: Int, displayId: CGDirectDisplayID) {
        var animations = layoutState.closingAnimationsByDisplay[displayId] ?? [:]
        if let animation = animations.removeValue(forKey: windowId) {
            forgetClosingAnimation(animation)
        }
        if animations.isEmpty {
            layoutState.closingAnimationsByDisplay.removeValue(forKey: displayId)
        } else {
            layoutState.closingAnimationsByDisplay[displayId] = animations
        }
    }

    private func closingAnimationId(for animation: SpringAnimation) -> UUID {
        let objectId = ObjectIdentifier(animation)
        if let animationId = closingAnimationIdsByObjectId[objectId] {
            return animationId
        }
        let animationId = UUID()
        closingAnimationIdsByObjectId[objectId] = animationId
        return animationId
    }

    func forgetClosingAnimation(_ animation: LayoutRefreshState.ClosingAnimation) {
        guard let animationId = closingAnimationIdsByObjectId.removeValue(
            forKey: ObjectIdentifier(animation.animation)
        ) else {
            return
        }
        lastSubmittedClosingFramesByAnimationId.removeValue(forKey: animationId)
    }

    func tickClosingAnimations(targetTime: CFTimeInterval, displayId: CGDirectDisplayID) {
        guard var animations = layoutState.closingAnimationsByDisplay.removeValue(forKey: displayId),
              !animations.isEmpty
        else {
            return
        }

        var completedWindowIds: [Int] = []
        completedWindowIds.reserveCapacity(animations.count)
        var targets: [AXClosingFrameTarget] = []
        targets.reserveCapacity(animations.count)

        for (windowId, animation) in animations {
            if controller?.workspaceManager.isWindowSuppressedByMacOS(WindowToken(
                pid: animation.pid,
                windowId: windowId
            )) == true {
                completedWindowIds.append(windowId)
                continue
            }
            let frame = animation.currentFrame(at: targetTime)
            let animationId = closingAnimationId(for: animation.animation)
            targets.append(
                AXClosingFrameTarget(
                    animationId: animationId,
                    pid: animation.pid,
                    expectedWindow: animation.axRef,
                    frame: frame,
                    currentFrameHint: lastSubmittedClosingFramesByAnimationId[animationId]
                        ?? animation.fromFrame
                )
            )
            lastSubmittedClosingFramesByAnimationId[animationId] = frame
            if animation.isComplete(at: targetTime) {
                completedWindowIds.append(windowId)
            }
        }

        controller?.axManager.applyClosingFrames(targets)

        for windowId in completedWindowIds {
            if let animation = animations.removeValue(forKey: windowId) {
                forgetClosingAnimation(animation)
            }
        }

        if animations.isEmpty {
            stopDisplayLinkIfIdle(for: displayId)
        } else {
            layoutState.closingAnimationsByDisplay[displayId] = animations
        }
    }
}

extension LayoutRefreshController {
    enum DisplayLinkStopReason {
        case idle
        case noWork
        case monitorDisconnect
        case reset
    }

    func setup() {
        detectRefreshRates()
        layoutState.screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleScreenParametersChanged()
            }
        }
    }

    func getOrCreateDisplayLink(for displayId: CGDirectDisplayID) -> CADisplayLink? {
        if let existing = layoutState.displayLinksByDisplay[displayId] {
            return existing
        }
        if displayLinkCreationAllowedForTests?(displayId) == false {
            return nil
        }

        guard let screen = NSScreen.screens.first(where: { $0.displayId == displayId }) else {
            return nil
        }
        let link = screen.displayLink(target: self, selector: #selector(displayLinkFired(_:)))
        layoutState.displayLinksByDisplay[displayId] = link
        if var counters = performanceCounters {
            counters.displayLinksCreated &+= 1
            counters.activeDisplayLinks = layoutState.displayLinksByDisplay.count
            counters.activeDisplayLinkHighWater = max(
                counters.activeDisplayLinkHighWater,
                counters.activeDisplayLinks
            )
            performanceCounters = counters
        }
        return link
    }

    private func handleScreenParametersChanged() {
        workspaceSwipe.cancelAll(reason: "display-change")
        detectRefreshRates()
        controller?.syncMonitorsToNiriEngine()
        controller?.surfaceReconciler.noteWorldChanged()
        screenParametersHandledForTests?()
    }

    func cleanupForMonitorDisconnect(displayId: CGDirectDisplayID, migrateAnimations: Bool) {
        if controller?.mouseEventHandler.state.modifierMouseResize?.monitorId.displayId == displayId {
            controller?.mouseEventHandler.cancelModifierMouseResize(settles: false)
        }
        workspaceSwipe.cancelFlights(onDisplay: displayId, reason: "display-disconnected")
        if let workspaceId = niriHandler.scrollAnimationByDisplay[displayId] {
            niriHandler.terminateViewportGesture(
                for: workspaceId,
                disposition: .settleLiveOffset
            )
        }
        invalidateDisplayLink(for: displayId, reason: .monitorDisconnect)

        if let animations = layoutState.closingAnimationsByDisplay.removeValue(forKey: displayId) {
            for animation in animations.values {
                forgetClosingAnimation(animation)
            }
        }

        if migrateAnimations {
            if let workspaceId = niriHandler.scrollAnimationByDisplay.removeValue(forKey: displayId) {
                startScrollAnimation(for: workspaceId)
            }
        } else if let workspaceId = niriHandler.scrollAnimationByDisplay.removeValue(forKey: displayId) {
            niriHandler.cancelAnimationMotion(for: workspaceId)
        }
    }

    private func detectRefreshRates() {
        layoutState.refreshRateByDisplay.removeAll()
        var backingScales: [CGDirectDisplayID: CGFloat] = [:]
        for screen in NSScreen.screens {
            guard let displayId = screen.displayId else { continue }
            layoutState.refreshRateByDisplay[displayId] = Monitor.refreshRate(for: displayId)
            backingScales[displayId] = screen.backingScaleFactor
        }
        layoutState.backingScaleByDisplay = backingScales
    }

    @objc private func displayLinkFired(_ displayLink: CADisplayLink) {
        guard let displayId = activeDisplayId(for: displayLink) else { return }
        _ = layoutState.lastTickTimestampByDisplay.updateValue(displayLink.timestamp, forKey: displayId)
        _ = applyDisplayAnimationTick(displayLink, displayId: displayId, traceActive: false)
        stopDisplayLinkIfIdle(for: displayId)
    }

    func frameAnimationDisplay(
        on displayId: CGDirectDisplayID,
        in workspaceId: WorkspaceDescriptor.ID?,
        isAnimationTick: Bool
    ) -> CGDirectDisplayID? {
        guard layoutState.displayLinksByDisplay.index(forKey: displayId) != nil else { return nil }
        if isAnimationTick { return displayId }
        guard let workspaceId, niriHandler.scrollAnimationByDisplay[displayId] == workspaceId,
              controller?.workspaceManager.animationDriver.hasMotion(in: workspaceId) == true
        else { return nil }
        return displayId
    }

    func startScrollAnimation(for workspaceId: WorkspaceDescriptor.ID, forGesture: Bool = false) {
        guard forGesture || controller?.motionPolicy.animationsEnabled != false else { return }
        guard let controller else { return }
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId),
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == workspaceId
        else {
            niriHandler.cancelActiveAnimations(for: workspaceId)
            return
        }
        let targetDisplayId = monitor.displayId

        let registrationChanged = niriHandler.registerScrollAnimation(workspaceId, on: targetDisplayId)
        if displayLinkActivationForTests?(targetDisplayId) == true {
            return
        }
        if !registrationChanged, layoutState.displayLinksByDisplay[targetDisplayId] != nil {
            return
        }
        guard let displayLink = getOrCreateDisplayLink(for: targetDisplayId) else {
            niriHandler.cancelAnimationMotion(for: workspaceId, gestureDisposition: .settleLiveOffset)
            niriHandler.scrollAnimationByDisplay.removeValue(forKey: targetDisplayId)
            return
        }
        displayLink.add(to: .main, forMode: .common)
    }

    func stopScrollAnimation(for displayId: CGDirectDisplayID) {
        if let workspaceId = niriHandler.scrollAnimationByDisplay[displayId] {
            niriHandler.terminateViewportGesture(
                for: workspaceId,
                disposition: .settleLiveOffset
            )
            controller?.mouseEventHandler.finishInterruptedLiveStackDrop(in: workspaceId, whileSettling: true)
        }
        niriHandler.scrollAnimationByDisplay.removeValue(forKey: displayId)
        stopDisplayLinkIfIdle(for: displayId)
    }

    func cancelFrameAnimations(forPID pid: pid_t) {
        let displayIds = Array(layoutState.closingAnimationsByDisplay.keys)
        for displayId in displayIds {
            guard var animations = layoutState.closingAnimationsByDisplay.removeValue(forKey: displayId)
            else { continue }
            let removedWindowIds = animations.compactMap { windowId, animation in
                animation.pid == pid ? windowId : nil
            }
            for windowId in removedWindowIds {
                if let animation = animations.removeValue(forKey: windowId) {
                    forgetClosingAnimation(animation)
                }
            }
            if animations.isEmpty {
                layoutState.closingAnimationsByDisplay.removeValue(forKey: displayId)
                stopDisplayLinkIfIdle(for: displayId)
            } else {
                layoutState.closingAnimationsByDisplay[displayId] = animations
            }
        }
    }

    func resetDisplayLinkAndAnimationState() {
        if layoutState.modifierResizeDisplayId != nil {
            controller?.mouseEventHandler.cancelModifierMouseResize(settles: false)
        }
        let niriWorkspaceIds = Set(niriHandler.scrollAnimationByDisplay.values)
        for workspaceId in niriWorkspaceIds {
            niriHandler.cancelAnimationMotion(
                for: workspaceId,
                gestureDisposition: .settleLiveOffsetWithoutRelayout
            )
        }
        for displayId in Array(layoutState.displayLinksByDisplay.keys) {
            invalidateDisplayLink(for: displayId, reason: .reset)
        }
        niriHandler.scrollAnimationByDisplay.removeAll()
        layoutState.closingAnimationsByDisplay.removeAll()
        closingAnimationIdsByObjectId.removeAll(keepingCapacity: true)
        lastSubmittedClosingFramesByAnimationId.removeAll(keepingCapacity: true)
    }

    func stopDisplayLinkIfIdle(
        for displayId: CGDirectDisplayID,
        reason: DisplayLinkStopReason = .idle
    ) {
        if layoutState.modifierResizeDisplayId != displayId,
           niriHandler.scrollAnimationByDisplay[displayId] == nil,
           !workspaceSwipe.hasDisplayWork(displayId),
           layoutState.closingAnimationsByDisplay[displayId].map({ $0.isEmpty }) ?? true
        {
            invalidateDisplayLink(for: displayId, reason: reason)
            scheduleTrailingParkAudits(displayId: displayId)
        }
    }

    private func invalidateDisplayLink(
        for displayId: CGDirectDisplayID,
        reason: DisplayLinkStopReason
    ) {
        guard let link = layoutState.displayLinksByDisplay.removeValue(forKey: displayId) else { return }
        link.invalidate()
        for context in AppAXContextRegistry.contexts.values {
            context.endAnimation(on: displayId)
        }
        layoutState.lastTickTimestampByDisplay.removeValue(forKey: displayId)
        performanceCounters?.displayLinksInvalidated &+= 1
        performanceCounters?.activeDisplayLinks = layoutState.displayLinksByDisplay.count
        switch reason {
        case .idle:
            performanceCounters?.displayLinkIdleStops &+= 1
        case .noWork:
            performanceCounters?.displayLinkNoWorkStops &+= 1
        case .monitorDisconnect:
            performanceCounters?.displayLinkMonitorDisconnectStops &+= 1
        case .reset:
            performanceCounters?.displayLinkResetStops &+= 1
        }
    }

    private func hasDisplayLinkWork(for displayId: CGDirectDisplayID) -> Bool {
        layoutState.modifierResizeDisplayId == displayId || hasDisplayAnimationWork(for: displayId)
    }

    private func hasDisplayAnimationWork(for displayId: CGDirectDisplayID) -> Bool {
        workspaceSwipe.hasDisplayWork(displayId)
            || niriHandler.scrollAnimationByDisplay[displayId] != nil
            || !(layoutState.closingAnimationsByDisplay[displayId]?.isEmpty ?? true)
    }

    func startModifierResizeDisplayLink(on displayId: CGDirectDisplayID) -> Bool {
        if displayLinkActivationForTests?(displayId) == true || layoutState.displayLinksByDisplay[displayId] != nil {
            layoutState.modifierResizeDisplayId = displayId
            return true
        }
        guard let displayLink = getOrCreateDisplayLink(for: displayId) else { return false }
        layoutState.modifierResizeDisplayId = displayId
        displayLink.add(to: .main, forMode: .common)
        return true
    }

    func stopModifierResizeDisplayLink(on displayId: CGDirectDisplayID) {
        guard layoutState.modifierResizeDisplayId == displayId else { return }
        layoutState.modifierResizeDisplayId = nil
        stopDisplayLinkIfIdle(for: displayId)
    }

    private func scheduleTrailingParkAudits(displayId: CGDirectDisplayID) {}

    private struct DisplayAnimationPhaseTiming {
        let scrollEndTime: CFTimeInterval
        let closingEndTime: CFTimeInterval
        let surfaceEndTime: CFTimeInterval
    }

    private func applyDisplayAnimationTick(
        _ displayLink: CADisplayLink,
        displayId: CGDirectDisplayID,
        traceActive: Bool
    ) -> DisplayAnimationPhaseTiming {
        var scrollEndTime: CFTimeInterval = 0
        var closingEndTime: CFTimeInterval = 0
        var surfaceEndTime: CFTimeInterval = 0

        if layoutState.modifierResizeDisplayId == displayId {
            controller?.mouseEventHandler.tickModifierMouseResize(on: displayId)
            if !hasDisplayAnimationWork(for: displayId) {
                let endTime = traceActive ? CACurrentMediaTime() : 0
                return DisplayAnimationPhaseTiming(
                    scrollEndTime: endTime, closingEndTime: endTime, surfaceEndTime: endTime
                )
            }
        }

        SkyLight.shared.withTransactionScope {
            workspaceSwipe.tick(displayId: displayId, timestamp: displayLink.targetTimestamp)
            _ = niriHandler.tickScrollAnimation(targetTime: displayLink.targetTimestamp, displayId: displayId)
            scrollEndTime = traceActive ? CACurrentMediaTime() : 0
            tickClosingAnimations(targetTime: displayLink.targetTimestamp, displayId: displayId)
            closingEndTime = traceActive ? CACurrentMediaTime() : 0
            surfaceEndTime = traceActive ? CACurrentMediaTime() : 0
        }
        return DisplayAnimationPhaseTiming(
            scrollEndTime: scrollEndTime,
            closingEndTime: closingEndTime,
            surfaceEndTime: surfaceEndTime
        )
    }

    private func activeDisplayId(for displayLink: CADisplayLink) -> CGDirectDisplayID? {
        guard let displayId = layoutState.displayLinksByDisplay.first(where: { $0.value === displayLink })?.key
        else { return nil }
        performanceCounters?.displayLinkCallbacks &+= 1
        guard hasDisplayLinkWork(for: displayId) else {
            performanceCounters?.noWorkDisplayLinkCallbacks &+= 1
            stopDisplayLinkIfIdle(for: displayId, reason: .noWork)
            return nil
        }
        performanceCounters?.meaningfulDisplayLinkCallbacks &+= 1

        return displayId
    }
}

extension LayoutRefreshController {
    func executeLayoutPlans(
        _ plans: [WorkspaceLayoutPlan],
        suppressWindowActivation: Bool
    ) -> [WorkspaceDescriptor.ID: AcceptedSeq] {
        var acceptedSeqs: [WorkspaceDescriptor.ID: AcceptedSeq] = [:]
        for plan in plans {
            if let acceptedSeq = executeLayoutPlanReturningAcceptedSeq(
                plan,
                suppressWindowActivation: suppressWindowActivation
            ) {
                acceptedSeqs[plan.workspaceId] = acceptedSeq
            }
        }
        return acceptedSeqs
    }

    func publishAcceptedLayoutSurfaces(_ plan: WorkspaceLayoutPlan, controller: WMController) {
        controller.surfaceReconciler.applyAcceptedNativeFullscreenSlots(
            plan.diff.nativeFullscreenSlots,
            workspaceId: plan.workspaceId,
            displayId: plan.monitor.displayId,
            displayContext: NativeFullscreenDisplayContext(
                workingFrame: plan.monitor.workingFrame,
                scale: plan.monitor.scale
            )
        )
        controller.surfaceReconciler.applyAcceptedTabRailGeometry(
            plan.diff.tabRailGeometryCommands,
            workspaceId: plan.workspaceId,
            displayId: plan.monitor.displayId
        )
    }

    func applyEffectPlan(_ plan: EffectPlan, controller: WMController) {
        var currentEffectActiveWorkspaceIds: Set<WorkspaceDescriptor.ID>?
        if plan.effects.visibility != nil {
            let activeWorkspaceIds = currentActiveWorkspaceIds()
            currentEffectActiveWorkspaceIds = activeWorkspaceIds
            rebuildInactiveWorkspaceWindowSet(activeWorkspaceIds: activeWorkspaceIds)
        }

        let actionWorkspacesCurrentAtEntry = plan.postLayoutActions.map {
            $0.currentWorkspaces(using: controller.workspaceManager)
        }
        let pendingAtEntry = currentPendingPostLayoutActions()
        let forwardedPostLayoutActions = { (acceptedSeqs: [WorkspaceDescriptor.ID: AcceptedSeq]) in
            zip(plan.postLayoutActions, actionWorkspacesCurrentAtEntry).map { action, currentAtEntry in
                action.forwarded(by: acceptedSeqs, currentAtEntry: currentAtEntry)
            }
        }

        var acceptedSeqs = executeLayoutPlans(
            plan.workspacePlans,
            suppressWindowActivation: plan.effects.suppressWindowActivation
        )
        layoutState.didExecuteEffectPlan = true

        applyEffectVisibility(
            plan, controller: controller,
            activeWorkspaceIds: &currentEffectActiveWorkspaceIds, acceptedSeqs: &acceptedSeqs
        )
        forwardPendingPostLayoutActions(pendingAtEntry, by: acceptedSeqs)

        let activeWorkspaceIdsForFocusValidation = currentEffectActiveWorkspaceIds ?? currentActiveWorkspaceIds()
        if !plan.effects.focusValidationWorkspaceIds.isEmpty, hasKeyboardHandoff(plan.postLayoutActions) {
            applyKeyboardHandoffActions(
                forwardedPostLayoutActions(acceptedSeqs), effects: plan.effects,
                activeWorkspaceIds: activeWorkspaceIdsForFocusValidation, controller: controller
            )
        } else {
            for workspaceId in plan.effects.focusValidationWorkspaceIds
                where activeWorkspaceIdsForFocusValidation.contains(workspaceId)
            {
                validateWorkspaceFocus(
                    in: workspaceId, preferredRecoveryToken: plan.effects.focusValidationPreferredTokens[workspaceId],
                    controller: controller
                )
            }
            for action in forwardedPostLayoutActions(acceptedSeqs) {
                action.runIfCurrent(using: controller.workspaceManager, keyboardFocusController: controller)
            }
        }

        completeEffectPlan(plan, controller: controller)
    }

    private nonisolated func hasKeyboardHandoff(_ actions: borrowing [RefreshPostLayoutAction]) -> Bool {
        let candidates = actions.span
        for index in candidates.indices where candidates[index].keyboardFocusTarget != nil {
            return true
        }
        return false
    }

    private func applyKeyboardHandoffActions(
        _ actions: borrowing [RefreshPostLayoutAction], effects: borrowing EffectPlanEffects,
        activeWorkspaceIds: Set<WorkspaceDescriptor.ID>, controller: WMController
    ) {
        let swipe = workspaceSwipe
        var deferredFocusAction: Int?
        for workspaceId in effects.focusValidationWorkspaceIds where activeWorkspaceIds.contains(workspaceId) {
            let preferred = effects.focusValidationPreferredTokens[workspaceId]
            if deferredFocusAction == nil, preferred == nil,
               let index = keyboardHandoffIndex(for: workspaceId, in: actions, swipe: swipe, controller: controller)
            {
                deferredFocusAction = index
            } else {
                validateWorkspaceFocus(in: workspaceId, preferredRecoveryToken: preferred, controller: controller)
            }
        }

        for index in actions.indices {
            let action = actions[index]
            if index == deferredFocusAction, let target = action.keyboardFocusTarget,
               controller.workspaceManager.monitorSessionSnapshots[target.monitorId]?.visibleWorkspaceId == target
                   .workspaceId
            {
                if isCurrentKeyboardHandoff(action, target: target, swipe: swipe, controller: controller) {
                    controller.commitWorkspaceFocusCandidate(target.token, in: target.workspaceId)
                    if controller.focusWindow(target.token, requiresAppliedFocus: true) == nil {
                        validateWorkspaceFocus(
                            in: target.workspaceId,
                            preferredRecoveryToken: nil,
                            controller: controller
                        )
                    }
                    action.submitPlacement()
                    continue
                }
                validateWorkspaceFocus(in: target.workspaceId, preferredRecoveryToken: nil, controller: controller)
            }
            action.runIfCurrent(using: controller.workspaceManager, keyboardFocusController: controller)
        }
    }

    private func keyboardHandoffIndex(
        for workspaceId: WorkspaceDescriptor.ID, in actions: borrowing [RefreshPostLayoutAction],
        swipe: borrowing WorkspaceSwipePresentation, controller: WMController
    ) -> Int? {
        let candidates = actions.span
        for index in candidates.indices {
            guard let target = candidates[index].keyboardFocusTarget, target.workspaceId == workspaceId,
                  canOwnWorkspaceFocus(candidates[index], target: target, swipe: swipe, controller: controller)
            else { continue }
            return index
        }
        return nil
    }

    private func canOwnWorkspaceFocus(
        _ action: borrowing RefreshPostLayoutAction,
        target: borrowing RefreshPostLayoutAction.KeyboardFocusTarget,
        swipe: borrowing WorkspaceSwipePresentation, controller: WMController
    ) -> Bool {
        let manager = controller.workspaceManager
        let workspaceId = target.workspaceId
        guard isCurrentKeyboardHandoff(action, target: target, swipe: swipe, controller: controller),
              manager.workspaceCatalog.name(for: workspaceId) != nil,
              !manager.hasPendingNativeFullscreenTransition(in: workspaceId), !manager.isAppHidden(target.token)
        else { return false }
        return manager.withEntry(target.token) { entry in
            guard case .external = entry.target else { return false }
            return entry.workspaceId == workspaceId
                && entry.layoutReason == .standard && !entry.observedState.isNativeSuppressed
        } == true
    }

    private func isCurrentKeyboardHandoff(
        _ action: borrowing RefreshPostLayoutAction,
        target: borrowing RefreshPostLayoutAction.KeyboardFocusTarget,
        swipe: borrowing WorkspaceSwipePresentation, controller: WMController
    ) -> Bool {
        let manager = controller.workspaceManager
        guard manager.interactionMonitorId == target.monitorId,
              controller.intentLedger.newestFocusIntentId() == target.focusIntent,
              swipe.ownsKeyboardFocus(target)
        else { return false }
        return action.isCurrent(using: manager)
    }

    private func validateWorkspaceFocus(
        in workspaceId: WorkspaceDescriptor.ID, preferredRecoveryToken: WindowToken?, controller: WMController
    ) {
        controller.ensureFocusedTokenValid(in: workspaceId, preferredRecoveryToken: preferredRecoveryToken)
    }

    private func applyEffectVisibility(
        _ plan: EffectPlan,
        controller: WMController,
        activeWorkspaceIds: inout Set<WorkspaceDescriptor.ID>?,
        acceptedSeqs: inout [WorkspaceDescriptor.ID: AcceptedSeq]
    ) {
        if plan.effects.visibility != nil {
            let resolvedActiveWorkspaceIds = activeWorkspaceIds ?? currentActiveWorkspaceIds()
            activeWorkspaceIds = resolvedActiveWorkspaceIds
            controller.withRuntimeFrameJobCancellationSuppressed {
                restoreWorkspaceInactiveFloatingWindows(activeWorkspaceIds: resolvedActiveWorkspaceIds)
                hideInactiveWorkspaces(activeWorkspaceIds: resolvedActiveWorkspaceIds)
            }
            for workspaceId in Array(acceptedSeqs.keys) {
                guard let accepted = acceptedSeqs[workspaceId] else { continue }
                acceptedSeqs[workspaceId] = AcceptedSeq(
                    after: controller.workspaceManager.worldSeq,
                    domains: accepted.domains
                )
            }
        }
    }

    private func completeEffectPlan(_ plan: EffectPlan, controller: WMController) {
        if plan.effects.markInitialRefreshComplete {
            layoutState.hasCompletedInitialRefresh = true
        }

        if plan.effects.drainDeferredCreatedWindows {
            controller.axEventHandler.drainDeferredCreatedWindows()
        }

        if plan.effects.subscribeManagedWindows {
            controller.axEventHandler.subscribeToManagedWindows()
        }
        workspaceSwipe.warmPreviews()
    }
}

extension LayoutRefreshController {
    @discardableResult
    func executeLayoutPlan(_ plan: WorkspaceLayoutPlan) -> Bool {
        executeLayoutPlanReturningAcceptedSeq(plan, suppressWindowActivation: false) != nil
    }

    func executeLayoutPlanReturningAcceptedSeq(
        _ plan: WorkspaceLayoutPlan,
        suppressWindowActivation: Bool = false
    ) -> AcceptedSeq? {
        if carriedWindowDrawStamp?.workspaceId == plan.workspaceId {
            carriedWindowDrawStamp = nil
        }
        guard let controller else { return nil }
        guard plan.sessionPatch.plannedSeq == 0
            || controller.workspaceManager.isSeqCurrent(
                plan.sessionPatch.plannedSeq,
                for: plan.workspaceId,
                domains: .layoutCommit.union(.focusCommit)
            )
        else {
            return nil
        }
        controller.workspaceManager.quietArrivalTokens.subtract(plan.quietArrivalTokens)
        return acceptLayoutPlan(plan, suppressWindowActivation: suppressWindowActivation, controller: controller)
    }

    private func acceptLayoutPlan(
        _ plan: WorkspaceLayoutPlan,
        suppressWindowActivation: Bool,
        controller: WMController
    ) -> AcceptedSeq {
        applyLayoutMutations(plan, controller: controller)
        publishAcceptedLayoutSurfaces(plan, controller: controller)
        controller.niriLayoutHandler.scheduleOverflowCheck()
        if !plan.animationDirectives.isEmpty {
            applyAnimationDirectives(
                plan.animationDirectives,
                workspaceId: plan.workspaceId,
                focusSeqAccepted: true,
                suppressWindowActivation: suppressWindowActivation,
                controller: controller
            )
        }
        if !plan.isAnimationTick {
            controller.surfaceReconciler.noteInvalidation(plan.isInteractiveMove ? .layoutEdge : .full)
        }
        return AcceptedSeq(
            after: controller.workspaceManager.worldSeq,
            domains: .layoutCommit.union(.focusCommit)
        )
    }
}

extension LayoutRefreshController {
    enum HiddenRevealOperation {
        case none
        case positionPlan(WindowPositionPlan)
        case asyncFrame(CGRect)
    }

    func proportionalPosition(topLeft: CGPoint, in frame: CGRect) -> CGPoint {
        HiddenState.proportionalPosition(topLeft: topLeft, in: frame)
    }

    func preferredHideSides(for monitors: [Monitor]) -> [Monitor.ID: HideSide] {
        let important = 10
        var preferredSides: [Monitor.ID: HideSide] = [:]

        for monitor in monitors {
            let monitorFrame = monitor.frame
            let xOff = monitorFrame.width * 0.1
            let yOff = monitorFrame.height * 0.1

            let bottomRight = CGPoint(x: monitorFrame.maxX, y: monitorFrame.minY)
            let bottomLeft = CGPoint(x: monitorFrame.minX, y: monitorFrame.minY)

            let rightPoints = [
                CGPoint(x: bottomRight.x + 2, y: bottomRight.y - yOff),
                CGPoint(x: bottomRight.x - xOff, y: bottomRight.y + 2),
                CGPoint(x: bottomRight.x + 2, y: bottomRight.y + 2)
            ]

            let leftPoints = [
                CGPoint(x: bottomLeft.x - 2, y: bottomLeft.y - yOff),
                CGPoint(x: bottomLeft.x + xOff, y: bottomLeft.y + 2),
                CGPoint(x: bottomLeft.x - 2, y: bottomLeft.y + 2)
            ]

            func sideScore(_ points: [CGPoint]) -> Int {
                monitors.reduce(0) { partial, other in
                    let c1 = other.frame.contains(points[0]) ? 1 : 0
                    let c2 = other.frame.contains(points[1]) ? 1 : 0
                    let c3 = other.frame.contains(points[2]) ? 1 : 0
                    return partial + c1 + c2 + important * c3
                }
            }

            let leftScore = sideScore(leftPoints)
            let rightScore = sideScore(rightPoints)
            preferredSides[monitor.id] = leftScore < rightScore ? .left : .right
        }

        return preferredSides
    }

    func preferredHideSide(for monitor: Monitor) -> HideSide {
        guard let controller else { return .right }
        return preferredHideSides(for: controller.workspaceManager.monitors)[monitor.id] ?? .right
    }

    func restoreWindowFromHiddenState(
        _ entry: WindowState,
        monitor: Monitor,
        hiddenState: HiddenState
    ) -> HiddenRevealOperation {
        if entry.mode == .floating,
           let controller,
           let frame = controller.workspaceManager.resolvedFloatingFrame(
               for: entry.token,
               preferredMonitor: monitor
           )
        {
            return .asyncFrame(frame)
        }

        if let plan = makeRestorePositionPlan(
            for: entry,
            monitor: monitor,
            hiddenState: hiddenState
        ) {
            return .positionPlan(plan)
        }

        return .none
    }

    func makeRestorePositionPlan(
        for entry: WindowState,
        monitor: Monitor,
        hiddenState: HiddenState
    ) -> WindowPositionPlan? {
        guard let controller else { return nil }
        guard let frame = fastFrame(for: entry.token, axRef: entry.axRef)
            ?? controller.axManager.lastAppliedFrame(for: entry.windowId)
            ?? entry.observedState.frame
            ?? entry.floatingState?.lastFrame
        else {
            return nil
        }

        let fallbackMonitor = hiddenState.referenceMonitorId
            .flatMap { controller.workspaceManager.monitor(byId: $0) }
        let restoreFrame: CGRect
        if monitor.frame.width > 1, monitor.frame.height > 1 {
            restoreFrame = monitor.frame
        } else {
            restoreFrame = fallbackMonitor?.frame ?? monitor.frame
        }

        let topLeft = topLeftPoint(from: hiddenState.proportionalPosition, in: restoreFrame)
        let restoredOrigin = clampedOrigin(forTopLeft: topLeft, windowSize: frame.size, in: restoreFrame)

        return WindowPositionPlan(
            entry: entry,
            frame: CGRect(origin: restoredOrigin, size: frame.size)
        )
    }

    private func topLeftPoint(from proportionalPosition: CGPoint, in frame: CGRect) -> CGPoint {
        let xRatio = min(max(proportionalPosition.x, 0), 1)
        let yRatio = min(max(proportionalPosition.y, 0), 1)
        return CGPoint(
            x: frame.minX + frame.width * xRatio,
            y: frame.maxY - frame.height * yRatio
        )
    }

    private func clampedOrigin(forTopLeft topLeft: CGPoint, windowSize: CGSize, in frame: CGRect) -> CGPoint {
        let minX = frame.minX
        let maxX = frame.maxX - windowSize.width
        let clampedX: CGFloat
        if maxX >= minX {
            clampedX = min(max(topLeft.x, minX), maxX)
        } else {
            clampedX = minX
        }

        let minTopLeftY = frame.minY + windowSize.height
        let maxTopLeftY = frame.maxY
        let clampedTopLeftY: CGFloat
        if maxTopLeftY >= minTopLeftY {
            clampedTopLeftY = min(max(topLeft.y, minTopLeftY), maxTopLeftY)
        } else {
            clampedTopLeftY = maxTopLeftY
        }

        return CGPoint(x: clampedX, y: clampedTopLeftY - windowSize.height)
    }
}

@MainActor
extension LayoutRefreshController {
    func beginInventoryStabilityBarrier() {
        let wasActive = layoutState.inventoryStabilityBarrierActive
        layoutState.inventoryStabilityBarrierActive = true
        layoutState.inventoryStabilityHoldFullRescans = true
        if let pendingRefresh = layoutState.pendingRefresh,
           pendingRefresh.kind == .fullRescan
        {
            layoutState.pendingRefresh = nil
            holdInventoryStabilityFullRescan(pendingRefresh, isNewerThanHeld: true)
        }
        layoutState.missingConfirmationTask?.cancel()
        layoutState.missingConfirmationTask = nil
        layoutState.pendingMissingConfirmationScope = nil
        if !wasActive {
            resetMissingDetectionCounts()
        }
        if layoutState.activeRefresh?.kind == .fullRescan {
            layoutState.activeRefreshTask?.cancel()
        }
    }

    func releaseInventoryStabilityHold() {
        guard layoutState.inventoryStabilityBarrierActive else { return }
        layoutState.inventoryStabilityHoldFullRescans = false
        releaseInventoryStabilityHeldFullRescan()
        startNextRefreshIfNeeded()
    }

    func endInventoryStabilityBarrier() {
        layoutState.inventoryStabilityBarrierActive = false
        layoutState.inventoryStabilityHoldFullRescans = false
        releaseInventoryStabilityHeldFullRescan()
        startNextRefreshIfNeeded()
    }

    func cancelInventoryStabilityBarrier() {
        layoutState.inventoryStabilityBarrierActive = false
        layoutState.inventoryStabilityHoldFullRescans = false
        releaseInventoryStabilityHeldFullRescan()
    }

    func scheduleMissingConfirmation(scope: RescanScope) {
        guard !scope.isEmpty else { return }
        if let pendingScope = layoutState.pendingMissingConfirmationScope {
            layoutState.pendingMissingConfirmationScope = pendingScope.merged(with: scope)
        } else {
            layoutState.pendingMissingConfirmationScope = scope
        }
        guard layoutState.missingConfirmationTask == nil else { return }
        layoutState.missingConfirmationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            guard let self,
                  let pendingScope = self.layoutState.pendingMissingConfirmationScope
            else { return }
            self.layoutState.missingConfirmationTask = nil
            self.layoutState.pendingMissingConfirmationScope = nil
            self.requestFullRescan(reason: .staleFullRescan, scope: pendingScope)
        }
    }

    func holdInventoryStabilityFullRescan(
        _ refresh: ScheduledRefresh,
        isNewerThanHeld: Bool
    ) {
        precondition(refresh.kind == .fullRescan)
        let pendingRefresh = layoutState.pendingRefresh
        let heldRefresh = layoutState.inventoryStabilityHeldFullRescan
        if isNewerThanHeld {
            layoutState.pendingRefresh = heldRefresh
            mergePendingRefresh(refresh)
        } else {
            layoutState.pendingRefresh = refresh
            if let heldRefresh {
                mergePendingRefresh(heldRefresh)
            }
        }
        layoutState.inventoryStabilityHeldFullRescan = layoutState.pendingRefresh
        layoutState.pendingRefresh = pendingRefresh
    }

    func releaseInventoryStabilityHeldFullRescan() {
        guard let heldRefresh = layoutState.inventoryStabilityHeldFullRescan else { return }
        layoutState.inventoryStabilityHeldFullRescan = nil
        mergePendingRefresh(heldRefresh)
    }
}

extension LayoutRefreshController {
    func buildWorkspacePlansInBatch(_ build: () -> [WorkspaceLayoutPlan]) -> [WorkspaceLayoutPlan] {
        guard let controller else { return [] }
        return controller.withRuntimeFrameJobCancellationSuppressed {
            controller.workspaceManager.withBatchedLayoutBuild(build)
        }
    }

    func buildRelayoutEffectPlan(
        useScrollAnimationPath: Bool,
        recoverFocus: Bool,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        emptyScopeUsesActiveWorkspaces: Bool = true
    ) -> EffectPlan {
        guard let controller else { return .init() }

        let activeWorkspaceIds = currentActiveWorkspaceIds()
        let layoutWorkspaceIds = affectedWorkspaceIds.isEmpty && emptyScopeUsesActiveWorkspaces
            ? activeWorkspaceIds
            : liveLayoutWorkspaceIds(affectedWorkspaceIds, controller: controller)
        if !affectedWorkspaceIds.isEmpty || !emptyScopeUsesActiveWorkspaces,
           layoutWorkspaceIds.isEmpty
        {
            var effects = EffectPlanEffects()
            effects.visibility = .init()
            return EffectPlan(effects: effects)
        }
        let workspacePlans = buildWorkspacePlansInBatch {
            guard !layoutWorkspaceIds.isEmpty else { return [] }
            return self.niriHandler.layoutWithNiriEngine(
                activeWorkspaces: layoutWorkspaceIds,
                useScrollAnimationPath: useScrollAnimationPath
            )
        }

        var effects = EffectPlanEffects()
        effects.visibility = .init()

        if recoverFocus,
           let focusedWorkspaceId = controller.activeWorkspace()?.id,
           !controller.workspaceManager.hasPendingNativeFullscreenTransition(in: focusedWorkspaceId),
           !controller.shouldSuppressManagedFocusRecovery,
           layoutWorkspaceIds.contains(focusedWorkspaceId)
        {
            effects.focusValidationWorkspaceIds = [focusedWorkspaceId]
        }

        return EffectPlan(workspacePlans: workspacePlans, effects: effects)
    }

    func buildWindowRemovalEffectPlan(
        payloads: [WindowRemovalPayload]
    ) -> EffectPlan {
        guard let controller else { return .init() }

        var focusedWorkspacesToRecover: Set<WorkspaceDescriptor.ID> = []
        var workspacesAllowingPreferredRecovery: Set<WorkspaceDescriptor.ID> = []
        let niriRemovalSeeds = makeNiriRemovalSeeds(from: payloads)

        for payload in payloads {
            if payload.shouldRecoverFocus {
                focusedWorkspacesToRecover.insert(payload.workspaceId)
            }
            if payload.allowsPreferredRecoveryToken {
                workspacesAllowingPreferredRecovery.insert(payload.workspaceId)
            }
        }

        let workspacePlans = buildWorkspacePlansInBatch {
            guard !niriRemovalSeeds.isEmpty else { return [] }
            return self.niriHandler.layoutWithNiriEngine(
                activeWorkspaces: Set(niriRemovalSeeds.keys),
                useScrollAnimationPath: true,
                removalSeeds: niriRemovalSeeds
            )
        }

        let effects = windowRemovalFocusEffects(
            workspacePlans: workspacePlans,
            focusedWorkspacesToRecover: focusedWorkspacesToRecover,
            workspacesAllowingPreferredRecovery: workspacesAllowingPreferredRecovery,
            controller: controller
        )

        return EffectPlan(workspacePlans: workspacePlans, effects: effects)
    }

    func liveLayoutWorkspaceIds(
        _ workspaceIds: Set<WorkspaceDescriptor.ID>,
        controller: WMController
    ) -> Set<WorkspaceDescriptor.ID> {
        var liveWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        liveWorkspaceIds.reserveCapacity(workspaceIds.count)
        for workspaceId in workspaceIds
            where controller.workspaceManager.descriptor(for: workspaceId) != nil
            && controller.workspaceManager.monitor(for: workspaceId) != nil
        {
            liveWorkspaceIds.insert(workspaceId)
        }
        return liveWorkspaceIds
    }

    func currentActiveWorkspaceIds() -> Set<WorkspaceDescriptor.ID> {
        guard let controller else { return [] }

        var activeWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        for monitor in controller.workspaceManager.monitors {
            if let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id) {
                activeWorkspaceIds.insert(workspace.id)
            }
        }
        return activeWorkspaceIds
    }

    func buildVisibilityEffectPlan(
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        recoverFocus: Bool
    ) -> EffectPlan {
        buildRelayoutEffectPlan(
            useScrollAnimationPath: false,
            recoverFocus: recoverFocus,
            affectedWorkspaceIds: affectedWorkspaceIds,
            emptyScopeUsesActiveWorkspaces: false
        )
    }

    private func windowRemovalFocusEffects(
        workspacePlans: [WorkspaceLayoutPlan],
        focusedWorkspacesToRecover: Set<WorkspaceDescriptor.ID>,
        workspacesAllowingPreferredRecovery: Set<WorkspaceDescriptor.ID>,
        controller: WMController
    ) -> EffectPlanEffects {
        let activeWorkspaceIds = currentActiveWorkspaceIds()
        let focusValidationWorkspaceIds = focusedWorkspacesToRecover
            .intersection(activeWorkspaceIds)
            .filter {
                !controller.workspaceManager.hasPendingNativeFullscreenTransition(in: $0)
                    && !controller.shouldSuppressManagedFocusRecovery
            }
            .sorted { $0.uuidString < $1.uuidString }

        let focusValidationPreferredTokens = workspacePlans.reduce(
            into: [WorkspaceDescriptor.ID: WindowToken]()
        ) { result, plan in
            guard let rememberedFocusToken = plan.sessionPatch.rememberedFocusToken,
                  focusValidationWorkspaceIds.contains(plan.workspaceId),
                  workspacesAllowingPreferredRecovery.contains(plan.workspaceId)
            else {
                return
            }
            result[plan.workspaceId] = rememberedFocusToken
        }

        var effects = EffectPlanEffects()
        effects.visibility = .init()

        effects.focusValidationWorkspaceIds = focusValidationWorkspaceIds
        effects.focusValidationPreferredTokens = focusValidationPreferredTokens

        return effects
    }
}
