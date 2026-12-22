// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

extension NiriLayoutHandler {
    func resolvedOrientation(
        for workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        engine: NiriLayoutEngine
    ) -> Monitor.Orientation {
        controller?.settings.monitors.effectiveOrientation(for: monitor)
            ?? engine.monitorForWorkspace(workspaceId)?.orientation
            ?? monitor.autoOrientation
    }

    func startScrollAnimationIfNeeded(
        for workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        engine: NiriLayoutEngine
    ) {
        guard let controller else { return }
        guard hasPendingNiriAnimationWork(
            state: state,
            driver: controller.workspaceManager.animationDriver,
            engine: engine,
            workspaceId: workspaceId
        ) else {
            return
        }
        controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
    }

    func registerScrollAnimation(_ workspaceId: WorkspaceDescriptor.ID, on displayId: CGDirectDisplayID) -> Bool {
        if scrollAnimationByDisplay[displayId] == workspaceId {
            return false
        }
        if let displacedWorkspaceId = scrollAnimationByDisplay[displayId] {
            cancelAnimationMotion(for: displacedWorkspaceId, gestureDisposition: .settleLiveOffset)
        }
        scrollAnimationByDisplay[displayId] = workspaceId
        return true
    }

    func hasScrollAnimation(for workspaceId: WorkspaceDescriptor.ID) -> Bool {
        scrollAnimationByDisplay.values.contains(workspaceId)
    }

    private func gestureOwnsLayout(in wsId: WorkspaceDescriptor.ID, engine: NiriLayoutEngine) -> Bool {
        engine.liveColumnMove == nil
            && !engine.hasAnyWindowAnimationsRunning(in: wsId)
            && !engine.hasAnyColumnAnimationsRunning(in: wsId)
    }

    func applyTrackpadMovement(
        in wsId: WorkspaceDescriptor.ID, engine: NiriLayoutEngine, monitor: Monitor
    ) -> Bool {
        guard scrollAnimationByDisplay[monitor.displayId] == wsId, let controller,
              gestureOwnsLayout(in: wsId, engine: engine)
        else { return false }
        var applied = false
        SkyLight.shared.withTransactionScope {
            applied = applyFramesOnDemand(
                wsId: wsId, state: controller.workspaceManager.niriViewportState(for: wsId),
                engine: engine, monitor: monitor, animationTime: CACurrentMediaTime(), edgeTuck: .settledOnly
            )
        }
        return applied
    }

    enum ScrollTickEffect {
        case reconcileSurfaces
        case trackpadAlreadyApplied
    }

    @discardableResult
    func tickScrollAnimation(targetTime: CFTimeInterval, displayId: CGDirectDisplayID) -> ScrollTickEffect {
        guard let wsId = scrollAnimationByDisplay[displayId] else { return .reconcileSurfaces }
        guard let controller else {
            scrollAnimationByDisplay.removeValue(forKey: displayId)
            return .reconcileSurfaces
        }
        guard let target = scrollAnimationTarget(workspaceId: wsId, displayId: displayId, controller: controller)
        else { return .reconcileSurfaces }
        let engine = target.engine

        let driver = controller.workspaceManager.animationDriver
        var trackpad: AnimationDriver.TrackpadLayout?
        let viewportTick = driver.tickResult(in: wsId, at: targetTime, trackpad: &trackpad)
        let alreadyApplied = trackpad?.needsLayout == false && gestureOwnsLayout(in: wsId, engine: engine)
        let windowAxes = engine.advanceWindowAnimations(in: wsId, at: targetTime)
        let columnAnimationsRunning = engine.tickAllColumnAnimations(in: wsId, at: targetTime)
        applyExpiredViewportGesture(viewportTick, workspaceId: wsId, controller: controller)
        controller.mouseEventHandler.handleLiveEdgeScrollTick(in: wsId, at: targetTime)
        if alreadyApplied, viewportTick.isRunning, windowAxes.isEmpty, !columnAnimationsRunning {
            return .trackpadAlreadyApplied
        }
        let viewportMotionRunning = viewportTick.isRunning
            || driver.hasEdgeScroll(in: wsId)
        let state = controller.workspaceManager.niriViewportState(for: wsId)
        let animationsOngoing = viewportMotionRunning
            || !windowAxes.isEmpty
            || columnAnimationsRunning

        guard applyFramesOnDemand(
            wsId: wsId,
            state: state,
            engine: engine,
            monitor: target.monitor,
            animationTime: targetTime,
            settlesAnimation: !animationsOngoing,
            edgeTuck: !viewportMotionRunning && !state.hasPendingOffsetAnimation && !columnAnimationsRunning
                ? .windowAnimations(windowAxes) : .settledOnly
        ) else {
            if let trackpad { driver.deferTrackpadLayout(in: wsId, sessionID: trackpad.sessionID) }
            controller.layoutRefreshController.requestRelayout(
                reason: .staleLayoutPlan,
                affectedWorkspaceIds: [wsId]
            )
            return .reconcileSurfaces
        }

        if !animationsOngoing {
            finishScrollAnimation(in: wsId, on: displayId, controller: controller)
        }
        return .reconcileSurfaces
    }

    private func finishScrollAnimation(
        in wsId: WorkspaceDescriptor.ID,
        on displayId: CGDirectDisplayID,
        controller: WMController
    ) {
        controller.surfaceReconciler.noteRestackOccurred()
        controller.finishNiriFocusWarp(in: wsId)
        controller.layoutRefreshController.hideInactiveWorkspaces(
            activeWorkspaceIds: activeWorkspaceIds(controller: controller)
        )
        controller.layoutRefreshController.stopScrollAnimation(for: displayId)
        controller.mouseEventHandler.handleNiriAnimationsSettled(in: wsId)
    }

    private func activeWorkspaceIds(controller: WMController) -> Set<WorkspaceDescriptor.ID> {
        var activeIds = Set<WorkspaceDescriptor.ID>()
        for monitor in controller.workspaceManager.monitors {
            if let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id) {
                activeIds.insert(workspace.id)
            }
        }
        return activeIds
    }

    @discardableResult
    func applyFramesOnDemand(
        wsId: WorkspaceDescriptor.ID,
        state: ViewportState,
        engine: NiriLayoutEngine,
        monitor: Monitor,
        animationTime: TimeInterval? = nil,
        settlesAnimation: Bool = false,
        animsMs: Double = 0,
        edgeTuck: NiriEdgeTuck? = nil,
        isInteractiveMove: Bool = false,
        requiringSettledFrameFor carried: WindowToken? = nil
    ) -> Bool {
        guard let controller,
              let activeWorkspaceId = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id
        else {
            return false
        }

        guard let snapshot = makeWorkspaceSnapshot(
            workspaceId: wsId,
            monitor: monitor,
            options: SnapshotOptions(
                viewportState: state,
                useScrollAnimationPath: true,
                removalSeed: nil,
                isActiveWorkspace: activeWorkspaceId == wsId
            )
        ) else {
            return false
        }

        let plan = buildOnDemandLayoutPlan(
            snapshot: snapshot, engine: engine, monitor: monitor,
            animationTime: animationTime, settlesAnimation: settlesAnimation,
            edgeTuck: edgeTuck, isInteractiveMove: isInteractiveMove
        )

        let applied = controller.layoutRefreshController.executeLayoutPlan(plan)
        guard applied, let carried else { return applied }
        return LayoutDiffExecutor.isFrameOnly(plan.diff) && plan.diff.frameChanges.contains { $0.token == carried }
    }

    func onDemandIsIdle(_ snapshot: NiriWorkspaceSnapshot, engine: NiriLayoutEngine) -> Bool {
        guard let controller else { return false }
        return !hasPendingNiriAnimationWork(
            state: snapshot.viewportState, driver: controller.workspaceManager.animationDriver,
            engine: engine, workspaceId: snapshot.workspaceId
        )
    }

    func onDemandTuck(
        snapshot: NiriWorkspaceSnapshot, engine: NiriLayoutEngine, time: TimeInterval?
    ) -> NiriEdgeTuck {
        guard time != nil,
              !snapshot.viewportState.hasPendingOffsetAnimation,
              controller?.workspaceManager.animationDriver.hasMotion(in: snapshot.workspaceId) == false,
              !engine.hasAnyColumnAnimationsRunning(in: snapshot.workspaceId)
        else { return .settledOnly }
        return .windowAnimations(engine.windowAnimationAxes(in: snapshot.workspaceId))
    }

    private struct ScrollTickSpans {
        let anims: Double
        let snapshot: Double
        let build: Double
        let commit: Double
    }

    private func recordScrollTickBreakdown(
        plan: WorkspaceLayoutPlan,
        monitor: Monitor,
        windowCount: Int,
        spans: ScrollTickSpans
    ) {
        var show = 0
        var hide = 0
        for change in plan.diff.visibilityChanges {
            switch change {
            case .show: show += 1
            case .hide: hide += 1
            }
        }
    }

    func cancelActiveAnimations(for workspaceId: WorkspaceDescriptor.ID, finishFocusWarp: Bool = true) {
        guard let controller else { return }

        if !finishFocusWarp, controller.deferredNiriFocusWarp?.workspaceId == workspaceId {
            controller.deferredNiriFocusWarp = nil
        }
        let hadScrollAnimation = scrollAnimationByDisplay.values.contains(workspaceId)
        let hadMotion = cancelAnimationMotion(for: workspaceId, gestureDisposition: .settleLiveOffset)
        for (displayId, wsId) in scrollAnimationByDisplay where wsId == workspaceId {
            controller.layoutRefreshController.stopScrollAnimation(for: displayId)
        }

        guard hadScrollAnimation || hadMotion else { return }
        let applied = if let engine = controller.niriEngine,
                         let monitor = controller.workspaceManager.monitor(for: workspaceId),
                         controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == workspaceId
        {
            applyFramesOnDemand(
                wsId: workspaceId,
                state: controller.workspaceManager.niriViewportState(for: workspaceId),
                engine: engine,
                monitor: monitor
            )
        } else {
            false
        }
        guard controller.deferredNiriFocusWarp?.workspaceId == workspaceId else { return }
        if applied {
            controller.retryDeferredNiriFocusWarp()
        } else {
            controller.deferredNiriFocusWarp = nil
        }
    }

    @discardableResult
    func cancelAnimationMotion(
        for workspaceId: WorkspaceDescriptor.ID,
        gestureDisposition: MouseEventHandler.ViewportGestureTerminationDisposition = .settleLiveOffset
    ) -> Bool {
        guard let controller else { return false }
        let driver = controller.workspaceManager.animationDriver
        let engine = controller.niriEngine
        let hadViewportMotion = driver.hasMotion(in: workspaceId)
        terminateViewportGesture(for: workspaceId, disposition: gestureDisposition)
        driver.removeMotions(for: [workspaceId])
        let hadEngineAnimations = engine?.cancelAnimations(in: workspaceId) == true
        controller.mouseEventHandler.finishInterruptedLiveStackDrop(in: workspaceId)
        return hadViewportMotion || hadEngineAnimations
    }

    @discardableResult
    func terminateViewportGesture(
        for workspaceId: WorkspaceDescriptor.ID,
        disposition: MouseEventHandler.ViewportGestureTerminationDisposition
    ) -> Bool {
        guard let controller else { return false }
        let driver = controller.workspaceManager.animationDriver
        guard let sessionID = driver.gestureSessionID(in: workspaceId) else { return false }
        let terminated = controller.mouseEventHandler.terminateViewportGesture(
            in: workspaceId,
            sessionID: sessionID,
            disposition: disposition
        )
        if driver.gestureSessionID(in: workspaceId) == sessionID {
            driver.removeMotions(for: [workspaceId])
        }
        return terminated
    }

    private func scrollAnimationTarget(
        workspaceId wsId: WorkspaceDescriptor.ID,
        displayId: CGDirectDisplayID,
        controller: WMController
    ) -> (engine: NiriLayoutEngine, monitor: Monitor)? {
        guard let engine = controller.niriEngine else {
            cancelAnimationMotion(for: wsId)
            controller.layoutRefreshController.stopScrollAnimation(for: displayId)
            return nil
        }

        guard let monitor = controller.workspaceManager.monitors.first(where: { $0.displayId == displayId }) else {
            cancelAnimationMotion(for: wsId, gestureDisposition: .settleLiveOffset)
            controller.layoutRefreshController.stopScrollAnimation(for: displayId)
            return nil
        }

        guard controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == wsId else {
            cancelAnimationMotion(for: wsId, gestureDisposition: .settleLiveOffset)
            controller.layoutRefreshController.stopScrollAnimation(for: displayId)
            controller.layoutRefreshController.hideInactiveWorkspaces(
                activeWorkspaceIds: activeWorkspaceIds(controller: controller)
            )
            return nil
        }

        return (engine, monitor)
    }

    private func applyExpiredViewportGesture(
        _ viewportTick: AnimationDriver.TickResult,
        workspaceId wsId: WorkspaceDescriptor.ID,
        controller: WMController
    ) {
        if case let .expiredGesture(relativeOffset, sessionID) = viewportTick {
            controller.workspaceManager.withNiriViewportState(for: wsId) { state in
                state.jumpOffset(to: state.viewOffset + CGFloat(relativeOffset))
                state.fullscreenViewportRestore = nil
                state.activatePrevColumnOnRemoval = nil
            }
            controller.mouseEventHandler.handleExpiredViewportGesture(
                in: wsId,
                sessionID: sessionID
            )
        }
    }
}

extension NiriLayoutHandler {
    func consumeOrExpelWindow(direction: Direction) -> Bool {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return false }
        return commitNormalStructuralMutation(consumeOrExpelWindow(handle: handle, direction: direction))
    }

    func consumeOrExpelWindow(
        handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        guard direction == .left || direction == .right else { return .unchanged }
        return performStructuralMutation(handle: handle) { ctx, state in
            let movement: Direction = ctx.orientation == .horizontal ? direction : (direction == .left ? .down : .up)
            return performWindowMove(in: ctx, direction: movement, state: &state, explicitTransfer: true)
        }
    }

    func consumeWindowIntoColumn() -> Bool {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return false }
        return commitNormalStructuralMutation(consumeWindowIntoColumn(containing: handle))
    }

    func consumeWindowIntoColumn(containing handle: WindowHandle) -> StructuralMutationOutcome {
        performStructuralMutation(handle: handle) { ctx, state in
            guard let column = ctx.engine.findColumn(containing: ctx.windowNode, in: ctx.wsId) else {
                return nil
            }
            let projectedColumns = ctx.engine.projectedColumns(in: ctx.wsId)
            guard let projectedIndex = projectedColumns.firstIndex(where: { $0.column === column }),
                  projectedColumns.indices.contains(projectedIndex + 1),
                  let movedToken = projectedColumns[projectedIndex + 1].windows.last?.token
            else { return nil }
            let oldFrames = ctx.captureTransferFrames()
            switch ctx.engine.consumeWindowIntoColumn(
                focusedColumn: column,
                context: .init(
                    workspaceId: ctx.wsId,
                    motion: ctx.motion,
                    workingFrame: ctx.workingFrame,
                    gaps: ctx.gaps,
                    orientation: ctx.orientation
                ),
                state: &state
            ) {
            case .changed:
                ctx.prepareTransferAnimation(state: state, oldFrames: oldFrames)
                return NiriStructuralMutation(operation: .windowConsumedOrExpelled(token: movedToken))
            case let .lacksRoom(neighbor):
                return swapColumn(withColumnAt: neighbor, in: ctx, state: &state)
            case .unchanged:
                return nil
            }
        }
    }

    func swapColumn(
        withColumnAt neighbor: Int,
        in ctx: NiriOperationContext,
        state: inout ViewportState
    ) -> NiriStructuralMutation? {
        guard let column = ctx.engine.findColumn(containing: ctx.windowNode, in: ctx.wsId) else { return nil }
        let swapped = ctx.engine.swapColumn(
            column,
            withColumnAt: neighbor,
            context: ctx.interactionContext(motion: ctx.motion),
            state: &state
        )
        guard swapped else { return nil }
        return NiriStructuralMutation(operation: .columnMoved)
    }

    func expelWindowFromColumn() -> Bool {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return false }
        return commitNormalStructuralMutation(expelWindowFromColumn(containing: handle))
    }

    func expelWindowFromColumn(containing handle: WindowHandle) -> StructuralMutationOutcome {
        performStructuralMutation(handle: handle) { ctx, state in
            guard let column = ctx.engine.findColumn(containing: ctx.windowNode, in: ctx.wsId) else {
                return nil
            }
            let visible = ctx.engine.projectedWindows(in: column, workspaceId: ctx.wsId)
            guard visible.count > 1, let movedToken = visible.first?.token else { return nil }
            let oldFrames = ctx.captureTransferFrames()
            guard ctx.engine.expelWindowFromColumn(
                focusedColumn: column, context: ctx.interactionContext(motion: ctx.motion), state: &state
            ) else { return nil }
            ctx.prepareTransferAnimation(state: state, oldFrames: oldFrames)
            return NiriStructuralMutation(
                operation: .windowConsumedOrExpelled(token: movedToken)
            )
        }
    }

    func moveColumn(direction: Direction) {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return }
        commitNormalStructuralMutation(moveColumn(containing: handle, direction: direction))
    }

    func moveColumn(
        containing handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        moveColumn(containing: handle, target: .direction(direction))
    }

    func moveColumnToFirst() {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return }
        commitNormalStructuralMutation(moveColumnToFirst(containing: handle))
    }

    func moveColumnToFirst(containing handle: WindowHandle) -> StructuralMutationOutcome {
        moveColumn(containing: handle, target: .first)
    }

    func moveColumnToLast() {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return }
        commitNormalStructuralMutation(moveColumnToLast(containing: handle))
    }

    func moveColumnToLast(containing handle: WindowHandle) -> StructuralMutationOutcome {
        moveColumn(containing: handle, target: .last)
    }

    func moveColumn(toOneBasedIndex index: Int) {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return }
        commitNormalStructuralMutation(moveColumn(containing: handle, toOneBasedIndex: index))
    }

    func moveColumnToIndex(_ index: Int) {
        moveColumn(toOneBasedIndex: index)
    }

    func moveColumn(
        containing handle: WindowHandle,
        toOneBasedIndex index: Int
    ) -> StructuralMutationOutcome {
        moveColumn(containing: handle, target: .index(index))
    }

    func moveColumn(
        containing handle: WindowHandle,
        target: NiriColumnMoveTarget,
        preservingViewport: Bool = false
    ) -> StructuralMutationOutcome {
        performStructuralMutation(handle: handle, preservesViewport: preservingViewport) { ctx, state in
            guard let column = ctx.engine.findColumn(containing: ctx.windowNode, in: ctx.wsId) else { return nil }
            let oldFrames = ctx.engine.captureWindowFrames(in: ctx.wsId)
            guard ctx.engine.moveColumn(
                column,
                target: target,
                context: ctx.interactionContext(motion: ctx.motion),
                state: &state,
                preservingViewport: preservingViewport
            ) else { return nil }
            ctx.prepareCapturedAnimation(oldFrames: oldFrames)
            return NiriStructuralMutation(operation: .columnMoved)
        }
    }

    func moveOverviewColumn(
        containing handle: WindowHandle,
        target: NiriColumnMoveTarget
    ) -> StructuralMutationOutcome {
        guard let controller, let engine = controller.niriEngine,
              let workspaceId = controller.workspaceManager.workspace(for: handle.id),
              let node = engine.findNode(for: handle, in: workspaceId),
              let column = engine.column(of: node),
              let columnIndex = engine.columnIndex(of: column, in: workspaceId)
        else { return .unchanged }

        let activeIndex = controller.workspaceManager.niriViewportState(for: workspaceId).activeColumnIndex
        let movesBackgroundColumn = activeIndex != columnIndex
        return moveColumn(
            containing: handle, target: target,
            preservingViewport: movesBackgroundColumn || preservedOverviewViewports.contains(workspaceId)
        )
    }

    func moveColumnPreservingFocus(
        containing handle: WindowHandle,
        target: NiriColumnMoveTarget
    ) -> Bool {
        var moved = false
        withNiriWindowContext(.window(handle)) { engine, windowNode, context, state in
            guard let column = engine.findColumn(containing: windowNode, in: context.workspaceId) else { return }
            moved = moveColumnPreservingFocus(column, target: target, engine: engine, context: context, state: &state)
        }
        return moved
    }

    func placeWindowInOwnColumn(containing handle: WindowHandle, at slot: Int) -> Bool {
        guard let controller,
              let workspaceId = controller.workspaceManager.entry(for: handle.id)?.workspaceId,
              let engine = controller.niriEngine,
              let windowNode = engine.findNode(for: handle, in: workspaceId),
              let ctx = operationContext(
                  controller: controller, engine: engine, workspaceId: workspaceId, windowNode: windowNode
              )
        else { return false }
        return controller.workspaceManager.withNiriViewportState(for: workspaceId) { state in
            _ = engine.reconcileProjectedSelection(state: &state, in: workspaceId)
            guard let column = engine.findColumn(containing: windowNode, in: workspaceId) else { return false }
            let context = ctx.interactionContext(motion: ctx.motion)
            guard column.windowNodes.count > 1 else {
                return moveColumnPreservingFocus(
                    column, target: .index(slot), engine: engine, context: context, state: &state
                )
            }
            let oldFrames = ctx.captureTransferFrames()
            guard engine.expelWindow(windowNode, toProjectedPosition: slot - 1, context: context, state: &state)
            else { return false }
            ctx.prepareTransferAnimation(state: state, oldFrames: oldFrames)
            recordLayoutOperation(.windowConsumedOrExpelled(token: handle.id), in: workspaceId)
            requestLayoutCommandRelayout(in: workspaceId)
            startScrollAnimationIfNeeded(for: workspaceId, state: state, engine: engine)
            return true
        }
    }

    private func moveColumnPreservingFocus(
        _ column: NiriContainer,
        target: NiriColumnMoveTarget,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        let workspaceId = context.workspaceId
        let focusedColumn = state.selectedNodeId
            .flatMap { engine.findNode(by: $0, in: workspaceId) }
            .flatMap(engine.column(of:))
        let oldFrames = engine.captureWindowFrames(in: workspaceId)
        let didMove = if let focusedColumn {
            engine.moveColumnPreservingFocus(
                column,
                target: target,
                focused: focusedColumn,
                context: context,
                state: &state
            )
        } else {
            engine.moveColumn(column, target: target, context: context, state: &state)
        }
        guard didMove else { return false }
        _ = engine.triggerMoveAnimations(
            in: workspaceId,
            oldFrames: oldFrames,
            newFrames: engine.captureWindowFrames(in: workspaceId),
            motion: context.motion
        )
        recordLayoutOperation(.columnMoved, in: workspaceId)
        requestLayoutCommandRelayout(in: workspaceId)
        startScrollAnimationIfNeeded(for: workspaceId, state: state, engine: engine)
        return true
    }

    @discardableResult
    func toggleColumnTabbed(target: WindowTarget) -> Bool {
        guard let controller else { return false }
        var toggled = false
        withNiriWindowContext(target) { engine, windowNode, context, _ in
            let workspaceId = context.workspaceId
            guard let column = engine.column(of: windowNode) else { return }
            let previousPlaces = context.motion.animationsEnabled
                ? engine.liveWindowPlaces(in: [column], context: context) : [:]
            let shownTab = context.motion.animationsEnabled && column.isTabbed
                ? engine.projectedActiveWindow(in: column, workspaceId: workspaceId)
                : nil
            guard engine.toggleColumnTabbed(
                column,
                in: workspaceId,
                motion: context.motion,
                orientation: context.orientation,
                animateWindowMovement: false
            ) else { return }
            if context.motion.animationsEnabled {
                engine.animateDisplayChange(of: column, from: previousPlaces, onlyMoving: shownTab, context: context)
            }
            recordLayoutOperation(.displayModeChanged, in: workspaceId)
            controller.layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: [workspaceId])
            if engine.hasAnyWindowAnimationsRunning(in: workspaceId) {
                controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
            }
            toggled = true
        }
        return toggled
    }
}

extension NiriLayoutHandler {
    func columnSummary(
        for workspaceId: WorkspaceDescriptor.ID, usesLiveBackingScale: Bool = true
    ) -> NiriColumnSummary? {
        guard let controller,
              let engine = controller.niriEngine
        else { return nil }
        let geometry = controller.workspaceManager.monitor(for: workspaceId).map { monitor in
            controller.columnSizingGeometry(on: monitor, usesLiveBackingScale: usesLiveBackingScale)
        }
        return engine.columnSummary(
            in: workspaceId,
            state: controller.workspaceManager.niriViewportState(for: workspaceId),
            geometry: geometry
        )
    }
}

extension WMController {
    func columnSizingGeometry(on monitor: Monitor, usesLiveBackingScale: Bool = true) -> NiriSizingGeometry {
        let scale = usesLiveBackingScale ? backingScaleFactor(for: monitor)
            : layoutRefreshController.layoutState.backingScaleByDisplay?[monitor.displayId]
            ?? monitor.backingScale
        let interaction = niriInteractionGeometry(for: monitor, scale: scale)
        return NiriSizingGeometry(
            workingFrame: interaction.workingFrame,
            gaps: interaction.innerGap,
            orientation: settings.monitors.effectiveOrientation(for: monitor)
        )
    }
}

extension NiriLayoutHandler {
    func focusDownOrLeftInNiri() {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusDownOrLeft(
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusUpOrRightInNiri() {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusUpOrRight(
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusWindowInColumnInNiri(index: Int) {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusWindowInColumn(
                index,
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusWindowTopInNiri() {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusWindowTop(
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusWindowBottomInNiri() {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusWindowBottom(
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusWindowDownOrTopInNiri() {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusWindowDownOrTop(
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusWindowUpOrBottomInNiri() {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusWindowUpOrBottom(
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusWindowOrWorkspaceInNiri(direction: Direction) {
        guard direction == .down || direction == .up else { return }
        executeCombinedNavigation(onNoTarget: { [weak self] in
            self?.controller?.workspaceNavigationHandler.switchWorkspaceRelative(
                isNext: direction == .down,
                wrapAround: false
            )
        }, { engine, currentNode, context, state in
            engine.focusTarget(
                direction: direction,
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        })
    }

    func focusColumnFirstInNiri() {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusColumnFirst(
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusColumnLastInNiri() {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusColumnLast(
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    func focusColumnInNiri(index: Int) {
        executeCombinedNavigation { engine, currentNode, context, state in
            engine.focusColumn(
                index,
                currentSelection: currentNode,
                context: context,
                state: &state
            )
        }
    }

    private func executeCombinedNavigation(
        onNoTarget: (() -> Void)? = nil,
        _ navigationAction: (
            NiriLayoutEngine,
            NiriNode,
            NiriInteractionContext,
            inout ViewportState
        )
            -> NiriNode?
    ) {
        guard let controller else { return }
        guard let engine = controller.niriEngine else { return }
        guard let wsId = controller.activeWorkspace()?.id else { return }
        guard let monitor = controller.workspaceManager.monitor(for: wsId) else { return }

        var state = controller.workspaceManager.niriViewportState(for: wsId)
        guard let currentNode = navigationSelection(engine: engine, workspaceId: wsId, state: &state) else {
            onNoTarget?()
            return
        }

        let gap = controller.innerGap(for: monitor)
        let workingFrame = controller.niriWorkingFrame(for: monitor)
        let motion = controller.motionPolicy.snapshot()
        let orientation = controller.settings.monitors.effectiveOrientation(for: monitor)
        let context = NiriInteractionContext(
            workspaceId: wsId,
            motion: motion,
            workingFrame: workingFrame,
            gaps: gap,
            orientation: orientation
        )
        guard let newNode = controller.workspaceManager.withEngineMutationScope(label: "focus_navigation", {
            navigationAction(engine, currentNode, context, &state)
        }) else {
            onNoTarget?()
            return
        }
        controller.niriLayoutHandler.activateNode(
            newNode, in: wsId, state: &state,
            options: .init(
                activateWindow: false,
                ensureVisible: false,
                layoutRefresh: false,
                axFocus: false
            )
        )
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: wsId,
                viewportState: state,
                rememberedFocusToken: nil,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
        let isPrimaryNavigation = engine.column(of: currentNode) !== engine.column(of: newNode)
        focusSelectedWindowAndRequestRelayout(
            in: wsId, raisesWindow: !isPrimaryNavigation, defersRetryRaise: isPrimaryNavigation,
            queuesCoveredFocus: isPrimaryNavigation
        )
    }

    private func navigationSelection(
        engine: NiriLayoutEngine,
        workspaceId wsId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) -> NiriNode? {
        guard let controller else { return nil }
        if let currentId = state.selectedNodeId,
           let node = engine.findNode(by: currentId, in: wsId)
        {
            return node
        } else if let lastFocused = controller.workspaceManager.lastFocusedToken(in: wsId),
                  let node = engine.findNode(for: lastFocused, in: wsId)
        {
            state.selectedNodeId = node.id
            return node
        } else if let selectedId = engine.validateSelection(state.selectedNodeId, in: wsId),
                  let node = engine.findNode(by: selectedId, in: wsId)
        {
            state.selectedNodeId = selectedId
            return node
        } else {
            return nil
        }
    }
}

extension NiriLayoutHandler {
    func enableNiriLayout(
        centerFocusedColumn: CenterFocusedColumn = .never,
        alwaysCenterSingleColumn: Bool = false
    ) {
        guard let controller else { return }
        let engine = NiriLayoutEngine()
        engine.centerFocusedColumn = centerFocusedColumn
        engine.alwaysCenterSingleColumn = alwaysCenterSingleColumn
        engine.renderStyle.tabIndicatorWidth = controller.tabRailReservedWidth
        engine.animationClock = controller.animationClock
        controller.niriEngine = engine

        syncMonitorsToNiriEngine()

        controller.layoutRefreshController.requestRelayout(reason: .layoutConfigChanged)
    }

    func syncMonitorsToNiriEngine() {
        guard let controller, let engine = controller.niriEngine else { return }

        let currentMonitors = controller.workspaceManager.monitors
        var orientations: [Monitor.ID: Monitor.Orientation] = [:]
        orientations.reserveCapacity(currentMonitors.count)
        for monitor in currentMonitors {
            orientations[monitor.id] = .horizontal
        }
        let workspaceAssignments: [(workspaceId: WorkspaceDescriptor.ID, monitor: Monitor)] =
            controller.workspaceManager.workspaces.compactMap { workspace in
                guard let monitor = controller.workspaceManager.monitor(for: workspace.id) else { return nil }
                return (workspaceId: workspace.id, monitor: monitor)
            }
        controller.workspaceManager.withEngineMutationScope {
            engine.updateMonitors(currentMonitors, orientations: orientations)
        }
        refreshResolvedMonitorSettings()
        controller.workspaceManager.withEngineMutationScope {
            engine.syncWorkspaceAssignments(workspaceAssignments, orientations: orientations)
        }
    }

    func refreshResolvedMonitorSettings(rebalanceChangedSpans: Bool = false) {
        guard let controller, let engine = controller.niriEngine else { return }

        var changedSpanMonitors: [Monitor.ID] = []
        let keepsSizes = controller.settings.niri.keepSizesOnSettingsChange
        controller.workspaceManager.withEngineMutationScope {
            for monitor in controller.workspaceManager.monitors {
                let resolved = controller.settings.niri.resolved(for: monitor)
                let previous = engine.effectiveSettings(for: monitor.id)
                if rebalanceChangedSpans, previous.defaultContainerPrimarySpan != resolved.defaultContainerPrimarySpan {
                    changedSpanMonitors.append(monitor.id)
                }
                if keepsSizes,
                   previous.visibleContainerCount != resolved.visibleContainerCount
                   || previous.fitsVisibleContainerCount != resolved.fitsVisibleContainerCount
                {
                    engine.holdPrimarySpans(on: monitor.id)
                }
                _ = engine.ensureMonitor(
                    for: monitor.id,
                    monitor: monitor,
                    orientation: .horizontal
                )
                engine.updateMonitorSettings(resolved, for: monitor.id)
            }
        }
        for monitorId in changedSpanMonitors {
            balanceSizesAllWorkspaces(on: monitorId)
        }
    }

    func updateNiriConfig(
        visibleContainerCount: Int? = nil,
        infiniteLoop: Bool? = nil,
        centerFocusedColumn: CenterFocusedColumn? = nil,
        alwaysCenterSingleColumn: Bool? = nil,
        singleWindowFit: SingleWindowFit? = nil,
        edgeOverscroll: NiriEdgeOverscroll? = nil,
        containerPrimarySpanPresets: [Double]? = nil,
        defaultContainerPrimarySpan: Double?? = nil,
        shrinkToFit: Bool? = nil
    ) {
        guard let controller else { return }
        controller.workspaceManager.withEngineMutationScope {
            controller.niriEngine?.updateConfiguration(
                visibleContainerCount: visibleContainerCount,
                infiniteLoop: infiniteLoop,
                centerFocusedColumn: centerFocusedColumn,
                alwaysCenterSingleColumn: alwaysCenterSingleColumn,
                singleWindowFit: singleWindowFit,
                edgeOverscroll: edgeOverscroll,
                presetContainerPrimarySpans: containerPrimarySpanPresets?.map { .proportion($0) },
                defaultContainerPrimarySpan: defaultContainerPrimarySpan.map { $0.map { CGFloat($0) } },
                shrinkToFit: shrinkToFit
            )
        }
        refreshResolvedMonitorSettings(rebalanceChangedSpans: defaultContainerPrimarySpan != nil)
        controller.layoutRefreshController.requestRelayout(reason: .layoutConfigChanged)
    }

    func updateNiriStripPolicies(_ policies: NiriStripPolicies) {
        guard let controller else { return }
        controller.workspaceManager.withEngineMutationScope {
            controller.niriEngine?.policies = policies
        }
        refreshResolvedMonitorSettings(rebalanceChangedSpans: true)
        controller.layoutRefreshController.requestRelayout(reason: .layoutConfigChanged)
    }
}

extension NiriLayoutHandler {
    private struct ExclusionChange {
        let columns: [NiriContainer]
        let columnIds: [NodeId]
        let widths: [ProportionalSize]
        let previous: Set<WindowToken>
        let current: Set<WindowToken>

        var hiddenColumns: [Int] {
            columns.indices.filter { showed(columns[$0]) && !shows(columns[$0]) }
        }

        var shownColumns: [Int] {
            columns.indices.filter {
                !showed(columns[$0]) && shows(columns[$0]) && !columns[$0].windowNodes.isEmpty
            }
        }

        var changedStacks: [NiriContainer] {
            columns.filter { column in
                showed(column) && shows(column)
                    && column.windowNodes.contains { previous.contains($0.token) != current.contains($0.token) }
            }
        }

        private func showed(_ column: NiriContainer) -> Bool {
            column.shownWindow(excluding: previous) != nil
        }

        private func shows(_ column: NiriContainer) -> Bool {
            column.shownWindow(excluding: current) != nil
        }
    }

    func slideAroundExclusionChanges(
        from previousExclusions: Set<WindowToken>?,
        pass: NiriLayoutPass,
        state: inout ViewportState,
        snapshot: NiriWorkspaceSnapshot
    ) {
        let exclusions = snapshot.excludedTokens
        guard snapshot.hasCompletedInitialRefresh,
              snapshot.isActiveWorkspace,
              let previousExclusions,
              previousExclusions != exclusions
        else { return }
        let columns = pass.engine.columns(in: pass.wsId)
        let columnIds = columns.map(\.id)
        let liveColumnIds = Set(columnIds)
        viewsBeforeExclusion[pass.wsId] = viewsBeforeExclusion[pass.wsId]?.filter { liveColumnIds.contains($0.key) }
        let change = ExclusionChange(
            columns: columns,
            columnIds: columnIds,
            widths: columns.map(\.width),
            previous: previousExclusions,
            current: exclusions
        )
        let hidden = change.hiddenColumns
        let shown = change.shownColumns
        rememberStackFrames(of: change, in: pass.wsId)
        guard !hidden.isEmpty || !shown.isEmpty else { return }
        slideAroundHiddenColumns(hidden, change: change, pass: pass, state: &state)
        slideAroundShownColumns(shown, change: change, pass: pass, state: &state)
    }

    private func rememberStackFrames(of change: ExclusionChange, in workspaceId: WorkspaceDescriptor.ID) {
        let changedStacks = change.changedStacks
        guard !changedStacks.isEmpty else { return }
        var frames: [WindowToken: CGRect] = [:]
        for window in changedStacks.flatMap(\.windowNodes) where !change.previous.contains(window.token) {
            if let frame = window.frame {
                frames[window.token] = frame
            }
        }
        stackFramesBeforeExclusion[workspaceId] = frames
    }

    private func slideAroundHiddenColumns(
        _ hidden: [Int],
        change: ExclusionChange,
        pass: NiriLayoutPass,
        state: inout ViewportState
    ) {
        for index in hidden {
            viewsBeforeExclusion[pass.wsId, default: [:]][change.columns[index].id] = ExcludedColumnView(
                before: viewPosition(state, columns: change.columns, exclusions: change.previous, pass: pass),
                columnIds: change.columnIds,
                widths: change.widths
            )
            if index == state.activeColumnIndex {
                reanchorView(awayFrom: index, change: change, pass: pass, state: &state)
            }
            pass.engine.animateColumnsAroundRemoval(
                columns: change.columns,
                removedIdx: index,
                activeIdx: state.activeColumnIndex,
                offset: change.columns[index][keyPath: pass.primarySpanKeyPath] + pass.gap,
                context: pass.interactionContext
            )
        }
    }

    private func slideAroundShownColumns(
        _ shown: [Int],
        change: ExclusionChange,
        pass: NiriLayoutPass,
        state: inout ViewportState
    ) {
        var undoing: [(index: Int, before: CGFloat)] = []
        var opening: [Int] = []
        for index in shown {
            let remembered = viewsBeforeExclusion[pass.wsId]?.removeValue(forKey: change.columns[index].id)
            let undoes = remembered.map { view in
                view.columnIds == change.columnIds && view.widths == change.widths
            } == true
            if undoes, let before = remembered?.before {
                undoing.append((index, before))
            } else {
                opening.append(index)
            }
        }
        if let first = undoing.first {
            restoreView(to: first.before, returning: undoing.map(\.index), change: change, pass: pass, state: &state)
        }
        for index in opening {
            if index < state.activeColumnIndex {
                anchorView(at: index, change: change, pass: pass, state: &state)
            }
            slideAside(
                change.columns[(index + 1)...],
                by: change.columns[index][keyPath: pass.primarySpanKeyPath] + pass.gap,
                pass: pass
            )
        }
    }

    private func stripPositions(
        _ columns: [NiriContainer],
        exclusions: Set<WindowToken>,
        pass: NiriLayoutPass
    ) -> [CGFloat] {
        var positions: [CGFloat] = []
        positions.reserveCapacity(columns.count + 1)
        var total: CGFloat = 0
        for column in columns {
            positions.append(total)
            if column.shownWindow(excluding: exclusions) != nil {
                total += column[keyPath: pass.primarySpanKeyPath] + pass.gap
            }
        }
        positions.append(total)
        return positions
    }

    private func viewPosition(
        _ state: ViewportState,
        columns: [NiriContainer],
        exclusions: Set<WindowToken>,
        pass: NiriLayoutPass
    ) -> CGFloat {
        viewPosition(state, in: stripPositions(columns, exclusions: exclusions, pass: pass))
    }

    private func viewPosition(_ state: ViewportState, in positions: [CGFloat]) -> CGFloat {
        positions[min(max(state.activeColumnIndex, 0), positions.count - 1)] + state.viewOffset
    }

    private func restoreView(
        to before: CGFloat,
        returning returningIndices: [Int],
        change: ExclusionChange,
        pass: NiriLayoutPass,
        state: inout ViewportState
    ) {
        let positionsNow = stripPositions(change.columns, exclusions: change.previous, pass: pass)
        let viewNow = viewPosition(state, in: positionsNow)
        resolvePrimaryContainerSpansIfNeeded(pass: pass)
        guard let index = returningIndices.first else { return }
        let positionsThen = stripPositions(change.columns, exclusions: change.current, pass: pass)
        state.rebaseOffset(by: before - positionsThen[index] - state.viewOffset)
        state.activeColumnIndex = index
        if let window = change.columns[index].shownWindow(excluding: change.current) {
            state.selectedNodeId = window.id
        }
        for (other, column) in change.columns.enumerated() where !returningIndices.contains(other)
            && column.shownWindow(excluding: change.current) != nil
        {
            let shift = (positionsNow[other] - viewNow) - (positionsThen[other] - before)
            slide(column, from: shift, pass: pass)
        }
    }

    private func reanchorView(
        awayFrom index: Int,
        change: ExclusionChange,
        pass: NiriLayoutPass,
        state: inout ViewportState
    ) {
        let isShown: (Int) -> Bool = { candidate in
            change.columns[candidate].shownWindow(excluding: change.current) != nil
        }
        guard let anchor = (0 ..< index).reversed().first(where: isShown)
            ?? ((index + 1) ..< change.columns.count).first(where: isShown)
        else { return }
        let positions = stripPositions(change.columns, exclusions: change.previous, pass: pass)
        state.rebaseOffset(by: viewPosition(state, in: positions) - positions[anchor] - state.viewOffset)
        state.activeColumnIndex = anchor
    }

    private func anchorView(
        at index: Int,
        change: ExclusionChange,
        pass: NiriLayoutPass,
        state: inout ViewportState
    ) {
        let positions = stripPositions(change.columns, exclusions: change.current, pass: pass)
        state.rebaseOffset(by: positions[state.activeColumnIndex] - positions[index + 1])
        state.activeColumnIndex = index
        if let window = change.columns[index].shownWindow(excluding: change.current) {
            state.selectedNodeId = window.id
        }
    }

    private func slideAside(_ columns: ArraySlice<NiriContainer>, by offset: CGFloat, pass: NiriLayoutPass) {
        for column in columns {
            slide(column, from: -offset, pass: pass)
        }
    }

    private func slide(_ column: NiriContainer, from shift: CGFloat, pass: NiriLayoutPass) {
        guard abs(shift) > 0.5 else { return }
        pass.engine.animateReorderedColumn(column, displacement: shift, context: pass.interactionContext)
    }
}
