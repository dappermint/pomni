// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct CrossDisplayDrop: Equatable {
    enum Placement: Equatable {
        case niriNewColumn(durableIndex: Int)
        case niriStack(target: WindowToken, after: Bool)
        case swap(target: WindowToken)
        case workspace
    }

    let sourceToken: WindowToken
    let sourceWorkspaceId: WorkspaceDescriptor.ID
    let workspaceId: WorkspaceDescriptor.ID
    let monitor: Monitor
    let placement: Placement
    let previewFrame: CGRect
}

enum MoveLocation: Equatable {
    case sourceDisplay
    case crossDisplay(CrossDisplayDrop)
    case cancel
}

extension MouseEventHandler {
    func classifyMoveLocation(
        _ point: CGPoint,
        sourceToken: WindowToken,
        sourceWorkspaceId: WorkspaceDescriptor.ID
    ) -> MoveLocation {
        guard let controller,
              let sourceMonitor = controller.workspaceManager.monitor(for: sourceWorkspaceId)
        else { return .sourceDisplay }
        let manager = controller.workspaceManager
        guard let monitor = manager.monitors.first(where: { $0.frame.contains(point) }),
              monitor.id != sourceMonitor.id
        else {
            return .sourceDisplay
        }
        return classifyCrossDisplayDrop(
            at: point, sourceToken: sourceToken, from: sourceWorkspaceId, to: monitor, controller: controller
        )
    }

    func classifyCrossDisplayDrop(
        at point: CGPoint, sourceToken: WindowToken, from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to monitor: Monitor, controller: borrowing WMController
    ) -> MoveLocation {
        let manager = controller.workspaceManager
        guard let workspaceId = manager.activeWorkspaceOrFirst(on: monitor.id)?.id,
              !manager.hasPendingNativeFullscreenTransition(in: workspaceId),
              !isPointerDisplayShowingFullscreenSpace(at: point)
        else {
            return .cancel
        }
        let resolved = resolveNiriDrop(
            at: point,
            in: workspaceId,
            monitor: monitor,
            movesGroup: controller.crossDisplayDragGroup(for: sourceToken, in: sourceWorkspaceId) != nil
        )
        guard let resolved else { return .cancel }
        return .crossDisplay(CrossDisplayDrop(
            sourceToken: sourceToken,
            sourceWorkspaceId: sourceWorkspaceId,
            workspaceId: workspaceId,
            monitor: monitor,
            placement: resolved.placement,
            previewFrame: resolved.previewFrame
        ))
    }

    private func resolveNiriDrop(
        at point: CGPoint,
        in workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        movesGroup: @autoclosure () -> Bool
    ) -> (placement: CrossDisplayDrop.Placement, previewFrame: CGRect)? {
        guard let controller, let engine = controller.niriEngine else { return nil }
        let workingFrame = controller.niriInteractionGeometry(for: monitor).workingFrame
        guard workingFrame.contains(point) else { return nil }
        guard let hit = engine.hitTestMoveTarget(
                  point: point,
                  excludingWindowId: nil,
                  allowsInsertion: true,
                  in: workspaceId
              ),
              let window = engine.findNode(by: hit.nodeId, in: workspaceId) as? NiriWindow,
              let frame = window.renderedFrame ?? window.frame,
              let column = engine.findColumn(containing: window, in: workspaceId),
              let columnIndex = engine.columnIndex(of: column, in: workspaceId)
        else {
            return (.workspace, workingFrame)
        }
        guard let direction = hit.direction else { return (.swap(target: hit.token), frame) }
        let preview = WindowMoveGeometry.targetFrame(in: frame, direction: direction)
        let orientation = resolvedNiriOrientation(engine: engine, workspaceId: workspaceId, monitor: monitor)
        if let step = direction.primaryStep(for: orientation) {
            return (.niriNewColumn(durableIndex: step > 0 ? columnIndex + 1 : columnIndex), preview)
        }
        guard !movesGroup() else { return (.workspace, workingFrame) }
        return (.niriStack(target: hit.token, after: direction.secondaryStep(for: orientation) == 1), preview)
    }
}

extension MouseEventHandler {
    nonisolated static func sessionEventMask(annotatedMoveTapInstalled: Bool) -> CGEventMask {
        var mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)
        if !annotatedMoveTapInstalled {
            mask |= 1 << CGEventType.mouseMoved.rawValue
        }
        return mask
    }

    nonisolated static func annotatedMoveEventMask(includesMouseMoved: Bool) -> CGEventMask {
        let dragged: CGEventMask = 1 << CGEventType.leftMouseDragged.rawValue
        return includesMouseMoved ? dragged | 1 << CGEventType.mouseMoved.rawValue : dragged
    }

    var mouseMovesNeeded: Bool {
        guard let controller else { return true }
        return controller.workspaceBarManager.needsAutoHideMouseMoves
            || (controller.settings.pointer.enabled && controller.workspaceManager.monitors.count > 1)
    }

    func setup() {
        tearDownEventTaps()
        MouseEventHandler._instance = self

        let annotatedMoveTapInstalled = installAnnotatedMoveTap()
        installSessionTap(annotatedMoveTapInstalled: annotatedMoveTapInstalled)

        controller?.settings.onTrackpadGestureAvailabilityChanged = { [weak self] _ in
            self?.reconcileMultitouchSource()
        }
        controller?.settings.onPointerSettingsChanged = { [weak self] in
            guard let self else { return }
            cancelDisabledModifierInteractions()
            reconcileMouseMoveSubscription()
            syncTapFilterSnapshot()
        }
        reconcileMultitouchSource()
        syncTapFilterSnapshot()
    }

    func cancelDisabledModifierInteractions() {
        if controller?.settings.gestures.mouseMoveModifier == .off {
            if state.isMoving, state.activeInteractionSource == .mouse(.left) {
                cancelActiveMouseInteraction()
            }
            destroyModifierDropPanel()
        }
        if controller?.settings.gestures.mouseResizeModifier == .off {
            cancelModifierMouseResize()
        }
    }

    func reconcileMouseMoveSubscription() {
        guard state.moveTap != nil, state.moveTapDeliversMouseMoved != mouseMovesNeeded else { return }
        controller?.resetMouseWarpTransientState()
        tearDownMoveEventTap()
        if !installAnnotatedMoveTap() {
            setup()
        }
    }

    private func installAnnotatedMoveTap() -> Bool {
        installAnnotatedMoveTap(callback: Self.annotatedMoveTapCallback)
    }

    static let annotatedMoveTapCallback: CGEventTapCallBack = { _, type, event, _ in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = MouseEventHandler._instance?.state.moveTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .leftMouseDragged, Thread.isMainThread {
            let windowId = MouseEventHandler.eventWindowIdUnderPointer(event)
            let location = ScreenCoordinateSpace.toAppKit(point: event.location)
            let timestamp = event.timestamp
            MainActor.assumeIsolated {
                guard let handler = MouseEventHandler._instance else { return }
                let activePressTimestamp = handler.state.awaitsNativeTitleBarDragTarget
                    ? handler.state.nativeTitleBarDragPressTimestamp : nil
                if let activePressTimestamp, timestamp < activePressTimestamp { return }
                if handler.eventIntake.recordPendingLeftMouseDragTarget(
                    at: location, windowId: windowId, timestamp: timestamp, hasActivePress: activePressTimestamp != nil
                ) { return }
                handler.dispatchAnnotatedLeftMouseDragged(at: location, windowIdUnderPointer: windowId)
            }
        } else {
            _ = MouseEventHandler.processTapCallback(type: type, event: event)
        }
        return Unmanaged.passUnretained(event)
    }

    private func installAnnotatedMoveTap(callback: CGEventTapCallBack) -> Bool {
        let includesMouseMoved = mouseMovesNeeded
        state.moveTap = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: Self.annotatedMoveEventMask(includesMouseMoved: includesMouseMoved),
            callback: callback,
            userInfo: nil
        )
        state.moveTapDeliversMouseMoved = includesMouseMoved

        var annotatedMoveTapInstalled = false
        if let tap = state.moveTap {
            if let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) {
                state.moveTapRunLoopSource = source
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                annotatedMoveTapInstalled = true
            } else {
                tearDownMoveEventTap()
            }
        } else {
        }

        return annotatedMoveTapInstalled
    }

    nonisolated static let sessionTapCallback: CGEventTapCallBack = { _, type, event, _ in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = MouseEventHandler._instance?.inputTapThread.sessionTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            Task { @MainActor in
                MouseEventHandler._instance?.recoverAfterTapDisable()
            }
            return Unmanaged.passUnretained(event)
        }
        if type == .leftMouseUp || type == .rightMouseUp { SyntheticClickAcknowledgement.observe(event) }

        guard let evaluated = MouseEventHandler.processTap(type: type, event: event) else {
            return nil
        }

        return Unmanaged.passUnretained(evaluated)
    }

    private func installSessionTap(annotatedMoveTapInstalled: Bool) {
        installSessionTap(annotatedMoveTapInstalled: annotatedMoveTapInstalled, callback: Self.sessionTapCallback)
    }

    private func installSessionTap(annotatedMoveTapInstalled: Bool, callback: CGEventTapCallBack) {
        let eventMask = Self.sessionEventMask(annotatedMoveTapInstalled: annotatedMoveTapInstalled)

        state.eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: nil
        )

        if let tap = state.eventTap {
            state.runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            if let source = state.runLoopSource {
                let tapRunLoop = inputTapThread.startAndGetRunLoop()
                state.eventTapRunLoop = tapRunLoop
                inputTapThread.sessionTap = tap
                CFRunLoopAddSource(tapRunLoop, source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                tearDownSessionEventTap()
            }
        } else {
        }
        if state.eventTap == nil {
            tapRecovery.failed { [weak self] in
                guard let self, Self._instance === self, state.eventTap == nil else { return }
                installSessionTap(annotatedMoveTapInstalled: state.moveTap != nil)
            }
        } else {
            tapRecovery.clear()
        }
    }

    func tearDownEventTaps() {
        tearDownMoveEventTap()
        tearDownSessionEventTap()
    }

    private func tearDownMoveEventTap() {
        var tap = state.moveTap
        var source = state.moveTapRunLoopSource
        EventTapTeardown.tearDown(tap: &tap, runLoopSource: &source)
        state.moveTap = tap
        state.moveTapRunLoopSource = source
    }

    private func tearDownSessionEventTap() {
        inputTapThread.sessionTap = nil
        var tap = state.eventTap
        var source = state.runLoopSource
        let runLoop = state.eventTapRunLoop ?? CFRunLoopGetMain()!
        EventTapTeardown.tearDown(tap: &tap, runLoopSource: &source, runLoop: runLoop)
        state.eventTap = tap
        state.runLoopSource = source
        state.eventTapRunLoop = nil
    }

    nonisolated static func processTap(type: CGEventType, event: CGEvent) -> CGEvent? {
        guard let handler = MouseEventHandler._instance else { return event }
        return handler.inputTapThread.evaluateTap(type: type, event: event)
    }

    nonisolated static func processTapCallback(
        type: CGEventType,
        event: CGEvent,
        isMainThread _: Bool = Thread.isMainThread
    ) -> Bool {
        processTap(type: type, event: event) == nil
    }

    func dispatchAuthoritativeTap(
        type: CGEventType,
        location: CGPoint,
        modifiers: CGEventFlags,
        buttonNumber: Int64,
        scrollPayload: MouseScrollIntake?,
        clickCount: Int64 = 1,
        windowIdUnderPointer: Int? = nil
    ) -> Bool {
        if isCapturingPerformance { recordCGEvent(type) }

        switch type {
        case .leftMouseDown:
            return receiveTapMouseDown(
                at: location,
                modifiers: modifiers,
                button: .left,
                clickCount: clickCount,
                authoritative: true
            )
        case .leftMouseDragged:
            let suppress = isCapturedInteraction(.left)
            receiveTapMouseDragged(at: location, button: .left)
            return suppress
        case .leftMouseUp:
            let suppress = isCapturedInteraction(.left)
            receiveTapMouseUp(at: location, button: .left)
            return suppress
        case .rightMouseDown:
            return beginModifierMouseResize(
                at: location,
                modifiers: modifiers,
                windowIdUnderPointer: windowIdUnderPointer
            )
        case .otherMouseDown,
             .otherMouseDragged,
             .otherMouseUp:
            if type == .otherMouseDragged, !isInputSuppressed {
                controller?.workspaceBarManager.handleAutoHideMouseMoved(at: location)
            }
            return receiveTapOtherMouseButton(type: type, button: buttonNumber, modifiers: modifiers)
        case .scrollWheel:
            guard let scrollPayload else { return false }
            return receiveTapScrollWheel(scrollPayload)
        default:
            return false
        }
    }

    nonisolated static func scrollPayload(
        _ event: CGEvent, at screenLocation: CGPoint, modifiersRawValue: UInt64
    ) -> MouseScrollIntake {
        let momentumPhase = UInt32(event.getIntegerValueField(.scrollWheelEventMomentumPhase))
        let phase = UInt32(event.getIntegerValueField(.scrollWheelEventScrollPhase))
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let needsSender = momentumPhase == 0 && phase == 0 && isContinuous
        let senderId = needsSender ? scrollSender(event) : nil
        return MouseScrollIntake(
            location: screenLocation,
            deltaX: resolvedWheelAxisDelta(
                pointDelta: CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)),
                fixedPointDelta: CGFloat(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)),
                isContinuous: isContinuous
            ),
            deltaY: resolvedWheelAxisDelta(
                pointDelta: CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)),
                fixedPointDelta: CGFloat(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)),
                isContinuous: isContinuous
            ),
            momentumPhase: momentumPhase,
            phase: phase,
            modifiersRawValue: modifiersRawValue,
            isContinuous: isContinuous,
            senderId: senderId
        )
    }

    private nonisolated static func scrollSender(_ event: CGEvent) -> UInt64? {
        guard let hidEvent = CGEventCopyIOHIDEvent(event)?.takeRetainedValue() else { return nil }
        let sender = IOHIDEventGetSenderID(hidEvent)
        return sender == 0 ? nil : sender
    }

    nonisolated static func eventWindowIdUnderPointer(_ event: CGEvent) -> Int? {
        let routedWindowId = event.getIntegerValueField(
            .mouseEventWindowUnderMousePointerThatCanHandleThisEvent
        )
        if routedWindowId != 0 {
            return normalizedEventWindowId(routedWindowId)
        }
        return normalizedEventWindowId(
            event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
        )
    }

    nonisolated static func normalizedEventWindowId(_ value: Int64) -> Int? {
        guard let windowId = UInt32(exactly: value), windowId != 0 else { return nil }
        return Int(windowId)
    }
}

extension MouseEventHandler {
    nonisolated static let fusionDoubleClickArmRadius: CGFloat = 8

    nonisolated static func takesFusionDoubleClick(_ flags: CGEventFlags) -> Bool {
        flags.isDisjoint(with: relevantModifierFlags)
    }

    nonisolated static func asksAboutFusionDoubleClick(
        clickCount: Int64,
        flags: CGEventFlags,
        armedAt: CGPoint?,
        location: CGPoint
    ) -> Bool {
        guard clickCount == 2, takesFusionDoubleClick(flags), let armedAt else { return false }
        return hypot(location.x - armedAt.x, location.y - armedAt.y) <= fusionDoubleClickArmRadius
    }

    nonisolated static let coveringWindowLayers = 0 ..< Int(CGWindowLevelForKey(.dockWindow))

    nonisolated static func topmostWindowId(at location: CGPoint) -> Int? {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return nil }
        return topmostWindowId(
            in: windows,
            at: ScreenCoordinateSpace.toWindowServer(point: location),
            ownPid: ProcessInfo.processInfo.processIdentifier
        )
    }

    nonisolated static func topmostWindowId(in windows: [[String: Any]], at point: CGPoint, ownPid: pid_t) -> Int? {
        for window in windows {
            guard let windowId = window[kCGWindowNumber as String] as? Int,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != ownPid,
                  let layer = window[kCGWindowLayer as String] as? Int, coveringWindowLayers.contains(layer),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.contains(point)
            else { continue }
            return windowId
        }
        return nil
    }

    func armFusionDoubleClick(
        at location: CGPoint,
        modifiers: CGEventFlags,
        clickCount: Int64,
        in strip: inout PressedStrip?
    ) {
        var armed = false
        if clickCount == 1, Self.takesFusionDoubleClick(modifiers), let pressed = strip {
            let candidate = lookUpFusionDoubleClickCandidate(at: location, in: pressed)
            armed = candidate != nil
        }
        let armedAt: CGPoint? = armed ? location : nil
        guard armedAt != inputTapThread.filterSnapshot.fusionDoubleClickArmedAt else { return }
        inputTapThread.updateFilterSnapshot { $0.fusionDoubleClickArmedAt = armedAt }
    }

    func handleFusionDoubleClick(at location: CGPoint, modifiers: CGEventFlags) -> Bool {
        guard Self.takesFusionDoubleClick(modifiers),
              !isInputSuppressed,
              !shouldBlockOwnWindowInput(at: location),
              !state.isMoving, !state.isResizing,
              tapInputs.capturedInteractionButton == nil,
              liveDragSession?.carriedWindow == nil,
              let strip = pressedStrip(at: location)
        else { return false }
        guard let target = fusionDoubleClickTarget(at: location, in: strip) else { return false }
        clearNativeTitleBarDrag()
        controller?.noteUserAction()
        performFusionDoubleClick(on: target)
        tapInputs.capturedInteractionButton = .left
        return true
    }

    struct FusionDoubleClickCandidate {
        let hit: FusionDoubleClickHit
        let engine: NiriLayoutEngine
        let workspaceId: WorkspaceDescriptor.ID
        let orientation: Monitor.Orientation
    }

    private struct FusionDoubleClickTarget {
        let handle: WindowHandle
        let window: NiriWindow
        let column: NiriContainer
        let workspaceId: WorkspaceDescriptor.ID
        let orientation: Monitor.Orientation
        let zone: FusionDoubleClickZone
    }

    func fusionDoubleClickCandidate(at location: CGPoint, in strip: PressedStrip) -> FusionDoubleClickCandidate? {
        if case let .done(candidate) = strip.doubleClick { return candidate }
        return lookUpFusionDoubleClickCandidate(at: location, in: strip)
    }

    private func lookUpFusionDoubleClickCandidate(
        at location: CGPoint,
        in strip: PressedStrip
    ) -> FusionDoubleClickCandidate? {
        guard let controller,
              canHandleManagedMouseInteraction(controller: controller),
              let engine = controller.niriEngine,
              let monitor = controller.workspaceManager.monitor(for: strip.workspaceId)
        else { return nil }
        let orientation = resolvedNiriOrientation(engine: engine, workspaceId: strip.workspaceId, monitor: monitor)
        guard let hit = engine.fusionDoubleClickHit(
                  at: location,
                  in: strip.workspaceId,
                  gap: controller.innerGap(for: monitor),
                  bounds: monitor.visibleFrame
              ),
              controller.workspaceManager.entry(for: hit.window.token)?.mode == .tiling
        else { return nil }
        return FusionDoubleClickCandidate(
            hit: hit, engine: engine, workspaceId: strip.workspaceId, orientation: orientation
        )
    }

    func isTitleBarDoubleClick(on token: WindowToken, at location: CGPoint) -> Bool {
        guard let controller else { return false }
        let window = controller.workspaceManager.withEntry(token) { $0.axRef?.element } ?? nil
        return TitleBarHitTest.isTitleBar(titleBarHitProvider((token.pid, window), location))
    }

    private func fusionDoubleClickTarget(at location: CGPoint, in strip: PressedStrip) -> FusionDoubleClickTarget? {
        guard let candidate = lookUpFusionDoubleClickCandidate(at: location, in: strip),
              let handle = controller?.workspaceManager.handle(for: candidate.hit.window.token),
              let column = candidate.engine.column(of: candidate.hit.window)
        else { return nil }
        if candidate.hit.zone == .titleBar, !isTitleBarDoubleClick(on: candidate.hit.window.token, at: location) {
            return nil
        }
        if case .edge = candidate.hit.zone,
           let topmost = topmostWindowIdProvider(location),
           topmost != candidate.hit.window.token.windowId
        {
            return nil
        }
        return FusionDoubleClickTarget(
            handle: handle,
            window: candidate.hit.window,
            column: column,
            workspaceId: candidate.workspaceId,
            orientation: candidate.orientation,
            zone: candidate.hit.zone
        )
    }

    private func performFusionDoubleClick(on target: FusionDoubleClickTarget) {
        guard let controller, let engine = controller.niriEngine else { return }
        forgetDoubleClickSizesOfGoneColumns(engine: engine, in: target.workspaceId)
        let layout = controller.niriLayoutHandler
        let changeStart = layout.layoutChangeStart(in: target.workspaceId)
        defer { layout.recordLayoutChange(since: changeStart) }
        switch target.zone {
        case .titleBar:
            layout.performWindowSizing(on: .window(target.handle)) { engine, window, context, viewport in
                guard let column = engine.findColumn(containing: window, in: context.workspaceId) else { return nil }
                guard engine.toggleColumnFullSpanAndBack(column, context: context, state: &viewport)
                else { return nil }
                return .containerPrimarySpanChanged
            }
        case let .edge(edge):
            let isPrimary = target.orientation == .horizontal
                ? edge == .left || edge == .right : edge == .bottom || edge == .top
            if isPrimary {
                stretchColumnFromDoubleClick(target, towardTrailingEdge: edge == .right || edge == .top)
            } else if engine.projectedWindows(in: target.column, workspaceId: target.workspaceId).count > 1 {
                toggleTabbedFromDoubleClick(target)
            }
        }
    }

    private func toggleTabbedFromDoubleClick(_ target: FusionDoubleClickTarget) {
        guard let controller, let engine = controller.niriEngine else { return }
        if !target.column.isTabbed {
            controller.workspaceManager.withEngineMutationScope(in: target.workspaceId) {
                engine.activateWindow(target.window.id, in: target.workspaceId)
            }
        }
        controller.niriLayoutHandler.toggleColumnTabbed(target: .window(target.handle))
    }

    private func stretchColumnFromDoubleClick(_ target: FusionDoubleClickTarget, towardTrailingEdge: Bool) {
        guard let controller else { return }
        let columnId = target.column.id
        controller.niriLayoutHandler
            .performWindowSizing(on: .window(target.handle)) { engine, window, context, viewport in
                guard let column = engine.findColumn(containing: window, in: context.workspaceId) else { return nil }
                let horizontal = context.orientation == .horizontal
                let span = horizontal ? column.settledWidth : column.settledHeight
                if let stretch = state.fusionDoubleClickSpans[columnId],
                   stretch.orientation == context.orientation, stretch.towardTrailingEdge == towardTrailingEdge,
                   abs(stretch.stretch.span - span) < 1
                {
                    state.fusionDoubleClickSpans[columnId] = nil
                    engine.stretchColumn(
                        column,
                        to: ColumnStretch(span: stretch.span, keptSideShift: -stretch.stretch.keptSideShift),
                        towardTrailingEdge: towardTrailingEdge,
                        context: context,
                        state: &viewport
                    )
                    stretch.restoreSpecification(on: column)
                    return .containerPrimarySpanChanged
                }
                guard let reach = engine.columnStretchToScreenEdge(
                    column,
                    towardTrailingEdge: towardTrailingEdge,
                    context: context,
                    state: viewport
                ), reach.span > span + 1
                else { return nil }
                state.fusionDoubleClickSpans[columnId] = FusionDoubleClickSpan(
                    workspaceId: context.workspaceId,
                    orientation: context.orientation,
                    towardTrailingEdge: towardTrailingEdge,
                    span: span,
                    spec: horizontal ? column.width : column.height,
                    presetIndex: horizontal ? column.presetWidthIdx : nil,
                    hadManualSpan: horizontal
                        ? column.hasManualSingleWindowWidthOverride : column.hasManualSingleWindowHeightOverride,
                    stretch: reach
                )
                engine.stretchColumn(
                    column,
                    to: reach,
                    towardTrailingEdge: towardTrailingEdge,
                    context: context,
                    state: &viewport
                )
                return .containerPrimarySpanChanged
            }
    }

    private func forgetDoubleClickSizesOfGoneColumns(engine: NiriLayoutEngine, in workspaceId: WorkspaceDescriptor.ID) {
        state.fusionDoubleClickSpans = state.fusionDoubleClickSpans.filter {
            $0.value.workspaceId != workspaceId || engine.findNode(by: $0.key, in: workspaceId) is NiriContainer
        }
    }
}

struct FusionDoubleClickSpan {
    let workspaceId: WorkspaceDescriptor.ID
    let orientation: Monitor.Orientation
    let towardTrailingEdge: Bool
    let span: CGFloat
    let spec: ProportionalSize
    let presetIndex: Int?
    let hadManualSpan: Bool
    let stretch: ColumnStretch

    func restoreSpecification(on column: NiriContainer) {
        if orientation == .horizontal {
            column.width = spec
            column.presetWidthIdx = presetIndex
            column.hasManualSingleWindowWidthOverride = hadManualSpan
        } else {
            column.height = spec
            column.hasManualSingleWindowHeightOverride = hadManualSpan
        }
    }
}

struct FusionEdgeResizeSlide {
    struct StackMate {
        let window: NiriWindow
        let frame: CGRect
    }

    let neighbourFrames: [WindowToken: CGRect]
    let stackMates: [StackMate]
    let start: CGRect
    let observed: CGRect
}

struct CentredPrimaryResize {
    let edges: ResizeEdge
    let observed: CGRect
    let centre: CGFloat?
}

extension MouseEventHandler {
    static func isCentredResize(_ start: ClosedRange<CGFloat>, _ observed: ClosedRange<CGFloat>) -> Bool {
        let low = observed.lowerBound - start.lowerBound
        let high = observed.upperBound - start.upperBound
        return low * high < 0 && min(abs(low), abs(high)) > FrameTolerance.screenMatch
    }

    nonisolated static func completedNativeResizeLength(
        from start: CGFloat,
        observed: CGFloat,
        asked: CGFloat
    ) -> CGFloat {
        let done = observed - start
        let wanted = asked - start
        guard done * wanted > 0,
              abs(wanted) - abs(done) > AXRecentFrameWriteFailure.maxAcceptedSizeSnap
        else { return observed }
        return asked
    }

    nonisolated static func nativeResizeFrame(_ observed: CGRect, edges: ResizeEdge, size: CGSize) -> CGRect {
        func low(_ origin: CGFloat, growth: CGFloat, lowMoved: Bool, highMoved: Bool) -> CGFloat {
            switch (lowMoved, highMoved) {
            case (true, true): origin - growth / 2
            case (true, false): origin - growth
            case (false, _): origin
            }
        }
        return CGRect(
            x: low(
                observed.minX,
                growth: size.width - observed.width,
                lowMoved: edges.contains(.left),
                highMoved: edges.contains(.right)
            ),
            y: low(
                observed.minY,
                growth: size.height - observed.height,
                lowMoved: edges.contains(.bottom),
                highMoved: edges.contains(.top)
            ),
            width: size.width,
            height: size.height
        )
    }

    func completedNativeResize(
        of drag: MouseInputState.NativeTitleBarDrag,
        edges: ResizeEdge,
        from start: CGRect,
        observed: CGRect,
        entry: WindowState
    ) -> CGRect {
        guard let asked = nativeResizeTarget(of: drag, from: start, observed: observed, entry: entry) else {
            return observed
        }
        let size = CGSize(
            width: Self.completedNativeResizeLength(from: start.width, observed: observed.width, asked: asked.width),
            height: Self.completedNativeResizeLength(
                from: start.height,
                observed: observed.height,
                asked: asked.height
            )
        )
        guard size != observed.size else { return observed }
        return Self.nativeResizeFrame(observed, edges: edges, size: size)
    }

    func centredPrimaryResize(
        _ edges: ResizeEdge, from start: CGRect, to observed: CGRect, orientation: Monitor.Orientation
    ) -> CentredPrimaryResize {
        let horizontal = orientation == .horizontal
        guard edges == (horizontal ? [.left, .right] : [.bottom, .top]) else {
            return CentredPrimaryResize(edges: edges, observed: observed, centre: nil)
        }
        return CentredPrimaryResize(
            edges: horizontal ? .right : .top,
            observed: CGRect(
                x: horizontal ? start.minX : observed.minX,
                y: horizontal ? observed.minY : start.minY,
                width: observed.width,
                height: observed.height
            ),
            centre: horizontal ? observed.midX : observed.midY
        )
    }

    func keepCentredResizeInPlace(
        _ window: NiriWindow,
        _ primary: CentredPrimaryResize,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        guard let centre = primary.centre,
              let engine = controller?.niriEngine,
              let column = engine.findColumn(containing: window, in: context.workspaceId)
        else { return }
        engine.centreColumn(column, on: centre, animated: false, context: context, state: &state)
    }

    func adoptedSecondarySpan(
        _ edges: ResizeEdge,
        of window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        frames: (start: CGRect, observed: CGRect),
        orientation: Monitor.Orientation
    ) -> CGFloat? {
        let (start, observed) = frames
        guard !edges.isEmpty, let engine = controller?.niriEngine else { return nil }
        let horizontal = orientation == .horizontal
        guard !horizontal || engine.singleWindowLayoutContext(in: workspaceId) == nil else { return nil }
        guard edges == (horizontal ? [.top, .bottom] : [.left, .right]) else {
            guard !isColumnEndEdge(edges, of: window, in: workspaceId, orientation: orientation) else { return nil }
            return horizontal ? observed.height : observed.width
        }
        guard let column = engine.findColumn(containing: window, in: workspaceId),
              !column.isTabbed
        else { return nil }
        switch engine.stackPlace(
            of: window,
            frame: start,
            in: column,
            workspaceId: workspaceId,
            orientation: orientation
        ) {
        case .top: return horizontal ? start.height + start.minY - observed.minY : start.width + start.minX - observed
            .minX
        case .bottom: return horizontal ? start.height + observed.maxY - start.maxY : start.width + observed
            .maxX - start.maxX
        case .alone,
             .middle: return horizontal ? observed.height : observed.width
        }
    }

    func neighboursGiveWay(
        to window: NiriWindow,
        from start: CGRect,
        to observed: CGRect,
        context: NiriInteractionContext
    ) -> Bool {
        let horizontal = context.orientation == .horizontal
        guard let engine = controller?.niriEngine,
              let column = engine.findColumn(containing: window, in: context.workspaceId),
              !column.isTabbed,
              case let .fixed(span) = horizontal ? window.height : window.windowWidth
        else { return true }
        let others = engine.projectedWindows(in: column, workspaceId: context.workspaceId).filter { $0 !== window }
        let (above, below) = secondaryNeighbours(among: others, from: start, horizontal: horizontal)
        let (up, down) = secondaryChangeSides(
            span - (horizontal ? start.height : start.width),
            frames: (start, observed),
            hasAbove: above != nil,
            hasBelow: below != nil,
            horizontal: horizontal
        )
        var spans = Dictionary(
            uniqueKeysWithValues: others
                .map { (ObjectIdentifier($0), horizontal ? $0.currentHeightForSizing() : $0.currentWidthForSizing()) }
        )
        for (neighbour, change) in [(above, up), (below, down)] {
            guard let neighbour else { continue }
            let resized = (horizontal ? neighbour.frame.height : neighbour.frame.width) - change
            let clamped = horizontal ? neighbour.window.constraints.clampHeight(resized)
                : neighbour.window.constraints.clampWidth(resized)
            guard resized >= 1, abs(clamped - resized) <= FrameTolerance.screenMatch else { return false }
            spans[ObjectIdentifier(neighbour.window)] = resized
            if horizontal, !neighbour.window.height.isAuto {
                neighbour.window.height = .fixed(resized)
            } else if !horizontal, !neighbour.window.windowWidth.isAuto {
                neighbour.window.windowWidth = .fixed(resized)
            }
        }
        let flexible = others.filter { horizontal ? $0.height.isAuto : $0.windowWidth.isAuto }
        let median = flexible.compactMap { spans[ObjectIdentifier($0)] }.sorted().dropFirst(flexible.count / 2).first
        for other in flexible {
            guard let median, let pixels = spans[ObjectIdentifier(other)] else { continue }
            let specification = WeightedSize.auto(weight: pixels / max(1, median))
            if horizontal {
                other.height = specification
            } else {
                other.windowWidth = specification
            }
        }
        return true
    }

    private func secondaryNeighbours(
        among windows: [NiriWindow],
        from start: CGRect,
        horizontal: Bool
    ) -> (above: (window: NiriWindow, frame: CGRect)?, below: (window: NiriWindow, frame: CGRect)?) {
        var above: (window: NiriWindow, frame: CGRect)?
        var below: (window: NiriWindow, frame: CGRect)?
        let low = horizontal ? start.minY : start.minX
        let high = horizontal ? start.maxY : start.maxX
        var nearestAbove = CGFloat.infinity
        var nearestBelow = -CGFloat.infinity
        for window in windows {
            guard let frame = window.renderedFrame ?? window.frame else { continue }
            let near = horizontal ? frame.minY : frame.minX
            let far = horizontal ? frame.maxY : frame.maxX
            if near >= high - FrameTolerance.screenMatch,
               near < nearestAbove
            {
                above = (window, frame)
                nearestAbove = near
            }
            if far <= low + FrameTolerance.screenMatch,
               far > nearestBelow
            {
                below = (window, frame)
                nearestBelow = far
            }
        }
        return (above, below)
    }

    private func secondaryChangeSides(
        _ growth: CGFloat,
        frames: (start: CGRect, observed: CGRect),
        hasAbove: Bool,
        hasBelow: Bool,
        horizontal: Bool
    ) -> (up: CGFloat, down: CGFloat) {
        let raisedTop = horizontal ? frames.observed.maxY - frames.start.maxY : frames.observed.maxX - frames.start.maxX
        let loweredBottom = horizontal ? frames.start.minY - frames.observed.minY : frames.start.minX - frames.observed
            .minX
        let moved = raisedTop + loweredBottom
        var up = abs(moved) > FrameTolerance.screenMatch ? growth * raisedTop / moved : 0
        if !hasBelow { up = growth }
        if !hasAbove { up = 0 }
        return (up, growth - up)
    }

    func fusionEdgeResizeSlide(
        around window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        resizedFrom start: CGRect,
        to observed: CGRect,
        includeStackMates: Bool
    ) -> FusionEdgeResizeSlide? {
        guard let engine = controller?.niriEngine,
              let column = engine.findColumn(containing: window, in: workspaceId)
        else { return nil }
        let stack = column.windowNodes
        return FusionEdgeResizeSlide(
            neighbourFrames: engine.captureWindowFrames(in: workspaceId, excluding: Set(stack.map(\.token))),
            stackMates: includeStackMates ? stack.compactMap { mate in
                guard mate !== window, let frame = mate.renderedFrame ?? mate.frame else { return nil }
                return FusionEdgeResizeSlide.StackMate(window: mate, frame: frame)
            } : [],
            start: start,
            observed: observed
        )
    }

    func settleFusionEdgeResize(
        _ window: NiriWindow,
        sliding slide: FusionEdgeResizeSlide,
        monitor: Monitor,
        context: NiriInteractionContext
    ) {
        guard let controller, let engine = controller.niriEngine else { return }
        let workspaceId = context.workspaceId
        let state = controller.workspaceManager.niriViewportState(for: workspaceId)
        NiriOperationContext(
            controller: controller,
            engine: engine,
            motion: context.motion,
            wsId: workspaceId,
            windowNode: window,
            monitor: monitor,
            orientation: context.orientation,
            workingFrame: context.workingFrame,
            gaps: context.gaps
        ).preparePredictedAnimation(
            state: state,
            oldFrames: slide.neighbourFrames.merging([window.token: slide.observed]) { $1 }
        )
        for mate in slide.stackMates {
            guard let settled = mate.window.frame else { continue }
            let horizontal = context.orientation == .horizontal
            let secondaryOnly = CGRect(
                x: horizontal ? settled.minX : mate.frame.minX,
                y: horizontal ? mate.frame.minY : settled.minY,
                width: horizontal ? settled.width : mate.frame.width,
                height: horizontal ? mate.frame.height : settled.height
            )
            engine.animateLiveWindow(mate.window, from: secondaryOnly, to: settled, context: context)
        }
        settleNiriResize(window.token, in: workspaceId)
        controller.niriLayoutHandler.startScrollAnimationIfNeeded(for: workspaceId, state: state, engine: engine)
    }

    func isColumnEndEdge(
        _ edges: ResizeEdge,
        of window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation
    ) -> Bool {
        guard let engine = controller?.niriEngine,
              let column = engine.findColumn(containing: window, in: workspaceId),
              let frame = window.renderedFrame ?? window.frame
        else { return false }
        let horizontal = orientation == .horizontal
        if column.isTabbed {
            return !edges.isDisjoint(with: horizontal ? [.top, .bottom] : [.left, .right])
        }
        switch engine.stackPlace(
            of: window,
            frame: frame,
            in: column,
            workspaceId: workspaceId,
            orientation: orientation
        ) {
        case .top: return edges.contains(horizontal ? .top : .right)
        case .bottom: return edges.contains(horizontal ? .bottom : .left)
        case .alone,
             .middle: return false
        }
    }
}
