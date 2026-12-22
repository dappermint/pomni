// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension MouseEventHandler {
    func commitGestureMode(
        metrics: GestureFrameMetrics,
        lockedContext: MouseInputState.LockedGestureContext,
        timestamp: TimeInterval
    ) -> Bool {
        guard let controller, var config = trackpadGestureConfig else {
            abortActiveGestureIfNeeded()
            return false
        }
        if let axis = lockedContext.workspaceAxis {
            config.workspaceSwipeAxis = axis
        }
        config.overviewAction = controller.settings.overview.enabled ? lockedContext.overviewAction : nil
        let translation = metrics.translation(surfaceAspectRatio: state.gestureSurfaceAspectRatio)
        guard let mode = TrackpadGestureIntent.resolveMode(
            config,
            fingerCount: lockedContext.fingerCount,
            cumulativeTranslation: translation,
            columnScrollAxis: lockedContext.columnScrollAxis,
            columnContextAvailable: lockedContext.columnScrollCandidate && controller.niriEngine != nil,
            windowContextAvailable: lockedContext.windowGestureTarget != nil
        ) else {
            dropGestureUnlessDirectionMayResolve(config, lockedContext: lockedContext, metrics: metrics)
            return false
        }
        if case .overview = mode, overviewGestureInteractive,
           !controller.windowActionHandler.beginOverviewGesture()
        {
            state.suppressGestureStartUntilAllTouchesLift = true
            resetGestureState()
            return false
        }
        if mode.isWindowInteraction, !beginGestureWindowInteraction(mode, lockedContext: lockedContext) {
            state.suppressGestureStartUntilAllTouchesLift = true
            resetGestureState()
            return false
        }
        metrics.traceRecognition(mode, timestamp: timestamp)
        state.activeGestureMode = mode
        tapInputs.gesturePhase = .committed
        if case let .workspaceSwitch(axis) = mode {
            beginWorkspaceSwipe(axis: axis, metrics: metrics, timestamp: timestamp, controller: controller)
        } else {
            controller.layoutRefreshController.workspaceSwipe.otherGestureRecognized(on: lockedContext.monitorId)
        }
        return true
    }

    private func beginWorkspaceSwipe(
        axis: WorkspaceSwipeAxis,
        metrics: GestureFrameMetrics,
        timestamp: TimeInterval,
        controller: WMController
    ) {
        state.workspaceSwipeSensitivity = CGFloat(controller.settings.gestures.workspaceSwipeSensitivityUntracked)
        if controller.layoutRefreshController.workspaceSwipe.begin(
            axis: axis,
            cumulative: workspaceSwipeTravel(axis, x: metrics.cumulativeX, y: metrics.cumulativeY),
            timestamp: timestamp,
            recognitionMovement: SwipeEvent(
                delta: workspaceSwipeTravel(axis, x: metrics.rawDeltaX, y: metrics.rawDeltaY),
                timestamp: metrics.previousTimestamp
            )
        ) { state.workspaceSwipeFired = true }
    }

    private func dropGestureUnlessDirectionMayResolve(
        _ config: TrackpadGestureIntent.Config,
        lockedContext: MouseInputState.LockedGestureContext,
        metrics: GestureFrameMetrics
    ) {
        if lockedContext.windowGestureTarget == nil,
           TrackpadGestureIntent.directionMayStillResolve(
               config,
               fingerCount: lockedContext.fingerCount,
               cumulativeTranslation: CGVector(dx: metrics.cumulativeX, dy: metrics.cumulativeY),
               surfaceAspectRatio: state.gestureSurfaceAspectRatio
           )
        {
            return
        }
        state.suppressGestureStartUntilAllTouchesLift = true
        if lockedContext.fingerCount != TrackpadGestureIntent.appScrollFingerCount {
            state.droppedGestureContext = lockedContext
        }
        resetGestureState()
    }

    func dispatchCommittedGestureFrame(
        metrics: GestureFrameMetrics,
        lockedContext: MouseInputState.LockedGestureContext,
        monitor: Monitor,
        timestamp: TimeInterval
    ) {
        guard let controller else { return }
        switch state.activeGestureMode {
        case let .overview(action):
            handleOverviewSwipe(action, metrics: metrics, timestamp: timestamp)
        case .columnScroll:
            guard let engine = controller.niriEngine else {
                abortActiveGestureIfNeeded()
                return
            }
            let horizontal = lockedContext.columnScrollAxis == .horizontal
            let orientation: Monitor.Orientation = horizontal ? .horizontal : .vertical
            let primaryDelta = horizontal ? metrics.rawDeltaX : metrics.rawDeltaY
            var deltaUnits = primaryDelta * CGFloat(controller.settings.gestures.scrollSensitivity)
            if controller.settings.gestures.invertDirection {
                deltaUnits = -deltaUnits
            }
            applyTrackpadViewportScrollDelta(
                deltaUnits,
                engine: engine,
                wsId: lockedContext.workspaceId,
                monitor: monitor,
                orientation: orientation,
                timestamp: timestamp
            )
        case let .workspaceSwitch(axis):
            dispatchWorkspaceSwipeFrame(
                axis: axis,
                metrics: metrics,
                monitorId: lockedContext.monitorId,
                timestamp: timestamp
            )
        case .windowMove:
            guard state.gestureOwnsWindowInteraction, state.isMoving else {
                abortActiveGestureIfNeeded()
                return
            }
            let speed = controller.settings.gestures.windowMoveSensitivity
            let point = gestureWindowLocation(for: lockedContext, in: monitor.frame, speed: speed, clamp: true)
            updateActiveMove(at: point, on: monitor)
        case .windowResize:
            guard state.gestureOwnsWindowInteraction, state.isResizing else {
                abortActiveGestureIfNeeded()
                return
            }
            let speed = controller.settings.gestures.windowResizeSensitivity
            let point = gestureWindowLocation(for: lockedContext, in: monitor.frame, speed: speed, clamp: false)
            updateManagedResize(at: point)
        case nil:
            abortActiveGestureIfNeeded()
        }
    }

    private func dispatchWorkspaceSwipeFrame(
        axis: WorkspaceSwipeAxis,
        metrics: GestureFrameMetrics,
        monitorId: Monitor.ID,
        timestamp: TimeInterval
    ) {
        guard let controller else { return }
        let cumulative = workspaceSwipeTravel(axis, x: metrics.cumulativeX, y: metrics.cumulativeY)
        if controller.layoutRefreshController.workspaceSwipe.update(
            cumulative: cumulative,
            timestamp: timestamp
        ) {
            state.workspaceSwipeFired = true
            return
        }
        handleWorkspaceSwipeFrame(axis: axis, cumulative: cumulative, monitorId: monitorId)
    }

    private func workspaceSwipeTravel(_ axis: WorkspaceSwipeAxis, x: CGFloat, y: CGFloat) -> CGFloat {
        (axis == .horizontal ? x : y) * state.workspaceSwipeSensitivity
    }

    private func handleOverviewSwipe(
        _ action: OverviewGestureAction,
        metrics: GestureFrameMetrics,
        timestamp: TimeInterval
    ) {
        guard let controller, controller.settings.overview.enabled,
              controller.settings.gestures.overviewGestureEnabled
        else {
            abortActiveGestureIfNeeded()
            return
        }
        if overviewGestureInteractive {
            controller.windowActionHandler.updateOverviewGesture(
                cumulativeUnits: Double(metrics.cumulativeY),
                timestamp: timestamp,
                recognitionMovement: action == .resume ? nil : SwipeEvent(
                    delta: Double(metrics.rawDeltaY), timestamp: metrics.previousTimestamp
                )
            )
            return
        }
        let translation = CGPoint(x: metrics.cumulativeX, y: metrics.cumulativeY)
        guard TrackpadGestureIntent.overviewTriggered(
            action: action, translation: translation, surfaceAspectRatio: state.gestureSurfaceAspectRatio
        ) else { return }
        retainConsumedTrackpadSession()
        state.suppressGestureStartUntilAllTouchesLift = true
        tapInputs.consumeTrackpadScrollUntilAllTouchesLift = true
        tapInputs.suppressTrackpadMomentumScroll = true
        resetGestureState(settleViewportGesture: false)
        switch action {
        case .open:
            controller.windowActionHandler.openOverview()
        case .close:
            controller.windowActionHandler.dismissOverview()
        case .resume:
            break
        }
    }

    private func handleWorkspaceSwipeFrame(
        axis: WorkspaceSwipeAxis,
        cumulative: CGFloat,
        monitorId: Monitor.ID
    ) {
        guard !state.workspaceSwipeFired,
              abs(cumulative) >= TrackpadGestureIntent.workspaceSwipeTriggerUnits,
              let isNext = TrackpadGestureIntent.isNextWorkspace(
                  axis: axis,
                  displacement: cumulative,
                  naturalDirection: controller?.settings.gestures.invertDirection ?? true
              )
        else { return }
        state.workspaceSwipeFired = true
        controller?.workspaceNavigationHandler.switchWorkspaceBySwipe(isNext: isNext, monitorId: monitorId)
    }

    func finishCommittedGestureOnRelease(timestamp: TimeInterval, allowFlick: Bool) {
        guard let lockedContext = state.lockedGestureContext else {
            assertionFailure("Committed gesture missing locked context")
            return
        }
        switch state.activeGestureMode {
        case .overview:
            controller?.windowActionHandler.endOverviewGesture(timestamp: allowFlick ? timestamp : nil)
            tapInputs.suppressTrackpadMomentumScroll = true
        case let .workspaceSwitch(axis):
            finalizeWorkspaceSwipe(
                monitorId: lockedContext.monitorId,
                axis: axis,
                allowFlick: allowFlick,
                timestamp: timestamp
            )
        case .windowMove,
             .windowResize:
            if allowFlick {
                commitGestureWindowInteraction(lockedContext: lockedContext)
            } else {
                cancelGestureWindowInteraction()
            }
        default:
            if let engine = controller?.niriEngine {
                finalizeOrCancelCommittedGesture(
                    using: lockedContext,
                    engine: engine,
                    shouldFocusSelection: allowFlick,
                    timestamp: timestamp
                )
            } else {
                cancelCommittedGestureViewportState(for: lockedContext.workspaceId)
            }
        }
    }

    private func finalizeWorkspaceSwipe(
        monitorId: Monitor.ID,
        axis: WorkspaceSwipeAxis,
        allowFlick: Bool,
        timestamp: TimeInterval
    ) {
        defer { tapInputs.suppressTrackpadMomentumScroll = true }
        if controller?.layoutRefreshController.workspaceSwipe
            .release(timestamp: timestamp, allowFlick: allowFlick) == true
        {
            return
        }
        defer {
        }
        guard let controller, allowFlick, !state.workspaceSwipeFired else { return }
        let cumulative = (axis == .horizontal
            ? state.gestureLastAverageX - state.gestureStartX
            : state.gestureLastAverageY - state.gestureStartY)
            * GestureEventSnapshot.normalizedPositionToGestureUnits
        guard let displacement = TrackpadGestureIntent.releaseFlickDisplacement(
                  cumulativeAxisUnits: cumulative,
                  velocity: state.workspaceSwipeTracker.velocity(atRelease: timestamp)
                      * Double(state.workspaceSwipeSensitivity)
              ),
              let isNext = TrackpadGestureIntent.isNextWorkspace(
                  axis: axis,
                  displacement: displacement,
                  naturalDirection: controller.settings.gestures.invertDirection
              )
        else { return }
        state.workspaceSwipeFired = true
        controller.workspaceNavigationHandler.switchWorkspaceBySwipe(isNext: isNext, monitorId: monitorId)
    }

    func finalizeOrCancelCommittedGesture(
        using lockedContext: MouseInputState.LockedGestureContext,
        engine: NiriLayoutEngine,
        shouldFocusSelection: Bool,
        timestamp: TimeInterval? = nil
    ) {
        guard let controller else { return }
        let wsId = lockedContext.workspaceId
        guard let monitor = controller.workspaceManager.monitor(byId: lockedContext.monitorId) else {
            cancelCommittedGestureViewportState(for: wsId)
            return
        }

        let geometry = controller.niriInteractionGeometry(for: monitor)
        let orientation: Monitor.Orientation = lockedContext.columnScrollAxis == .horizontal
            ? .horizontal
            : .vertical
        let viewportSpan = orientation == .horizontal
            ? geometry.workingFrame.width
            : geometry.workingFrame.height

        guard let sample = controller.workspaceManager.animationDriver.sampleGestureEnd(
            in: wsId,
            isTrackpad: true,
            viewportWidth: Double(viewportSpan),
            timestamp: timestamp
        ) else { return }

        let baseOffset = Double(controller.workspaceManager.niriViewportState(for: wsId).viewOffset)
        let settings = engine.effectiveSettings(in: wsId)

        var selectedWindow: NiriWindow?
        controller.workspaceManager.withNiriViewportState(for: wsId) { endState in
            selectedWindow = engine.endProjectedGesture(
                state: &endState,
                context: NiriInteractionContext(
                    workspaceId: wsId,
                    motion: controller.motionPolicy.snapshot(),
                    workingFrame: geometry.workingFrame,
                    gaps: geometry.innerGap,
                    orientation: orientation
                ),
                currentOffset: baseOffset + sample.relativeOffset,
                projectedOffset: baseOffset + sample.relativeProjectedOffset,
                snapToColumn: controller.settings.gestures.trackpadScrollStyle == .snap,
                centerMode: settings.centerFocusedColumn,
                alwaysCenterSingleColumn: settings.alwaysCenterSingleColumn,
                viewFrame: monitor.frame,
                scale: geometry.scale
            )
        }
        completeTrackpadViewportGesture(
            selectedWindow, engine: engine, workspaceId: wsId, orientation: orientation, focus: shouldFocusSelection
        )
    }

    private func completeTrackpadViewportGesture(
        _ selectedWindow: NiriWindow?, engine: NiriLayoutEngine, workspaceId wsId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation, focus shouldFocusSelection: Bool
    ) {
        guard let controller else { return }
        if let selectedWindow {
            rememberViewportFocusAnchor(selectedWindow, engine: engine, wsId: wsId)
            if shouldFocusSelection {
                focusViewportSelectionAfterGesture(selectedWindow, in: wsId, orientation: orientation)
            }
        }
        if controller.workspaceManager.animationDriver.hasMotion(in: wsId) {
            controller.layoutRefreshController.startScrollAnimation(for: wsId)
        } else {
            controller.layoutRefreshController.requestImmediateRelayout(reason: .interactiveGesture)
        }
    }

    func finalizeCommittedGestureAfterTouchRelease(timestamp: TimeInterval) {
        retainConsumedTrackpadSession()
        finishCommittedGestureOnRelease(timestamp: timestamp, allowFlick: true)
        state.suppressGestureStartUntilAllTouchesLift = true
        tapInputs.consumeTrackpadScrollUntilAllTouchesLift = true
        resetGestureState()
        tapInputs.suppressTrackpadMomentumScroll = true
    }

    func cancelCommittedGestureViewportState(
        for wsId: WorkspaceDescriptor.ID,
        requestRelayout: Bool = true
    ) {
        guard let controller else { return }
        let driver = controller.workspaceManager.animationDriver
        let semanticOffset = controller.workspaceManager.niriViewportState(for: wsId).viewOffset
        guard let liveOffset = driver.liveViewOffset(in: wsId, semanticOffset: semanticOffset) else { return }
        controller.workspaceManager.withNiriViewportState(for: wsId) { vstate in
            vstate.jumpOffset(to: liveOffset)
            vstate.fullscreenViewportRestore = nil
            vstate.activatePrevColumnOnRemoval = nil
        }
        if requestRelayout {
            controller.layoutRefreshController.requestImmediateRelayout(reason: .interactiveGesture)
        }
    }

    func abortActiveGestureIfNeeded() {
        if tapInputs.gesturePhase == .committed {
            retainConsumedTrackpadSession()
            if case .overview = state.activeGestureMode {
                tapInputs.suppressTrackpadMomentumScroll = true
            } else if case .workspaceSwitch = state.activeGestureMode {
                controller?.layoutRefreshController.workspaceSwipe.cancel(reason: "gesture-aborted")
                tapInputs.suppressTrackpadMomentumScroll = true
            } else if state.activeGestureMode?.isWindowInteraction == true {
                cancelGestureWindowInteraction()
            } else if let lockedContext = state.lockedGestureContext {
                if let engine = controller?.niriEngine {
                    finalizeOrCancelCommittedGesture(
                        using: lockedContext,
                        engine: engine,
                        shouldFocusSelection: false
                    )
                } else {
                    cancelCommittedGestureViewportState(for: lockedContext.workspaceId)
                }
            } else {
                assertionFailure("Committed gesture missing locked context")
            }
            state.suppressGestureStartUntilAllTouchesLift = true
            tapInputs.consumeTrackpadScrollUntilAllTouchesLift = true
        }
        resetGestureState()
    }

    func resetGestureState(settleViewportGesture: Bool = true) {
        controller?.layoutRefreshController.workspaceSwipe.stopPreparing(warm: true)
        cancelGestureWindowInteraction()
        if state.lockedGestureContext?.overviewAction != nil {
            controller?.windowActionHandler.endOverviewGesture(timestamp: nil)
        }
        if settleViewportGesture,
           let lockedContext = state.lockedGestureContext,
           controller?.workspaceManager.animationDriver.hasGesture(in: lockedContext.workspaceId) == true
        {
            cancelCommittedGestureViewportState(for: lockedContext.workspaceId)
        }
        tapInputs.gesturePhase = .idle
        state.gestureStartX = 0.0
        state.gestureStartY = 0.0
        state.gestureLastAverageX = 0.0
        state.gestureLastAverageY = 0.0
        state.gestureLastTimestamp = 0
        state.lockedGestureContext = nil
        state.activeGestureMode = nil
        state.gestureFingerCountMismatchSince = nil
        state.viewportGestureSessionID = nil
        state.workspaceSwipeFired = false
        state.workspaceSwipeSensitivity = 1
    }
}

extension MouseEventHandler {
    struct GestureFrameMetrics {
        var cumulativeX: CGFloat
        var cumulativeY: CGFloat
        var rawDeltaX: CGFloat
        var rawDeltaY: CGFloat
        var previousTimestamp: TimeInterval

        func translation(surfaceAspectRatio: CGFloat) -> CGVector {
            CGVector(dx: cumulativeX, dy: cumulativeY * surfaceAspectRatio)
        }

        var reachedRecognitionThreshold: Bool {
            TrackpadGestureIntent.reachedRecognitionThreshold(x: cumulativeX, y: cumulativeY)
        }

        func favorsWorkspaceSwipe(_ axis: WorkspaceSwipeAxis, surfaceAspectRatio: CGFloat) -> Bool {
            let travel = translation(surfaceAspectRatio: surfaceAspectRatio)
            let along = abs(axis == .horizontal ? travel.dx : travel.dy)
            let across = abs(axis == .horizontal ? travel.dy : travel.dx)
            return along >= TrackpadGestureIntent.workspacePreviewThreshold
                && along > across * TrackpadGestureIntent.undecidedDirectionAxisRatio
        }

        func traceRecognition(_ mode: TrackpadGestureMode, timestamp: TimeInterval) {
        }
    }

    func handleGestureEvent(_ snapshot: GestureEventSnapshot) {
        let location = snapshot.location
        let phase = NSEvent.Phase(rawValue: snapshot.phaseRawValue)
        let activeTouchCount = Self.activeTouchCount(in: snapshot.touches)
        state.gestureSurfaceAspectRatio = snapshot.surfaceAspectRatio

        if phase == .ended || phase == .cancelled {
            finishGestureEvent(phase: phase, location: location, timestamp: snapshot.timestamp)
            return
        }

        guard gestureFramePreconditionsSatisfied(at: location) else { return }

        if phase == .began, tapInputs.gesturePhase != .idle {
            abortActiveGestureIfNeeded()
        }

        guard !snapshot.touches.isEmpty else {
            abortActiveGestureIfNeeded()
            return
        }

        let requiredFingers = state.lockedGestureContext?.fingerCount ?? activeTouchCount
        guard let averageTouchPosition = Self.averageGestureTouchPosition(
            requiredFingers: requiredFingers,
            touches: snapshot.touches
        ) else {
            handleGestureFingerCountMismatch(
                activeTouchCount: activeTouchCount,
                requiredFingers: requiredFingers,
                snapshot: snapshot
            )
            return
        }
        state.gestureFingerCountMismatchSince = nil

        if tapInputs.gesturePhase == .idle {
            armGestureIfPossible(
                at: location,
                activeTouchCount: activeTouchCount,
                average: averageTouchPosition,
                timestamp: snapshot.timestamp
            )
            state.lockedGestureContext?.contactSession = snapshot.contactSession
            return
        }
        processActiveGestureFrame(
            average: averageTouchPosition, at: snapshot.timestamp, pendingFourth: snapshot.hasPendingFourthContact,
            lastBelowThreshold: snapshot.lastBelowThreshold
        )
    }

    private func handleGestureFingerCountMismatch(
        activeTouchCount: Int,
        requiredFingers: Int,
        snapshot: GestureEventSnapshot
    ) {
        let wasOverviewCandidate = state.lockedGestureContext?.overviewAction != nil
        if tapInputs.gesturePhase == .committed {
            let since = state.gestureFingerCountMismatchSince ?? snapshot.timestamp
            state.gestureFingerCountMismatchSince = since
            let held = snapshot.timestamp - since
            if activeTouchCount > 0, held < (state.activeGestureMode?.fingerCountGrace ?? 0) {
                return
            }
            if activeTouchCount < requiredFingers {
                finalizeCommittedGestureAfterTouchRelease(timestamp: snapshot.timestamp)
                return
            }
        } else if tapInputs.gesturePhase == .armed,
                  activeTouchCount > requiredFingers,
                  let config = trackpadGestureConfig,
                  TrackpadGestureIntent.allowsRearm(
                      config,
                      from: requiredFingers,
                      overviewAction: state.lockedGestureContext?.overviewAction,
                      to: activeTouchCount
                  ),
                  let average = Self.averageGestureTouchPosition(
                      requiredFingers: activeTouchCount,
                      touches: snapshot.touches
                  )
        {
            resetGestureState()
            armGestureIfPossible(
                at: snapshot.location,
                activeTouchCount: activeTouchCount,
                average: average,
                timestamp: snapshot.timestamp
            )
            state.lockedGestureContext?.contactSession = snapshot.contactSession
            guard tapInputs.gesturePhase == .idle else { return }
        }
        if tapInputs.gesturePhase == .armed {
        }
        abortActiveGestureIfNeeded()
        if wasOverviewCandidate {
            state.suppressGestureStartUntilAllTouchesLift = true
        }
    }

    private func gestureFramePreconditionsSatisfied(at location: CGPoint) -> Bool {
        guard let controller else { return false }
        guard controller.isEnabled,
              controller.settings.effectiveTrackpadGesturesEnabled
        else {
            abortActiveGestureIfNeeded()
            return false
        }
        let isOverviewOpen = controller.isOverviewOpen()
        if let context = state.lockedGestureContext {
            let invalid: Bool
            if let action = context.overviewAction {
                let tracking = action == .resume
                    || (overviewGestureInteractive && state.activeGestureMode == .overview(action))
                invalid = tracking
                    ? !controller.windowActionHandler.isOverviewGestureActive
                    : action != trackpadGestureConfig?.overviewAction
            } else {
                invalid = isOverviewOpen
            }
            if invalid {
                abortActiveGestureIfNeeded()
                state.suppressGestureStartUntilAllTouchesLift = true
                return false
            }
        }
        if !isOverviewOpen, shouldBlockOwnWindowGestureInput(at: location) {
            abortActiveGestureIfNeeded()
            return false
        }
        if isLiveColumnDragActive || state.isResizing || state.isMoving, !state.gestureOwnsWindowInteraction {
            abortActiveGestureIfNeeded()
            return false
        }
        return true
    }

    private func armGestureIfPossible(
        at location: CGPoint,
        activeTouchCount: Int,
        average: CGPoint,
        timestamp: TimeInterval
    ) {
        guard let context = resolveGestureArmContext(at: location, fingerCount: activeTouchCount) else {
            if state.droppedGestureContext != nil {
                state.droppedGestureContext = nil
                return
            }
            if let config = trackpadGestureConfig,
               TrackpadGestureIntent.windowGestureMode(config, fingerCount: activeTouchCount) != nil
            {
                state.suppressGestureStartUntilAllTouchesLift = true
            }
            return
        }
        if state.droppedGestureContext != nil { state.suppressGestureStartUntilAllTouchesLift = false }
        controller?.noteUserAction()
        state.lockedGestureContext = context
        if context.workspaceAxis != nil {
            state.workspaceSwipeTracker.reset()
            state.workspaceSwipeTracker.push(delta: 0, timestamp: timestamp)
        }
        state.gestureStartX = average.x
        state.gestureStartY = average.y
        state.gestureLastAverageX = average.x
        state.gestureLastAverageY = average.y
        state.gestureLastTimestamp = timestamp
        tapInputs.gesturePhase = .armed
        if context.overviewAction == .resume {
            _ = controller?.windowActionHandler.beginOverviewGesture()
        }
        if let axis = context.workspaceAxis,
           controller?.layoutRefreshController.workspaceSwipe.prepare(
               monitorId: context.monitorId, timestamp: timestamp, waitForDirection: context.columnScrollCandidate
           ) == true
        {
            tapInputs.gesturePhase = .committed
            state.activeGestureMode = .workspaceSwitch(axis: axis)
            state.workspaceSwipeFired = true
        }
    }

    private func resolveGestureArmContext(
        at location: CGPoint,
        fingerCount: Int
    ) -> MouseInputState.LockedGestureContext? {
        guard let controller, let config = trackpadGestureConfig else { return nil }
        guard let monitor = location.monitorApproximation(in: controller.workspaceManager.monitors),
              let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
        else { return nil }
        let layoutType = controller.settings.workspaces.layoutType(for: workspace.name)
        let supportsColumnScroll = supportsColumnScroll(layoutType, in: controller)
        let target = TrackpadGestureIntent.windowGestureMode(config, fingerCount: fingerCount) != nil
            ? windowGestureTarget(at: location, wsId: workspace.id, layoutType: layoutType) : nil
        guard TrackpadGestureIntent.hasCandidateMode(
            config,
            fingerCount: fingerCount,
            columnContextAvailable: supportsColumnScroll,
            windowContextAvailable: target != nil
        ) else { return nil }
        let columnScrollCandidate = config.columnScrollEnabled
            && fingerCount == config.columnScrollFingerCount
            && supportsColumnScroll
        let isWorkspaceCandidate = config.workspaceSwipeEnabled && fingerCount == config.workspaceSwipeFingerCount
        let columnScrollAxis = gestureColumnScrollAxis(
            workspaceId: workspace.id,
            monitor: monitor,
            supportsColumnScroll: supportsColumnScroll
        )
        let workspaceAxis: WorkspaceSwipeAxis? = if isWorkspaceCandidate {
            TrackpadGestureIntent.effectiveWorkspaceSwipeAxis(
                config,
                columnScrollAxis: supportsColumnScroll ? columnScrollAxis : nil
            )
        } else {
            nil
        }
        return .init(
            workspaceId: workspace.id,
            monitorId: monitor.id,
            fingerCount: fingerCount,
            columnScrollCandidate: columnScrollCandidate,
            columnScrollAxis: columnScrollAxis,
            workspaceAxis: workspaceAxis,
            overviewAction: fingerCount == config.overviewFingerCount ? config.overviewAction : nil,
            windowGestureTarget: target,
            waitsForFourthContact: target != nil && fingerCount == 3 && TrackpadGestureIntent.hasCandidateMode(
                config, fingerCount: 4, columnContextAvailable: supportsColumnScroll, windowContextAvailable: true
            ),
            startLocation: location
        )
    }

    private func processActiveGestureFrame(
        average: CGPoint, at timestamp: TimeInterval, pendingFourth: Bool, lastBelowThreshold: CGPoint?
    ) {
        guard let controller else { return }
        guard let lockedContext = state.lockedGestureContext else {
            assertionFailure("Active gesture missing locked context")
            abortActiveGestureIfNeeded()
            return
        }
        guard let monitor = controller.workspaceManager.monitor(byId: lockedContext.monitorId) else {
            abortActiveGestureIfNeeded()
            return
        }

        var metrics = GestureFrameMetrics(
            cumulativeX: (average.x - state.gestureStartX) * GestureEventSnapshot.normalizedPositionToGestureUnits,
            cumulativeY: (average.y - state.gestureStartY) * GestureEventSnapshot.normalizedPositionToGestureUnits,
            rawDeltaX: (average.x - state.gestureLastAverageX) * GestureEventSnapshot.normalizedPositionToGestureUnits,
            rawDeltaY: (average.y - state.gestureLastAverageY) * GestureEventSnapshot.normalizedPositionToGestureUnits,
            previousTimestamp: state.gestureLastTimestamp
        )

        if let axis = lockedContext.workspaceAxis,
           tapInputs.gesturePhase == .armed || state.activeGestureMode == .workspaceSwitch(axis: axis)
        {
            state.workspaceSwipeTracker.push(
                delta: Double(axis == .horizontal ? metrics.rawDeltaX : metrics.rawDeltaY),
                timestamp: timestamp
            )
        }

        if tapInputs.gesturePhase == .armed {
            guard let updated = commitArmedGestureFrame(
                metrics: metrics, lockedContext: lockedContext, average: average,
                at: timestamp, trailing: (pendingFourth, lastBelowThreshold)
            ) else { return }
            metrics = updated
        }

        rememberGestureSample(average, at: timestamp)
        dispatchCommittedGestureFrame(
            metrics: metrics,
            lockedContext: lockedContext,
            monitor: monitor,
            timestamp: timestamp
        )
    }

    private func finishGestureEvent(phase: NSEvent.Phase, location: CGPoint, timestamp: TimeInterval) {
        retainConsumedTrackpadSession()
        defer {
            clearGestureLatches()
            resetGestureState()
        }
        guard gestureFramePreconditionsSatisfied(at: location) else { return }
        if tapInputs.gesturePhase == .committed {
            finishCommittedGestureOnRelease(timestamp: timestamp, allowFlick: phase == .ended)
        }
    }

    private func commitArmedGestureFrame(
        metrics: GestureFrameMetrics,
        lockedContext: MouseInputState.LockedGestureContext,
        average: CGPoint,
        at timestamp: TimeInterval,
        trailing: (pendingFourth: Bool, lastBelowThreshold: CGPoint?)
    ) -> GestureFrameMetrics? {
        var metrics = metrics
        guard metrics.reachedRecognitionThreshold,
              !trailing.pendingFourth || !lockedContext.waitsForFourthContact
        else {
            if lockedContext.columnScrollCandidate, let axis = lockedContext.workspaceAxis,
               metrics.favorsWorkspaceSwipe(axis, surfaceAspectRatio: state.gestureSurfaceAspectRatio)
            {
                controller?.layoutRefreshController.workspaceSwipe.preparePreview()
            }
            rememberGestureSample(average, at: timestamp)
            return nil
        }
        guard commitGestureMode(metrics: metrics, lockedContext: lockedContext, timestamp: timestamp) else {
            if tapInputs.gesturePhase == .armed { rememberGestureSample(average, at: timestamp) }
            return nil
        }
        if state.activeGestureMode == .columnScroll, let lastBelowThreshold = trailing.lastBelowThreshold {
            metrics.rawDeltaX = (average.x - lastBelowThreshold.x) * GestureEventSnapshot
                .normalizedPositionToGestureUnits
            metrics.rawDeltaY = (average.y - lastBelowThreshold.y) * GestureEventSnapshot
                .normalizedPositionToGestureUnits
        }
        return metrics
    }

    private func rememberGestureSample(_ average: CGPoint, at timestamp: TimeInterval) {
        state.gestureLastAverageX = average.x
        state.gestureLastAverageY = average.y
        state.gestureLastTimestamp = timestamp
    }

    static func averageGestureTouchPosition(
        requiredFingers: Int,
        touches: [GestureTouchSample]
    ) -> CGPoint? {
        guard requiredFingers > 0 else { return nil }

        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        var touchCount = 0
        var activeCount = 0

        for touch in touches {
            if touch.phase == .ended || touch.phase == .cancelled {
                continue
            }

            touchCount += 1
            if touchCount > requiredFingers {
                return nil
            }

            guard let normalizedPosition = touch.normalizedPosition else {
                return nil
            }

            sumX += normalizedPosition.x
            sumY += normalizedPosition.y
            activeCount += 1
        }

        guard touchCount == requiredFingers, activeCount > 0 else { return nil }

        return CGPoint(
            x: sumX / CGFloat(activeCount),
            y: sumY / CGFloat(activeCount)
        )
    }
}

extension MouseEventHandler {
    enum ScrollDecision: String, Sendable {
        case inputSuppressed
        case ownedSession
        case activeGesture
        case liftLatch
        case momentumTail
        case terminalTail
        case freshPhase
        case trackpadUnclaimed
        case wheelDisabled
        case overview
        case ownWindow
        case windowInteraction
        case modifierMismatch
        case wheelBinding
        case wheelUnclaimed

        var suppresses: Bool {
            switch self {
            case .ownedSession,
                 .activeGesture,
                 .liftLatch,
                 .momentumTail,
                 .terminalTail,
                 .wheelBinding:
                true
            default:
                false
            }
        }
    }

    enum ViewportGestureTerminationDisposition {
        case settleLiveOffset
        case settleLiveOffsetWithoutRelayout
        case viewportAlreadySettled
    }

    struct PerformanceSnapshot: Equatable, Sendable {
        let cgEvents: UInt64
        let mouseMovedEvents: UInt64
        let mouseDraggedEvents: UInt64
        let scrollEvents: UInt64
        let buttonEvents: UInt64
        let droppedTrackpadScrollEvents: UInt64
        let mouseWarpSamples: UInt64
        let multitouch: MultitouchFrameMailbox.PerformanceSnapshot?
    }

    enum MouseButton: Hashable {
        case left
        case right

        var pressedMask: Int {
            switch self {
            case .left: 1
            case .right: 2
            }
        }
    }

    struct GestureTouchSample: Equatable, Sendable {
        let phase: NSTouch.Phase
        let normalizedPosition: CGPoint?
    }

    struct GestureEventSnapshot: Sendable {
        static let normalizedPositionToGestureUnits: CGFloat = 500.0
        let location: CGPoint
        let phaseRawValue: NSEvent.Phase.RawValue
        let timestamp: TimeInterval
        let touches: [GestureTouchSample]
        let contactSession: MultitouchContactSession?
        var lastBelowThreshold: CGPoint?
        let hasPendingFourthContact: Bool
        var surfaceAspectRatio: CGFloat = 1

        init(
            location: CGPoint,
            phaseRawValue: NSEvent.Phase.RawValue,
            timestamp: TimeInterval = CACurrentMediaTime(),
            touches: [GestureTouchSample],
            contactSession: MultitouchContactSession? = nil,
            hasPendingFourthContact: Bool = false
        ) {
            self.location = location
            self.phaseRawValue = phaseRawValue
            self.timestamp = timestamp
            self.touches = touches
            self.contactSession = contactSession
            self.hasPendingFourthContact = hasPendingFourthContact
        }
    }
}

extension MouseEventHandler {
    struct ScrollContext {
        let engine: NiriLayoutEngine
        let wsId: WorkspaceDescriptor.ID
        let monitor: Monitor
    }

    func applyTrackpadViewportScrollDelta(
        _ delta: CGFloat,
        engine: NiriLayoutEngine,
        wsId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        orientation: Monitor.Orientation,
        timestamp: TimeInterval = CACurrentMediaTime()
    ) {
        guard let controller else { return }
        let insetFrame = controller.niriWorkingFrame(for: monitor)
        let driver = controller.workspaceManager.animationDriver
        let viewportSpan = orientation == .horizontal ? insetFrame.width : insetFrame.height

        if !driver.hasGesture(in: wsId) {
            guard !engine.columns(in: wsId).isEmpty else { return }
            let semanticOffset = controller.workspaceManager.niriViewportState(for: wsId).viewOffset
            if let liveOffset = driver.liveViewOffset(in: wsId, semanticOffset: semanticOffset) {
                controller.workspaceManager.withNiriViewportState(for: wsId) { vstate in
                    vstate.jumpOffset(to: liveOffset)
                }
            }
            if engine.effectiveSettings(in: wsId).edgeOverscroll != .disabled {
                controller.workspaceManager.withNiriViewportState(for: wsId) { vstate in
                    vstate.preservesGestureOffset = true
                }
            }
            if driver.beginGesture(in: wsId, isTrackpad: true, timestamp: timestamp) != nil,
               engine.fullSpanViewportRestoreCount > 0,
               engine.states[wsId]?.fullSpanViewportRestore != nil
            {
                controller.workspaceManager.withEngineMutationScope(in: wsId) {
                    engine.discardFullSpanViewportRestore(in: wsId)
                }
            }
        }

        guard let gestureSessionID = driver.gestureSessionID(in: wsId) else {
            resetGestureState()
            return
        }
        state.viewportGestureSessionID = gestureSessionID

        let moved = driver.updateGesture(
            in: wsId,
            delta: Double(delta),
            timestamp: timestamp,
            isTrackpad: true,
            viewportWidth: Double(viewportSpan)
        )
        controller.layoutRefreshController.startScrollAnimation(for: wsId, forGesture: true)
        if moved, state.viewportGestureSessionID == gestureSessionID,
           !controller.niriLayoutHandler.applyTrackpadMovement(in: wsId, engine: engine, monitor: monitor)
        {
            driver.deferTrackpadLayout(in: wsId, sessionID: gestureSessionID)
        }
    }

    func resolveScrollContext(at location: CGPoint) -> ScrollContext? {
        guard let controller,
              let engine = controller.niriEngine
        else {
            return nil
        }

        let monitors = controller.workspaceManager.monitors
        guard let monitor = location.monitorApproximation(in: monitors),
              let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
        else {
            return nil
        }

        return ScrollContext(engine: engine, wsId: workspace.id, monitor: monitor)
    }

    func currentSelectionNode(
        engine: NiriLayoutEngine,
        wsId: WorkspaceDescriptor.ID,
        state: ViewportState,
        columns: [NiriProjectedColumn]? = nil
    ) -> NiriNode? {
        if let selectedNodeId = state.selectedNodeId,
           let selectedNode = engine.findNode(by: selectedNodeId, in: wsId)
        {
            let isExcluded = (selectedNode as? NiriWindow).map {
                engine.isExcludedFromProjection($0.token, in: wsId)
            } == true
            if !isExcluded {
                return selectedNode
            }
        }

        let columns = columns ?? engine.projectedColumns(in: wsId)
        guard !columns.isEmpty else { return nil }
        let activeColumnIndex = engine.projectedActiveColumnIndex(
            state: state,
            columns: columns,
            in: wsId
        )
        guard columns.indices.contains(activeColumnIndex) else { return nil }
        return engine.projectedActiveWindow(in: columns[activeColumnIndex])
    }

    func focusViewportSelectionAfterGesture(
        _ window: NiriWindow, in workspaceId: WorkspaceDescriptor.ID, orientation: Monitor.Orientation
    ) {
        guard let controller else { return }
        guard !controller.hasFrontmostOwnedWindow else { return }
        let pending = controller.workspaceManager.pendingFocusedToken
        if controller.workspaceManager.selectedManagedToken == window.token {
            guard let pending, pending != window.token else { return }
        } else if pending == window.token, controller.intentLedger.activeManagedRequest?.origin == .viewportGesture {
            return
        }
        let animatesViewport = controller.workspaceManager.animationDriver.hasMotion(in: workspaceId)
        controller.focusWindow(
            window.token,
            origin: .viewportGesture,
            raisesWindow: !animatesViewport,
            defersRetryRaise: animatesViewport,
            gestureLandingOrientation: animatesViewport ? orientation : nil
        )
    }

    func rememberViewportFocusAnchor(
        _ window: NiriWindow,
        engine: NiriLayoutEngine,
        wsId: WorkspaceDescriptor.ID
    ) {
        guard let controller else { return }
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: wsId,
                viewportState: nil,
                rememberedFocusToken: window.token,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
        controller.workspaceManager.withEngineMutationScope {
            engine.updateFocusTimestamp(for: window.id, in: wsId)
        }
    }
}

extension MouseEventHandler {
    func supportsColumnScroll(_: LayoutType, in controller: WMController) -> Bool {
        controller.niriEngine != nil
    }

    func workspaceSwipeAxis(for workspace: WorkspaceDescriptor, on monitor: Monitor) -> WorkspaceSwipeAxis? {
        guard let controller, let config = trackpadGestureConfig else { return nil }
        let layoutType = controller.settings.workspaces.layoutType(for: workspace.name)
        let columnScrollAxis = supportsColumnScroll(layoutType, in: controller)
            ? gestureColumnScrollAxis(workspaceId: workspace.id, monitor: monitor, supportsColumnScroll: true)
            : nil
        return TrackpadGestureIntent.effectiveWorkspaceSwipeAxis(config, columnScrollAxis: columnScrollAxis)
    }

    func gestureColumnScrollAxis(
        workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        supportsColumnScroll: Bool
    ) -> WorkspaceSwipeAxis {
        guard let engine = controller?.niriEngine, supportsColumnScroll else { return .horizontal }
        return resolvedNiriOrientation(engine: engine, workspaceId: workspaceId, monitor: monitor) == .horizontal
            ? .horizontal
            : .vertical
    }

    func windowGestureTarget(
        at location: CGPoint,
        wsId: WorkspaceDescriptor.ID,
        layoutType _: LayoutType
    ) -> WindowToken? {
        guard let controller else { return nil }
        return controller.niriEngine?.hitTestTiled(point: location, in: wsId)?.token
    }

    func beginGestureWindowInteraction(
        _ mode: TrackpadGestureMode,
        lockedContext: MouseInputState.LockedGestureContext
    ) -> Bool {
        guard let controller,
              let token = lockedContext.windowGestureTarget
        else { return false }
        let wsId = lockedContext.workspaceId
        let location = lockedContext.startLocation
        let began: Bool
        switch mode {
        case .windowMove:
            guard let engine = controller.niriEngine, let window = engine.findNode(for: token, in: wsId) else {
                return false
            }
            began = beginNiriGestureMove(window: window, engine: engine, wsId: wsId, at: location)
        case .windowResize:
            guard let engine = controller.niriEngine, let window = engine.findNode(for: token, in: wsId) else {
                return false
            }
            began = beginNiriResize(window: window, engine: engine, wsId: wsId, at: location, source: .trackpadGesture)
        case .overview,
             .columnScroll,
             .workspaceSwitch:
            return false
        }
        guard began else {
            return false
        }
        controller.hotkeys.onWindowGestureEscape = { [weak self] in
            self?.abortActiveGestureIfNeeded()
        }
        return true
    }

    func gestureWindowLocation(for lockedContext: MouseInputState.LockedGestureContext) -> CGPoint {
        guard let controller, let monitor = controller.workspaceManager.monitor(byId: lockedContext.monitorId) else {
            return lockedContext.startLocation
        }
        let isMove = state.activeGestureMode == .windowMove
        let gestures = controller.settings.gestures
        return gestureWindowLocation(
            for: lockedContext,
            in: monitor.frame,
            speed: isMove ? gestures.windowMoveSensitivity : gestures.windowResizeSensitivity,
            clamp: isMove
        )
    }

    func gestureWindowLocation(
        for lockedContext: MouseInputState.LockedGestureContext,
        in monitorFrame: CGRect,
        speed: Double,
        clamp: Bool
    ) -> CGPoint {
        TrackpadGestureIntent.windowGestureLocation(
            start: lockedContext.startLocation,
            startTouch: CGPoint(x: state.gestureStartX, y: state.gestureStartY),
            currentTouch: CGPoint(x: state.gestureLastAverageX, y: state.gestureLastAverageY),
            monitorFrame: monitorFrame,
            sensitivity: CGFloat(speed),
            clampToMonitor: clamp
        )
    }

    func commitGestureWindowInteraction(lockedContext: MouseInputState.LockedGestureContext) {
        guard state.gestureOwnsWindowInteraction else { return }
        let location = gestureWindowLocation(for: lockedContext)
        if state.isMoving {
            completeActiveMove(at: location)
        } else if state.isResizing {
            completeActiveResize()
        }
    }

    func rollBackGestureResize() {
        guard let controller, let engine = controller.niriEngine, let resize = engine.interactiveResize else { return }
        controller.workspaceManager.withEngineMutationScope(in: resize.workspaceId, source: .mouse) {
            if let offset = engine.rollBackInteractiveResize() {
                controller.workspaceManager
                    .withNiriViewportState(for: resize.workspaceId) { $0.jumpOffset(to: offset) }
            }
        }
        if controller.hasStartedServices {
            controller.layoutRefreshController.requestImmediateRelayout(reason: .interactiveGesture)
        }
    }

    func cancelGestureWindowInteraction() {
        guard state.gestureOwnsWindowInteraction else { return }
        cancelActiveMouseInteraction()
    }
}
