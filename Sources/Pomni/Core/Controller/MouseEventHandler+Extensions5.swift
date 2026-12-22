// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension MouseEventHandler {
    func nativeTitleBarDragCandidate(
        windowIdUnderPointer: Int?
    ) -> (token: WindowToken, workspaceId: WorkspaceDescriptor.ID)? {
        guard let windowIdUnderPointer,
              let entry = controller?.workspaceManager.entry(forWindowId: windowIdUnderPointer),
              entry.mode == .tiling, entry.axRef != nil
        else { return nil }
        return (entry.token, entry.workspaceId)
    }

    func geometricFocusIntentCandidate(at location: CGPoint, in strip: PressedStrip) -> WindowToken? {
        guard let controller else { return nil }
        let token = controller.niriEngine?.hitTestFocusableWindow(
            point: location,
            in: strip.workspaceId
        )?.token
        guard let token,
              controller.workspaceManager.entry(for: token)?.mode == .tiling
        else { return nil }
        return token
    }

    func confirmNativeMouseDrag(at location: CGPoint, button: MouseButton) {
        guard button == .left else { return }
        state.nativeCrossDisplayMove?.wasDragged = true
        if !state.leftPressWasDragged, let press = state.leftPressLocation,
           abs(location.x - press.x) > FrameTolerance.frameWrite
           || abs(location.y - press.y) > FrameTolerance.frameWrite
        {
            state.leftPressWasDragged = true
        }
        if let start = state.nativeResizeStart, !start.wasDragged,
           abs(location.x - start.location.x) <= FrameTolerance.frameWrite,
           abs(location.y - start.location.y) <= FrameTolerance.frameWrite
        {
            return
        }
        state.nativeResizeStart?.wasDragged = true
        let deferredToken = state.nativeResizeStart.flatMap { $0.hasDeferredFrameChange ? $0.token : nil }
        if state.moveTap == nil {
            finishNiriSlideBeforeUnannotatedDrag()
        }
        beginNativeTitleBarDragIfNeeded(button: button)
        handleDeferredNativeTitleBarFrameIfNeeded(for: deferredToken)
    }

    private func finishNiriSlideBeforeUnannotatedDrag() {
        guard state.nativeTitleBarDrag == nil,
              state.awaitsNativeTitleBarDragTarget,
              let token = state.nativeTitleBarDragFallbackToken,
              let controller,
              let pressed = controller.workspaceManager.entry(for: token),
              pressed.mode == .tiling
        else { return }
        finishNiriSlideBeforeDrag(in: pressed.workspaceId, controller: controller)
    }

    func recheckUnannotatedDragAfterSlide(in workspaceId: WorkspaceDescriptor.ID) {
        guard state.nativeTitleBarDrag == nil,
              let token = state.nativeTitleBarDragFallbackToken,
              let pressed = controller?.workspaceManager.entry(for: token),
              pressed.workspaceId == workspaceId
        else { return }
        _ = handleNativeTitleBarDragFrameChanged(for: pressed)
    }

    private func handleDeferredNativeTitleBarFrameIfNeeded(for token: WindowToken? = nil) {
        let deferredToken = token ?? state.nativeResizeStart.flatMap { $0.hasDeferredFrameChange ? $0.token : nil }
        guard let deferredToken,
              let entry = controller?.workspaceManager.entry(for: deferredToken)
        else { return }
        if let drag = state.nativeTitleBarDrag {
            guard drag.token == deferredToken, drag.phase == .dragging else { return }
        } else {
            guard state.awaitsNativeTitleBarDragTarget,
                  state.nativeTitleBarDragFallbackToken == deferredToken
            else { return }
        }
        _ = handleNativeTitleBarDragFrameChanged(for: entry)
    }

    func correctDeferredNativeResizeFrameIfNeeded(excluding token: WindowToken? = nil) {
        guard let start = state.nativeResizeStart,
              start.hasDeferredFrameChange,
              start.token != token
        else { return }
        state.nativeResizeStart = nil
        guard let controller,
              controller.hasStartedServices,
              let entry = controller.workspaceManager.entry(for: start.token),
              entry.mode == .tiling,
              entry.hiddenState == nil
        else { return }
        requestNativeTitleBarDragCorrection(for: entry)
    }

    func rejectNativeTitleBarDragTarget() {
        let fallbackToken = state.nativeTitleBarDragFallbackToken
        let releasedToken = state.nativeTitleBarDrag == nil && state.nativeTitleBarDragFallbackReleased
            ? fallbackToken : nil
        state.awaitsNativeTitleBarDragTarget = false
        state.nativeTitleBarDragFallbackToken = nil
        state.nativeTitleBarDragFallbackReleased = false
        state.nativeCrossDisplayMove = nil
        guard let releasedToken, let controller, controller.hasStartedServices,
              let entry = controller.workspaceManager.entry(for: releasedToken),
              entry.mode == .tiling, entry.hiddenState == nil
        else {
            correctDeferredNativeResizeFrameIfNeeded()
            state.nativeResizeStart = nil
            if let fallbackToken { recheckRetainedNativeResizeCorrection(for: fallbackToken) }
            return
        }
        state.nativeResizeStart = nil
        state.nativeTitleBarDrag = .init(token: releasedToken, phase: .awaitingFrameChange, targetWasRejected: true)
        _ = handleNativeTitleBarDragFrameChanged(for: entry)
    }

    var nativeTitleBarDragBlocksOverview: Bool {
        guard let drag = state.nativeTitleBarDrag else { return false }
        guard drag.targetWasRejected, drag.phase == .awaitingFrameChange,
              let controller,
              controller.axManager.pendingFrameWrite(for: drag.token.windowId) == nil,
              let entry = controller.workspaceManager.entry(for: drag.token),
              let observedFrame = fastNativeWindowFrame(for: entry),
              nativeWindowFrameMatchesManagedTarget(observedFrame, entry: entry)
        else { return true }
        return false
    }

    func retainNativeResizeCorrection(for token: WindowToken) {
        guard let controller, controller.hasStartedServices,
              let entry = controller.workspaceManager.entry(for: token),
              entry.mode == .tiling, entry.hiddenState == nil, entry.axRef != nil
        else { return }
        if state.nativeResizeCorrectionsByWindowId[token.windowId]?.token != token {
            state.nativeResizeCorrectionsByWindowId[token.windowId] = .init(token: token)
        }
    }

    func handleRetainedNativeResizeCorrection(for entry: WindowState) -> Bool {
        guard var correction = state.nativeResizeCorrectionsByWindowId[entry.windowId] else { return false }
        guard correction.token == entry.token, let controller, controller.hasStartedServices,
              entry.mode == .tiling, entry.hiddenState == nil, entry.axRef != nil
        else {
            state.nativeResizeCorrectionsByWindowId[entry.windowId] = nil
            return false
        }
        if controller.axManager.pendingFrameWrite(for: entry.windowId) != nil {
            correction.needsFrameWriteRecheck = true
            state.nativeResizeCorrectionsByWindowId[entry.windowId] = correction
            return true
        }
        correction.needsFrameWriteRecheck = false
        if let observedFrame = fastNativeWindowFrame(for: entry) {
            correction.issuedUnreadableCorrection = false
            state.nativeResizeCorrectionsByWindowId[entry.windowId] = correction
            if nativeWindowFrameMatchesManagedTarget(observedFrame, entry: entry) { return true }
        } else {
            guard !correction.issuedUnreadableCorrection else {
                state.nativeResizeCorrectionsByWindowId[entry.windowId] = correction
                controller.axManager.invalidateAppliedFrame(for: entry.windowId)
                return true
            }
            correction.issuedUnreadableCorrection = true
            state.nativeResizeCorrectionsByWindowId[entry.windowId] = correction
        }
        requestNativeTitleBarDragCorrection(for: entry)
        return true
    }

    func beginNativeTitleBarDragIfNeeded(button: MouseButton) {
        guard button == .left,
              var drag = state.nativeTitleBarDrag,
              drag.phase == .armed,
              let controller,
              let dragged = controller.workspaceManager.entry(for: drag.token),
              dragged.mode == .tiling
        else { return }
        finishNiriSlideBeforeDrag(in: dragged.workspaceId, controller: controller)
        state.nativeResizeCorrectionsByWindowId[drag.token.windowId] = nil
        let hadUnsettledFrameWrite = controller.axManager.isAwaitingFrameWrite(drag.token.windowId)
            || controller.axManager.hasInFlightFrameWrite(for: drag.token)
        let startFrame = state.nativeResizeStart.flatMap { $0.token == drag.token ? $0.frame : nil }
        let rejection = state.nativeResizeStartRejections[drag.token]
        state.nativeResizeStart = nil
        clearNativeResizeStartRejections()
        drag.phase = .dragging
        let pendingFrameChangesSize = recordNativeDragStartFrames(
            &drag,
            from: (startFrame, rejection),
            awaitingWrite: hadUnsettledFrameWrite,
            in: dragged.workspaceId,
            controller: controller
        )
        state.nativeTitleBarDrag = drag
        controller.axManager.beginNativeTitleBarDrag(for: drag.token)

        guard hadUnsettledFrameWrite,
              !pendingFrameChangesSize,
              let startFrame,
              let entry = controller.workspaceManager.entry(for: drag.token),
              !controller.axManager.hasInFlightFrameWrite(for: drag.token),
              !controller.axManager.isAwaitingFrameWrite(entry.windowId),
              controller.axManager.lastAppliedFrame(for: entry.windowId)?.approximatelyEqual(
                  to: startFrame, tolerance: FrameTolerance.frameWrite
              ) == true,
              var currentDrag = state.nativeTitleBarDrag,
              currentDrag.token == drag.token,
              currentDrag.phase == .dragging
        else { return }
        currentDrag.adoptionStartFrame = startFrame
        state.nativeTitleBarDrag = currentDrag
    }

    private func recordNativeDragStartFrames(
        _ drag: inout MouseInputState.NativeTitleBarDrag,
        from start: (frame: CGRect?, rejection: MouseInputState.NativeResizeStartRejection?),
        awaitingWrite hadUnsettledFrameWrite: Bool,
        in workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) -> Bool {
        let (startFrame, rejection) = start
        let onNiriStrip = controller.isNiriStrip(workspaceId)
        let onLandscapeStrip = onNiriStrip && controller.isOnLandscapeDisplay(workspaceId)
        let layoutStartFrame = controller.axManager.lastAppliedFrame(for: drag.token.windowId)
        let pending = hadUnsettledFrameWrite ? controller.axManager.awaitedFrameWrite(for: drag.token.windowId) : nil
        let pendingChangesSize = hadUnsettledFrameWrite
            ? (startFrame ?? (onLandscapeStrip ? nil : layoutStartFrame)).map {
                controller.axManager.hasPendingFrameSizeChange(for: drag.token.windowId, comparedTo: $0.size)
            } ?? true : false
        let hasResizePress = onLandscapeStrip || isPortraitResizePress(in: pending ?? layoutStartFrame)
        drag.canStartLiveNiriDrag = onNiriStrip && (onLandscapeStrip || !hasResizePress)
        let resizeFallbackFrame = onNiriStrip || rejection == nil ? layoutStartFrame : nil
        drag
            .adoptionStartFrame = hadUnsettledFrameWrite ? nil : startFrame ??
            (hasResizePress ? resizeFallbackFrame : nil)
        drag.pendingWriteStartFrame = hadUnsettledFrameWrite && hasResizePress
            && (onNiriStrip || rejection != .sizeWrite)
            && (onLandscapeStrip || !pendingChangesSize) ? pending ?? layoutStartFrame : nil
        if drag.canStartLiveNiriDrag {
            drag.pressFrame = startFrame
            let entry = controller.workspaceManager.entry(for: drag.token)
            drag.liveStartFrame = entry.flatMap(fastNativeWindowFrame) ?? layoutStartFrame ?? startFrame
                ?? entry.flatMap { entry in
                    guard let window = controller.niriEngine?.findNode(for: drag.token, in: entry.workspaceId)
                    else { return nil }
                    return onLandscapeStrip ? window.frame : window.renderedFrame
                }
        }
        return pendingChangesSize
    }

    private func isPortraitResizePress(in frame: CGRect?) -> Bool {
        guard let frame, let press = state.leftPressLocation else { return false }
        return Self.isNativeResizePress(at: press, in: frame)
    }

    static func isNativeResizePress(at point: CGPoint, in frame: CGRect) -> Bool {
        let outset = NiriLayoutEngine.doubleClickEdgeOutset
        let inset = NiriLayoutEngine.doubleClickEdgeInset
        return frame.insetBy(dx: -outset, dy: -outset).contains(point)
            && (point.x < frame.minX + inset || point.x >= frame.maxX - inset
                || point.y < frame.minY + inset || point.y >= frame.maxY - inset)
    }

    private func finishNiriSlideBeforeDrag(in workspaceId: WorkspaceDescriptor.ID, controller: WMController) {
        guard controller.isNiriStrip(workspaceId),
              let engine = controller.niriEngine,
              !engine.isLiveColumnMoveActive(in: workspaceId),
              !engine.isLiveStackDropPending(in: workspaceId),
              hasPendingNiriAnimationWork(
                  state: controller.workspaceManager.niriViewportState(for: workspaceId),
                  driver: controller.workspaceManager.animationDriver,
                  engine: engine,
                  workspaceId: workspaceId
              )
        else { return }
        controller.niriLayoutHandler.cancelAnimationMotion(for: workspaceId)
        refreshLiveColumnLayout(in: workspaceId, engine: engine)
    }

    private func prepareNativeTitleBarDragForSettlement(button: MouseButton) -> MouseInputState.NativeTitleBarDrag? {
        if state.moveTap != nil, state.nativeTitleBarDrag == nil, state.nativeResizeStart?.wasDragged != true {
            correctDeferredNativeResizeFrameIfNeeded()
        }
        markNativeTitleBarDragFallbackReleased(button: button)
        if state.nativeTitleBarDrag == nil,
           state.nativeTitleBarDragFallbackReleased
        {
            handleDeferredNativeTitleBarFrameIfNeeded()
            return nil
        }
        state.awaitsNativeTitleBarDragTarget = false
        state.nativeTitleBarDragFallbackToken = nil
        state.nativeTitleBarDragFallbackReleased = false
        return state.nativeTitleBarDrag
    }

    func finishNativeTitleBarDragIfNeeded(button: MouseButton) {
        guard button == .left, var drag = prepareNativeTitleBarDragForSettlement(button: button) else { return }
        switch drag.phase {
        case .armed,
             .dragging:
            break
        case .awaitingFrameChange,
             .awaitingFrameWrite,
             .awaitingCorrection:
            return
        }
        drag.pointerWasDragged = state.leftPressWasDragged
        drag.pressLocation = state.leftPressLocation
        drag.releaseLocation = state.leftReleaseLocation
        completeNativeTitleBarRelease(drag)
    }

    private func completeNativeTitleBarRelease(_ drag: MouseInputState.NativeTitleBarDrag) {
        var drag = drag
        guard let controller else {
            discardNativeTitleBarDragState()
            return
        }
        let excludedFrameWrite = controller.axManager.endNativeTitleBarDrag(for: drag.token)
        guard drag.phase == .dragging,
              controller.hasStartedServices,
              let entry = controller.workspaceManager.entry(for: drag.token),
              entry.mode == .tiling
        else {
            discardNativeTitleBarDragState()
            return
        }
        let finishedLiveDrag = if liveCrossDisplayMove != nil {
            finishLiveCrossDisplayMove(token: drag.token)
        } else {
            drag.liveDrag && finishLiveColumnDrag(token: drag.token, startSize: drag.adoptionStartFrame?.size)
        }
        drag.liveDrag = false
        drag.pendingExcludedCorrection = excludedFrameWrite
        state.nativeTitleBarDrag = drag
        let observedFrame = terminalNativeWindowFrame(for: entry)
        let lastAppliedFrame = controller.axManager.lastAppliedFrame(for: entry.windowId)
        let observedDisplacement = Self.nativeTitleBarWasDisplaced(
            observedFrame: observedFrame, lastAppliedFrame: lastAppliedFrame,
            receivedFrameChange: drag.receivedFrameChange
        )
        let needsCorrection = finishedLiveDrag || excludedFrameWrite || observedDisplacement
        settleReleasedNativeTitleBarDrag(
            drag,
            entry: entry,
            observedFrame: observedFrame,
            needsCorrection: needsCorrection,
            controller: controller
        )
    }

    private func settleReleasedNativeTitleBarDrag(
        _ drag: MouseInputState.NativeTitleBarDrag,
        entry: WindowState,
        observedFrame: CGRect?,
        needsCorrection: Bool,
        controller: WMController
    ) {
        var drag = drag
        if settleNativeCrossDisplayMoveIfNeeded(entry, observedFrame: observedFrame) { return }
        guard needsCorrection else {
            if drag.receivedFrameChange {
                state.nativeTitleBarDrag = nil
            } else {
                drag.phase = .awaitingFrameChange
                state.nativeTitleBarDrag = drag
            }
            return
        }

        if settleNativeFullscreenIfNeeded(drag, entry: entry, observedFrame: observedFrame, controller: controller) {
            return
        }
        if adoptNativeResizeIfEligible(&drag, entry: entry, observedFrame: observedFrame) {
            state.nativeTitleBarDrag = drag
            return
        }
        drag.phase = .awaitingCorrection
        state.nativeTitleBarDrag = drag
        requestNativeTitleBarDragCorrection(for: entry)
    }

    private static func nativeTitleBarWasDisplaced(
        observedFrame: CGRect?, lastAppliedFrame: CGRect?, receivedFrameChange: Bool
    ) -> Bool {
        if let observedFrame, let lastAppliedFrame {
            return !observedFrame.approximatelyEqual(
                to: lastAppliedFrame,
                tolerance: FrameTolerance.frameWrite
            )
        } else if observedFrame != nil {
            return true
        } else {
            return receivedFrameChange
        }
    }
}

extension MouseEventHandler {
    func retireNativeTitleBarDragAtInputBoundary() {
        guard let drag = state.nativeTitleBarDrag else {
            discardNativeTitleBarDragState()
            return
        }
        guard drag.phase != .armed,
              let controller,
              let entry = controller.workspaceManager.entry(for: drag.token),
              entry.mode == .tiling
        else {
            discardNativeTitleBarDragState()
            return
        }
        if drag.phase == .awaitingFrameChange,
           !drag.pendingExcludedCorrection,
           controller.axManager.pendingFrameWrite(for: entry.windowId) == nil,
           let lastAppliedFrame = controller.axManager.lastAppliedFrame(for: entry.windowId),
           let axRef = entry.axRef,
           let observedFrame = nativeWindowFrameProvider(axRef),
           observedFrame.approximatelyEqual(
               to: lastAppliedFrame,
               tolerance: FrameTolerance.frameWrite
           )
        {
            discardNativeTitleBarDragState()
            return
        }
        let correctionScheduledDuringCancellation = cancelPendingWriteAtRetirement(
            of: drag,
            entry: entry,
            controller: controller
        )
        discardNativeTitleBarDragState()
        if !correctionScheduledDuringCancellation {
            controller.axManager.invalidateAppliedFrame(for: entry.windowId)
            requestNativeTitleBarDragCorrection(for: entry)
        }
    }

    @inline(__always)
    private func cancelPendingWriteAtRetirement(
        of drag: MouseInputState.NativeTitleBarDrag,
        entry: WindowState,
        controller: WMController
    ) -> Bool {
        guard controller.axManager.pendingFrameWrite(for: entry.windowId) != nil else { return false }
        let priorTerminalFailureRequestId = drag.terminalFailureRetryRequestId
        controller.axManager.cancelPendingFrameJobs(
            [(pid: entry.pid, windowId: entry.windowId)],
            reason: "native-drag-end"
        )
        guard let currentDrag = state.nativeTitleBarDrag,
              currentDrag.token == drag.token,
              currentDrag.terminalFailureRetryRequestId != nil
        else { return false }
        return currentDrag.terminalFailureRetryRequestId != priorTerminalFailureRequestId
    }

    func discardNativeTitleBarDragState() {
        cancelLiveCrossDisplayMove()
        correctDeferredNativeResizeFrameIfNeeded()
        state.nativeResizeStart = nil
        clearNativeResizeStartRejections()
        state.nativeCrossDisplayMove = nil
        cancelLiveColumnDrag()
        livePointer.location = nil
        livePointer.samples = []
        state.awaitsNativeTitleBarDragTarget = false
        state.nativeTitleBarDragPressTimestamp = nil
        state.nativeTitleBarDragFallbackToken = nil
        state.nativeTitleBarDragFallbackReleased = false
        if let drag = state.nativeTitleBarDrag {
            _ = controller?.axManager.endNativeTitleBarDrag(for: drag.token)
        }
        state.nativeTitleBarDrag = nil
    }

    func clearNativeTitleBarDrag() {
        guard let drag = state.nativeTitleBarDrag else {
            discardNativeTitleBarDragState()
            return
        }
        discardNativeTitleBarDragState()
        if drag.phase != .armed || drag.receivedFrameChange,
           let controller,
           controller.workspaceManager.entry(for: drag.token)?.mode == .tiling
        {
            controller.axManager.invalidateAppliedFrame(for: drag.token.windowId)
            controller.axManager.forceApplyNextFrame(for: drag.token.windowId)
        }
    }

    func tracksNativeTitleBarDrag(windowId: Int) -> Bool {
        state.nativeTitleBarDrag?.token.windowId == windowId
            || state.nativeTitleBarDragFallbackToken?.windowId == windowId
            || state.nativeResizeCorrectionsByWindowId[windowId] != nil
    }

    func discardNativeTitleBarDrag(for token: WindowToken) {
        if state.modifierMouseResize?.token == token {
            cancelModifierMouseResize(settles: false)
        }
        if state.isMoving, liveDragSession?.carriedWindow?.token == token {
            cancelLiveColumnDrag()
        }
        if state.nativeResizeCorrectionsByWindowId[token.windowId]?.token == token {
            state.nativeResizeCorrectionsByWindowId[token.windowId] = nil
        }
        guard state.nativeTitleBarDrag?.token == token
            || state.nativeTitleBarDragFallbackToken == token
            || state.nativeCrossDisplayMove?.token == token
        else { return }
        discardNativeTitleBarDragState()
    }

    func requestNativeTitleBarDragCorrection(for entry: WindowState) {
        guard let controller else { return }
        controller.axManager.forceApplyNextFrame(for: entry.windowId)
        controller.layoutRefreshController.requestImmediateRelayout(
            reason: .interactiveGesture,
            affectedWorkspaceIds: [entry.workspaceId]
        )
    }

    func markNativeTitleBarDragFallbackReleased(button: MouseButton, at location: CGPoint? = nil) {
        if button == .left, let location {
            state.nativeCrossDisplayMove?.releaseLocation = location
        }
        guard button == .left,
              state.nativeTitleBarDrag == nil,
              state.awaitsNativeTitleBarDragTarget,
              state.nativeTitleBarDragFallbackToken != nil,
              state.moveTap == nil || state.nativeResizeStart?.wasDragged == true
        else { return }
        state.nativeTitleBarDragFallbackReleased = true
    }
}

extension MouseInputState.NativeTitleBarDrag {
    fileprivate var resizeReferenceFrame: CGRect? {
        adoptionStartFrame ?? pendingWriteStartFrame ?? liveStartFrame
    }
}

extension MouseEventHandler {
    func handleNativeTitleBarDragFrameChanged(for entry: WindowState) -> Bool {
        guard entry.hiddenState == nil else {
            discardNativeTitleBarDrag(for: entry.token)
            return false
        }
        if state.nativeTitleBarDrag == nil,
           state.awaitsNativeTitleBarDragTarget,
           state.nativeTitleBarDragFallbackReleased
           || pressedMouseButtonsProvider() & MouseButton.left.pressedMask != 0,
           state.nativeTitleBarDragFallbackToken == entry.token,
           entry.mode == .tiling,
           let controller
        {
            return adoptNativeTitleBarFallback(entry, controller: controller)
        }
        if state.nativeTitleBarDrag?.token != entry.token,
           handleRetainedNativeResizeCorrection(for: entry)
        {
            return true
        }
        guard var drag = state.nativeTitleBarDrag,
              drag.token == entry.token
        else {
            return false
        }
        return advanceNativeTitleBarDrag(&drag, on: entry)
    }

    private func advanceNativeTitleBarDrag(
        _ drag: inout MouseInputState.NativeTitleBarDrag,
        on entry: WindowState
    ) -> Bool {
        switch drag.phase {
        case .armed:
            return false
        case .dragging:
            drag.receivedFrameChange = true
            if handleLiveColumnDragFrameChange(&drag, entry: entry) {
                return true
            }
            return updateNativeTitleBarDraggingFrame(entry, drag: &drag)
        case .awaitingFrameChange:
            return settleAwaitedNativeTitleBarFrame(entry, drag: drag)
        case .awaitingFrameWrite:
            drag.receivedFrameChange = true
            if controller?.axManager.pendingFrameWrite(for: entry.windowId) == nil {
                drag.phase = .awaitingCorrection
                state.nativeTitleBarDrag = drag
                requestNativeTitleBarDragCorrection(for: entry)
            } else {
                state.nativeTitleBarDrag = drag
            }
            return true
        case .awaitingCorrection:
            drag.receivedFrameChange = true
            state.nativeTitleBarDrag = drag
            return true
        }
    }

    private func updateNativeTitleBarDraggingFrame(
        _: WindowState, drag: inout MouseInputState.NativeTitleBarDrag
    ) -> Bool {
        drag.receivedFrameChange = true
        state.nativeTitleBarDrag = drag
        return true
    }

    private func adoptNativeTitleBarFallback(_ entry: WindowState, controller: WMController) -> Bool {
        guard !controller.niriLayoutHandler.hasScrollAnimation(for: entry.workspaceId) else {
            return false
        }
        guard let observedFrame = terminalNativeWindowFrame(for: entry),
              !nativeWindowFrameMatchesManagedTarget(observedFrame, entry: entry)
        else { return false }
        let released = state.nativeTitleBarDragFallbackReleased
        let hasResizeStart = state.nativeResizeStart?.token == entry.token
            && state.nativeResizeStart?.wasDragged == true
        let onNiriStrip = controller.isNiriStrip(entry.workspaceId)
        let keepsBaseline = hasResizeStart || onNiriStrip
        if !released || state.moveTap != nil,
           state.nativeResizeStart?.token == entry.token,
           state.nativeResizeStart?.wasDragged == false || state.moveTap != nil
        {
            state.nativeResizeStart?.hasDeferredFrameChange = true
            return true
        }
        guard state.moveTap == nil else { return false }
        state.awaitsNativeTitleBarDragTarget = false
        state.nativeTitleBarDragFallbackToken = nil
        state.nativeTitleBarDragFallbackReleased = false
        let drag = MouseInputState.NativeTitleBarDrag(token: entry.token)
        if released {
            if settleNativeCrossDisplayMoveIfNeeded(entry, observedFrame: observedFrame) { return true }
            if let pendingFrame = controller.axManager.pendingFrameWrite(for: entry.windowId),
               !keepsBaseline || controller.axManager.hasInFlightFrameWrite(for: entry.token)
            {
                awaitNativeTitleBarDragFrameWrite(
                    pendingFrame,
                    entry: entry,
                    drag: drag
                )
                return true
            }
        }
        state.nativeTitleBarDrag = drag
        beginNativeTitleBarDragIfNeeded(button: .left)
        if !keepsBaseline {
            state.nativeTitleBarDrag?.adoptionStartFrame = nil
        }
        if released {
            finishNativeTitleBarDragIfNeeded(button: .left)
        } else {
            _ = handleNativeTitleBarDragFrameChanged(for: entry)
        }
        return true
    }

    func settleNativeFullscreenIfNeeded(
        _ drag: borrowing MouseInputState.NativeTitleBarDrag,
        entry: WindowState,
        observedFrame: CGRect?,
        controller: WMController
    ) -> Bool {
        guard drag.pointerWasDragged,
              let observedFrame, let press = drag.pressLocation,
              let start = drag.resizeReferenceFrame,
              start.contains(press), !Self.isNativeResizePress(at: press, in: start),
              controller.workspaceManager.matchesDisplayFrame(observedFrame),
              controller.isNiriStrip(entry.workspaceId)
        else { return false }
        state.nativeTitleBarDrag = nil
        return true
    }

    private func settleAwaitedNativeTitleBarFrame(
        _ entry: WindowState, drag: MouseInputState.NativeTitleBarDrag
    ) -> Bool {
        var drag = drag
        guard let controller,
              !controller.niriLayoutHandler.hasScrollAnimation(for: entry.workspaceId) else { return false }
        let observedFrame = terminalNativeWindowFrame(for: entry)
        let settledDisplay = settleNativeCrossDisplayMoveIfNeeded(entry, observedFrame: observedFrame)
        if !settledDisplay, let observedFrame,
           nativeWindowFrameMatchesManagedTarget(observedFrame, entry: entry)
        {
            drag.receivedFrameChange = false
            drag.issuedUnreadableCorrection = false
            state.nativeTitleBarDrag = drag
            return true
        }
        if settledDisplay { return true }
        if settleNativeFullscreenIfNeeded(drag, entry: entry, observedFrame: observedFrame, controller: controller) {
            return true
        }
        if adoptLateNativeResizeIfNeeded(drag, entry: entry, observedFrame: observedFrame) {
            return true
        }
        if let pendingFrame = controller.axManager.pendingFrameWrite(for: entry.windowId) {
            awaitNativeTitleBarDragFrameWrite(
                pendingFrame,
                entry: entry,
                drag: drag
            )
            return true
        }
        if observedFrame == nil, drag.issuedUnreadableCorrection {
            drag.receivedFrameChange = true
            state.nativeTitleBarDrag = drag
            controller.axManager.invalidateAppliedFrame(for: entry.windowId)
            return true
        }
        if adoptNativeResizeIfEligible(&drag, entry: entry, observedFrame: observedFrame) {
            state.nativeTitleBarDrag = drag
            return true
        }
        drag.issuedUnreadableCorrection = observedFrame == nil
        drag.phase = .awaitingCorrection
        drag.receivedFrameChange = false
        state.nativeTitleBarDrag = drag
        requestNativeTitleBarDragCorrection(for: entry)
        return true
    }

    private func adoptLateNativeResizeIfNeeded(
        _ drag: MouseInputState.NativeTitleBarDrag,
        entry: WindowState,
        observedFrame: CGRect?
    ) -> Bool {
        guard let controller,
              controller.isNiriStrip(entry.workspaceId),
              let observedFrame,
              let start = drag.resizeReferenceFrame,
              abs(observedFrame.width - start.width) > FrameTolerance.screenMatch
              || abs(observedFrame.height - start.height) > FrameTolerance.screenMatch,
              drag.pressLocation != nil, drag.releaseLocation != nil, entry.axRef != nil
        else { return false }
        let edges = Self.nativeResizeEdges(from: start, to: observedFrame, allowsCentred: true)
        guard !edges.isEmpty else { return false }
        var late = drag
        late.lateResize = true
        late.adoptionStartFrame = start
        guard adoptNativeResizeIfEligible(&late, entry: entry, observedFrame: observedFrame) else { return false }
        state.nativeTitleBarDrag = late
        return true
    }

    private func awaitNativeTitleBarDragFrameWrite(
        _ pendingFrame: CGRect,
        entry: WindowState,
        drag: MouseInputState.NativeTitleBarDrag
    ) {
        guard let controller, let axRef = entry.axRef else { return }
        var drag = drag
        drag.phase = .awaitingFrameWrite
        drag.receivedFrameChange = true
        state.nativeTitleBarDrag = drag
        controller.axManager.applyFramesParallel(
            [AXFrameApplicationTarget(pid: entry.pid, window: axRef, frame: pendingFrame)],
            terminalObserver: { [weak self] result in
                self?.handleNativeTitleBarDragPendingFrameSettled(result)
            }
        )
    }

    func nativeWindowFrameMatchesManagedTarget(
        _ observedFrame: CGRect,
        entry: WindowState
    ) -> Bool {
        if let pendingFrame = controller?.axManager.pendingFrameWrite(for: entry.windowId),
           pendingFrame.approximatelyEqual(
               to: observedFrame,
               tolerance: FrameTolerance.frameWrite
           )
        {
            return true
        }
        return controller?.axManager.lastAppliedFrame(for: entry.windowId)?.approximatelyEqual(
            to: observedFrame,
            tolerance: FrameTolerance.frameWrite
        ) == true
    }

    func fastNativeWindowFrame(for entry: WindowState) -> CGRect? {
        guard let axRef = entry.axRef else { return controller?.hostedWindowManager.frame(for: entry.token) }
        return nativeWindowFrameProvider(axRef)
    }

    func terminalNativeWindowFrame(for entry: WindowState) -> CGRect? {
        fastNativeWindowFrame(for: entry) ?? entry.axRef.flatMap(nativeWindowFrameFallbackProvider)
    }

    func handleNativeTitleBarDragFrameApplySucceeded(_ result: AXFrameApplyResult) {
        settleRetainedNativeResizeCorrectionAfterWrite(result)
        guard let controller, var drag = state.nativeTitleBarDrag,
              drag.phase == .awaitingCorrection || drag.phase == .awaitingFrameWrite,
              drag.token == WindowToken(pid: result.pid, windowId: result.windowId)
        else { return }
        guard let entry = controller.workspaceManager.entry(for: drag.token),
              entry.mode == .tiling
        else {
            discardNativeTitleBarDragState()
            return
        }
        guard let axRef = entry.axRef, sameAXWindowIdentity(result.expectedWindow, axRef) else { return }
        guard let confirmedFrame = result.confirmedFrame else {
            discardNativeTitleBarDragState()
            return
        }
        drag.phase = .awaitingCorrection
        drag.pendingExcludedCorrection = false
        var retainUnreadableFrameChange = false
        if drag.receivedFrameChange {
            let observedFrame = terminalNativeWindowFrame(for: entry)
            if let observedFrame,
               !observedFrame.approximatelyEqual(to: confirmedFrame, tolerance: FrameTolerance.frameWrite)
            {
                drag.issuedUnreadableCorrection = false
                drag.receivedFrameChange = false
                state.nativeTitleBarDrag = drag
                requestNativeTitleBarDragCorrection(for: entry)
                return
            }
            if observedFrame == nil {
                controller.axManager.invalidateAppliedFrame(for: entry.windowId)
                if !drag.issuedUnreadableCorrection {
                    drag.issuedUnreadableCorrection = true
                    drag.receivedFrameChange = false
                    state.nativeTitleBarDrag = drag
                    requestNativeTitleBarDragCorrection(for: entry)
                    return
                }
                retainUnreadableFrameChange = true
            } else {
                drag.issuedUnreadableCorrection = false
            }
        }
        drag.phase = .awaitingFrameChange
        drag.receivedFrameChange = retainUnreadableFrameChange
        drag.adoptionStartFrame = nil
        state.nativeTitleBarDrag = drag
    }

    private func settleRetainedNativeResizeCorrectionAfterWrite(_ result: AXFrameApplyResult) {
        guard var correction = state.nativeResizeCorrectionsByWindowId[result.windowId],
              correction.token == WindowToken(pid: result.pid, windowId: result.windowId),
              let controller, controller.hasStartedServices,
              let entry = controller.workspaceManager.entry(for: correction.token),
              entry.mode == .tiling, entry.hiddenState == nil,
              let reference = entry.axRef, sameAXWindowIdentity(result.expectedWindow, reference)
        else { return }
        if result.confirmedFrame != nil {
            correction.issuedTerminalFailureCorrection = false
        } else {
            guard !correction.issuedTerminalFailureCorrection else { return }
            correction.issuedTerminalFailureCorrection = true
            correction.issuedUnreadableCorrection = false
            correction.needsFrameWriteRecheck = true
            controller.axManager.invalidateAppliedFrame(for: entry.windowId)
        }
        state.nativeResizeCorrectionsByWindowId[entry.windowId] = correction
        recheckRetainedNativeResizeCorrection(for: correction.token)
    }

    func recheckRetainedNativeResizeCorrection(for token: WindowToken) {
        guard let correction = state.nativeResizeCorrectionsByWindowId[token.windowId],
              correction.token == token, correction.needsFrameWriteRecheck,
              state.nativeTitleBarDrag?.token != correction.token,
              state.nativeTitleBarDragFallbackToken != correction.token,
              let entry = controller?.workspaceManager.entry(for: correction.token)
        else { return }
        _ = handleRetainedNativeResizeCorrection(for: entry)
    }

    func handleNativeTitleBarDragPendingFrameSettled(_ result: AXFrameApplyResult) {
        guard let drag = state.nativeTitleBarDrag,
              drag.phase == .awaitingFrameWrite,
              drag.token == WindowToken(pid: result.pid, windowId: result.windowId)
        else { return }
        guard let controller,
              let entry = controller.workspaceManager.entry(for: drag.token),
              entry.mode == .tiling
        else {
            discardNativeTitleBarDragState()
            return
        }
        guard let axRef = entry.axRef, sameAXWindowIdentity(result.expectedWindow, axRef) else { return }
        if result.confirmedFrame != nil {
            handleNativeTitleBarDragFrameApplySucceeded(result)
            return
        }
        handleNativeTitleBarDragFrameApplyTerminated(result, allowsAwaitingFrameWrite: true)
    }

    func handleNativeTitleBarDragFrameApplyTerminated(_ result: AXFrameApplyResult) {
        settleRetainedNativeResizeCorrectionAfterWrite(result)
        handleNativeTitleBarDragFrameApplyTerminated(result, allowsAwaitingFrameWrite: false)
    }

    private func handleNativeTitleBarDragFrameApplyTerminated(
        _ result: AXFrameApplyResult,
        allowsAwaitingFrameWrite: Bool
    ) {
        guard var drag = state.nativeTitleBarDrag,
              drag.token == WindowToken(pid: result.pid, windowId: result.windowId),
              drag.phase == .awaitingCorrection
              || (allowsAwaitingFrameWrite && drag.phase == .awaitingFrameWrite),
              let controller
        else { return }
        guard let entry = controller.workspaceManager.entry(for: drag.token),
              entry.mode == .tiling
        else {
            discardNativeTitleBarDragState()
            return
        }
        guard let axRef = entry.axRef, sameAXWindowIdentity(result.expectedWindow, axRef) else { return }
        guard drag.terminalFailureRetryRequestId != result.requestId else { return }
        controller.axManager.invalidateAppliedFrame(for: entry.windowId)
        guard drag.terminalFailureRetryRequestId == nil else {
            discardNativeTitleBarDragState()
            return
        }
        drag.terminalFailureRetryRequestId = result.requestId
        drag.phase = .awaitingCorrection
        state.nativeTitleBarDrag = drag
        requestNativeTitleBarDragCorrection(for: entry)
    }
}

extension MouseEventHandler {
    func workspaceIdForPointer(at location: CGPoint) -> WorkspaceDescriptor.ID? {
        guard let controller else { return nil }
        guard let monitor = location.monitorApproximation(in: controller.workspaceManager.monitors) else {
            return controller.activeWorkspace()?.id
        }
        return controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id
    }

    func resolvedNiriOrientation(
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor
    ) -> Monitor.Orientation {
        controller?.settings.monitors.effectiveOrientation(for: monitor)
            ?? engine.monitorForWorkspace(workspaceId)?.orientation
            ?? monitor.autoOrientation
    }

    func shouldBlockOwnWindowInput(
        at location: CGPoint, windowIdUnderPointer: Int? = nil, excludingWindow: NSWindow? = nil
    ) -> Bool {
        guard let controller, controller.isPointInOwnWindow(location, excludingWindow: excludingWindow)
        else { return false }
        if let windowIdUnderPointer, windowIdUnderPointer > 0,
           excludingWindow != nil || !controller.isOwnedWindow(windowNumber: windowIdUnderPointer)
        {
            return controller.ownedWindowRegistry.contains(
                point: location, excludingWindow: excludingWindow
            )
        }
        return true
    }

    func shouldBlockOwnWindowGestureInput(at location: CGPoint) -> Bool {
        controller?.ownedWindowRegistry.contains(point: location, excluding: SurfaceKind.gestureTransparent) == true
    }

    func hasPendingNativeFullscreenTransition(at location: CGPoint) -> Bool {
        guard let workspaceManager = controller?.workspaceManager else { return false }
        guard let monitor = location.monitorApproximation(in: workspaceManager.monitors),
              let workspace = workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
        else {
            return workspaceManager.hasPendingNativeFullscreenTransition
        }
        return workspaceManager.hasPendingNativeFullscreenTransition(in: workspace.id)
    }

    func isPointerDisplayShowingFullscreenSpace(at location: CGPoint) -> Bool {
        guard let controller else { return false }
        let workspaceManager = controller.workspaceManager
        guard workspaceManager.hasNativeFullscreenLifecycleContext else { return false }
        let topology = workspaceManager.spaceTopology
        guard topology.isPopulated,
              let monitor = location.monitorApproximation(in: workspaceManager.monitors)
        else { return true }
        return topology.isDisplayShowingFullscreenSpace(on: monitor) ?? true
    }
}

extension MouseEventHandler {
    func receiveTapScrollWheel(_ payload: MouseScrollIntake) -> Bool {
        guard !isInputSuppressed else {
            handleInputSuppressionBegan()
            return false
        }
        if payload.phase == 0, payload.momentumPhase == 0, payload.isContinuous,
           let senderId = payload.senderId, senderId != 0
        {
            drainTrackpadFrames(for: senderId, at: payload.location)
            if consumesTrackpadSession(senderId: senderId) {
                recordDroppedTrackpadScroll()
                return true
            }
        }
        let decision = scrollDecision(
            at: payload.location,
            momentumPhase: payload.momentumPhase,
            phase: payload.phase,
            modifiers: payload.modifiers
        )
        if payload.momentumPhase == 0, payload.phase == 0 {
            EventIntake.post(.mouseScroll(payload))
        } else {
            recordDroppedTrackpadScroll()
        }
        return decision.suppresses
    }

    private func scrollDecision(
        at location: CGPoint,
        momentumPhase: UInt32,
        phase: UInt32,
        modifiers: CGEventFlags
    ) -> ScrollDecision {
        let isTrackpad = momentumPhase != 0 || phase != 0
        if isTrackpad { return trackpadScrollDecision(momentumPhase: momentumPhase, phase: phase) }

        guard let controller, controller.isEnabled,
              controller.settings.effectiveTrackpadGesturesEnabled
        else {
            return .wheelDisabled
        }
        if controller.isOverviewOpen() { return .overview }
        if shouldBlockOwnWindowGestureInput(at: location) { return .ownWindow }
        guard !state.isResizing, !state.isMoving, !isLiveColumnDragActive, liveDragSession?.carriedWindow == nil
        else { return .windowInteraction }
        guard controller.settings.gestures.scrollEnabled else { return .wheelDisabled }
        let requiredModifiers = controller.settings.gestures.scrollModifierKey.cgEventFlag
        guard Self.mouseWheelModifiersMatch(modifiers, required: requiredModifiers) else { return .modifierMismatch }
        return resolveScrollContext(at: location) != nil ? .wheelBinding : .wheelUnclaimed
    }

    private func trackpadScrollDecision(momentumPhase: UInt32, phase: UInt32) -> ScrollDecision {
        if isTrackpadSwipeSessionActive {
            if phase == CGScrollPhase.began.rawValue { tapInputs.suppressTrackpadMomentumScroll = false }
            return .activeGesture
        }
        if tapInputs.consumeTrackpadScrollUntilAllTouchesLift { return .liftLatch }
        if tapInputs.suppressTrackpadMomentumScroll {
            if momentumPhase != 0 { return .momentumTail }
            if phase == CGScrollPhase.ended.rawValue || phase == CGScrollPhase.cancelled.rawValue {
                return .terminalTail
            }
            guard phase == CGScrollPhase.began.rawValue else { return .momentumTail }
            tapInputs.suppressTrackpadMomentumScroll = false
            return .freshPhase
        }
        return .trackpadUnclaimed
    }
}
