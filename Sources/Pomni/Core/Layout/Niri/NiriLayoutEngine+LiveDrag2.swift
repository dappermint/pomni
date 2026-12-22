// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension NiriLayoutEngine {
    func liveColumnMoveBegin(
        windowId: NodeId,
        windowToken: WindowToken,
        pullsTab: Bool = false,
        canCarry: Bool = false,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        guard liveColumnMove == nil, interactiveMove == nil, interactiveResize == nil,
              let window = findNode(by: windowId, in: context.workspaceId) as? NiriWindow,
              !window.isFullscreen,
              !isExcludedFromProjection(windowToken, in: context.workspaceId),
              let column = findColumn(containing: window, in: context.workspaceId),
              let index = column.windowNodes.firstIndex(where: { $0 === window }),
              !pullsTab || column.isTabbed
        else {
            return false
        }
        let isWholeColumn = column.isTabbed && !pullsTab
        let inStack = projectedWindows(in: column, workspaceId: context.workspaceId).count > 1 && !isWholeColumn
        guard inStack || canCarry || projectedColumns(in: context.workspaceId).count > 1 else {
            return false
        }

        let columns = columns(in: context.workspaceId)
        let positions = primaryPositions(context: context, state: state)
        let activeColumn = columns.indices.contains(state.activeColumnIndex) ? columns[state.activeColumnIndex] : column
        let windowSizing = LiveColumnMove.WindowSizing(height: window.height, windowWidth: window.windowWidth)
        liveColumnMove = LiveColumnMove(
            windowId: windowId,
            windowToken: windowToken,
            workspaceId: context.workspaceId,
            homeColumnId: column.id,
            isWholeColumn: isWholeColumn,
            pullsTab: pullsTab,
            home: inStack ? .stackSlot : .origin,
            homeSlotIndex: index,
            originalSlot: .init(of: column, at: index, windowSizing: windowSizing),
            ownSizing: containerSizingState(for: column),
            ownWindowSizing: windowSizing,
            originalColumnOrder: columns.map(\.id),
            originalViewport: state,
            originalActiveColumnId: activeColumn.id,
            originalViewPosition: (positions[activeColumn.id] ?? 0) + state.viewOffset
        )
        retargetActiveColumn(to: column, context: context, state: &state)
        state.selectedNodeId = windowId
        return true
    }

    func liveColumnMoveUpdate(
        cursor: CGPoint,
        windowMidX: CGFloat? = nil,
        at time: TimeInterval,
        immediate: Bool = false,
        slowed: Bool = false,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> LiveColumnMove.Step {
        guard let decision = liveColumnMoveDecision(
            .init(cursor: cursor, time: immediate ? nil : time, slowed: slowed),
            windowMidX: windowMidX,
            context: context,
            strip: liveColumnStrip(context: context, state: state)
        ) else { return .unchanged }
        return applyLiveColumnMoveDecision(decision, context: context, state: &state)
    }

    func liveColumnMoveDecision(
        _ pointer: LiveColumnMove.Pointer,
        windowMidX: CGFloat?,
        context: NiriInteractionContext,
        strip: [LiveColumnMove.StripColumn]
    ) -> LiveColumnMove.Decision? {
        guard let move = liveColumnMove,
              move.workspaceId == context.workspaceId,
              liveDraggedColumn(for: move) != nil
        else { return nil }
        var decision = LiveColumnMove.Decision(move: move, pointer: pointer, strip: strip)
        decision.closing = liveClosingSlotDecision(
            windowMidX: windowMidX ?? context.primaryCoordinate(of: pointer.cursor),
            strip: decision.strip,
            move: &decision.move,
            context: context
        )
        guard decision.closing == nil else { return decision }
        decision.action = liveStepDecision(
            decision.pointer,
            strip: decision.strip,
            move: &decision.move,
            context: context
        )
        return decision
    }

    func keepLiveColumnMoveDecision(_ decision: LiveColumnMove.Decision) -> LiveColumnMove.Step? {
        guard let step = decision.passiveStep else { return nil }
        liveColumnMove = decision.move
        return step
    }

    func applyLiveColumnMoveDecision(
        _ decision: LiveColumnMove.Decision,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> LiveColumnMove.Step {
        var current = decision.strip
        var closed = false
        let step: LiveColumnMove.Step
        if let closing = decision.closing {
            liveColumnMove = decision.move
            if let strip = placeLiveSlot(closing, in: current, context: context, state: &state) {
                current = strip
                closed = true
            }
            step = liveColumnMoveStep(decision.pointer, strip: current, context: context, state: &state)
        } else {
            step = applyLiveAction(
                decision.action,
                pointer: decision.pointer,
                move: decision.move,
                context: context,
                state: &state
            )
        }
        guard closed else { return step }
        if case let .hovering(until) = step {
            return .changedWhileHovering(until: until)
        }
        return .changed
    }

    private func liveColumnMoveStep(
        _ pointer: LiveColumnMove.Pointer,
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> LiveColumnMove.Step {
        guard var move = liveColumnMove, move.workspaceId == context.workspaceId else { return .unchanged }
        let action = liveStepDecision(pointer, strip: strip, move: &move, context: context)
        return applyLiveAction(action, pointer: pointer, move: move, context: context, state: &state)
    }

    private func liveStepDecision(
        _ pointer: LiveColumnMove.Pointer,
        strip: [LiveColumnMove.StripColumn],
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) -> LiveColumnMove.Action {
        guard let dragged = liveDraggedColumn(for: move) else { return .nothing }
        let cursor = pointer.cursor

        let dropSpace = liveDropSpace(for: move)
        noteLiveHeading(&move, at: context.primaryCoordinate(of: cursor))
        if let action = liveSpecialModeDecision(pointer: pointer, strip: strip, move: &move, context: context) {
            return action
        }
        let previousDwell = move.dwell
        move.endSideDwell()
        let homeClosed = move.originClosedToward != nil
        let underPointer = liveColumnOrStripEnd(
            in: strip, at: cursor,
            ignoring: dropSpace,
            closedHome: homeClosed ? dragged : nil,
            context: context
        )
        let side = livePointerSide(of: underPointer, pointer: pointer, strip: strip, context: context)
        if let underPointer, move.lockedTarget != .init(columnId: underPointer.id, side: side) {
            move.lockedTarget = nil
        }
        guard let target = liveTarget(
                  underPointer,
                  side: side,
                  dragged: dragged,
                  homeClosed: homeClosed,
                  dropSpace: dropSpace
              ),
              move.lockedTarget != .init(columnId: target.id, side: side)
        else {
            return .nothing
        }
        if let until = liveHoverUntil(on: target.id, side: side, since: previousDwell, pointer: pointer, move: &move) {
            return .hovering(until: until)
        }
        let pinned = livePinnedColumn(
            underPointer,
            target: target,
            in: liveWindowColumns(in: strip, besides: dragged, dropSpace),
            heading: move.heading,
            at: context.primaryCoordinate(of: cursor)
        )
        let besideHome = liveNeighbour(of: target, on: side) === dragged
        let kind: LiveColumnMove.ReorderKind = if target === dragged, let dropSpace {
            .closeDropSpace(dropSpace, revealsHome: false)
        } else if let dropSpace, besideHome, !homeClosed {
            .closeDropSpace(dropSpace, revealsHome: true)
        } else {
            .openDropSpace(existing: dropSpace, beside: besideHome && homeClosed ? dragged : target)
        }
        return .reorder(.init(dragged: dragged, target: target, side: side, pinned: pinned, kind: kind))
    }

    private func livePointerSide(
        of underPointer: NiriContainer?,
        pointer: LiveColumnMove.Pointer,
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> LiveColumnMove.Side {
        guard let underPointer else { return .after }
        return liveTargetSide(
            underPointer,
            cursor: pointer.cursor,
            strip: strip,
            awayFromHome: pointer.time == nil,
            context: context
        )
    }

    private func liveHoverUntil(
        on targetId: NodeId,
        side: LiveColumnMove.Side,
        since previousDwell: LiveColumnMove.Dwell?,
        pointer: LiveColumnMove.Pointer,
        move: inout LiveColumnMove
    ) -> TimeInterval? {
        let delay = liveHoverDelay
        guard let time = pointer.time, delay > 0 else { return nil }
        let since = previousDwell?.start(on: targetId, in: .side(side)) ?? time
        let until = since + delay
        guard pointer.slowed || time >= until else {
            move.dwell = .init(columnId: targetId, region: .side(side), since: since)
            return until
        }
        return nil
    }

    private func liveSpecialModeDecision(
        pointer: LiveColumnMove.Pointer,
        strip: [LiveColumnMove.StripColumn],
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) -> LiveColumnMove.Action? {
        let cursor = pointer.cursor
        if move.home == .stackSlot {
            return liveInStackDecision(cursor: cursor, strip: strip, move: &move, context: context)
        }
        return liveCentreDecision(pointer: pointer, strip: strip, move: &move, context: context)
    }

    private func noteLiveHeading(_ move: inout LiveColumnMove, at x: CGFloat) {
        guard let from = move.headingFromX else {
            move.headingFromX = x
            return
        }
        guard abs(x - from) >= 2 else { return }
        move.heading = x > from ? .after : .before
        move.headingFromX = x
    }

    private func liveTarget(
        _ underPointer: NiriContainer?,
        side: LiveColumnMove.Side,
        dragged: NiriContainer,
        homeClosed: Bool,
        dropSpace: NiriContainer?
    ) -> NiriContainer? {
        guard let target = underPointer else { return nil }
        if target === dragged { return dropSpace == nil ? nil : target }
        switch liveNeighbour(of: target, on: side) {
        case let neighbour? where neighbour === dropSpace: return nil
        case let neighbour? where neighbour === dragged && homeClosed:
            guard let dropSpace else { return target }
            return liveNeighbour(of: dragged, on: side) === dropSpace ? nil : target
        case let neighbour? where neighbour === dragged: return dropSpace == nil ? nil : target
        default: return target
        }
    }

    private func liveNeighbour(of column: NiriContainer, on side: LiveColumnMove.Side) -> NiriContainer? {
        (side == .before ? column.prevSibling() : column.nextSibling()) as? NiriContainer
    }

    private func livePinnedColumn(
        _ underPointer: NiriContainer?,
        target: NiriContainer,
        in windows: [LiveColumnMove.StripColumn],
        heading: LiveColumnMove.Side?,
        at primary: CGFloat
    ) -> NiriContainer {
        if let underPointer,
           windows.contains(where: { $0.column === underPointer && $0.contains(x: primary) })
        {
            return underPointer
        }
        let ahead = heading == .before
            ? windows.last { $0.maxX <= primary }
            : windows.first { $0.minX >= primary }
        return ahead?.column ?? target
    }

    private func liveWindowColumns(
        in strip: [LiveColumnMove.StripColumn],
        besides dragged: NiriContainer,
        _ dropSpace: NiriContainer?
    ) -> [LiveColumnMove.StripColumn] {
        strip.filter { !$0.column.isLiveDropSpace && $0.column !== dragged && $0.column !== dropSpace }
    }

    func liveDropSpacePin(
        leaving dragged: NiriContainer,
        beside target: NiriContainer,
        heading: LiveColumnMove.Side?,
        strip: [LiveColumnMove.StripColumn],
        at primary: CGFloat
    ) -> (under: NiriContainer?, pinned: NiriContainer) {
        let under = strip.first { $0.column !== dragged && $0.contains(x: primary) }?.column
        let windows = liveWindowColumns(in: strip, besides: dragged, nil)
        return (
            under,
            livePinnedColumn(under, target: target, in: windows, heading: heading, at: primary)
        )
    }

    private func applyLiveAction(
        _ action: LiveColumnMove.Action,
        pointer: LiveColumnMove.Pointer,
        move: LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> LiveColumnMove.Step {
        var move = move
        defer { liveColumnMove = move }
        return performLiveAction(action, pointer: pointer, move: &move, context: context, state: &state)
    }

    func performLiveAction(
        _ action: LiveColumnMove.Action,
        pointer: LiveColumnMove.Pointer,
        move: inout LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> LiveColumnMove.Step {
        let cursor = pointer.cursor
        switch action {
        case .nothing:
            return .unchanged
        case let .hovering(until):
            return .hovering(until: until)
        case let .leaveStack(towardTrailingSide):
            guard leaveLiveStack(
                towardTrailingSide: towardTrailingSide,
                cursor: cursor,
                move: &move,
                context: context,
                state: &state
            ) else { return .unchanged }
            move.pointerHold = nil
            move.phase = .settling
            return .changed
        case let .moveInStack(window, home, index):
            moveLiveSlot(window, in: home, to: index, context: context)
            move.homeSlotIndex = index
            armLiveStackSuppression(&move, at: cursor, context: context)
            move.phase = .settling
            return .changed
        case .closeHint:
            closeLiveLandingHint(move: &move, context: context, state: &state)
            return .changed
        case let .showHint(landing):
            guard showLiveLandingHint(landing, move: &move, context: context, state: &state) else {
                return .unchanged
            }
            return .changed
        case let .switchHint(columnId, dwellSince):
            closeLiveLandingHint(move: &move, context: context, state: &state)
            move.dwell = dwellSince.map { .init(columnId: columnId, region: .centre, since: $0) }
            return .changed
        case let .reorder(reorder):
            return applyLiveReorder(reorder, cursor: cursor, move: &move, context: context, state: &state)
        }
    }

    func liveColumnMoveWouldChange(
        cursor: CGPoint,
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> Bool {
        guard var move = liveColumnMove, move.workspaceId == context.workspaceId else { return false }
        let action = liveStepDecision(.init(cursor: cursor, time: nil), strip: strip, move: &move, context: context)
        return action.passiveStep == nil
    }

    func isLiveColumnMoveActive(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        liveColumnMove?.workspaceId == workspaceId || isLiveStackDropSettling(in: workspaceId)
    }

    func isLiveStackDropSettling(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard liveStackDrop?.workspaceId == workspaceId else { return false }
        return hasAnyColumnAnimationsRunning(in: workspaceId) || hasAnyWindowAnimationsRunning(in: workspaceId)
    }

    func isLiveDraggedWindow(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let move = liveColumnMove else { return false }
        return move.windowToken == token && move.workspaceId == workspaceId
    }

    func isLiveDraggedColumn(_ column: NiriContainer) -> Bool {
        guard let move = liveColumnMove, !move.pullsTab else { return false }
        return liveDraggedColumn(for: move) === column
    }

    func liveColumnMoveSettled() {
        liveColumnMove?.phase = .dragging
    }

    func liveColumnMoveEdgeScrolls(toward side: LiveColumnMove.Side?) {
        liveColumnMove?.edgeScrollSide = side
    }

    func liveColumnMovePointerInEdgeZone(_ inZone: Bool) {
        liveColumnMove?.pointerInEdgeZone = inZone
    }
}

extension NiriLayoutEngine {
    func liveColumnMoveEnd(
        releasedFrame: CGRect? = nil,
        releasedAt cursor: CGPoint? = nil,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        guard var move = liveColumnMove, move.workspaceId == context.workspaceId else { return false }
        restoreWidenedLiveColumn(move.carry?.widenedColumn)
        let overLanding = move.landing != nil
        if overLanding || move.home == .stackSlot {
            return endLiveMoveInPlace(
                overLanding: overLanding,
                releasedAt: releasedFrame,
                move: move,
                context: context,
                state: &state
            )
        }
        if let cursor {
            _ = liveColumnMoveUpdate(cursor: cursor, at: 0, immediate: true, context: context, state: &state)
            move = liveColumnMove ?? move
        }
        let dropSpace = liveDropSpace(for: move)
        guard let dragged = liveDraggedColumn(for: move) else {
            endLiveColumnMove()
            return true
        }

        retargetActiveColumn(to: dragged, context: context, state: &state)
        let before = primaryPositions(context: context, state: state)
        let viewBefore = liveViewPosition(positions: before, context: context, state: state)
        let landingBefore = dropSpace.flatMap { before[$0.id] }
            ?? before[dragged.id].map { $0 - (move.narrowedSlot?.leftCut ?? 0) }
        landLiveColumn(dragged, in: dropSpace, sizing: move.ownSizing, context: context)
        let releasedAt = liveReleasePosition(of: dragged, frame: releasedFrame, view: viewBefore, context: context)
        animateLiveColumnChange(
            from: before,
            anchoredOn: dragged,
            animatingAnchorFrom: releasedAt ?? landingBefore,
            context: context,
            state: &state
        )
        growLiveWindowAfterDrop(move.windowId, in: dragged, releasedAt: releasedFrame, context: context, state: state)
        let stay = viewBefore.flatMap { view in landingBefore.map { view - $0 } }
        if let settled = liveSettledOffset(
            of: dragged,
            preDragView: move.originalViewPosition,
            stayingAt: stay,
            context: context,
            state: state
        ) {
            settleLiveView(on: move.windowId, at: settled, context: context, state: &state)
        }
        state.selectedNodeId = move.windowId
        return true
    }

    private func endLiveMoveInPlace(
        overLanding: Bool,
        releasedAt releasedFrame: CGRect?,
        move: LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        if overLanding {
            return liveStackDropBegin(
                releasedAt: releasedFrame,
                move: move,
                context: context,
                state: &state
            )
        }
        return liveInStackEnd(
            releasedAt: releasedFrame,
            move: move,
            context: context,
            state: &state
        )
    }

    private func landLiveColumn(
        _ dragged: NiriContainer,
        in dropSpace: NiriContainer?,
        sizing: NiriContainerSizingState,
        context: NiriInteractionContext
    ) {
        if let dropSpace,
           let root = root(for: context.workspaceId),
           let landingIndex = root.children.firstIndex(where: { $0 === dropSpace })
        {
            root.insertChild(dragged, at: landingIndex)
        }
        endLiveColumnMove()
        dragged.isLiveHomeSpot = false
        restoreLiveSizing(sizing, to: dragged)
    }

    private func liveReleasePosition(
        of dragged: NiriContainer,
        frame releasedFrame: CGRect?,
        view viewBefore: CGFloat?,
        context: NiriInteractionContext
    ) -> CGFloat? {
        let tilesOrigin = projectedTilesOrigin(
            displayMode: dragged.displayMode,
            visibleWindowCount: projectedWindows(in: dragged, workspaceId: context.workspaceId).count
        )
        return viewBefore.flatMap { view in
            releasedFrame
                .map {
                    context.primaryStart(of: $0) - (context.orientation == .horizontal ? tilesOrigin.x : 0) - context
                        .primaryOrigin + view
                }
        }
    }

    private func liveSettledOffset(
        of dragged: NiriContainer,
        preDragView: CGFloat,
        stayingAt stay: CGFloat?,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> CGFloat? {
        guard let landed = primaryPositions(context: context, state: state)[dragged.id] else { return nil }
        let preDragOffset = preDragView - landed
        let stayOffset = stay ?? state.viewOffset
        return isLiveColumnFullyVisible(
            dragged,
            atOffset: preDragOffset,
            context: context,
            state: state
        )
            ? preDragOffset
            : stayOffset
    }

    private func settleLiveView(
        on windowId: NodeId,
        at offset: CGFloat,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let final = liveDropFinalView(of: windowId, settledAt: offset, context: context, state: state)
        let columns = columns(in: context.workspaceId)
        if final.activeColumnIndex != state.activeColumnIndex, columns.indices.contains(final.activeColumnIndex) {
            retargetActiveColumn(to: columns[final.activeColumnIndex], context: context, state: &state)
        }
        state.animateToOffset(
            final.viewOffset,
            motion: context.motion,
            scale: displayScale(in: context.workspaceId)
        )
    }

    func liveDropFinalView(
        of windowId: NodeId,
        settledAt offset: CGFloat,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> ViewportState {
        var settled = state
        settled.jumpOffset(to: offset)
        guard let window = findNode(by: windowId, in: context.workspaceId) else { return settled }
        settled.selectedNodeId = windowId
        ensureSelectionVisible(node: window, context: context, state: &settled)
        return settled
    }

    private func growLiveWindowAfterDrop(
        _ windowId: NodeId,
        in column: NiriContainer,
        releasedAt release: CGRect?,
        context: NiriInteractionContext,
        state: ViewportState
    ) {
        guard let release,
              let window = findNode(by: windowId, in: context.workspaceId) as? NiriWindow,
              let landed = liveWindowFrame(of: window, in: column, context: context, state: state)
        else { return }
        let start = context.orientation == .horizontal
            ? CGRect(x: landed.minX, y: release.minY, width: landed.width, height: release.height)
            : CGRect(x: release.minX, y: landed.minY, width: release.width, height: landed.height)
        animateLiveWindow(window, from: start, to: landed, leavingColumnVertically: true, context: context)
    }

    func restoreLiveSizing(_ sizing: NiriContainerSizingState, to column: NiriContainer) {
        guard containerSizingState(for: column) != sizing else { return }
        applyContainerSizingState(sizing, to: column)
    }

    func liveViewPosition(
        positions: [NodeId: CGFloat],
        context: NiriInteractionContext,
        state: ViewportState
    ) -> CGFloat? {
        let columns = columns(in: context.workspaceId)
        guard columns.indices.contains(state.activeColumnIndex),
              let activePosition = positions[columns[state.activeColumnIndex].id]
        else { return nil }
        return activePosition + state.viewOffset
    }

    func isLiveColumnFullyVisible(
        _ column: NiriContainer,
        atOffset offset: CGFloat,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> Bool {
        var probe = state
        probe.viewOffset = offset
        guard let placed = liveColumnStrip(context: context, state: probe).first(where: { $0.column === column })
        else { return false }
        return placed.isFullyVisible(in: context)
    }

    func liveColumnMoveCancel(
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        guard var move = liveColumnMove, move.workspaceId == context.workspaceId else { return false }
        guard let root = root(for: context.workspaceId), liveDraggedColumn(for: move) != nil else {
            endLiveColumnMove()
            return false
        }
        if move.landing != nil {
            placeLiveLanding(nil, move: &move, context: context, state: &state)
        }
        if let original = liveColumn(withId: move.originalSlot.columnId, in: context.workspaceId) {
            retargetActiveColumn(to: original, context: context, state: &state)
        }
        restoreLiveOriginalSlot(&move, context: context)
        liveColumnMove = move
        guard let dragged = liveDraggedColumn(for: move) else {
            endLiveColumnMove()
            return false
        }

        let before = primaryPositions(context: context, state: state)
        endLiveColumnMove()
        let columnsById = Dictionary(uniqueKeysWithValues: root.columns.map { ($0.id, $0) })
        let restoredOrder = move.originalColumnOrder.compactMap { columnsById[$0] }
        for (index, column) in restoredOrder.enumerated() {
            root.insertChild(column, at: index)
        }
        restoreLiveSizing(move.ownSizing, to: dragged)
        animateLiveColumnChange(from: before, anchoredOn: dragged, context: context, state: &state)

        let original = move.originalViewport
        let columns = columns(in: context.workspaceId)
        if let originalActive = columns.first(where: { $0.id == move.originalActiveColumnId }) {
            retargetActiveColumn(to: originalActive, context: context, state: &state)
            state.animateToOffset(
                original.viewOffset,
                motion: context.motion,
                scale: displayScale(in: context.workspaceId)
            )
        }
        state.selectedNodeId = original.selectedNodeId
        return true
    }
}

extension NiriLayoutEngine {
    func applyLiveReorder(
        _ reorder: LiveColumnMove.Reorder,
        cursor: CGPoint,
        move: inout LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> LiveColumnMove.Step {
        let dragged = reorder.dragged
        let target = reorder.target
        let side = reorder.side
        switch reorder.kind {
        case let .closeDropSpace(dropSpace, revealsHome):
            closeLiveDropSpace(dropSpace, anchor: reorder.pinned, context: context, state: &state)
            move.dropSpaceId = nil
            if revealsHome {
                scrollLiveLandingUnderPointer(dragged, target: target, cursor: cursor, context: context, state: &state)
            }
            return markLiveChange(&move, target: target, side: side)
        case .openDropSpace:
            guard let opened = openLiveDropSpace(for: reorder, context: context, state: &state) else {
                return .unchanged
            }
            move.dropSpaceId = opened.id
            move.pulledStripEnd = scrollLiveLandingUnderPointer(
                opened,
                target: target,
                cursor: cursor,
                pulledEnd: move.pulledStripEnd,
                context: context,
                state: &state
            )
            return markLiveChange(&move, target: target, side: side)
        }
    }

    func liveTargetLock(
        under: NiriContainer?,
        cursor: CGPoint,
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> LiveColumnMove.TargetLock? {
        under.map { under in
            .init(
                columnId: under.id,
                side: liveTargetSide(under, cursor: cursor, strip: strip, awayFromHome: false, context: context)
            )
        }
    }

    @discardableResult
    func scrollLiveLandingUnderPointer(
        _ landing: NiriContainer,
        target: NiriContainer,
        cursor: CGPoint,
        pulledEnd: LiveColumnMove.Side? = nil,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> LiveColumnMove.Side? {
        let reveal = liveLandingReveal(
            showing: landing,
            besideTargetUnder: (target, cursor),
            strip: liveColumnStrip(context: context, state: state),
            pulledEnd: pulledEnd,
            context: context
        )
        state.animateToOffset(
            state.viewOffset + reveal.shift,
            motion: context.motion,
            scale: displayScale(in: context.workspaceId)
        )
        return reveal.pulledEnd
    }

    func closeOpenLiveDropSpace(
        move: inout LiveColumnMove,
        anchor: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        guard let dropSpace = liveDropSpace(for: move) else { return }
        closeLiveDropSpace(dropSpace, anchor: anchor, context: context, state: &state)
        move.dropSpaceId = nil
    }

    func liveLandingReveal(
        showing column: NiriContainer,
        besideTargetUnder pointer: (target: NiriContainer, cursor: CGPoint),
        strip: [LiveColumnMove.StripColumn],
        pulledEnd: LiveColumnMove.Side?,
        context: NiriInteractionContext
    ) -> (shift: CGFloat, pulledEnd: LiveColumnMove.Side?) {
        guard let landing = strip.first(where: { $0.column === column }),
              let target = strip.first(where: { $0.column === pointer.target })
        else { return (0, pulledEnd) }
        let leadingEdge = context.primaryOrigin + context.gaps
        let trailingEdge = context.primaryEnd - context.gaps
        let pull = landing.width + context.gaps
        let opensStripStart = strip.first?.column === column
        let opensStripEnd = strip.last?.column === column
        let pullsStart = column.isLiveDropSpace && opensStripStart && pulledEnd != .before
        let pullsEnd = column.isLiveDropSpace && opensStripEnd && pulledEnd != .after
        let edgeScrollReveals = liveColumnMove.map { $0.pointerInEdgeZone || $0.edgeScrollSide != nil } ?? false
        let wanted: CGFloat
        if pullsStart {
            wanted = min(-pull, landing.minX - leadingEdge)
        } else if pullsEnd {
            wanted = max(pull, landing.maxX - trailingEdge)
        } else if landing.maxX <= context.primaryOrigin || opensStripStart && landing.minX < leadingEdge - 0.5 {
            wanted = landing.minX - leadingEdge
        } else if landing.minX >= context.primaryEnd || opensStripEnd && landing.maxX > trailingEdge + 0.5 {
            wanted = landing.maxX - trailingEdge
        } else {
            return (0, pulledEnd)
        }
        let pointerX = context.primaryCoordinate(of: pointer.cursor)
        let lowest = min(0, min(landing.minX, target.minX) - pointerX)
        let highest = max(0, max(landing.maxX, target.maxX) - pointerX - 1)
        var shift = wanted.clamped(to: lowest ... highest)
        let slidesInWhole = edgeScrollReveals && (pullsStart || pullsEnd)
        if !slidesInWhole, liveCentreThird(of: target, context: context)?.contains(pointerX) != true {
            shift = liveShiftKeepingPointerOutOfCentre(shift, target: target, pointerX: pointerX, context: context)
        }
        if pullsStart, shift < -0.5 {
            return (shift, .before)
        }
        if pullsEnd, shift > 0.5 {
            return (shift, .after)
        }
        return (shift, pulledEnd)
    }

    private func liveShiftKeepingPointerOutOfCentre(
        _ shift: CGFloat,
        target: LiveColumnMove.StripColumn,
        pointerX: CGFloat,
        context: NiriInteractionContext
    ) -> CGFloat {
        func keepsOut(_ candidate: CGFloat) -> Bool {
            liveCentreThird(of: target, shiftedBy: candidate, context: context)?.contains(pointerX + candidate) != true
        }
        guard !keepsOut(shift) else { return shift }
        var allowed: CGFloat = 0
        var refused = shift
        while abs(refused - allowed) > 0.5 {
            let middle = (allowed + refused) / 2
            if keepsOut(middle) { allowed = middle } else { refused = middle }
        }
        return allowed
    }

    func liveDropSpaceWidth(context: NiriInteractionContext) -> CGFloat {
        min(
            context.primarySpan * MoveConfiguration.liveDropSpaceShare,
            MoveConfiguration.liveDropSpaceMaximumWidth
        )
    }

    private func markLiveChange(
        _ move: inout LiveColumnMove,
        target: NiriContainer,
        side: LiveColumnMove.Side
    ) -> LiveColumnMove.Step {
        move.lockedTarget = .init(columnId: target.id, side: side)
        move.phase = .settling
        return .changed
    }

    func liveDropSpace(for move: LiveColumnMove) -> NiriContainer? {
        guard let dropSpaceId = move.dropSpaceId else { return nil }
        return liveColumn(withId: dropSpaceId, in: move.workspaceId)
    }

    @inline(__always)
    private func openLiveDropSpace(
        for reorder: LiveColumnMove.Reorder,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriContainer? {
        guard case let .openDropSpace(existing, target) = reorder.kind,
              let root = root(for: context.workspaceId),
              root.children.contains(where: { $0 === target }),
              root.children.contains(where: { $0 === reorder.pinned })
        else { return nil }
        retargetActiveColumn(to: reorder.pinned, context: context, state: &state)
        let before = primaryPositions(context: context, state: state)
        let dropSpace = existing ?? {
            let column = NiriContainer()
            column.isLiveDropSpace = true
            if context.orientation == .horizontal {
                column.width = .fixed(liveDropSpaceWidth(context: context))
            } else {
                column.height = .fixed(liveDropSpaceWidth(context: context))
            }
            return column
        }()
        dropSpace.detach()
        guard let targetIndex = root.children.firstIndex(where: { $0 === target }) else { return nil }
        root.insertChild(dropSpace, at: reorder.side == .before ? targetIndex : targetIndex + 1)
        dropSpace.setCachedPrimarySpan(0, orientation: context.orientation)
        animateLivePinnedChange(from: before, pinning: reorder.pinned, context: context, state: &state)
        return dropSpace
    }

    private func closeLiveDropSpace(
        _ dropSpace: NiriContainer,
        anchor: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        retargetActiveColumn(to: anchor, context: context, state: &state)
        let before = primaryPositions(context: context, state: state)
        dropSpace.remove()
        animateLivePinnedChange(from: before, pinning: anchor, context: context, state: &state)
    }

    func animateLivePinnedChange(
        from before: [NodeId: CGFloat],
        pinning pinned: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        if let index = columnIndex(of: pinned, in: context.workspaceId) {
            state.activeColumnIndex = index
        }
        let after = primaryPositions(context: context, state: state)
        let drift = (after[pinned.id] ?? 0) - (before[pinned.id] ?? 0)
        for column in columns(in: context.workspaceId) {
            guard let previous = before[column.id], let current = after[column.id] else { continue }
            let displacement = previous - current + drift
            guard abs(displacement) > 0.001 else { continue }
            animateReorderedColumn(column, displacement: displacement, context: context)
        }
    }

    func liveColumnMoveHop(
        towardTrailingEdge: Bool,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriContainer? {
        guard var move = liveColumnMove,
              move.workspaceId == context.workspaceId,
              move.home != .stackSlot,
              let dragged = liveDraggedColumn(for: move),
              let root = root(for: context.workspaceId)
        else { return nil }
        defer { replaceLiveColumnMove(with: move) }
        let hinted = move.landing.flatMap { liveColumn(withId: $0.columnId, in: move.workspaceId) }
        if move.landing != nil {
            closeLiveLandingHint(move: &move, context: context, state: &state)
        }
        let dropSpace = liveDropSpace(for: move)
        let side: LiveColumnMove.Side = towardTrailingEdge ? .after : .before
        let columns = root.children.compactMap { $0 as? NiriContainer }
        guard let anchorIndex = columns.firstIndex(where: { $0 === (dropSpace ?? dragged) }) else { return nil }
        let primaryOrigin = context.primaryOrigin
        let primaryEnd = context.primaryEnd
        let placedById = liveColumnsByIdentity(context: context, state: state)
        let placedColumn: (NiriContainer) -> LiveColumnMove.StripColumn? = { placedById[ObjectIdentifier($0)] }
        let isWindow: (NiriContainer) -> Bool = {
            $0 !== dragged && !$0.isLiveDropSpace && placedColumn($0) != nil
        }
        let homeBeyondView = dropSpace == nil && hinted == nil && placedColumn(dragged).map { home in
            towardTrailingEdge ? home.minX >= primaryEnd - 0.5 : home.maxX <= primaryOrigin + 0.5
        } == true
        let ahead = liveColumnsAhead(of: anchorIndex, in: columns, wholeStrip: homeBeyondView, toward: side)
        let behindView: (LiveColumnMove.StripColumn) -> Bool = towardTrailingEdge
            ? { $0.maxX <= primaryOrigin + 0.5 }
            : { $0.minX >= primaryEnd - 0.5 }
        let onScreen: (LiveColumnMove.StripColumn) -> Bool = {
            $0.maxX > primaryOrigin + 0.5 && $0.minX < primaryEnd - 0.5
        }
        let windowsAhead = ahead.filter(isWindow).drop { placedColumn($0).map(behindView) ?? false }
        let reachable = windowsAhead.prefix { placedColumn($0).map(onScreen) ?? false }
        let passed = hinted ?? reachable.last ?? windowsAhead.first
        let hopsBesideHome = dropSpace == nil && move.originClosedToward != nil
        guard let beside = passed ?? (hopsBesideHome ? dragged : nil) else { return nil }
        let reorder = LiveColumnMove.Reorder(
            dragged: dragged,
            target: beside,
            side: side,
            pinned: beside,
            kind: .openDropSpace(existing: dropSpace, beside: beside)
        )
        guard let opened = openLiveDropSpace(for: reorder, context: context, state: &state) else { return nil }
        move.dropSpaceId = opened.id
        revealLiveDropSpace(opened, toward: side, context: context, state: &state)
        move.endSideDwell()
        _ = markLiveChange(&move, target: beside, side: side)
        return beside
    }

    private func liveColumnsByIdentity(
        context: NiriInteractionContext,
        state: ViewportState
    ) -> [ObjectIdentifier: LiveColumnMove.StripColumn] {
        Dictionary(
            liveColumnStrip(context: context, state: state).map { (ObjectIdentifier($0.column), $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func liveColumnsAhead(
        of anchorIndex: Int,
        in columns: [NiriContainer],
        wholeStrip: Bool,
        toward side: LiveColumnMove.Side
    ) -> [NiriContainer] {
        if wholeStrip {
            side == .after ? columns : columns.reversed()
        } else if side == .after {
            Array(columns[(anchorIndex + 1)...])
        } else {
            Array(columns[..<anchorIndex].reversed())
        }
    }

    private func revealLiveDropSpace(
        _ opened: NiriContainer,
        toward side: LiveColumnMove.Side,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let shift = liveEdgeRevealShift(
            showing: opened,
            checking: [side],
            slack: 0.5,
            strip: liveColumnStrip(context: context, state: state),
            context: context
        )
        animateLiveViewShift(shift, context: context, state: &state)
    }
}

extension NiriLayoutEngine {
    @discardableResult
    func placeLiveLanding(
        _ landing: LiveColumnMove.LandingSlot?,
        move: inout LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        guard let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow,
              let home = liveDraggedColumn(for: move),
              let source = findColumn(containing: window, in: move.workspaceId)
        else { return false }
        let target = landing.flatMap { liveColumn(withId: $0.columnId, in: move.workspaceId) }
        let affected = [source, target ?? home]
        retargetActiveColumn(to: home, context: context, state: &state)
        let columnsBefore = primaryPositions(context: context, state: state)
        let wasDeferred = window.deferredMinimumOrientation
        let placed = slideLiveWindows(in: affected, skipping: window, context: context) {
            clearLiveSpanOverrides(in: affected)
            window.deferredMinimumOrientation = target != nil && target !== home ? context.orientation : nil
            let hintBase = target.map { liveHintBaseSpans(in: $0, without: window, context: context) }
            restoreLiveMateHeight(&move)
            guard relocateLiveWindow(window, to: landing, from: source, move: &move, context: context) else {
                return false
            }
            shareLiveColumn(target, with: window, move: &move, context: context)
            keepLiveColumnWidths(landing: landing != nil, move: &move, context: context)
            if let hintBase, let target {
                applyLiveLandingHint(window, in: target, base: hintBase, context: context)
            }
            return true
        }
        guard placed else {
            window.deferredMinimumOrientation = wasDeferred
            return false
        }
        move.landing = landing
        animateLiveColumnChange(from: columnsBefore, anchoredOn: home, context: context, state: &state)
        return true
    }

    private func shareLiveColumn(
        _ column: NiriContainer?,
        with window: NiriWindow,
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) {
        guard let column, !column.isTabbed else { return }
        let mates = column.windowNodes.filter { $0 !== window }
        guard mates.count == 1, let mate = mates.first,
              mate.secondarySizing(orientation: context.orientation) != .default else { return }
        move.mateHeight = .init(
            windowId: mate.id,
            height: mate.secondarySizing(orientation: context.orientation),
            orientation: context.orientation
        )
        mate.setSecondarySizing(.default, orientation: context.orientation)
    }

    private func keepLiveColumnWidths(landing: Bool, move: inout LiveColumnMove, context: NiriInteractionContext) {
        let workspace = ensureState(for: move.workspaceId)
        guard landing else {
            if let kept = move.keptWidths {
                kept.restore(in: workspace)
                move.keptWidths = nil
            }
            return
        }
        if move.keptWidths == nil {
            move.keptWidths = .init(
                manualColumnCount: context.orientation == .horizontal ? workspace.manualWidthColumnCount : workspace
                    .manualHeightColumnCount,
                orientation: context.orientation
            )
        }
        let count = projectedColumns(in: move.workspaceId).filter { !$0.windows.isEmpty }.count
        if context.orientation == .horizontal { workspace.manualWidthColumnCount = count }
        else { workspace.manualHeightColumnCount = count }
    }

    private func restoreLiveMateHeight(_ move: inout LiveColumnMove) {
        guard let saved = move.mateHeight else { return }
        move.mateHeight = nil
        if let mate = findNode(by: saved.windowId, in: move.workspaceId) as? NiriWindow {
            saved.apply(to: mate)
        }
    }

    private func relocateLiveWindow(
        _ window: NiriWindow,
        to landing: LiveColumnMove.LandingSlot?,
        from source: NiriContainer,
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) -> Bool {
        guard let home = liveDraggedColumn(for: move) else { return false }
        let target = landing.flatMap { liveColumn(withId: $0.columnId, in: move.workspaceId) }
        if move.isWholeColumn, target != nil, target !== home {
            holdLiveTabs(of: home, except: window, move: &move)
        }
        let sourceActive = source !== home && source.isTabbed
            ? projectedActiveWindow(in: source, workspaceId: move.workspaceId)
            : nil
        if let landing, let target {
            guard insertLiveLanding(window, at: landing, in: target, home: home, context: context) else {
                return false
            }
            if target === home {
                move.ownWindowSizing.apply(to: window)
            }
        } else {
            returnLiveWindowHome(window, to: home, move: move, context: context)
            restoreHeldLiveTabs(to: home, around: window, move: &move, context: context)
        }
        if let sourceActive, source !== target, sourceActive.parent === source {
            activateWindow(sourceActive.id, in: move.workspaceId)
            source.setCachedPrimarySpan(0, orientation: context.orientation)
        }
        return true
    }

    private func insertLiveLanding(
        _ window: NiriWindow,
        at landing: LiveColumnMove.LandingSlot,
        in column: NiriContainer,
        home: NiriContainer,
        context: NiriInteractionContext
    ) -> Bool {
        guard let targetWindow = findNode(by: landing.targetWindowId, in: context.workspaceId) as? NiriWindow
        else { return false }
        let homeWidth = home.cachedPrimarySpan(orientation: context.orientation)
        let shownTab = column.isTabbed ? projectedActiveWindow(in: column, workspaceId: context.workspaceId) : nil
        guard stackWindow(
            window,
            beside: targetWindow,
            position: !column.isTabbed && landing.above ? .after : .before,
            removingEmptySource: false,
            in: context.workspaceId
        ) else { return false }
        if context.orientation == .vertical { window.windowWidth = .default }

        if let shownTab, shownTab.parent === column {
            activateWindow(shownTab.id, in: context.workspaceId)
            column.setCachedPrimarySpan(0, orientation: context.orientation)
        } else {
            window.isHiddenInTabbedMode = false
        }
        if projectedWindows(in: home, workspaceId: context.workspaceId).isEmpty, !home.isLiveHomeSpot {
            home.isLiveHomeSpot = true
            if context.orientation == .horizontal { home.width = .fixed(homeWidth) }
            else { home.height = .fixed(homeWidth) }
            home.setCachedPrimarySpan(0, orientation: context.orientation)
        }
        return true
    }

    private func holdLiveTabs(of home: NiriContainer, except window: NiriWindow, move: inout LiveColumnMove) {
        guard move.heldTabs.isEmpty, window.parent === home else { return }
        move.heldTabs = home.windowNodes.filter { $0 !== window }
        liveColumnMove?.heldTabs = move.heldTabs
        home.invalidateAxisSolveInputs()
    }

    private func restoreHeldLiveTabs(
        to home: NiriContainer,
        around window: NiriWindow,
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) {
        guard !move.heldTabs.isEmpty else { return }
        move.heldTabs = []
        liveColumnMove?.heldTabs = []
        activateWindow(window.id, in: move.workspaceId)
        home.invalidateAxisSolveInputs()
        home.setCachedPrimarySpan(0, orientation: context.orientation)
    }

    private func returnLiveWindowHome(
        _ window: NiriWindow,
        to home: NiriContainer,
        move: LiveColumnMove,
        context: NiriInteractionContext
    ) {
        if let source = window.parent as? NiriContainer, source.isTabbed {
            source.setCachedPrimarySpan(0, orientation: context.orientation)
        }
        home.insertChild(window, at: min(move.homeSlotIndex, home.windowNodes.count))
        move.ownWindowSizing.apply(to: window)
        window.isHiddenInTabbedMode = false
        if move.home == .stackSlot {
            activateWindow(window.id, in: move.workspaceId)
            home.setCachedPrimarySpan(0, orientation: context.orientation)
            return
        }
        home.isLiveHomeSpot = false
        restoreLiveSizing(move.ownSizing, to: home)
    }
}
