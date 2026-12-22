// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension MouseEventHandler {
    func handleTabRailDrag(_ drag: TabRailDrag) {
        beginLiveNiriTabPull(drag)
    }

    private func beginLiveNiriTabPull(_ drag: borrowing TabRailDrag) {
        guard let token = drag.token,
              !isLiveColumnDragActive,
              liveDragSession?.carriedWindow == nil,
              let controller,
              let entry = controller.workspaceManager.entry(for: token),
              controller.isNiriStrip(entry.workspaceId),
              let engine = controller.niriEngine,
              let context = liveColumnContext(for: entry.workspaceId),
              let window = engine.findNode(for: token, in: entry.workspaceId),
              let column = engine.findColumn(containing: window, in: entry.workspaceId)
        else { return }
        finishPendingLiveStackDrop()
        let viewport = controller.workspaceManager.niriViewportState(for: entry.workspaceId)
        guard let startFrame = engine.liveWindowFrame(of: window, in: column, context: context, state: viewport)
            ?? entry.axRef.flatMap(nativeWindowFrameProvider)
        else { return }

        let layoutStart = controller.niriLayoutHandler
            .layoutChangeStartCoveringEveryNiriWorkspace(in: entry.workspaceId)
        let began = controller.workspaceManager.withNiriViewportState(for: entry.workspaceId) { viewportState in
            engine.liveColumnMoveBegin(
                windowId: window.id,
                windowToken: token,
                pullsTab: true,
                context: context,
                state: &viewportState
            )
        }
        guard began else { return }
        startCarryingNiriWindow(
            .init(token: token, anchorLocation: drag.location, startFrame: startFrame), in: context,
            layoutStart: layoutStart
        )
        controller.syncLiveDragPointerHold(active: true)
        let location = drag.location
        let towardTrailingSide = context.primaryCoordinate(of: location)
            >= context.primaryCoordinate(of: drag.pressLocation)
        let detached = controller.workspaceManager.withNiriViewportState(for: entry.workspaceId) { viewportState in
            engine.liveColumnMoveDetachTab(
                towardTrailingSide: towardTrailingSide,
                cursor: location,
                context: context,
                state: &viewportState
            )
        }
        if detached {
            engine.liveColumnMoveSettled()
        }
        moveCarriedWindow(to: drag.location)
    }

    func startCarryingNiriWindow(
        _ carried: MouseInputState.CarriedWindow, in context: NiriInteractionContext,
        layoutStart: consuming NiriLayoutChangeStart?, referenceOffset: CGFloat? = nil
    ) {
        state.liveDragLayoutStart = layoutStart
        liveDragSession = .init(carriedWindow: carried, referenceOffset: referenceOffset)
        if let monitor = controller?.workspaceManager.monitor(for: context.workspaceId) {
            holdLiveEdgeZone(
                startingAt: carried.anchorLocation,
                monitorFrame: monitor.frame,
                orientation: context.orientation
            )
        }
        state.deferredClickScroll = nil
    }

    func moveCarriedWindow(to location: CGPoint) {
        guard let pull = liveDragSession?.carriedWindow,
              let controller,
              let engine = controller.niriEngine,
              engine.liveColumnMove?.windowToken == pull.token
        else {
            if state.isMoving { cancelLiveColumnDrag() }
            return
        }
        let frame = pull.startFrame.offsetBy(
            dx: location.x - pull.anchorLocation.x,
            dy: location.y - pull.anchorLocation.y
        )
        guard engine.liveColumnMove?.floatingFrame != frame else { return }
        engine.liveColumnMove?.floatingFrame = frame
        livePointer.location = location
        recordLivePointerSample(location)
        if state.isMoving {
            updateLiveColumnDrag(at: location, drawing: frame)
            return
        }
        updateLiveColumnDrag(at: location)
        if liveDragSession?.carriedWindow != nil, let workspaceId = engine.liveColumnMove?.workspaceId {
            controller.layoutRefreshController.requestImmediateRelayout(
                reason: .interactiveGesture, affectedWorkspaceIds: [workspaceId]
            )
        }
    }

    func endCarriedWindowMove(at location: CGPoint) {
        guard liveDragSession?.carriedWindow != nil else { return }
        moveCarriedWindow(to: location)
        guard let pull = liveDragSession?.carriedWindow, let controller else { return }
        if liveCrossDisplayMove != nil {
            let frame = controller.niriEngine?.liveColumnMove?.floatingFrame
            _ = finishLiveCrossDisplayMove(token: pull.token, releaseFrame: frame)
            return
        }
        guard let engine = controller.niriEngine else { return }
        let released = engine.liveColumnMove?.floatingFrame
        _ = finishLiveColumnDrag(token: pull.token, releaseFrame: released)
    }
}

extension MouseEventHandler {
    func handleMouseDraggedFromTap(
        at location: CGPoint,
        button: MouseButton,
        requirePressedButtonCheck: Bool = true
    ) {
        guard let controller else { return }
        guard canHandleManagedMouseInteraction(controller: controller) else { return }
        guard !state.gestureOwnsWindowInteraction else { return }
        if requirePressedButtonCheck {
            guard pressedMouseButtonsProvider() & button.pressedMask != 0 else {
                cancelActiveMouseInteraction()
                return
            }
        }

        if state.isMoving {
            guard shouldAcceptInteractionButton(button) else { return }
            updateActiveMove(at: location)
            return
        }

        if trackLiveColumnDrag(at: location, button: button) { return }

        guard state.isResizing, state.modifierMouseResize == nil else { return }
        guard shouldAcceptInteractionButton(button) else { return }

        updateManagedResize(at: location)
    }

    func canHandleManagedMouseInteraction(controller: WMController) -> Bool {
        guard controller.isEnabled else {
            cancelActiveMouseInteraction()
            return false
        }
        if controller.isOverviewOpen() {
            cancelActiveMouseInteraction()
            return false
        }

        return true
    }

    func updateActiveMove(at location: CGPoint, on _: Monitor? = nil) {
        moveCarriedWindow(to: location)
    }

    func restoreManagedMove(in workspaceId: WorkspaceDescriptor.ID?) {
        guard let workspaceId, let controller,
              controller.workspaceManager.descriptor(for: workspaceId) != nil
        else { return }
        controller.layoutRefreshController.requestImmediateRelayout(
            reason: .interactiveGesture, affectedWorkspaceIds: [workspaceId]
        )
    }

    @discardableResult
    func updateManagedResize(at location: CGPoint) -> Bool {
        guard let controller else { return false }

        guard let engine = controller.niriEngine,
              let resize = engine.interactiveResize,
              let monitor = controller.workspaceManager.monitor(for: resize.workspaceId)
        else {
            cancelActiveMouseInteraction()
            return false
        }

        let geometry = controller.niriInteractionGeometry(for: monitor)
        let gaps = LayoutGaps(
            horizontal: geometry.innerGap,
            vertical: geometry.innerGap
        )
        let wsId = resize.workspaceId

        if engine.interactiveResizeUpdate(
            currentLocation: location,
            monitorFrame: geometry.workingFrame,
            gaps: gaps,
            viewportState: { mutate in
                controller.workspaceManager.withNiriViewportState(for: wsId, mutate)
            }
        ) {
            controller.layoutRefreshController.renderInteractiveResize(for: wsId)
            return true
        }
        return false
    }
}

extension MouseEventHandler {
    func handleModifierCrossing(
        at location: CGPoint, released: Bool, from source: WorkspaceDescriptor.ID,
        to destination: Monitor, controller: borrowing WMController
    ) {
        guard let token = liveDragSession?.carriedWindow?.token
        else {
            cancelActiveMouseInteraction()
            return
        }
        if released {
            cancelLiveColumnDrag(refresh: false)
        } else if livePointer.location != nil {
            endLiveEdgeScroll()
            cancelLiveHoverCheck()
            cancelLiveDragFollowUp()
            livePointer.location = nil
        }
        let target = classifyCrossDisplayDrop(
            at: location, sourceToken: token, from: source, to: destination, controller: controller
        )
        if released {
            guard case let .crossDisplay(drop) = target, let plan = controller.crossDisplayDropPlan(for: drop),
                  controller.performCrossDisplayDrop(plan)
            else {
                if let engine = controller.niriEngine {
                    refreshLiveColumnLayout(in: source, engine: engine)
                } else {
                    restoreManagedMove(in: source)
                }
                return
            }
        } else if case let .crossDisplay(drop) = target {
            showModifierDrop(drop.previewFrame.intersection(destination.frame), controller: controller)
        } else {
            hideModifierDrop()
        }
    }

    private func showModifierDrop(_ frame: CGRect, controller: borrowing WMController) {
        guard state.modifierDropFrame != frame else { return }
        let reveal = state.modifierDropFrame == nil
        state.modifierDropFrame = frame
        guard controller.hasStartedServices else { return }
        let panel: ModifierDropPanel
        if let existing = modifierDropPanel {
            panel = existing
            panel.setFrame(frame, display: true)
        } else {
            panel = ModifierDropPanel(frame: frame)
            modifierDropPanel = panel
            controller.ownedWindowRegistry.register(
                panel, surfaceId: "modifier-drop-\(ObjectIdentifier(panel).hashValue)",
                policy: SurfacePolicy(
                    kind: .dragGhost, hitTestPolicy: .passthrough, capturePolicy: .excluded,
                    suppressesManagedFocusRecovery: false
                ),
                visibilityProvider: { [weak self] in self?.state.modifierDropFrame != nil }
            )
        }
        if reveal { panel.reveal() }
    }

    func hideModifierDrop() {
        guard state.modifierDropFrame != nil else { return }
        state.modifierDropFrame = nil
        modifierDropPanel?.hidePreview()
    }

    func destroyModifierDropPanel() {
        guard let panel = modifierDropPanel else { return }
        controller?.ownedWindowRegistry.unregister(panel)
        panel.close()
        modifierDropPanel = nil
    }
}

@MainActor
final class ModifierDropPanel: NSPanel {
    init(frame: CGRect) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        level = .floating
        ignoresMouseEvents = true
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.borderWidth = 2
        view.layer?.cornerRadius = 10
        contentView = view
    }

    func reveal() {
        let accent = NSColor.controlAccentColor
        contentView?.layer?.backgroundColor = accent.withAlphaComponent(0.18).cgColor
        contentView?.layer?.borderColor = accent.cgColor
        if !isVisible || !SkyLight.shared.transactionOrder(UInt32(windowNumber), .above) {
            orderFrontRegardless()
        }
    }

    func hidePreview() {
        if !SkyLight.shared.transactionOrder(UInt32(windowNumber), .out) {
            orderOut(nil)
        }
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }
}

extension MouseEventHandler {
    nonisolated static let relevantModifierFlags: CGEventFlags = [
        .maskAlternate,
        .maskShift,
        .maskControl,
        .maskCommand
    ]

    nonisolated static func modifierFlagsMatch(_ modifiers: CGEventFlags, required: CGEventFlags) -> Bool {
        modifiers.intersection(Self.relevantModifierFlags) == required
    }
}

extension MouseEventHandler {
    func beginModifierMouseResize(at location: CGPoint, modifiers: CGEventFlags, windowIdUnderPointer: Int?) -> Bool {
        beginModifierMouseInteraction(
            .right,
            at: location,
            modifiers: modifiers,
            windowIdUnderPointer: windowIdUnderPointer
        )
    }

    func beginModifierMouseInteraction(
        _ button: MouseButton, at location: CGPoint, modifiers: CGEventFlags, windowIdUnderPointer: Int?
    ) -> Bool {
        eventIntake.drainNow()
        let other: MouseButton = button == .left ? .right : .left
        guard let controller, controller.isEnabled, !isInputSuppressed, !controller.isOverviewOpen(),
              tapInputs.capturedInteractionButton == nil, tapInputs.capturedOtherMouseButton == nil,
              !isInteractiveGestureActive, !isTrackpadSwipeSessionActive,
              pressedMouseButtonsProvider() & other.pressedMask == 0
        else { return false }
        let gestures = controller.settings.gestures
        let required = (button == .left ? gestures.mouseMoveModifier : gestures.mouseResizeModifier).cgEventFlags
        guard !required.isEmpty, Self.modifierFlagsMatch(modifiers, required: required),
              !shouldBlockOwnWindowInput(at: location, windowIdUnderPointer: windowIdUnderPointer),
              !hasPendingNativeFullscreenTransition(at: location), !isPointerDisplayShowingFullscreenSpace(at: location)
        else { return false }

        let manager = controller.workspaceManager
        guard let monitor = location.monitorApproximation(in: manager.monitors), monitor.frame.contains(location),
              let workspace = manager.activeWorkspaceOrFirst(on: monitor.id)
        else { return false }
        guard let token = windowGestureTarget(
                  at: location, wsId: workspace.id, layoutType: .niri
              ),
              let entry = manager.entry(for: token), entry.mode == .tiling, entry.workspaceId == workspace.id,
              controller.isManagedWindowDisplayable(entry),
              button == .left || manager.cachedConstraints(for: token)?.isFixed != true,
              (windowIdUnderPointer ?? topmostWindowIdProvider(location)) == token.windowId
        else { return false }

        if button == .left {
            state.liveDropScroll = nil
            retireNativeTitleBarDragAtInputBoundary()
        }
        guard beginModifierDrag(
            button, target: entry, at: location, controller: controller
        ) else { return false }
        controller.noteUserAction()
        guard button == .right else { return true }
        state.modifierMouseResize = .init(
            token: token, workspaceId: workspace.id, monitorId: monitor.id, monitorRevision: manager.monitorRevision,
            appliedLocation: location
        )
        return true
    }

    private func beginModifierDrag(
        _ button: MouseButton, target: borrowing WindowState, at location: CGPoint,
        controller: WMController
    ) -> Bool {
        let token = target.token
        let workspaceId = target.workspaceId
        let source = MouseInputState.InteractionSource.mouse(button)
        guard let engine = controller.niriEngine, let window = engine.findNode(for: token, in: workspaceId)
        else { return false }
        if button == .left {
            return beginNiriGestureMove(
                window: window, engine: engine, wsId: workspaceId, at: location, source: source
            )
        }
        return beginNiriResize(window: window, engine: engine, wsId: workspaceId, at: location, source: source)
    }

    func handleModifierMouseMove(at location: CGPoint, released: Bool) {
        guard state.isMoving, state.activeInteractionSource == .mouse(.left), let controller else { return }
        let showingDrop = state.modifierDropFrame != nil
        let workspace = controller.niriEngine?.liveColumnMove?.workspaceId
        let manager = controller.workspaceManager
        guard !isInputSuppressed, controller.isEnabled, !controller.isOverviewOpen(),
              let workspace, let monitorId = manager.monitorIdShowingWorkspace(workspace),
              let monitor = manager.monitor(byId: monitorId),
              !manager.hasPendingNativeFullscreenTransition(in: workspace)
        else {
            cancelActiveMouseInteraction()
            return
        }
        let frame = monitor.frame
        var point = location
        if !frame.contains(location) {
            let monitors = manager.monitors
            for index in monitors.indices where monitors[index].frame.contains(location) {
                handleModifierCrossing(
                    at: location, released: released, from: workspace, to: monitors[index], controller: controller
                )
                return
            }
            point.x = location.x.clamped(to: frame.minX ... (frame.maxX - 1))
            point.y = location.y.clamped(to: frame.minY ... (frame.maxY - 1))
        }
        if showingDrop { hideModifierDrop() }
        if released {
            completeActiveMove(at: point)
        } else {
            updateActiveMove(at: point, on: monitor)
        }
    }

    func queueModifierMouseResize(at location: CGPoint) {
        guard let resize = state.modifierMouseResize,
              location != (resize.pendingLocation ?? resize.appliedLocation)
        else { return }
        if !resize.hasDisplayLink {
            guard controller?.layoutRefreshController
                .startModifierResizeDisplayLink(on: resize.monitorId.displayId) == true
            else {
                cancelModifierMouseResize()
                return
            }
            state.modifierMouseResize?.hasDisplayLink = true
        }
        state.modifierMouseResize?.pendingLocation = location
    }

    func tickModifierMouseResize(on displayId: CGDirectDisplayID) {
        guard let resize = state.modifierMouseResize, resize.monitorId.displayId == displayId,
              let location = resize.pendingLocation
        else { return }
        guard modifierMouseResizeTargetIsCurrent(resize) else {
            cancelModifierMouseResize()
            return
        }
        applyModifierResize(at: location)
    }

    func endModifierMouseResize(at location: CGPoint) {
        guard let resize = state.modifierMouseResize else { return }
        if modifierMouseResizeTargetIsCurrent(resize) { applyModifierResize(at: location) }
        cancelModifierMouseResize()
    }

    func cancelModifierMouseResize(settles: Bool = true) {
        guard let resize = state.modifierMouseResize else { return }
        if settles, resize.didChange, modifierMouseResizeTargetIsCurrent(resize) {
            completeActiveResize()
            return
        }
        controller?.niriEngine?.clearInteractiveResize()
        clearResizeInteractionState()
        NSCursor.arrow.set()
    }

    private func applyModifierResize(at location: CGPoint) {
        state.modifierMouseResize?.pendingLocation = nil
        guard state.modifierMouseResize?.appliedLocation != location else { return }
        state.modifierMouseResize?.appliedLocation = location
        if updateManagedResize(at: location) { state.modifierMouseResize?.didChange = true }
    }

    private func modifierMouseResizeTargetIsCurrent(_ resize: MouseInputState.ModifierMouseResize) -> Bool {
        guard let controller, controller.isEnabled, !isInputSuppressed,
              !controller.isOverviewOpen() else { return false }
        let manager = controller.workspaceManager
        return manager.monitorRevision == resize.monitorRevision
            && manager.monitorIdShowingWorkspace(resize.workspaceId) == resize.monitorId
            && !manager.hasPendingNativeFullscreenTransition(in: resize.workspaceId)
            && manager.entry(for: resize.token).map {
                $0.workspaceId == resize.workspaceId && $0.mode == .tiling && $0.layoutReason == .standard
                    && !manager.isWindowSuppressedByMacOS($0)
            } == true
    }
}

extension MouseEventHandler {
    enum FusionDoubleClickLookup {
        case pending
        case done(FusionDoubleClickCandidate?)
    }

    struct PressedStrip {
        let workspaceId: WorkspaceDescriptor.ID
        var doubleClick = FusionDoubleClickLookup.pending
    }

    func pressedStrip(at location: CGPoint) -> PressedStrip? {
        guard let controller,
              let workspaceId = workspaceIdForPointer(at: location) ?? controller.activeWorkspace()?.id
        else { return nil }
        return PressedStrip(workspaceId: workspaceId)
    }

    func handleMouseDownFromTap(
        at location: CGPoint,
        modifiers: CGEventFlags,
        button: MouseButton,
        windowIdUnderPointer: Int?,
        windowServerFramesAtMouseDown: [WindowToken: CGRect]?,
        strip: PressedStrip? = nil
    ) -> Bool {
        guard let controller else { return false }
        guard canHandleManagedMouseInteraction(controller: controller) else { return false }

        if shouldBlockOwnWindowInput(at: location) {
            return false
        }
        guard !state.isMoving, !state.isResizing else { return false }

        guard let strip = strip ?? pressedStrip(at: location) else { return false }

        if button == .left {
            recordPointerFocusIntent(
                at: location,
                strip: strip,
                windowIdUnderPointer: windowIdUnderPointer,
                windowServerFramesAtMouseDown: windowServerFramesAtMouseDown
            )
        }

        return false
    }

    private func recordPointerFocusIntent(
        at location: CGPoint,
        strip: PressedStrip,
        windowIdUnderPointer: Int?,
        windowServerFramesAtMouseDown: [WindowToken: CGRect]?
    ) {
        guard let controller else { return }
        state.awaitsNativeTitleBarDragTarget = windowIdUnderPointer == nil
        state.nativeTitleBarDragFallbackReleased = false
        let exact = nativeTitleBarDragCandidate(windowIdUnderPointer: windowIdUnderPointer)
        let exactToken = exact?.token
        let focusIntentToken = exactToken ?? (windowIdUnderPointer == nil
            ? geometricFocusIntentCandidate(at: location, in: strip)
            : nil)
        captureNativeCrossDisplayMove(for: focusIntentToken)
        captureNativeResizeStart(
            for: focusIntentToken,
            at: location,
            windowServerFramesAtMouseDown: windowServerFramesAtMouseDown
        )
        if let token = focusIntentToken {
            controller.axEventHandler.noteMouseFocusIntent(token: token)
        } else {
            controller.axEventHandler.noteUnmanagedPointerClick()
        }
        state.nativeTitleBarDragFallbackToken = exactToken == nil ? focusIntentToken : nil
        state.liveDragTracedDecline = nil
        if let exactToken {
            state.awaitsNativeTitleBarDragTarget = false
            let token = exactToken
            state.nativeTitleBarDrag = .init(token: token)
        }
    }

    func resizeEdges(for location: CGPoint, in frame: CGRect) -> ResizeEdge {
        var edges: ResizeEdge = location.x < frame.midX ? [.left] : [.right]
        edges.insert(location.y < frame.midY ? .bottom : .top)
        return edges
    }

    func shouldAcceptInteractionButton(_ button: MouseButton) -> Bool {
        state.activeInteractionSource == nil || state.activeInteractionSource == .mouse(button)
    }

    func isCapturedInteraction(_ button: MouseButton) -> Bool {
        tapInputs.capturedInteractionButton == button
    }
}

private let mouseWheelAxisEpsilon: CGFloat = 0.001

extension MouseEventHandler {
    private struct MouseWheelColumnDelta {
        var axis: MouseWheelColumnAxis
        var value: CGFloat
    }

    private enum MouseWheelColumnAxis {
        case horizontal
        case vertical
    }

    func handleScrollWheelFromTap(_ payload: MouseScrollIntake) {
        let modifiers = payload.modifiers
        guard let controller else { return }
        guard canHandleMouseWheel(controller: controller, at: payload.location) else { return }

        let isTrackpad = payload.momentumPhase != 0 || payload.phase != 0
        if isTrackpad {
            return
        }

        let requiredModifiers = controller.settings.gestures.scrollModifierKey.cgEventFlag
        guard Self.mouseWheelModifiersMatch(modifiers, required: requiredModifiers) else {
            resetMouseWheelTrackers()
            return
        }

        guard let columnDelta = Self.resolvedMouseWheelColumnDelta(
            deltaX: payload.deltaX,
            deltaY: payload.deltaY,
            allowVerticalFallback: modifiers.contains(.maskShift)
        ) else { return }
        guard let context = resolveScrollContext(at: payload.location) else { return }

        let delta = Self.scaledWheelAxisDelta(
            columnDelta.value,
            isContinuous: payload.isContinuous,
            sensitivity: controller.settings.gestures.mouseWheelSensitivity
        )
        let ticks: Int
        switch columnDelta.axis {
        case .horizontal:
            ticks = state.horizontalWheelTracker.accumulate(delta)
        case .vertical:
            ticks = state.verticalWheelTracker.accumulate(delta)
        }
        guard ticks != 0 else { return }
        controller.noteUserAction()

        applyMouseWheelColumnTicks(
            ticks,
            engine: context.engine,
            wsId: context.wsId,
            monitor: context.monitor
        )
    }

    private func canHandleMouseWheel(controller: WMController, at location: CGPoint) -> Bool {
        guard controller.isEnabled else {
            cancelActiveMouseInteraction()
            return false
        }
        guard controller.settings.gestures.scrollEnabled else { return false }
        if controller.isOverviewOpen() {
            cancelActiveMouseInteraction()
            return false
        }
        if shouldBlockOwnWindowGestureInput(at: location) { return false }
        guard !state.isResizing, !state.isMoving, !isLiveColumnDragActive else { return false }

        return true
    }

    private func applyMouseWheelColumnTicks(
        _ ticks: Int,
        engine: NiriLayoutEngine,
        wsId: WorkspaceDescriptor.ID,
        monitor: Monitor
    ) {
        guard let controller else { return }
        let geometry = controller.niriInteractionGeometry(for: monitor)
        let step = ticks > 0 ? 1 : -1
        let motion = controller.motionPolicy.snapshot()
        let orientation = resolvedNiriOrientation(
            engine: engine,
            workspaceId: wsId,
            monitor: monitor
        )

        if controller.workspaceManager.animationDriver.trackpadGestureActive(in: wsId) {
            return
        }

        let context = NiriInteractionContext(
            workspaceId: wsId,
            motion: motion,
            workingFrame: geometry.workingFrame,
            gaps: geometry.innerGap,
            orientation: orientation
        )
        let columns = engine.projectedColumns(in: wsId)
        var didApply = false
        var shouldStartAnimation = false
        controller.workspaceManager.withNiriViewportState(for: wsId) { vstate in
            for _ in 0 ..< abs(ticks) {
                guard advanceMouseWheelColumn(
                    step: step, engine: engine, columns: columns, context: context, viewportState: &vstate
                ) else { break }
                didApply = true
            }
            shouldStartAnimation = vstate.hasPendingOffsetAnimation
        }

        if didApply {
            controller.niriLayoutHandler.focusSelectedWindowAndRequestRelayout(
                in: wsId, raisesWindow: false, defersRetryRaise: true
            )
            if shouldStartAnimation {
                controller.layoutRefreshController.startScrollAnimation(for: wsId)
            }
        }
    }

    private func advanceMouseWheelColumn(
        step: Int, engine: NiriLayoutEngine, columns: [NiriProjectedColumn], context: NiriInteractionContext,
        viewportState: inout ViewportState
    ) -> Bool {
        guard let controller else { return false }
        let activeColumnIndex = engine.projectedActiveColumnIndex(
            state: viewportState,
            columns: columns,
            in: context.workspaceId
        )
        let targetColumnIndex = activeColumnIndex + step
        guard columns.indices.contains(targetColumnIndex),
              let currentNode = currentSelectionNode(
                  engine: engine,
                  wsId: context.workspaceId,
                  state: viewportState,
                  columns: columns
              ),
              let newNode = engine.focusColumn(
                  targetColumnIndex,
                  currentSelection: currentNode,
                  context: context,
                  state: &viewportState
              )
        else {
            return false
        }

        controller.niriLayoutHandler.activateNode(
            newNode,
            in: context.workspaceId,
            state: &viewportState,
            options: .init(
                activateWindow: true,
                ensureVisible: false,
                updateTimestamp: true,
                layoutRefresh: false,
                axFocus: false,
                startAnimation: false
            )
        )
        return true
    }

    nonisolated static func resolvedWheelAxisDelta(
        pointDelta: CGFloat, fixedPointDelta: CGFloat, isContinuous: Bool
    ) -> CGFloat {
        let delta = abs(pointDelta) > mouseWheelAxisEpsilon ? pointDelta : fixedPointDelta
        guard !isContinuous, abs(delta) > mouseWheelAxisEpsilon else { return delta }
        return delta > 0 ? niriWheelScrollTickAmount : -niriWheelScrollTickAmount
    }

    nonisolated static func scaledWheelAxisDelta(
        _ delta: CGFloat, isContinuous: Bool, sensitivity: Double
    ) -> CGFloat {
        guard isContinuous else { return delta }
        return delta * CGFloat(GestureSettings.normalizedMouseWheelSensitivity(sensitivity))
    }

    nonisolated static func mouseWheelModifiersMatch(_ modifiers: CGEventFlags, required: CGEventFlags) -> Bool {
        modifierFlagsMatch(modifiers, required: required)
    }

    private nonisolated static func resolvedMouseWheelColumnDelta(
        deltaX: CGFloat,
        deltaY: CGFloat,
        allowVerticalFallback: Bool
    ) -> MouseWheelColumnDelta? {
        if abs(deltaX) > mouseWheelAxisEpsilon {
            return MouseWheelColumnDelta(axis: .horizontal, value: deltaX)
        }
        guard allowVerticalFallback else {
            return nil
        }
        guard abs(deltaY) > mouseWheelAxisEpsilon else {
            return nil
        }
        return MouseWheelColumnDelta(axis: .vertical, value: deltaY)
    }
}

extension MouseEventHandler {
    func captureNativeCrossDisplayMove(for token: WindowToken?) {
        guard let controller,
              let token,
              let entry = controller.workspaceManager.entry(for: token),
              entry.mode == .tiling,
              !controller.axManager.isAwaitingFrameWrite(token.windowId),
              let frame = controller.axManager.lastAppliedFrame(for: token.windowId)
        else {
            state.nativeCrossDisplayMove = nil
            return
        }
        state.nativeCrossDisplayMove = .init(token: token, workspaceId: entry.workspaceId, startFrame: frame)
    }

    func settleNativeCrossDisplayMoveIfNeeded(_ entry: WindowState, observedFrame: CGRect?) -> Bool {
        guard let controller,
              controller.hasStartedServices,
              let move = state.nativeCrossDisplayMove,
              move.wasDragged,
              let point = move.releaseLocation,
              move.token == entry.token,
              move.workspaceId == entry.workspaceId,
              entry.mode == .tiling,
              case let .crossDisplay(drop) = classifyMoveLocation(
                  point, sourceToken: move.token, sourceWorkspaceId: move.workspaceId
              )
        else {
            state.nativeCrossDisplayMove = nil
            return false
        }
        if observedFrame == nil || observedFrame?.approximatelyEqual(
            to: move.startFrame, tolerance: FrameTolerance.screenMatch
        ) == true {
            var drag = state.nativeTitleBarDrag ?? .init(token: entry.token)
            drag.phase = .awaitingFrameChange
            state.nativeTitleBarDrag = drag
            return true
        }
        guard let observedFrame,
              abs(observedFrame.width - move.startFrame.width) <= FrameTolerance.screenMatch,
              abs(observedFrame.height - move.startFrame.height) <= FrameTolerance.screenMatch,
              !nativeWindowFrameMatchesManagedTarget(observedFrame, entry: entry),
              let plan = controller.crossDisplayDropPlan(for: drop)
        else {
            state.nativeCrossDisplayMove = nil
            return false
        }
        discardNativeTitleBarDragState()
        controller.axManager.cancelPendingFrameJobs(
            [(pid: entry.pid, windowId: entry.windowId)], reason: "native-cross-display-drop"
        )
        controller.performCrossDisplayDrop(plan)
        return true
    }
}

extension MouseEventHandler {
    func captureNativeResizeStart(
        for token: WindowToken?, at location: CGPoint,
        windowServerFramesAtMouseDown: [WindowToken: CGRect]?
    ) {
        state.nativeResizeStart = nil
        clearNativeResizeStartRejections()
        guard let controller else { return }
        let axManager = controller.axManager
        if state.awaitsNativeTitleBarDragTarget, let windowServerFramesAtMouseDown {
            for (candidate, bounds) in windowServerFramesAtMouseDown where candidate != token {
                if let write = axManager.inFlightFrameWrite(for: candidate),
                   Self.changesSize(write, from: axManager.lastAppliedFrame(for: candidate.windowId)),
                   Self.isNativeResizePress(at: location, in: ScreenCoordinateSpace.toAppKit(rect: bounds))
                {
                    state.nativeResizeStartRejections[candidate] = .sizeWrite
                }
            }
        }
        guard let token,
              let entry = controller.workspaceManager.entry(for: token),
              let axRef = entry.axRef,
              entry.layoutReason == .standard
        else { return }
        let appliedFrame = axManager.lastAppliedFrame(for: token.windowId)
        if let write = axManager.inFlightFrameWrite(for: token) {
            if Self.changesSize(write, from: appliedFrame) {
                state.nativeResizeStartRejections[token] = .sizeWrite
            }
            return
        }
        guard let frame = appliedFrame else { return }
        let observedFrame = if let windowServerFramesAtMouseDown {
            windowServerFramesAtMouseDown[token].map(ScreenCoordinateSpace.toAppKit(rect:))
        } else {
            nativeWindowFrameProvider(axRef)
        }
        guard observedFrame?.approximatelyEqual(to: frame, tolerance: FrameTolerance.frameWrite) == true else {
            state.nativeResizeStartRejections[token] = .frameMismatch
            return
        }
        state.nativeResizeStart = .init(token: token, frame: frame, location: location)
    }

    func clearNativeResizeStartRejections() {
        guard !state.nativeResizeStartRejections.isEmpty else { return }
        state.nativeResizeStartRejections.removeAll(keepingCapacity: true)
    }

    private static func changesSize(_ write: AppAXFrameWriteRequest, from frame: CGRect?) -> Bool {
        guard write.components.contains(.size) else { return false }
        guard let frame else { return true }
        return !axFrameMatches(frame, target: write.frame, components: .size)
    }

    func adoptNativeResizeIfEligible(
        _ drag: inout MouseInputState.NativeTitleBarDrag,
        entry: WindowState,
        observedFrame: CGRect?
    ) -> Bool {
        guard let controller else { return false }
        guard drag.pointerWasDragged,
              let start = nativeResizeStartFrame(drag, entry: entry),
              let observedFrame
        else { return false }
        let edges = Self.nativeResizeEdges(from: start, to: observedFrame, allowsCentred: true)
        guard !edges.isEmpty else { return false }
        if edges.contains([.left, .right]) || edges.contains([.top, .bottom]),
           !controller.isOnLandscapeDisplay(entry.workspaceId),
           drag.pressLocation.map({ Self.isNativeResizePress(at: $0, in: start) }) != true
        {
            return false
        }
        let completed = completedNativeResize(
            of: drag, edges: edges, from: start, observed: observedFrame, entry: entry
        )
        guard adoptNiriNativeResize(entry, edges: edges, from: start, to: completed, shownAt: observedFrame)
        else { return false }
        drag.adoptionStartFrame = nil
        drag.pendingWriteStartFrame = nil
        drag.liveStartFrame = nil
        drag.phase = .awaitingCorrection
        drag.receivedFrameChange = false
        return true
    }

    @discardableResult
    func adoptHostedNativeResize(_ entry: WindowState, from start: CGRect, to observed: CGRect) -> Bool {
        guard controller != nil,
              entry.target.hostedMetadata != nil, entry.mode == .tiling, entry.layoutReason == .standard,
              entry.hiddenState == nil else { return false }
        let edges = Self.nativeResizeEdges(from: start, to: observed, allowsCentred: true)
        guard !edges.isEmpty else { return false }
        return adoptNiriNativeResize(entry, edges: edges, from: start, to: observed, shownAt: observed)
    }

    private func nativeResizeStartFrame(
        _ drag: MouseInputState.NativeTitleBarDrag,
        entry: WindowState
    ) -> CGRect? {
        guard let controller, entry.layoutReason == .standard else { return nil }
        guard let start = drag.adoptionStartFrame else { return drag.pendingWriteStartFrame }
        if entry.target.hostedMetadata != nil || drag.lateResize { return start }
        guard !controller.axManager.isAwaitingFrameWrite(entry.windowId),
              controller.axManager.lastAppliedFrame(for: entry.windowId)?.approximatelyEqual(
                  to: start,
                  tolerance: FrameTolerance.frameWrite
              ) == true
        else {
            return nil
        }
        return start
    }

    static func nativeResizeEdges(from start: CGRect, to observed: CGRect, allowsCentred: Bool = false) -> ResizeEdge {
        func moved(_ before: CGFloat, _ after: CGFloat) -> Bool {
            abs(after - before) > FrameTolerance.screenMatch
        }
        let left = moved(start.minX, observed.minX)
        let right = moved(start.maxX, observed.maxX)
        let bottom = moved(start.minY, observed.minY)
        let top = moved(start.maxY, observed.maxY)
        guard !(left && right)
            || allowsCentred && isCentredResize(start.minX ... start.maxX, observed.minX ... observed.maxX),
            !(bottom && top)
            || allowsCentred && isCentredResize(start.minY ... start.maxY, observed.minY ... observed.maxY)
        else { return [] }
        var edges: ResizeEdge = []
        if left { edges.insert(.left) }
        if right { edges.insert(.right) }
        if bottom { edges.insert(.bottom) }
        if top { edges.insert(.top) }
        return edges
    }

    private static func nativeResizeLocation(
        _ edges: ResizeEdge,
        from start: CGRect,
        to observed: CGRect
    ) -> CGPoint {
        let dx: CGFloat = if edges.contains(.left) {
            observed.minX - start.minX
        } else if edges.contains(.right) {
            observed.maxX - start.maxX
        } else {
            0
        }
        let dy: CGFloat = if edges.contains(.bottom) {
            observed.minY - start.minY
        } else if edges.contains(.top) {
            observed.maxY - start.maxY
        } else {
            0
        }
        return CGPoint(x: start.minX + dx, y: start.minY + dy)
    }

    private func adoptNiriNativeResize(
        _ entry: WindowState,
        edges: ResizeEdge,
        from start: CGRect,
        to observed: CGRect,
        shownAt shown: CGRect
    ) -> Bool {
        let workspaceId = entry.workspaceId
        guard let controller,
              let engine = controller.niriEngine,
              let monitor = controller.workspaceManager.monitor(for: workspaceId),
              !controller.niriLayoutHandler.hasScrollAnimation(for: workspaceId),
              let window = engine.findNode(for: entry.token, in: workspaceId),
              engine.interactiveResizeTarget(windowId: window.id, in: workspaceId) != nil,
              let context = liveColumnContext(for: workspaceId)
        else {
            return false
        }
        let horizontal = context.orientation == .horizontal
        let primaryEdges = edges.intersection(horizontal ? [.left, .right] : [.top, .bottom])
        let secondary = edges.subtracting(primaryEdges)
        let secondarySpan = adoptedSecondarySpan(
            secondary, of: window, in: workspaceId, frames: (start, observed), orientation: context.orientation
        )
        guard !primaryEdges.isEmpty || secondarySpan != nil else { return false }

        let slide = fusionEdgeResizeSlide(
            around: window, in: workspaceId, resizedFrom: start, to: observed,
            includeStackMates: horizontal || !secondary.isEmpty
        )
        let changeStart = controller.niriLayoutHandler.layoutChangeStart(in: workspaceId)
        var changed = false
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { viewportState in
            if let secondarySpan {
                changed = adoptNiriSecondarySpan(
                    window,
                    span: secondarySpan,
                    frames: (start, observed),
                    context: context
                )
            }
            if !primaryEdges.isEmpty,
               resizeNiriPrimarySpan(
                   window,
                   edges: edges,
                   frames: (start, observed),
                   context: context,
                   state: &viewportState
               )
            {
                changed = true
            }
        }
        guard changed else { return false }
        confirmAdoptedNiriFrame(shown, for: entry, horizontal: horizontal, controller: controller)
        settleAdoptedNiriResize(window, sliding: slide, monitor: monitor, context: context)
        controller.niriLayoutHandler.recordLayoutChange(since: changeStart)
        return true
    }

    private func settleAdoptedNiriResize(
        _ window: NiriWindow,
        sliding slide: FusionEdgeResizeSlide?,
        monitor: Monitor,
        context: NiriInteractionContext
    ) {
        guard let slide else {
            settleNiriResize(window.token, in: context.workspaceId)
            return
        }
        settleFusionEdgeResize(window, sliding: slide, monitor: monitor, context: context)
    }

    private func confirmAdoptedNiriFrame(
        _ observed: CGRect,
        for entry: WindowState,
        horizontal: Bool,
        controller: WMController
    ) {
        guard entry.axRef != nil else { return }
        if horizontal {
            controller.axManager.confirmFrameWrite(for: entry.windowId, frame: observed)
        } else {
            controller.axManager.forceApplyNextFrame(for: entry.windowId)
        }
    }

    private func adoptNiriSecondarySpan(
        _ window: NiriWindow,
        span: CGFloat,
        frames: (start: CGRect, observed: CGRect),
        context: NiriInteractionContext
    ) -> Bool {
        guard let engine = controller?.niriEngine,
              let column = engine.findColumn(containing: window, in: context.workspaceId)
        else {
            return false
        }
        let siblings = engine.projectedWindows(in: column, workspaceId: context.workspaceId)
            .map { (window: $0, height: $0.height, width: $0.windowWidth) }
        let savedHeight = window.savedHeight
        let sizingMode = window.sizingMode
        engine.setWindowSecondarySpan(
            window,
            change: .setFixed(span),
            in: context.workspaceId,
            geometry: context.sizingGeometry
        )
        let horizontal = context.orientation == .horizontal
        let renderedSpan = horizontal ? frames.start.height : frames.start.width
        let applied = horizontal ? window.height : window.windowWidth
        guard case let .fixed(value) = applied else { return true }
        if abs(value - renderedSpan) > FrameTolerance.frameWrite,
           neighboursGiveWay(to: window, from: frames.start, to: frames.observed, context: context)
        {
            return true
        }
        for sibling in siblings {
            sibling.window.height = sibling.height
            sibling.window.windowWidth = sibling.width
        }
        window.savedHeight = savedHeight
        window.sizingMode = sizingMode
        return false
    }

    private func resizeNiriPrimarySpan(
        _ window: NiriWindow,
        edges: ResizeEdge,
        frames: (start: CGRect, observed: CGRect),
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        let horizontal = context.orientation == .horizontal
        let primaryEdges = edges.intersection(horizontal ? [.left, .right] : [.bottom, .top])
        let primary = centredPrimaryResize(
            primaryEdges, from: frames.start, to: frames.observed, orientation: context.orientation
        )
        guard let engine = controller?.niriEngine,
              let target = engine.interactiveResizeTarget(windowId: window.id, in: context.workspaceId)
        else { return false }
        engine.beginInteractiveResize(
            target: target, edges: primary.edges, startLocation: frames.start.origin,
            orientation: context.orientation, viewOffset: state.viewOffset
        )
        let onScreen = engine.visibleColumnsForShrinkToFit(around: target.column, context: context, state: state)
        guard engine.interactiveResizeUpdate(
            currentLocation: Self.nativeResizeLocation(primary.edges, from: frames.start, to: primary.observed),
            monitorFrame: context.workingFrame,
            gaps: LayoutGaps(horizontal: context.gaps, vertical: context.gaps),
            viewportState: { $0(&state) }
        ) else {
            engine.clearInteractiveResize()
            return false
        }
        engine.clearInteractiveResize()
        keepCentredResizeInPlace(window, primary, context: context, state: &state)
        if !onScreen.isEmpty {
            engine.shrinkVisibleColumnsToFit(around: target.column, onScreen: onScreen, context: context, state: &state)
        }
        return true
    }

    func nativeResizeTarget(
        of drag: MouseInputState.NativeTitleBarDrag,
        from start: CGRect,
        observed: CGRect,
        entry: WindowState
    ) -> CGSize? {
        guard let controller,
              let press = drag.pressLocation,
              let release = drag.releaseLocation,
              entry.axRef != nil
        else { return nil }
        let edges = Self.nativeResizeEdges(from: start, to: observed, allowsCentred: true)
        guard !edges.isEmpty else { return nil }
        let dx = release.x - press.x
        let dy = release.y - press.y
        func span(_ length: CGFloat, low: Bool, high: Bool, delta: CGFloat, pressedHigh: Bool) -> CGFloat {
            switch (low, high) {
            case (true, true): length + 2 * (pressedHigh ? delta : -delta)
            case (false, true): length + delta
            case (true, false): length - delta
            case (false, false): length
            }
        }
        let reported = controller.workspaceManager.cachedConstraints(for: entry.token, maxAge: .greatestFiniteMagnitude)
            ?? .unconstrained
        let constraints = reported.isFixed ? WindowSizeConstraints.unconstrained : reported
        let learned = controller.workspaceManager.observedSizeEvidence(for: entry.token)?.minSize ?? .zero
        func clamped(_ value: CGFloat, min minimum: CGFloat, max maximum: CGFloat) -> CGFloat {
            let floor = max(value, minimum)
            return maximum > 0 ? min(floor, maximum) : floor
        }
        return CGSize(
            width: clamped(
                span(
                    start.width,
                    low: edges.contains(.left),
                    high: edges.contains(.right),
                    delta: dx,
                    pressedHigh: press.x >= start.midX
                ),
                min: max(constraints.minSize.width, learned.width),
                max: constraints.maxSize.width
            ),
            height: clamped(
                span(
                    start.height,
                    low: edges.contains(.bottom),
                    high: edges.contains(.top),
                    delta: dy,
                    pressedHigh: press.y >= start.midY
                ),
                min: max(constraints.minSize.height, learned.height),
                max: constraints.maxSize.height
            )
        )
    }
}
