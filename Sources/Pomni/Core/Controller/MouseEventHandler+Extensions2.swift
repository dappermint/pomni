// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension MouseEventHandler {
    var isCarryingWindowByGesture: Bool {
        state.activeInteractionSource == .trackpadGesture && state.isMoving
    }

    var isInputSuppressed: Bool {
        guard let controller else { return true }
        return controller.isLockScreenActive || controller.isFrontmostAppLockScreen()
    }

    var trackpadGestureConfig: TrackpadGestureIntent.Config? {
        guard let controller else { return nil }
        let settings = controller.settings
        let overviewState = controller.windowActionHandler.overviewState
        let isOverviewOpen = overviewState.isOpen
        return TrackpadGestureIntent.Config(
            columnScrollEnabled: settings.gestures.scrollEnabled && !isOverviewOpen,
            columnScrollFingerCount: settings.gestures.fingerCount.rawValue,
            workspaceSwipeEnabled: settings.gestures.workspaceSwipeEnabled && !isOverviewOpen,
            workspaceSwipeFingerCount: settings.gestures.workspaceSwipeFingerCount.rawValue,
            workspaceSwipeAxis: settings.gestures.workspaceSwipeAxis,
            overviewAction: settings.overview.enabled && settings.gestures.overviewGestureEnabled
                ? overviewState.gestureAction : nil,
            overviewFingerCount: settings.gestures.overviewGestureFingerCount.rawValue,
            windowMoveEnabled: settings.gestures.windowMoveEnabled && !isOverviewOpen,
            windowMoveFingerCount: settings.gestures.windowMoveFingerCount.rawValue,
            windowResizeEnabled: settings.gestures.windowResizeEnabled && !isOverviewOpen,
            windowResizeFingerCount: settings.gestures.windowResizeFingerCount.rawValue
        )
    }

    var steadyTouchFrameFloor: Int {
        guard tapInputs.gesturePhase == .idle, let config = trackpadGestureConfig else { return 0 }
        return config.minimumFingerCount
    }

    var overviewGestureInteractive: Bool {
        controller?.motionPolicy.animationsEnabled == true
    }

    func dispatchMouseMoved(
        at location: CGPoint,
        modifiersRawValue _: UInt64 = 0,
        windowIdUnderPointer _: Int? = nil
    ) {
        guard !isInputSuppressed else {
            handleInputSuppressionBegan()
            resetHoveredEdgesIfNeeded()
            return
        }
        controller?.mouseWarpHandler.handleMouseWarpMoved(at: location)
        recordMouseWarpSample()
        if let controller, controller.isEnabled, !controller.isOverviewOpen() {
            controller.workspaceBarManager.handleAutoHideMouseMoved(at: location)
        }
        if !state.isResizing {
            resetHoveredEdgesIfNeeded()
        }
    }

    @discardableResult
    func dispatchMouseDown(
        at location: CGPoint,
        modifiers: CGEventFlags,
        button: MouseButton = .left,
        windowIdUnderPointer: Int? = nil,
        windowServerFramesAtMouseDown: [WindowToken: CGRect]? = nil,
        strip: PressedStrip? = nil
    ) -> Bool {
        guard !isInputSuppressed else {
            handleInputSuppressionBegan()
            return false
        }
        guard controller != nil, !isCarryingWindowByGesture else { return false }
        controller?.noteUserAction()
        if button == .left {
            state.leftPressLocation = location
            state.leftPressModifiers = modifiers
            state.leftPressWasDragged = false
        }
        let blocked = shouldBlockOwnWindowInput(at: location, windowIdUnderPointer: windowIdUnderPointer)
        if blocked {
            return false
        }
        if button == .left {
            clearNativeTitleBarDrag()
        }
        let suppress = handleMouseDownFromTap(
            at: location,
            modifiers: modifiers,
            button: button,
            windowIdUnderPointer: windowIdUnderPointer,
            windowServerFramesAtMouseDown: windowServerFramesAtMouseDown,
            strip: strip
        )
        return suppress
    }

    func dispatchMouseDragged(at location: CGPoint, button: MouseButton = .left) {
        guard !isInputSuppressed else {
            handleInputSuppressionBegan()
            return
        }
        guard !isCarryingWindowByGesture else { return }
        warpDraggedPointer(at: location)
        controller?.workspaceBarManager.handleAutoHideMouseMoved(at: location)
        confirmNativeMouseDrag(at: location, button: button)
        if ownWindowInterruptsDrag(button, at: location) {
            cancelActiveMouseInteraction()
            return
        }
        handleMouseDraggedFromTap(at: location, button: button)
    }

    func dispatchMouseUp(at location: CGPoint, button: MouseButton = .left) {
        guard !isInputSuppressed else {
            handleInputSuppressionBegan()
            return
        }
        guard !isCarryingWindowByGesture else { return }
        if button == .left {
            state.leftReleaseLocation = location
        }
        markNativeTitleBarDragFallbackReleased(button: button, at: location)
        finishNativeTitleBarDragIfNeeded(button: button)
        if button == .left {
            endCarriedWindowMove(at: location)
            runDeferredClickScroll()
            if !state.isMoving, !state.isResizing, let controller {
                controller.surfaceReconciler.recheckOverlayOrderingAfterMouseUp(at: location, in: controller)
            }
        }
        if !isCapturedInteraction(button), shouldBlockOwnWindowInput(at: location) {
            cancelActiveMouseInteraction()
            return
        }
        handleMouseUpFromTap(at: location, button: button)
    }

    func dispatchScrollWheel(_ payload: MouseScrollIntake) {
        guard !isInputSuppressed else {
            handleInputSuppressionBegan()
            return
        }
        handleScrollWheelFromTap(payload)
    }

    func receiveTapMouseMoved(
        at location: CGPoint,
        modifiersRawValue: UInt64,
        windowIdUnderPointer: Int? = nil
    ) {
        EventIntake.post(
            .mouseMoved(
                location: location,
                modifiersRawValue: modifiersRawValue,
                windowIdUnderPointer: windowIdUnderPointer
            )
        )
    }

    func receiveTapOtherMouseButton(type: CGEventType, button: Int64, modifiers: CGEventFlags = []) -> Bool {
        if tapInputs.capturedOtherMouseButton == button {
            if type == .otherMouseUp {
                tapInputs.capturedOtherMouseButton = nil
            }
            return true
        }
        guard type == .otherMouseDown, let controller else { return false }
        if isOverviewMouseButton(button, controller: controller) {
            return captureOverviewMouseButton(button, controller: controller)
        }
        guard canCaptureOtherMouseButton(controller),
              controller.hotkeys.dispatchMouseButton(button, flags: modifiers)
        else { return false }
        tapInputs.capturedOtherMouseButton = button
        return true
    }

    private func isOverviewMouseButton(_ button: Int64, controller: WMController) -> Bool {
        OverviewInputSettingsValidation.mouseButtons.contains(button)
            && controller.settings.overview.enabled
            && controller.settings.overview.mouseButton == button
    }

    private func captureOverviewMouseButton(_ button: Int64, controller: WMController) -> Bool {
        flushQueuedTapEventsBeforeImmediateDispatch()
        guard canCaptureOtherMouseButton(controller), !isTrackpadSwipeSessionActive,
              !nativeTitleBarDragBlocksOverview, !state.awaitsNativeTitleBarDragTarget
        else { return false }
        tapInputs.capturedOtherMouseButton = button
        controller.windowActionHandler.toggleOverview()
        return true
    }

    private func canCaptureOtherMouseButton(_ controller: WMController) -> Bool {
        controller.isEnabled && !isInputSuppressed
            && tapInputs.capturedOtherMouseButton == nil && tapInputs.capturedInteractionButton == nil
            && !state.isMoving && !state.isResizing
    }

    @discardableResult
    func receiveTapMouseDown(
        at location: CGPoint,
        modifiers: CGEventFlags,
        button: MouseButton = .left,
        clickCount: Int64 = 1,
        queuedLeftPress: LeftMouseDownIntake? = nil,
        authoritative: Bool = false
    ) -> Bool {
        if isCarryingWindowByGesture, !isInputSuppressed { return false }
        let blocked = shouldBlockOwnWindowInput(at: location)
        prepareForMouseDown(button, blocked: blocked, queued: queuedLeftPress != nil)
        var strip = button == .left ? pressedStrip(at: location) : nil
        if button == .left {
            armFusionDoubleClick(at: location, modifiers: modifiers, clickCount: clickCount, in: &strip)
        }
        if authoritative, button == .left, clickCount == 2,
           handleFusionDoubleClick(at: location, modifiers: modifiers)
        {
            return true
        }
        let suppress = dispatchMouseDown(
            at: location,
            modifiers: modifiers,
            button: button,
            windowServerFramesAtMouseDown: queuedLeftPress?.windowServerFrames,
            strip: strip
        )
        if !blocked, let queuedLeftPress, state.awaitsNativeTitleBarDragTarget {
            state.nativeTitleBarDragPressTimestamp = queuedLeftPress.timestamp
            if let target = queuedLeftPress.dragTarget {
                dispatchAnnotatedLeftMouseDragged(at: target.location, windowIdUnderPointer: target.windowId)
            }
        }
        return suppress
    }

    private func prepareForMouseDown(_ button: MouseButton, blocked: Bool, queued: Bool) {
        if blocked {
            if !queued { dropPendingTapMovement() }
            if button == .left, !isInputSuppressed,
               state.nativeTitleBarDrag == nil,
               state.awaitsNativeTitleBarDragTarget,
               state.nativeTitleBarDragFallbackReleased
            {
                retireNativeTitleBarDragAtInputBoundary()
            }
        } else {
            if !queued { flushQueuedTapEventsBeforeImmediateDispatch() }
            if button == .left, !isInputSuppressed {
                state.liveDropScroll = nil
                retireNativeTitleBarDragAtInputBoundary()
            }
        }
    }

    func receiveTapMouseDragged(at location: CGPoint, button: MouseButton = .left) {
        if !isInputSuppressed {
            guard !isCarryingWindowByGesture else { return }
            confirmNativeMouseDrag(at: location, button: button)
        }
        EventIntake.post(.mouseDragged(button: button, location: location))
    }

    func dispatchAnnotatedLeftMouseDragged(at location: CGPoint, windowIdUnderPointer: Int?) {
        guard state.awaitsNativeTitleBarDragTarget else { return }
        if isCapturingPerformance { recordCGEvent(.leftMouseDragged) }
        receiveAnnotatedNativeMouseDragged(at: location, windowIdUnderPointer: windowIdUnderPointer)
    }

    private static func crossedResizeEdge(from press: CGPoint, to point: CGPoint, in frame: CGRect) -> Bool {
        guard frame.contains(press) else { return false }
        let inset = NiriLayoutEngine.doubleClickEdgeInset
        return press.x >= frame.maxX - inset && point.x >= frame.maxX
            || press.x < frame.minX + inset && point.x < frame.minX
            || press.y >= frame.maxY - inset && point.y >= frame.maxY
            || press.y < frame.minY + inset && point.y < frame.minY
    }

    func receiveAnnotatedNativeMouseDragged(at location: CGPoint, windowIdUnderPointer: Int?) {
        guard state.awaitsNativeTitleBarDragTarget,
              state.nativeTitleBarDrag == nil,
              let windowIdUnderPointer,
              let entry = controller?.workspaceManager.entry(forWindowId: windowIdUnderPointer),
              entry.mode == .tiling
        else {
            if state.awaitsNativeTitleBarDragTarget, state.nativeTitleBarDrag == nil {
            }
            if windowIdUnderPointer != nil || state.nativeTitleBarDragFallbackReleased {
                rejectNativeTitleBarDragTarget()
            }
            return
        }
        let released = state.nativeTitleBarDragFallbackReleased
        let fallbackToken = state.nativeTitleBarDragFallbackToken
        var target = entry.token
        if let fallbackToken, fallbackToken != target {
            if released {
                retainNativeResizeCorrection(for: fallbackToken)
            } else if let start = state.nativeResizeStart, start.token == fallbackToken,
                      Self.crossedResizeEdge(from: start.location, to: location, in: start.frame)
            {
                target = fallbackToken
            }
        }
        correctDeferredNativeResizeFrameIfNeeded(excluding: target)
        state.awaitsNativeTitleBarDragTarget = false
        state.nativeTitleBarDragFallbackToken = nil
        state.nativeTitleBarDragFallbackReleased = false
        state.nativeTitleBarDrag = .init(token: target)
        if let fallbackToken { recheckRetainedNativeResizeCorrection(for: fallbackToken) }
        if state.nativeCrossDisplayMove?.token != target {
            captureNativeCrossDisplayMove(for: target)
        }
        confirmNativeMouseDrag(at: location, button: .left)
        if released { finishNativeTitleBarDragIfNeeded(button: .left) }
    }

    func receiveTapMouseUp(at location: CGPoint, button: MouseButton = .left, drainPendingEvents: Bool = true) {
        if isCarryingWindowByGesture, !isInputSuppressed { return }
        markNativeTitleBarDragFallbackReleased(button: button, at: location)
        defer {
            if tapInputs.capturedInteractionButton == button {
                tapInputs.capturedInteractionButton = nil
            }
        }
        if drainPendingEvents {
            if !isCapturedInteraction(button), shouldBlockOwnWindowInput(at: location) {
                dropPendingTapMovement()
            } else {
                flushQueuedTapEventsBeforeImmediateDispatch()
            }
        }
        dispatchMouseUp(at: location, button: button)
    }

    func receiveTapGestureEvent(_ snapshot: GestureEventSnapshot) {
        guard !isInputSuppressed else {
            handleInputSuppressionBegan()
            return
        }
        guard shouldProcessGestureFrame(snapshot) else { return }
        if shouldBlockOwnWindowGestureInput(at: snapshot.location) {
            dropPendingTapMovement()
        } else {
            flushQueuedTapEventsBeforeImmediateDispatch()
        }
        handleGestureEvent(snapshot)
    }

    private func shouldProcessGestureFrame(_ snapshot: GestureEventSnapshot) -> Bool {
        guard tapInputs.gesturePhase == .idle else { return true }
        let activeTouchCount = Self.activeTouchCount(in: snapshot.touches)
        guard activeTouchCount > 0 else {
            state.suppressGestureStartUntilAllTouchesLift = false
            tapInputs.consumeTrackpadScrollUntilAllTouchesLift = false
            return true
        }
        if state.suppressGestureStartUntilAllTouchesLift { return canRearmDroppedGesture(to: activeTouchCount) }
        guard let config = trackpadGestureConfig else { return false }
        return TrackpadGestureIntent.allowsGestureStart(config, fingerCount: activeTouchCount)
    }

    private func canRearmDroppedGesture(to activeTouchCount: Int) -> Bool {
        guard let droppedFingerCount = state.droppedGestureContext?.fingerCount,
              activeTouchCount > droppedFingerCount,
              let config = trackpadGestureConfig
        else { return false }
        return TrackpadGestureIntent.allowsRearm(
            config,
            from: droppedFingerCount,
            overviewAction: state.droppedGestureContext?.overviewAction,
            to: activeTouchCount
        )
    }

    nonisolated static func activeTouchCount(in touches: [GestureTouchSample]) -> Int {
        touches.count(where: { $0.phase != .ended && $0.phase != .cancelled })
    }

    func dropPendingTapEvents() {
        eventIntake.removePendingMouseEvents(includingButtons: true)
    }

    private func dropPendingTapMovement() {
        eventIntake.removePendingMouseEvents(includingButtons: false)
    }

    private func flushQueuedTapEventsBeforeImmediateDispatch() {
        eventIntake.drainNow()
    }

    func dispatchQueuedMouseDragged(at location: CGPoint, button: MouseButton) {
        guard !isInputSuppressed else {
            handleInputSuppressionBegan()
            return
        }
        guard !isCarryingWindowByGesture else { return }
        warpDraggedPointer(at: location)
        controller?.workspaceBarManager.handleAutoHideMouseMoved(at: location)
        confirmNativeMouseDrag(at: location, button: button)
        if ownWindowInterruptsDrag(button, at: location) {
            cancelActiveMouseInteraction()
            return
        }
        handleMouseDraggedFromTap(at: location, button: button, requirePressedButtonCheck: false)
    }

    private func ownWindowInterruptsDrag(_ button: MouseButton, at location: CGPoint) -> Bool {
        !isCapturedInteraction(button) && !isLiveColumnDragActive && liveDragSession?.carriedWindow == nil
            && shouldBlockOwnWindowInput(at: location)
    }

    private func warpDraggedPointer(at location: CGPoint) {
        controller?.mouseWarpHandler.handleMouseWarpMoved(at: location)
        recordMouseWarpSample()
    }
}

extension MouseEventHandler {
    func beginNiriGestureMove(
        window: NiriWindow, engine: NiriLayoutEngine, wsId: WorkspaceDescriptor.ID, at location: CGPoint,
        source: MouseInputState.InteractionSource = .trackpadGesture
    ) -> Bool {
        guard let controller, liveDragSession == nil, let context = liveColumnContext(for: wsId)
        else { return false }
        finishPendingLiveStackDrop()
        guard let frame = window.renderedFrame ?? window.frame else { return false }
        let start = controller.niriLayoutHandler.layoutChangeStart(in: wsId)
        let began = controller.workspaceManager.withNiriViewportState(
            for: wsId, committingIf: { $0 },
            { viewport in
                engine.liveColumnMoveBegin(
                    windowId: window.id, windowToken: window.token, canCarry: true, context: context, state: &viewport
                )
            }
        )
        guard began else { return false }

        state.isMoving = true
        state.moveLayout = .niri
        state.activeInteractionSource = source
        startCarryingNiriWindow(
            .init(token: window.token, anchorLocation: location, startFrame: frame), in: context, layoutStart: start,
            referenceOffset: context.primaryStart(of: frame) + context.primarySpan(of: frame) / 2
                - context.primaryCoordinate(of: location)
        )
        engine.liveColumnMove?.floatingFrame = frame
        livePointer.location = location
        recordLivePointerSample(location)
        NSCursor.closedHand.set()
        return true
    }

    func beginNiriResize(
        window tiledWindow: NiriWindow,
        engine: NiriLayoutEngine,
        wsId: WorkspaceDescriptor.ID,
        at location: CGPoint,
        source: MouseInputState.InteractionSource
    ) -> Bool {
        guard let controller,
              let monitor = controller.workspaceManager.monitor(for: wsId),
              let frame = tiledWindow.renderedFrame ?? tiledWindow.frame,
              let target = engine.interactiveResizeTarget(windowId: tiledWindow.id, in: wsId)
        else { return false }

        let edges = resizeEdges(for: location, in: frame)
        let orientation = resolvedNiriOrientation(
            engine: engine,
            workspaceId: wsId,
            monitor: monitor
        )
        controller.niriLayoutHandler.cancelActiveAnimations(for: wsId, finishFocusWarp: false)
        let currentViewOffset = controller.workspaceManager.niriViewportState(for: wsId).viewOffset
        engine.beginInteractiveResize(
            target: target, edges: edges, startLocation: location, orientation: orientation,
            viewOffset: currentViewOffset
        )

        state.isResizing = true
        state.resizeLayout = .niri
        state.activeInteractionSource = source
        tapInputs.capturedInteractionButton = source.mouseButton
        state.currentHoveredEdges = edges
        edges.cursor.set()

        return true
    }
}

extension MouseEventHandler {
    var isTrackpadSwipeSessionActive: Bool {
        tapInputs.gesturePhase != .idle
    }

    var isViewportGestureActive: Bool {
        switch tapInputs.gesturePhase {
        case .idle:
            false
        case .armed:
            state.lockedGestureContext?.columnScrollCandidate == true
        case .committed:
            state.activeGestureMode == .columnScroll
        }
    }

    var isInteractiveGestureActive: Bool {
        state.isMoving || state.isResizing || isViewportGestureActive || isLiveColumnDragActive
    }

    func handleExpiredViewportGesture(
        in workspaceId: WorkspaceDescriptor.ID,
        sessionID: AnimationDriver.GestureSessionID
    ) {
        terminateViewportGesture(
            in: workspaceId,
            sessionID: sessionID,
            disposition: .viewportAlreadySettled
        )
    }

    @discardableResult
    func terminateViewportGesture(
        in workspaceId: WorkspaceDescriptor.ID,
        sessionID: AnimationDriver.GestureSessionID,
        disposition: ViewportGestureTerminationDisposition
    ) -> Bool {
        guard tapInputs.gesturePhase == .committed,
              state.lockedGestureContext?.workspaceId == workspaceId,
              state.activeGestureMode == .columnScroll,
              state.viewportGestureSessionID == sessionID
        else { return false }
        let liveSessionID = controller?.workspaceManager.animationDriver.gestureSessionID(in: workspaceId)
        guard liveSessionID == sessionID || disposition == .viewportAlreadySettled && liveSessionID == nil else {
            return false
        }
        retainConsumedTrackpadSession()
        switch disposition {
        case .settleLiveOffset:
            cancelCommittedGestureViewportState(for: workspaceId)
        case .settleLiveOffsetWithoutRelayout:
            cancelCommittedGestureViewportState(for: workspaceId, requestRelayout: false)
        case .viewportAlreadySettled:
            break
        }
        if disposition != .viewportAlreadySettled {
            state.suppressGestureStartUntilAllTouchesLift = true
            tapInputs.consumeTrackpadScrollUntilAllTouchesLift = true
            tapInputs.suppressTrackpadMomentumScroll = true
        }
        resetGestureState(settleViewportGesture: false)
        return true
    }

    func handleInputSuppressionBegan() {
        clearNativeTitleBarDrag()
        cancelActiveMouseInteraction()
        dropPendingTapEvents()
        resetMouseWheelTrackers()
        abortActiveGestureIfNeeded()
        clearGestureLatches()
        clearConsumedTrackpadSessions()
    }

    func handleAppVisibilityChanged() {
        clearNativeTitleBarDrag()
        cancelActiveMouseInteraction()
        dropPendingTapEvents()
        resetMouseWheelTrackers()
        abortActiveGestureIfNeeded()
        clearGestureLatches()
    }

    func resetMouseWheelTrackers() {
        state.horizontalWheelTracker.reset()
        state.verticalWheelTracker.reset()
    }

    func cancelActiveMouseInteraction() {
        guard let controller else { return }
        cancelLiveCrossDisplayMove()
        cancelLiveColumnDrag()
        let wasActive = state.isMoving || state.isResizing

        if state.isMoving {
            let restoredWorkspace = controller.niriEngine?.interactiveMove?.workspaceId
                ?? state.lockedGestureContext?.workspaceId
            controller.niriEngine?.interactiveMoveCancel()
            clearMoveInteractionState()
            restoreManagedMove(in: restoredWorkspace)
        }

        if state.modifierMouseResize != nil {
            cancelModifierMouseResize()
        } else if state.isResizing {
            if state.gestureOwnsWindowInteraction {
                rollBackGestureResize()
            } else {
                finishActiveResize()
            }
            clearResizeInteractionState()
        }

        resetHoveredEdgesIfNeeded()
        if wasActive {
            NSCursor.arrow.set()
        }
    }

    func recoverAfterTapDisable() {
        cancelActiveMouseInteraction()
        let pressedButtons = pressedMouseButtonsProvider()
        if pressedButtons & MouseButton.right.pressedMask == 0 {
            inputTapThread.clearRightResizePress()
        }
        if pressedButtons & MouseButton.left.pressedMask == 0 {
            inputTapThread.clearLeftMovePress()
            finishNativeTitleBarDragIfNeeded(button: .left)
        }
        if let button = tapInputs.capturedInteractionButton, pressedButtons & button.pressedMask == 0 {
            tapInputs.capturedInteractionButton = nil
        }
        if let button = tapInputs.capturedOtherMouseButton, pressedButtons & (1 << Int(button)) == 0 {
            tapInputs.capturedOtherMouseButton = nil
        }
    }

    private func finishActiveResize() {
        finishNiriResize()
    }

    private func finishNiriResize() {
        guard let controller, let engine = controller.niriEngine, let resize = engine.interactiveResize else { return }
        let workspaceId = resize.workspaceId
        let resizedToken = (engine.findNode(by: resize.windowId, in: workspaceId) as? NiriWindow)?.token
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId), let resizedToken else {
            engine.clearInteractiveResize()
            return
        }
        let geometry = controller.niriInteractionGeometry(for: monitor)
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { viewportState in
            engine.interactiveResizeEnd(
                motion: controller.motionPolicy.snapshot(),
                state: &viewportState,
                workingFrame: geometry.workingFrame,
                gaps: geometry.innerGap,
                preservesSelection: state.modifierMouseResize != nil
            )
        }
        settleNiriResize(resizedToken, in: workspaceId)
    }

    func settleNiriResize(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) {
        guard let controller else { return }
        controller.workspaceManager.recordLayoutOperation(
            .interactiveResizeEnded(token: token),
            in: workspaceId,
            source: .mouse
        )
        if controller.workspaceManager.animationDriver.hasMotion(in: workspaceId) {
            controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
        } else if controller.hasStartedServices {
            controller.layoutRefreshController.requestImmediateRelayout(reason: .interactiveGesture)
        }
    }

    func resetHoveredEdgesIfNeeded() {
        if !state.currentHoveredEdges.isEmpty {
            NSCursor.arrow.set()
            state.currentHoveredEdges = []
        }
    }

    func handleMouseUpFromTap(at location: CGPoint, button: MouseButton) {
        guard let controller else { return }
        if controller.isOverviewOpen() {
            cancelActiveMouseInteraction()
            return
        }
        if state.isMoving {
            guard shouldAcceptInteractionButton(button) else { return }
            completeActiveMove(at: location)
            return
        }

        guard state.isResizing else { return }
        guard shouldAcceptInteractionButton(button) else { return }
        completeActiveResize()
    }

    func clearMoveInteractionState() {
        if state.modifierDropFrame != nil { hideModifierDrop() }
        if state.gestureOwnsWindowInteraction { controller?.hotkeys.onWindowGestureEscape = nil }
        state.isMoving = false
        state.moveLayout = nil
        state.activeInteractionSource = nil
    }

    func clearResizeInteractionState() {
        if state.gestureOwnsWindowInteraction { controller?.hotkeys.onWindowGestureEscape = nil }
        state.isResizing = false
        state.activeInteractionSource = nil
        state.resizeLayout = nil
        state.currentHoveredEdges = []
        if let resize = state.modifierMouseResize {
            state.modifierMouseResize = nil
            tapInputs.capturedInteractionButton = nil
            controller?.layoutRefreshController.stopModifierResizeDisplayLink(on: resize.monitorId.displayId)
        }
    }

    func completeActiveMove(at location: CGPoint) {
        endCarriedWindowMove(at: location)
    }

    func completeActiveResize() {
        finishActiveResize()
        clearResizeInteractionState()
        NSCursor.arrow.set()
    }
}

extension MouseEventHandler {
    @discardableResult
    func updateLiveColumnDrag(at location: CGPoint, immediate: Bool = false, drawing frame: CGRect? = nil) -> Bool {
        cancelLiveDragFollowUp()
        return runLiveColumnDragPass(at: location, immediate: immediate, drawing: frame)
    }

    private func scheduleLiveDragFollowUp() {
        guard liveDragSession != nil, liveDragSession?.followUp == nil else { return }
        liveDragSession?.followUp = scheduleLiveDragTimer(after: 0) { [weak self] in
            self?.runLiveDragFollowUp()
        }
    }

    private func runLiveDragFollowUp() {
        guard liveDragSession?.followUp != nil else { return }
        liveDragSession?.followUp = nil
        guard let location = livePointer.location else { return }
        updateLiveColumnDrag(at: location)
    }

    func cancelLiveDragFollowUp() {
        liveDragSession?.followUp?.invalidate()
        liveDragSession?.followUp = nil
    }

    private func runLiveColumnDragPass(at location: CGPoint, immediate: Bool, drawing frame: CGRect?) -> Bool {
        guard isLiveColumnDragActive,
              let controller,
              let engine = controller.niriEngine,
              let move = engine.liveColumnMove,
              move.windowToken == (liveDragSession?.carriedWindow?.token ?? state.nativeTitleBarDrag?.token)
        else {
            endLiveDragSession()
            return false
        }
        let (workspaceId, token) = (move.workspaceId, move.windowToken)
        let slowed = livePointerHasSlowed(at: liveDragClock())
        let updateLabel = slowed ? "update slowed=1" : "update slowed=0"
        guard let monitor = liveDragMonitor(in: workspaceId, at: location, label: updateLabel, controller: controller)
        else { return false }
        let context = liveColumnContext(for: workspaceId, engine: engine, monitor: monitor, controller: controller)
        var refreshed = false
        defer {
            if let frame, !refreshed {
                controller.layoutRefreshController.renderCarriedWindow(
                    token, frame: frame, engine: engine, monitor: monitor, context: context
                )
            }
        }
        trackLiveEdgeZone(at: location, monitorFrame: monitor.frame, orientation: context.orientation)
        let reference = liveDragReference(location, orientation: context.orientation)
        let manager = controller.workspaceManager
        let viewport = manager.niriViewportState(for: workspaceId)
        var strip = engine.liveColumnStrip(context: context, state: viewport)
        traceLiveStrip(updateLabel, in: workspaceId, at: location, strip: strip, viewport: viewport)
        publishLiveDragHold(on: monitor, strip: strip, context: context, state: viewport)
        let gate = liveEdgeScrollGate(home: move.home, at: reference, engine: engine, workspaceId: workspaceId)
        guard gate != .blocked else { return false }
        if gate == .stopped {
            strip = engine.liveColumnStrip(context: context, state: manager.niriViewportState(for: workspaceId))
        }
        if move.phase == .settling, !hasPendingLiveColumnAnimation(in: workspaceId, engine: engine) {
            engine.liveColumnMoveSettled()
        }

        let immediate = immediate || gate == .stopped
        let now = liveDragClock()
        let step = runLiveColumnMoveUpdate(
            .init(cursor: reference, time: immediate ? nil : now, slowed: slowed),
            windowMidX: liveDragWindowMidX(location, orientation: context.orientation),
            engine: engine,
            context: context,
            strip: strip
        )
        scheduleLiveHoverCheck(for: step, at: now)
        refreshed = settleLiveDragStep(step, immediate: immediate, at: location, in: workspaceId, engine: engine)
        return refreshed
    }

    private func scheduleLiveHoverCheck(for step: LiveColumnMove.Step, at now: TimeInterval) {
        if let until = step.hoverDeadline {
            let stopCheck = livePointerStopCheckDelay(at: now) ?? .infinity
            scheduleLiveHoverCheck(after: min(until - now, stopCheck))
        } else {
            cancelLiveHoverCheck()
        }
    }

    @inline(__always)
    private func liveDragMonitor(
        in workspaceId: WorkspaceDescriptor.ID,
        at location: CGPoint,
        label: String,
        controller: WMController
    ) -> Monitor? {
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else {
            traceLiveDrag(label, at: location)
            cancelLiveColumnDrag()
            return nil
        }
        if !state.isMoving, pointerHasLeft(monitor, at: location) {
            traceLiveDrag(label, at: location)
            if !carryLiveColumnDrag(from: workspaceId, at: location) {
                handOverLiveColumnDrag()
            }
            return nil
        }
        return monitor
    }

    private enum LiveEdgeScrollGate {
        case open
        case blocked
        case stopped
    }

    @inline(__always)
    private func liveEdgeScrollGate(
        home: LiveColumnMove.Home,
        at reference: CGPoint,
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID
    ) -> LiveEdgeScrollGate {
        if let edgeScroll = liveDragSession?.edgeScroll,
           edgeScroll.hopping || edgeScroll.hopsDone || home != .stackSlot
        {
            return .blocked
        }
        guard isLiveEdgeScrolling else { return .open }
        guard liveEdgeScrollReachesColumn(
            at: reference,
            time: CACurrentMediaTime(),
            engine: engine,
            workspaceId: workspaceId
        ) else { return .blocked }
        stopLiveEdgeScroll()
        return .stopped
    }

    @inline(__always)
    private func settleLiveDragStep(
        _ step: LiveColumnMove.Step,
        immediate: Bool,
        at location: CGPoint,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine
    ) -> Bool {
        guard step.changesLayout else {
            if step == .unchanged {
                startLiveEdgeScrollIfDue()
            }
            return false
        }
        traceLiveDrag(immediate ? "changed-immediate" : "changed", at: location)
        refreshLiveColumnLayout(in: workspaceId, engine: engine)
        if !hasPendingLiveColumnAnimation(in: workspaceId, engine: engine) {
            engine.liveColumnMoveSettled()
            scheduleLiveDragFollowUp()
        }
        return true
    }

    @inline(__always)
    private func runLiveColumnMoveUpdate(
        _ pointer: LiveColumnMove.Pointer,
        windowMidX: CGFloat?,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        strip: [LiveColumnMove.StripColumn]
    ) -> LiveColumnMove.Step {
        guard let manager = controller?.workspaceManager,
              let decision = engine.liveColumnMoveDecision(
                  pointer,
                  windowMidX: windowMidX,
                  context: context,
                  strip: strip
              )
        else { return .unchanged }
        if let step = engine.keepLiveColumnMoveDecision(decision) {
            return step
        }
        return manager.withNiriViewportState(
            for: context.workspaceId,
            committingIf: { $0.changesLayout },
            { engine.applyLiveColumnMoveDecision(decision, context: context, state: &$0) }
        )
    }

    private func scheduleLiveHoverCheck(after delay: TimeInterval) {
        let fireDate = Date(timeIntervalSinceNow: max(0, delay))
        if let timer = liveDragSession?.hoverTimer, timer.isValid {
            if abs(timer.fireDate.timeIntervalSince(fireDate)) >= 0.005 {
                timer.fireDate = fireDate
            }
            return
        }
        liveDragSession?.hoverTimer = scheduleLiveDragTimer(after: delay) { [weak self] in
            guard let self, let location = livePointer.location else { return }
            liveDragSession?.hoverTimer = nil
            updateLiveColumnDrag(at: location)
        }
    }

    func scheduleLiveDragTimer(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: max(0, delay), repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    func cancelLiveHoverCheck() {
        liveDragSession?.hoverTimer?.invalidate()
        liveDragSession?.hoverTimer = nil
    }
}
