// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension NiriLayoutHandler {
    @discardableResult
    func moveWindow(direction: Direction) -> WindowMoveOutcome {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return .blocked }
        let outcome = moveWindow(handle: handle, direction: direction)
        return commitWindowMoveOutcome(outcome, handle: handle, direction: direction)
    }

    private func commitWindowMoveOutcome(
        _ outcome: StructuralMutationOutcome,
        handle: WindowHandle,
        direction: Direction
    ) -> WindowMoveOutcome {
        commitNormalStructuralMutation(outcome)
        let moveOutcome: WindowMoveOutcome = switch outcome {
        case .changed:
            .movedWithinWorkspace
        case .atWorkspaceEdge:
            .atWorkspaceEdge
        case .unchanged:
            .blocked
        }
        return moveOutcome
    }

    func moveWindow(handle: WindowHandle, direction: Direction) -> StructuralMutationOutcome {
        var edgeOutcome = WindowMoveOutcome.blocked
        let outcome = performStructuralMutation(handle: handle) { ctx, state in
            edgeOutcome = windowMoveOutcomeAtEdge(
                for: ctx.windowNode,
                direction: direction,
                engine: ctx.engine,
                in: ctx.wsId,
                orientation: ctx.orientation
            )
            return performWindowMove(in: ctx, direction: direction, state: &state)
        }

        if case .unchanged = outcome, edgeOutcome == .atWorkspaceEdge {
            return .atWorkspaceEdge
        }
        return outcome
    }

    func performWindowMove(
        in ctx: NiriOperationContext,
        direction: Direction,
        state: inout ViewportState,
        explicitTransfer: Bool = false
    ) -> NiriStructuralMutation? {
        let allowEdgeWrap = !explicitTransfer && !ctx.controller.settings.focus.moveCrossesMonitorAtEdge
        let stacksIntoColumn = explicitTransfer || ctx.controller.settings.niri.moveWindowStacksIntoColumn
        let movesAcrossContainers = direction.primaryStep(for: ctx.orientation) != nil
        if !stacksIntoColumn, movesAcrossContainers,
           let column = ctx.engine.findColumn(containing: ctx.windowNode, in: ctx.wsId),
           ctx.engine.projectedWindows(in: column, workspaceId: ctx.wsId).count == 1,
           !adjacentColumnIsTabbed(to: column, direction: direction, in: ctx)
        {
            guard ctx.engine.moveColumn(
                column,
                direction: direction,
                context: ctx.interactionContext(motion: ctx.motion),
                state: &state
            ) else {
                return nil
            }
            return NiriStructuralMutation(operation: .columnMoved)
        }
        let oldFrames = movesAcrossContainers
            ? ctx.captureTransferFrames()
            : ctx.engine.captureWindowFrames(in: ctx.wsId)
        var context = ctx.interactionContext(motion: ctx.motion)
        context.predictsVerticalTransfer = movesAcrossContainers && ctx.orientation == .vertical
        switch ctx.engine.moveWindow(
            ctx.windowNode,
            direction: direction,
            context: context,
            state: &state,
            allowEdgeWrap: allowEdgeWrap
        ) {
        case .changed:
            break
        case let .lacksRoom(neighbor):
            return swapColumn(withColumnAt: neighbor, in: ctx, state: &state)
        case .unchanged:
            return nil
        }

        let yContainmentFrame = ctx.orientation == .vertical ? ctx.monitor.frame : nil
        if !movesAcrossContainers {
            return NiriStructuralMutation(
                operation: .windowMovedInColumn(token: ctx.windowNode.token),
                stackSwap: (oldFrames, yContainmentFrame)
            )
        }

        ctx.prepareTransferAnimation(state: state, oldFrames: oldFrames)
        return NiriStructuralMutation(operation: .windowConsumedOrExpelled(token: ctx.windowNode.token))
    }

    private func adjacentColumnIsTabbed(
        to column: NiriContainer,
        direction: Direction,
        in ctx: NiriOperationContext
    ) -> Bool {
        guard let step = direction.primaryStep(for: ctx.orientation) else { return false }
        let columns = ctx.engine.projectedColumns(in: ctx.wsId)
        guard let index = columns.firstIndex(where: { $0.column === column }),
              columns.indices.contains(index + step)
        else { return false }
        return columns[index + step].column.isTabbed
    }

    @discardableResult
    func moveWindowWithinContainer(direction: Direction) -> WindowMoveOutcome {
        guard let handle = selectedWindowHandleInActiveWorkspace() else { return .blocked }
        return commitWindowMoveOutcome(
            moveWindowWithinContainer(handle: handle, direction: direction),
            handle: handle,
            direction: direction
        )
    }

    func moveWindowWithinContainer(
        handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        guard let step = direction.secondaryStep(for: .horizontal) else { return .unchanged }
        var edgeOutcome = WindowMoveOutcome.blocked
        let outcome = performStructuralMutation(handle: handle) { ctx, _ in
            edgeOutcome = windowMoveOutcomeAtEdge(
                for: ctx.windowNode,
                direction: direction,
                engine: ctx.engine,
                in: ctx.wsId,
                orientation: .horizontal
            )
            let oldFrames = ctx.engine.captureWindowFrames(in: ctx.wsId)
            guard ctx.engine.moveWindowWithinContainer(
                ctx.windowNode,
                step: step,
                in: ctx.wsId
            ) else {
                return nil
            }
            return NiriStructuralMutation(
                operation: .windowMovedInColumn(token: ctx.windowNode.token),
                stackSwap: (oldFrames, nil)
            )
        }

        if case .unchanged = outcome, edgeOutcome == .atWorkspaceEdge {
            return .atWorkspaceEdge
        }
        return outcome
    }

    func moveWindowOrToAdjacentWorkspace(
        direction: Direction,
        widening changeStart: inout NiriLayoutChangeStart?
    ) {
        guard direction == .down || direction == .up else { return }
        guard moveWindowWithinContainer(direction: direction) == .atWorkspaceEdge else { return }
        changeStart = coveringEveryNiriWorkspace(changeStart)
        controller?.workspaceNavigationHandler.moveWindowToAdjacentWorkspace(direction: direction)
    }

    func moveWindowOrToAdjacentWorkspace(
        handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        guard direction == .down || direction == .up else { return .unchanged }
        let outcome = moveWindowWithinContainer(handle: handle, direction: direction)
        guard case .atWorkspaceEdge = outcome else { return outcome }
        return controller?.workspaceNavigationHandler.moveWindowToAdjacentWorkspace(
            handle: handle,
            direction: direction
        ) ?? .unchanged
    }

    func consumeTransferredWindow(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        enteringFrom direction: Direction,
        anchorToken: WindowToken?
    ) {
        guard let controller, let engine = controller.niriEngine else { return }
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else { return }
        let context = transferredWindowContext(
            workspaceId: workspaceId,
            monitor: monitor,
            engine: engine,
            controller: controller
        )
        var targetState = controller.workspaceManager.niriViewportState(for: workspaceId)

        var consumed = false

        controller.workspaceManager.withEngineMutationScope(in: workspaceId, label: "drag_drop_move") {
            guard let movedNode = engine.findNode(for: token, in: workspaceId),
                  let column = engine.findColumn(containing: movedNode, in: workspaceId)
            else { return }

            movedNode.stopMoveAnimations()

            let anchorColumn = anchorToken
                .flatMap { engine.findNode(for: $0, in: workspaceId) }
                .flatMap { engine.findColumn(containing: $0, in: workspaceId) }

            if let anchorColumn, anchorColumn.id != column.id {
                consumed = engine.consumeWindow(
                    movedNode,
                    into: anchorColumn,
                    enteringFrom: direction,
                    context: context,
                    state: &targetState
                )
            }

            if !consumed {
                activateUnconsumedWindow(
                    movedNode, engine: engine,
                    context: context,
                    state: &targetState
                )
            }
        }

        targetState.cancelAnimation()

        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: targetState,
                rememberedFocusToken: token,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
    }

    private func activateUnconsumedWindow(
        _ movedNode: NiriWindow,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        engine.activateWindow(movedNode.id, in: context.workspaceId)
        state.selectedNodeId = movedNode.id
        engine.ensureSelectionVisible(
            node: movedNode,
            context: context,
            state: &state
        )
    }

    private func transferredWindowContext(
        workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> NiriInteractionContext {
        let workingFrame = controller.niriWorkingFrame(for: monitor)
        let gaps = controller.innerGap(for: monitor)
        let orientation = resolvedOrientation(
            for: workspaceId,
            monitor: monitor,
            engine: engine
        )
        return NiriInteractionContext(
            workspaceId: workspaceId, motion: .disabled, workingFrame: workingFrame,
            gaps: gaps, orientation: orientation
        )
    }
}

extension NiriLayoutHandler {
    func syncWindowsAndInstallConstraints(
        pass: NiriLayoutPass,
        selectedNodeId: NodeId?,
        preferredFocusToken: WindowToken?
    ) {
        if !pass.engine.hasInitialPlacement(in: pass.wsId) {
            let containerSizingStates = containerSizingStatesForMissingWindows(pass: pass)
            _ = pass.engine.syncWindows(
                pass.windowTokens,
                in: pass.wsId,
                selectedNodeId: selectedNodeId,
                focusedToken: preferredFocusToken,
                containerSizingStates: containerSizingStates,
                unpositionedPlacements: unpositionedPlacements(pass: pass)
            )
        } else {
            syncWindowsWithInitialPlacement(
                pass,
                selectedNodeId: selectedNodeId,
                preferredFocusToken: preferredFocusToken
            )
        }
        for window in pass.windows {
            pass.engine.updateWindowConstraints(
                for: window.token,
                constraints: window.constraints,
                packingHints: window.packingHints,
                in: pass.wsId,
                motion: controller?.motionPolicy.snapshot() ?? .enabled
            )
        }
    }

    private func containerSizingStatesForMissingWindows(
        pass: NiriLayoutPass
    ) -> [WindowToken: NiriContainerSizingState]? {
        guard let controller else { return nil }

        var states: [WindowToken: NiriContainerSizingState]?
        for token in pass.windowTokens where pass.engine.findNode(for: token, in: pass.wsId) == nil {
            guard let state = sizingStateForMissingWindow(token, pass: pass, controller: controller)
            else { continue }
            if states == nil {
                states = [:]
            }
            states?[token] = state
        }
        return states
    }

    private func syncWindowsWithInitialPlacement(
        _ pass: NiriLayoutPass, selectedNodeId: NodeId?, preferredFocusToken: WindowToken?
    ) {
        guard let controller else { return }
        let engine = pass.engine
        let workspace = pass.wsId
        let allowsInitialPlacement = engine.interactiveMove?.workspaceId != workspace
            && engine.interactiveResize?.workspaceId != workspace
            && !engine.isLiveColumnMoveActive(in: workspace)
            && !engine.isLiveStackDropPending(in: workspace)
            && !controller.workspaceManager.animationDriver.hasGesture(in: workspace)
            && controller.layoutRefreshController.workspaceSwipe.flights[pass.monitor.id] == nil
            && controller.workspaceManager.spaceTopology.isDisplayShowingFullscreenSpace(on: pass.monitor) != true
        engine.syncWindowsWithInitialPlacement(
            pass.windowTokens,
            target: NiriInsertionTarget(
                workspaceId: workspace,
                selectedNodeId: selectedNodeId,
                focusedToken: preferredFocusToken
            ),
            unpositionedPlacements: unpositionedPlacements(pass: pass),
            allowsInitialPlacement: allowsInitialPlacement
        ) { token in
            sizingStateForMissingWindow(token, pass: pass, controller: controller)
        }
    }

    private func sizingStateForMissingWindow(
        _ token: WindowToken, pass: NiriLayoutPass, controller: WMController
    ) -> NiriContainerSizingState? {
        if let kept = keptPrimarySpanSizingState(for: token, pass: pass) { return kept }
        if let detached = controller.workspaceManager.restoreIntent(for: token)?.detachedNiriContainerSizingState {
            return detached
        }
        if let initial = controller.workspaceManager.admissionHints(for: token)?.initialNiriContainerPrimarySpan {
            return pass.engine.initialContainerSizingState(for: CGFloat(initial))
        }
        return nil
    }

    private func keptPrimarySpanSizingState(
        for token: WindowToken,
        pass: NiriLayoutPass
    ) -> NiriContainerSizingState? {
        guard let controller else { return nil }
        return keptPrimarySpanSizingState(
            for: token, engine: pass.engine, in: pass.wsId,
            geometry: NiriSizingGeometry(workingFrame: pass.insetFrame, gaps: pass.gap, orientation: pass.orientation),
            controller: controller
        )
    }

    func keptPrimarySpanSizingState(
        for token: WindowToken,
        engine: NiriLayoutEngine,
        in workspaceId: WorkspaceDescriptor.ID,
        geometry: NiriSizingGeometry,
        controller: WMController
    ) -> NiriContainerSizingState? {
        guard controller.settings.niri.readsObservedWindowWidths else { return nil }
        let takesSavedSizing = controller.workspaceManager.restoreIntent(for: token)?
            .detachedNiriSizingIsSavedWidth == true
        let opening = engine.takeOpeningWindow(token)
        guard engine.keepsEnteringWindowWidth(
                  opening: opening,
                  hasRuleWidth: takesSavedSizing || controller.workspaceManager.admissionHints(for: token)?
                      .initialNiriContainerPrimarySpan != nil,
                  keepsExistingWidth: controller.settings.niri.keepExistingWindowWidth && !takesSavedSizing,
                  in: workspaceId
              ),
              let entry = controller.workspaceManager.entry(for: token),
              let frame = controller.axEventHandler.observedFrame(for: entry)
        else { return nil }
        return engine.keptContainerSizingState(
            primarySpan: geometry.orientation == .horizontal ? frame.width : frame.height,
            in: workspaceId,
            workingSpan: geometry.orientation == .horizontal ? geometry.workingFrame.width : geometry.workingFrame
                .height,
            gaps: geometry.gaps,
            orientation: geometry.orientation
        )
    }

    private func unpositionedPlacements(
        pass: NiriLayoutPass
    ) -> [WindowToken: PersistedNiriPlacement]? {
        guard let controller else { return nil }

        var placements: [WindowToken: PersistedNiriPlacement]?
        for token in pass.windowTokens where pass.engine.findNode(for: token, in: pass.wsId) == nil {
            guard let placement = controller.workspaceManager.restoreIntent(for: token)?.niriPlacement,
                  !placement.hasColumnPosition
            else { continue }
            if placements == nil {
                placements = [:]
            }
            placements?[token] = placement
        }
        return placements
    }

    func resolveSelection(
        pass: NiriLayoutPass,
        state: inout ViewportState,
        removal: RemovalContext,
        snapshot: NiriWorkspaceSnapshot
    ) -> (viewportNeedsRecalc: Bool, rememberedFocusToken: WindowToken?) {
        selectSurvivingWindow(pass: pass, state: &state, removal: removal, snapshot: snapshot)

        if let restore = state.fullscreenViewportRestore, restore.geometry != pass.interactionContext.sizingGeometry {
            state.fullscreenViewportRestore = nil
        }

        if let alignment = state.explicitAlignment,
           removal.removedColumn || !removal.removalResult.removedTokens.isEmpty
           || alignment == .edge && pass.engine.effectiveSettings(in: pass.wsId).centerFocusedColumn != .always
        {
            state.explicitAlignment = nil
        }

        let usesSingleWindowFit = pass.engine.singleWindowLayoutContext(
            in: pass.wsId,
            excluding: snapshot.excludedTokens
        ) != nil
        if usesSingleWindowFit,
           !state.preservesGestureOffset || removal.removedColumn
           || pass.engine.effectiveSettings(in: pass.wsId).edgeOverscroll == .disabled
        {
            if state.viewOffset != 0 || state.activeColumnIndex != 0 {
            }
            resetViewportForSingleWindowFit(state: &state)
        }

        let preservesOverviewViewport = !preservedOverviewViewports.isEmpty
            && preservedOverviewViewports.contains(pass.wsId)
            && removal.removalResult.removedTokens.isEmpty
        let viewportNeedsRecalc = preservesOverviewViewport
            || controller?.mouseEventHandler.holdsSelectionScroll(in: pass.wsId) == true
            ? removal.removalResult.viewportNeedsRecalc
            : reconcileSelectionVisibility(
                pass: pass, state: &state, removal: removal, snapshot: snapshot,
                usesSingleWindowFit: usesSingleWindowFit
            )

        let rememberedFocusToken: WindowToken?
        if let selectedId = state.selectedNodeId,
           let selectedNode = pass.engine.findNode(by: selectedId, in: pass.wsId) as? NiriWindow,
           !snapshot.excludedTokens.contains(selectedNode.token)
        {
            rememberedFocusToken = selectedNode.token
        } else {
            rememberedFocusToken = nil
        }

        return (viewportNeedsRecalc, rememberedFocusToken)
    }

    func resolvePrimaryContainerSpansIfNeeded(pass: NiriLayoutPass) {
        pass.engine.resolvePrimaryContainerSpans(
            in: pass.wsId,
            workingFrame: pass.insetFrame,
            gaps: pass.gap,
            orientation: pass.orientation,
            motion: pass.motion
        )
    }

    func currentViewOrigin(pass: NiriLayoutPass, state: ViewportState) -> CGFloat? {
        let columns = pass.engine.columns(in: pass.wsId)
        guard !columns.isEmpty else { return nil }
        resolvePrimaryContainerSpansIfNeeded(pass: pass)
        let activeIndex = state.activeColumnIndex.clamped(to: 0 ... columns.count - 1)
        return state.containerPosition(
            at: activeIndex,
            containers: columns,
            gap: pass.gap,
            sizeKeyPath: pass.primarySpanKeyPath
        ) + state.viewOffset
    }

    func resetViewportForSingleWindowFit(state: inout ViewportState) {
        state.preservesGestureOffset = false
        state.explicitAlignment = nil
        state.activeColumnIndex = 0
        state.jumpOffset(to: 0)
        state.activatePrevColumnOnRemoval = nil
        state.fullscreenViewportRestore = nil
    }

    private func selectSurvivingWindow(
        pass: NiriLayoutPass,
        state: inout ViewportState,
        removal: RemovalContext,
        snapshot: NiriWorkspaceSnapshot
    ) {
        state.displayRefreshRate = snapshot.displayRefreshRate
        let visibleWindowTokens = pass.windowTokens.filter { !snapshot.excludedTokens.contains($0) }

        if let finalSelectionId = removal.removalResult.finalSelectionId {
            state.selectedNodeId = finalSelectionId
        } else if let selectedId = state.selectedNodeId,
                  pass.engine.findNode(by: selectedId, in: pass.wsId) == nil
        {
            state.selectedNodeId = pass.engine.validateSelection(selectedId, in: pass.wsId)
        }

        if let selectedNodeId = state.selectedNodeId,
           let selectedWindow = pass.engine.findNode(by: selectedNodeId, in: pass.wsId) as? NiriWindow,
           snapshot.excludedTokens.contains(selectedWindow.token)
        {
            let neighbour = neighbourAfterExclusion(
                of: selectedWindow,
                pass: pass,
                excludedTokens: snapshot.excludedTokens
            )
            state.selectedNodeId = neighbour?.id
        }

        if state.selectedNodeId == nil {
            let fallbackToken = snapshot.preferredFocusToken.flatMap {
                visibleWindowTokens.contains($0) ? $0 : nil
            } ?? visibleWindowTokens.first
            if let firstToken = fallbackToken,
               let firstNode = pass.engine.findNode(for: firstToken, in: pass.wsId)
            {
                state.selectedNodeId = firstNode.id
            }
        }
    }

    private func neighbourAfterExclusion(
        of window: NiriWindow,
        pass: NiriLayoutPass,
        excludedTokens: Set<WindowToken>
    ) -> NiriWindow? {
        guard let column = pass.engine.column(of: window) else { return nil }
        let isShown: (NiriWindow) -> Bool = { !excludedTokens.contains($0.token) }
        let stack = column.windowNodes
        if let index = stack.firstIndex(where: { $0 === window }),
           let mate = stack[(index + 1)...].first(where: isShown) ?? stack[..<index].reversed().first(where: isShown)
        {
            return mate
        }
        let columns = pass.engine.columns(in: pass.wsId)
        guard let columnIndex = columns.firstIndex(where: { $0 === column }) else { return nil }
        let shownWindow: (NiriContainer) -> NiriWindow? = { $0.shownWindow(excluding: excludedTokens) }
        return columns[(columnIndex + 1)...].lazy.compactMap(shownWindow).first
            ?? columns[..<columnIndex].reversed().lazy.compactMap(shownWindow).first
    }

    private func reconcileSelectionVisibility(
        pass: NiriLayoutPass,
        state: inout ViewportState,
        removal: RemovalContext,
        snapshot: NiriWorkspaceSnapshot,
        usesSingleWindowFit: Bool
    ) -> Bool {
        var viewportNeedsRecalc = removal.removalResult.viewportNeedsRecalc

        let controller = controller
        let isGestureOrAnimation = controller?.workspaceManager.animationDriver.hasMotion(in: pass.wsId) == true

        resolvePrimaryContainerSpansIfNeeded(pass: pass)

        let preservesGesture = state.preservesGestureOffset
            && pass.engine.effectiveSettings(in: pass.wsId).edgeOverscroll != .disabled
            && !removal.removedColumn && removal.removalResult.removedTokens.isEmpty
        let keepsClickedSelectionOffscreen = state.clickFocusedNodeId != nil
            && state.clickFocusedNodeId == state.selectedNodeId
            && controller?.settings.focus.clickFocusWithoutScrolling == true
        if !usesSingleWindowFit,
           !preservesGesture,
           !state.hasExplicitAlignment,
           !isGestureOrAnimation,
           !keepsClickedSelectionOffscreen,
           snapshot.isActiveWorkspace,
           let selectedId = state.selectedNodeId,
           let selectedNode = pass.engine.findNode(by: selectedId, in: pass.wsId),
           !removal.removalResult.visibilityWasCorrected,
           removal.removalResult.removedTokens.isEmpty || removal.removalResult.fromIndexForVisibility != nil,
           scrollSelectionIntoView(
               selectedNode,
               from: removal.removalResult.fromIndexForVisibility,
               projected: !snapshot.excludedTokens.isEmpty,
               pass: pass,
               state: &state
           )
        {
            viewportNeedsRecalc = true
        }

        let correctionNeedsRecalc = correctViewportAfterSelection(
            pass: pass, state: &state, removal: removal, snapshot: snapshot,
            usesSingleWindowFit: usesSingleWindowFit
        )
        return viewportNeedsRecalc || correctionNeedsRecalc
    }

    private func scrollSelectionIntoView(
        _ selectedNode: NiriNode,
        from fromContainerIndex: Int?,
        projected: Bool,
        pass: NiriLayoutPass,
        state: inout ViewportState
    ) -> Bool {
        let offsetBefore = state.viewOffset
        let rebaseDeltaBefore = state.offsetTransition.rebaseDelta
        if projected {
            pass.engine.ensureProjectedSelectionVisible(
                node: selectedNode,
                context: pass.interactionContext,
                state: &state,
                animationConfig: nil,
                fromContainerIndex: fromContainerIndex
            )
        } else {
            pass.engine.ensureSelectionVisible(
                node: selectedNode,
                context: pass.interactionContext,
                state: &state,
                fromContainerIndex: fromContainerIndex
            )
        }
        let liveOffsetDelta = state.hasPendingOffsetAnimation
            ? state.offsetTransition.rebaseDelta - rebaseDeltaBefore
            : state.viewOffset - offsetBefore
        guard abs(liveOffsetDelta) > 1 else { return false }
        return true
    }

    private func correctViewportAfterSelection(
        pass: NiriLayoutPass,
        state: inout ViewportState,
        removal: RemovalContext,
        snapshot: NiriWorkspaceSnapshot,
        usesSingleWindowFit: Bool
    ) -> Bool {
        var viewportNeedsRecalc = false
        if usesSingleWindowFit,
           pass.engine.correctSingleWindowGestureOffset(
               context: pass.interactionContext,
               state: &state,
               workingArea: WorkingAreaContext(
                   workingFrame: pass.insetFrame,
                   singleWindowFrame: snapshot.monitor.workingFrame,
                   fullscreenLayoutFrame: snapshot.fullscreenLayoutFrame,
                   viewFrame: snapshot.monitor.frame,
                   scale: snapshot.monitor.scale
               )
           )
        {
            viewportNeedsRecalc = true
        }

        if !usesSingleWindowFit,
           snapshot.excludedTokens.isEmpty,
           removal.removalResult.removedColumnIndicesBefore.isEmpty,
           pass.engine.correctViewportAfterColumnRemoval(
               context: pass.interactionContext,
               state: &state,
               preservesCenteredView: !removal.removedColumn
           )
        {
            viewportNeedsRecalc = true
        }

        return viewportNeedsRecalc
    }
}

extension NiriLayoutHandler {
    func moveColumnToIndex(
        containing handle: WindowHandle,
        index: Int
    ) -> StructuralMutationOutcome {
        moveColumn(containing: handle, toOneBasedIndex: index)
    }

    func windowMoveOutcomeAtEdge(
        for node: NiriWindow,
        direction: Direction,
        engine: NiriLayoutEngine,
        in workspaceId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation
    ) -> WindowMoveOutcome {
        guard node.parent is NiriContainer else {
            return .blocked
        }

        if let step = direction.secondaryStep(for: orientation) {
            guard let column = engine.findColumn(containing: node, in: workspaceId) else {
                return .blocked
            }
            let visibleWindows = engine.projectedWindows(in: column, workspaceId: workspaceId)
            guard let index = visibleWindows.firstIndex(where: { $0 === node }) else { return .blocked }
            return visibleWindows.indices.contains(index + step) ? .blocked : .atWorkspaceEdge
        }

        guard let step = direction.primaryStep(for: orientation) else { return .blocked }
        return isAtPrimaryWorkspaceEdge(node, step: step, engine: engine, in: workspaceId)
            ? .atWorkspaceEdge : .blocked
    }

    private func isAtPrimaryWorkspaceEdge(
        _ node: NiriWindow,
        step: Int,
        engine: NiriLayoutEngine,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let column = engine.findColumn(containing: node, in: workspaceId),
              engine.projectedWindows(in: column, workspaceId: workspaceId).count == 1
        else {
            return false
        }

        let projectedColumns = engine.projectedColumns(in: workspaceId)
        guard let index = projectedColumns.firstIndex(where: { $0.column === column }) else { return false }
        return step > 0 ? index == projectedColumns.count - 1 : index == 0
    }

    func withNiriWorkspaceContext(
        perform: (
            NiriLayoutEngine,
            WorkspaceDescriptor.ID,
            MotionSnapshot,
            inout ViewportState,
            Monitor,
            CGRect,
            CGFloat,
            Monitor.Orientation
        ) -> Void
    ) {
        guard let controller else { return }
        guard let engine = controller.niriEngine else { return }
        guard let wsId = controller.activeWorkspace()?.id else { return }
        guard let monitor = controller.workspaceManager.monitor(for: wsId) else { return }
        let motion = controller.motionPolicy.snapshot()
        let workingFrame = controller.niriWorkingFrame(for: monitor)
        let gaps = controller.innerGap(for: monitor)
        let orientation = resolvedOrientation(for: wsId, monitor: monitor, engine: engine)
        controller.workspaceManager.withNiriViewportState(for: wsId) { state in
            _ = engine.reconcileProjectedSelection(state: &state, in: wsId)
            perform(engine, wsId, motion, &state, monitor, workingFrame, gaps, orientation)
        }
    }

    func withNiriWorkspaceContext(
        for workspaceId: WorkspaceDescriptor.ID,
        perform: (
            NiriLayoutEngine,
            WorkspaceDescriptor.ID,
            MotionSnapshot,
            inout ViewportState,
            Monitor,
            CGRect,
            CGFloat,
            Monitor.Orientation
        ) -> Void
    ) {
        guard let controller else { return }
        guard let engine = controller.niriEngine else { return }
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else { return }
        let motion = controller.motionPolicy.snapshot()
        let workingFrame = controller.niriWorkingFrame(for: monitor)
        let gaps = controller.innerGap(for: monitor)
        let orientation = resolvedOrientation(for: workspaceId, monitor: monitor, engine: engine)
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { state in
            _ = engine.reconcileProjectedSelection(state: &state, in: workspaceId)
            perform(engine, workspaceId, motion, &state, monitor, workingFrame, gaps, orientation)
        }
    }

    func withNiriWindowContext(
        _ target: WindowTarget,
        perform: (NiriLayoutEngine, NiriWindow, NiriInteractionContext, inout ViewportState) -> Void
    ) {
        let workspaceId: WorkspaceDescriptor.ID? = switch target {
        case .focused:
            controller?.activeWorkspace()?.id
        case let .window(handle):
            controller?.workspaceManager.entry(for: handle.id)?.workspaceId
        }
        guard let workspaceId else { return }
        withNiriWorkspaceContext(for: workspaceId) {
            engine, wsId, motion, state, _, workingFrame, gaps, orientation in
            let window: NiriWindow? = switch target {
            case .focused:
                state.selectedNodeId.flatMap { engine.findNode(by: $0, in: wsId) as? NiriWindow }
            case let .window(handle):
                engine.findNode(for: handle, in: wsId)
            }
            guard let window else { return }
            perform(
                engine,
                window,
                NiriInteractionContext(
                    workspaceId: wsId,
                    motion: motion,
                    workingFrame: workingFrame,
                    gaps: gaps,
                    orientation: orientation
                ),
                &state
            )
        }
    }

    func preservingFocusedColumnAnchor<Result>(
        for token: WindowToken,
        _ body: () -> Result
    ) -> Result {
        guard let controller,
              let engine = controller.niriEngine,
              let workspaceId = controller.workspaceManager.entry(for: token)?.workspaceId,
              let selectedId = controller.workspaceManager.niriViewportState(for: workspaceId).selectedNodeId,
              let focusedColumn = engine.findNode(by: selectedId, in: workspaceId).flatMap(engine.column(of:)),
              !focusedColumn.windowNodes.contains(where: { $0.token == token })
        else { return body() }
        let result = body()
        if let focusedIndex = engine.columnIndex(of: focusedColumn, in: workspaceId),
           controller.workspaceManager.niriViewportState(for: workspaceId).activeColumnIndex != focusedIndex
        {
            controller.workspaceManager.withNiriViewportState(for: workspaceId) { $0.activeColumnIndex = focusedIndex }
        }
        return result
    }

    @discardableResult
    func insertWindow(
        handle: WindowHandle,
        targetHandle: WindowHandle,
        position: InsertPosition,
        in workspaceId: WorkspaceDescriptor.ID,
        source: WMEventSource = .command
    ) -> Bool {
        guard let controller,
              let sourceEntry = controller.workspaceManager.entry(for: handle.id),
              sourceEntry.workspaceId == workspaceId,
              controller.workspaceManager.handle(for: handle.id) === handle,
              !controller.workspaceManager.isWindowSuppressedByMacOS(sourceEntry.token),
              let targetEntry = controller.workspaceManager.entry(for: targetHandle.id),
              targetEntry.workspaceId == workspaceId,
              controller.workspaceManager.handle(for: targetHandle.id) === targetHandle,
              !controller.workspaceManager.isWindowSuppressedByMacOS(targetEntry.token)
        else {
            return false
        }
        var didMove = false
        withNiriWorkspaceContext(
            for: workspaceId
        ) { engine, wsId, motion, state, _, workingFrame, gaps, orientation in
            guard let sourceNode = engine.findNode(for: handle, in: wsId) else { return }
            guard let target = engine.findNode(for: targetHandle, in: wsId) else { return }
            didMove = engine.insertWindowByMove(
                sourceWindowId: sourceNode.id,
                targetWindowId: target.id,
                position: position,
                context: .init(
                    workspaceId: wsId,
                    motion: motion,
                    workingFrame: workingFrame,
                    gaps: gaps,
                    orientation: orientation
                ),
                state: &state
            )
        }
        if didMove {
            recordLayoutOperation(.windowInserted(token: handle.id), in: workspaceId, source: source)
        }
        return didMove
    }

    @discardableResult
    func insertWindowInNewColumn(
        handle: WindowHandle,
        insertIndex: Int,
        in workspaceId: WorkspaceDescriptor.ID,
        sizingPolicy: NiriLayoutEngine.NewContainerSizingPolicy = .workspaceDefault,
        source: WMEventSource = .command
    ) -> Bool {
        guard let controller,
              let entry = controller.workspaceManager.entry(for: handle.id),
              entry.workspaceId == workspaceId,
              controller.workspaceManager.handle(for: handle.id) === handle,
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token)
        else {
            return false
        }
        var didMove = false
        withNiriWorkspaceContext(
            for: workspaceId
        ) { engine, wsId, motion, state, _, workingFrame, gaps, orientation in
            guard let window = engine.findNode(for: handle, in: wsId) else { return }
            didMove = engine.insertWindowInNewColumn(
                window,
                insertIndex: insertIndex,
                context: .init(
                    workspaceId: wsId,
                    motion: motion,
                    workingFrame: workingFrame,
                    gaps: gaps,
                    orientation: orientation
                ),
                state: &state,
                sizingPolicy: sizingPolicy
            )
        }
        if didMove {
            recordLayoutOperation(.windowInserted(token: handle.id), in: workspaceId, source: source)
        }
        return didMove
    }
}
