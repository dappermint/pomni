// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct LiveSpanOverride: Equatable {
    let span: CGFloat
    let ignoresMinimum: Bool
}

extension NiriLayoutEngine {
    func liveSpanOverrideInput(
        _ override: LiveSpanOverride,
        weight: CGFloat,
        minimum: CGFloat
    ) -> NiriAxisSolver.Input {
        NiriAxisSolver.Input(
            weight: max(0.1, weight),
            minConstraint: minimum,
            maxConstraint: 0,
            hasMaxConstraint: false,
            isConstraintFixed: false,
            hasFixedValue: true,
            fixedValue: override.span
        )
    }

    func liveCentreDecision(
        pointer: LiveColumnMove.Pointer,
        strip: [LiveColumnMove.StripColumn],
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) -> LiveColumnMove.Action? {
        let time = pointer.time
        switch liveCentreChoice(cursor: pointer.cursor, strip: strip, move: move, context: context) {
        case .keep:
            return move.landing != nil ? .nothing : nil
        case .home:
            move.endCentreDwell()
            return move.landing != nil ? .closeHint : nil
        case let .land(landing):
            move.endSideDwell()
            if move.landing != nil {
                guard landing != move.landing else { return .nothing }
                if landing.columnId == move.landing?.columnId {
                    return .showHint(landing)
                }
                return .switchHint(columnId: landing.columnId, dwellSince: time)
            }
            guard let time else { return nil }
            let since = move.dwell?.start(on: landing.columnId, in: .centre) ?? time
            move.dwell = .init(columnId: landing.columnId, region: .centre, since: since)
            let until = since + liveCentreStackDelay
            guard pointer.slowed || time >= until else { return .hovering(until: until) }
            return .showHint(landing)
        }
    }

    func liveCentreChoice(
        cursor: CGPoint,
        strip: [LiveColumnMove.StripColumn],
        move: LiveColumnMove,
        context: NiriInteractionContext
    ) -> LiveColumnMove.StackChoice {
        guard move.home != .stackSlot,
              !move.pointerInEdgeZone,
              let column = liveColumn(in: strip, at: cursor, ignoring: liveDropSpace(for: move), context: context),
              column.id != move.homeColumnId,
              let placed = strip.first(where: { $0.column === column }),
              let centre = liveCentreThird(
                  of: placed,
                  margin: move.landing?.columnId == column.id ? MoveConfiguration.liveCentreExitMargin : 0,
                  context: context
              ),
              centre.contains(context.primaryCoordinate(of: cursor))
        else { return .home }
        return liveStackChoice(cursor: cursor, strip: strip, move: move, context: context)
    }

    func liveCentreThird(
        of placed: LiveColumnMove.StripColumn,
        shiftedBy shift: CGFloat = 0,
        margin: CGFloat = 0,
        context: NiriInteractionContext
    ) -> Range<CGFloat>? {
        let minX = max(placed.minX, context.primaryOrigin + shift)
        let maxX = min(placed.maxX, context.primaryEnd + shift)
        guard maxX - minX >= MoveConfiguration.liveCentreMinimumWidth - 0.5 else { return nil }
        let third = (maxX - minX) / 3
        return (minX + third - margin) ..< (maxX - third + margin)
    }

    @discardableResult
    func showLiveLandingHint(
        _ landing: LiveColumnMove.LandingSlot,
        move: inout LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        guard placeLiveLanding(landing, move: &move, context: context, state: &state) else {
            return false
        }
        if let hinted = liveColumn(withId: landing.columnId, in: move.workspaceId) {
            closeOpenLiveDropSpace(move: &move, anchor: hinted, context: context, state: &state)
        }
        move.endSideDwell()
        move.lockedTarget = nil
        move.phase = .settling
        return true
    }

    func closeLiveLandingHint(
        move: inout LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        if move.landing != nil {
            placeLiveLanding(nil, move: &move, context: context, state: &state)
        }
        move.endSideDwell()
        move.phase = .settling
    }

    func liveLandingHintHeight(besideWindowCount count: Int, context: NiriInteractionContext) -> CGFloat {
        let share = count == 1
            ? MoveConfiguration.liveLandingHintSingleWindowShare
            : MoveConfiguration.liveLandingHintShare
        return max(context.secondarySpan * share, MoveConfiguration.liveLandingHintMinimumHeight)
    }

    func liveHintBaseSpans(
        in column: NiriContainer,
        without window: NiriWindow,
        context: NiriInteractionContext
    ) -> [NodeId: CGFloat] {
        let spans = liveWindowSpans(in: column, context: context)
        let others = spans.filter { $0.window !== window }
        let freed = spans.first(where: { $0.window === window }).map { $0.maxY - $0.minY + context.gaps } ?? 0
        let total = others.reduce(CGFloat.zero) { $0 + $1.maxY - $1.minY }
        var base: [NodeId: CGFloat] = [:]
        for span in others {
            let height = span.maxY - span.minY
            base[span.window.id] = height + (total > 0 ? freed * height / total : 0)
        }
        return base
    }

    func applyLiveLandingHint(
        _ window: NiriWindow,
        in column: NiriContainer,
        base: [NodeId: CGFloat],
        context: NiriInteractionContext
    ) {
        guard !column.isTabbed else { return }
        let windows = projectedWindows(in: column, workspaceId: context.workspaceId)
        guard let index = windows.firstIndex(where: { $0 === window }),
              windows.allSatisfy({ $0 === window || base[$0.id] != nil })
        else { return }
        let neighbours = [index - 1, index + 1].filter { windows.indices.contains($0) }.map { windows[$0] }
        guard !neighbours.isEmpty else { return }
        let hint = liveLandingHintHeight(besideWindowCount: windows.count - 1, context: context)
        let taken = (hint + context.gaps) / CGFloat(neighbours.count)
        for other in windows where other !== window {
            let height = base[other.id] ?? 0
            let span = neighbours.contains(where: { $0 === other }) ? height - taken : height
            other.liveSpanOverride = .init(span: max(1, span), ignoresMinimum: false)
        }
        window.liveSpanOverride = .init(span: hint, ignoresMinimum: true)
    }

    func releaseLiveLandingState(of move: LiveColumnMove) {
        guard let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow else { return }
        let wasDeferred = window.deferredMinimumOrientation
        window.deferredMinimumOrientation = nil
        guard let column = window.parent as? NiriContainer else { return }
        clearLiveSpanOverrides(in: [column])
        if let orientation = wasDeferred {
            if orientation == .horizontal {
                clampColumnWidthToBounds(column, in: move.workspaceId, motion: .disabled)
            } else {
                clampColumnHeightToBounds(column, in: move.workspaceId, motion: .disabled)
            }
        }
    }

    func clearLiveSpanOverrides(in columns: [NiriContainer]) {
        for column in columns {
            for window in column.windowNodes {
                window.liveSpanOverride = nil
            }
        }
    }
}

extension NiriLayoutEngine {
    private func liveHomePlacement(
        of move: LiveColumnMove,
        in strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> (home: NiriContainer, placed: LiveColumnMove.StripColumn)? {
        guard move.workspaceId == context.workspaceId,
              move.home != .stackSlot,
              let home = liveDraggedColumn(for: move),
              !home.hasPrimarySpanAnimation(orientation: context.orientation),
              let placed = strip.first(where: { $0.column === home })
        else { return nil }
        return (home, placed)
    }

    func liveClosingSlotDecision(
        windowMidX: CGFloat,
        strip: [LiveColumnMove.StripColumn],
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) -> LiveColumnMove.SlotResize? {
        guard let placement = liveHomePlacement(of: move, in: strip, context: context) else { return nil }
        let span = originLiveSlotSpan(
            placement.placed,
            of: move,
            windowMidX: windowMidX,
            strip: strip,
            context: context
        )
        move.originClosedToward = span.closedToward
        return liveSlotResize(placement, minX: span.minX, width: span.width)
    }

    private func originLiveSlotSpan(
        _ placed: LiveColumnMove.StripColumn,
        of move: LiveColumnMove,
        windowMidX: CGFloat,
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> LiveColumnMove.SlotSpan {
        let slot = move.narrowedSlot
        let fullWidth = slot?.fullWidth ?? placed.width
        let originMinX = placed.minX - (slot?.leftCut ?? 0)
        let closedCut = max(0, fullWidth + context.gaps)
        if let closedToward = move.originClosedToward {
            return .init(
                minX: closedToward == .after ? originMinX + closedCut : originMinX,
                width: fullWidth - closedCut,
                closedToward: closedToward
            )
        }
        let shift = windowMidX - (originMinX + fullWidth / 2)
        if let index = strip.firstIndex(where: { $0.column === placed.column }) {
            let ahead = shift < 0 ? strip[..<index] : strip[(index + 1)...]
            guard ahead.contains(where: { !$0.column.isLiveDropSpace }) else {
                return .init(minX: originMinX, width: fullWidth, closedToward: nil)
            }
        }
        let cut = min(abs(shift), closedCut)
        let closed: LiveColumnMove.Side? = cut >= closedCut - 0.5 ? (shift > 0 ? .after : .before) : nil
        return .init(minX: shift > 0 ? originMinX + cut : originMinX, width: fullWidth - cut, closedToward: closed)
    }

    private func liveSlotResize(
        _ placement: (home: NiriContainer, placed: LiveColumnMove.StripColumn),
        minX: CGFloat,
        width: CGFloat
    ) -> LiveColumnMove.SlotResize? {
        guard abs(width - placement.placed.width) > 0.5 else { return nil }
        return .init(home: placement.home, placed: placement.placed, minX: minX, width: width)
    }

    func closeLivePlace(
        _ column: NiriContainer,
        toward side: LiveColumnMove.Side,
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) {
        column.liveSlotSpan = nil
        column.setCachedPrimarySpan(0, orientation: context.orientation)
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )
        let fullWidth = column.cachedPrimarySpan(orientation: context.orientation)
        let closedCut = max(0, fullWidth + context.gaps)
        move.narrowedSlot = .init(
            columnId: column.id,
            fullWidth: fullWidth,
            orientation: context.orientation,
            leftCut: side == .after ? closedCut : 0
        )
        move.originClosedToward = side
        column.liveSlotSpan = .init(span: fullWidth - closedCut, orientation: context.orientation)
        column.setCachedPrimarySpan(fullWidth - closedCut, orientation: context.orientation)
    }

    func placeLiveSlot(
        _ resize: LiveColumnMove.SlotResize,
        in stripBefore: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> [LiveColumnMove.StripColumn]? {
        let home = resize.home
        guard var move = liveColumnMove else { return nil }
        let unchanged = (
            move: move,
            slotSpan: home.liveSlotSpan,
            cachedSpan: home.cachedPrimarySpan(orientation: context.orientation),
            state: state
        )
        let leftCut = resize.minX - resize.placed.minX
        var slot = move.narrowedSlot ?? .init(
            columnId: home.id,
            fullWidth: home.cachedPrimarySpan(orientation: context.orientation),
            orientation: context.orientation,
            leftCut: 0
        )
        slot.leftCut += leftCut
        move.narrowedSlot = slot
        move.phase = .settling
        liveColumnMove = move

        let columns = columns(in: context.workspaceId)
        let active = columns.indices.contains(state.activeColumnIndex) ? columns[state.activeColumnIndex] : home
        let before = primaryPositions(context: context, state: state)
        home.liveSlotSpan = .init(span: resize.width, orientation: context.orientation)
        home.setCachedPrimarySpan(resize.width, orientation: context.orientation)
        let after = primaryPositions(context: context, state: state)
        state.rebaseOffset(by: -((after[active.id] ?? 0) - (before[active.id] ?? 0)) - leftCut)
        let stripAfter = liveColumnStrip(context: context, state: state)
        guard stripAfter.contains(where: { $0.column === home }) else {
            liveColumnMove = unchanged.move
            home.liveSlotSpan = unchanged.slotSpan
            home.setCachedPrimarySpan(unchanged.cachedSpan, orientation: context.orientation)
            state = unchanged.state
            return nil
        }
        for placed in stripAfter where placed.column !== home {
            guard let previous = stripBefore.first(where: { $0.column === placed.column }),
                  abs(previous.minX - placed.minX) > 0.001
            else { continue }
            animateReorderedColumn(placed.column, displacement: previous.minX - placed.minX, context: context)
        }
        return stripAfter
    }

    func widenLiveSlot(_ slot: LiveColumnMove.NarrowedSlot, in workspaceId: WorkspaceDescriptor.ID?) {
        guard let workspaceId,
              let column = columns(in: workspaceId).first(where: { $0.id == slot.columnId }),
              column.liveSlotSpan != nil
        else { return }
        if column.windowNodes.isEmpty {
            column.liveSlotSpan = nil
        } else {
            restoreLiveSlotWidth(slot, of: column)
        }
    }

    func restoreLiveSlotWidth(_ slot: LiveColumnMove.NarrowedSlot, of column: NiriContainer) {
        column.liveSlotSpan = nil
        column.setCachedPrimarySpan(slot.fullWidth, orientation: slot.orientation)
    }
}

extension NiriLayoutEngine {
    func liveColumnMoveCloseLandingForEdgeScroll(context: NiriInteractionContext, state: inout ViewportState) -> Bool {
        assertSanctionedMutation()
        guard var move = liveColumnMove,
              move.workspaceId == context.workspaceId,
              move.landing != nil
        else { return false }
        defer { liveColumnMove = move }
        move.pointerHold = nil
        move.endCentreDwell()
        return placeLiveLanding(nil, move: &move, context: context, state: &state)
    }

    func liveWindowSpans(in column: NiriContainer, context: NiriInteractionContext) -> [LiveColumnMove.WindowSpan] {
        liveWindowSpans(
            in: column,
            windows: projectedWindows(in: column, workspaceId: context.workspaceId),
            context: context
        )
    }

    private func liveWindowSpans(
        in column: NiriContainer,
        windows: borrowing [NiriWindow],
        context: NiriInteractionContext
    ) -> [LiveColumnMove.WindowSpan] {
        guard !windows.isEmpty else { return [] }
        let isTabbed = column.isTabbed && windows.count > 1
        let horizontal = context.orientation == .horizontal
        let available = horizontal ? context.workingFrame.height : availableWindowWidth(
            in: column, projectedWindowCount: windows.count, workingFrame: context.workingFrame
        )
        let spans = resolveWindowSpans(
            container: column,
            windows: windows,
            axis: NiriAxisLayout(
                availableSpace: available,
                gap: context.gaps,
                isTabbed: isTabbed,
                orientation: context.orientation
            ),
            secondarySpanOverride: nil
        )
        var position = context.gaps + (horizontal
            ? context.workingFrame.minY
            : context.workingFrame.maxX - available)
        var result: [LiveColumnMove.WindowSpan] = []
        for (window, span) in zip(windows, spans) {
            result.append(.init(window: window, minY: position, maxY: position + span.value))
            if !isTabbed {
                position += span.value + context.gaps
            }
        }
        return result
    }

    func liveStackDropBegin(
        releasedAt release: CGRect?,
        move: LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        let dropped = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow
        guard let landing = move.landing,
              let window = dropped,
              let column = liveColumn(withId: landing.columnId, in: move.workspaceId),
              window.parent === column
        else {
            dropped?.deferredMinimumOrientation = nil
            if let parent = dropped?.parent as? NiriContainer {
                clearLiveSpanOverrides(in: [parent])
                if let dropped {
                    joinHeldLiveTabs(after: dropped, in: parent, move: move, context: context)
                }
            }
            endLiveColumnMove()
            return false
        }
        replaceLiveStackDrop(with: .init(
            workspaceId: move.workspaceId,
            windowId: move.windowId,
            homeColumnId: move.homeColumnId,
            dropSpaceId: move.dropSpaceId,
            targetColumnId: column.id,
            originalViewPosition: move.carry == nil ? move.originalViewPosition : nil
        ))
        endLiveColumnMove()
        slideLiveWindows(in: [column], skipping: window, context: context) {
            clearLiveSpanOverrides(in: [column])
            joinHeldLiveTabs(after: window, in: column, move: move, context: context)
        }
        widenLiveStackForDrop(
            column,
            for: window,
            home: liveColumn(withId: move.homeColumnId, in: move.workspaceId),
            context: context,
            state: &state
        )
        settleLiveWindow(window, in: column, releasedAt: release, context: context, state: &state)
        return true
    }

    func settleLiveWindow(
        _ window: NiriWindow,
        in column: NiriContainer,
        releasedAt release: CGRect?,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        activateWindow(window.id, in: context.workspaceId)
        retargetActiveColumn(to: column, context: context, state: &state)
        state.selectedNodeId = window.id
        if let release,
           let landed = liveWindowFrame(of: window, in: column, context: context, state: state)
        {
            animateLiveWindow(window, from: release, to: landed, leavingColumnVertically: true, context: context)
        }
    }

    func liveStackDropAbandon(in workspaceId: WorkspaceDescriptor.ID) {
        guard liveStackDrop?.workspaceId == workspaceId else { return }
        assertSanctionedMutation()
        endLiveStackDrop()
    }

    func liveStackDropFinish(context: NiriInteractionContext, state: inout ViewportState) -> Bool {
        assertSanctionedMutation()
        guard let drop = liveStackDrop, drop.workspaceId == context.workspaceId else { return false }
        guard let target = liveColumn(withId: drop.targetColumnId, in: drop.workspaceId) else {
            endLiveStackDrop()
            return false
        }
        let before = primaryPositions(context: context, state: state)
        endLiveStackDrop()
        animateLiveColumnChange(from: before, anchoredOn: target, context: context, state: &state)
        retargetActiveColumn(to: target, context: context, state: &state)
        if let original = drop.originalViewPosition,
           let landed = primaryPositions(context: context, state: state)[target.id],
           isLiveColumnFullyVisible(target, atOffset: original - landed, context: context, state: state)
        {
            var atOriginal = state
            atOriginal.jumpOffset(to: original - landed)
            let centring = fittingStripDrift(liveColumnStrip(context: context, state: atOriginal), context: context)
            state.animateToOffset(
                original - landed + (centring ?? 0),
                motion: context.motion,
                scale: displayScale(in: context.workspaceId)
            )
            return true
        }
        let revealed = state.viewOffset + liveEdgeRevealShift(
            showing: target,
            checking: [.before, .after],
            slack: 0,
            strip: liveColumnStrip(context: context, state: state),
            context: context
        )
        var final = liveDropFinalView(of: drop.windowId, settledAt: revealed, context: context, state: state)
        final.jumpOffset(to: final.viewOffset + liveStripEndsShift(context: context, state: final))
        state.animateToOffset(final.viewOffset, motion: context.motion, scale: displayScale(in: context.workspaceId))
        return true
    }

    private func liveStripEndsShift(context: NiriInteractionContext, state: ViewportState) -> CGFloat {
        let strip = liveColumnStrip(context: context, state: state)
        if let centred = fittingStripDrift(strip, context: context) {
            return centred
        }
        guard let ends = stripEndsDrift(strip: strip, context: context) else { return 0 }
        if ends.lowest > 0 {
            return ends.lowest
        }
        guard keptStripEndsDrift(strip: strip, context: context) != nil else { return 0 }
        return min(0, ends.highest)
    }

    func endLiveColumnMove() {
        replaceLiveColumnMove(with: nil)
    }

    func replaceLiveColumnMove(with move: LiveColumnMove?) {
        let previous = liveColumnMove
        liveColumnMove = move
        if let previous {
            releaseLivePlaceholders(of: previous)
        }
    }

    func endLiveStackDrop() {
        replaceLiveStackDrop(with: nil)
    }

    func replaceLiveStackDrop(with drop: LiveColumnMove.StackDrop?) {
        let previous = liveStackDrop
        liveStackDrop = drop
        if let previous {
            releaseLivePlaceholders(of: previous)
        }
    }

    private func releaseLivePlaceholders(of previous: LiveColumnMove) {
        if let slot = previous.narrowedSlot,
           liveColumnMove?.narrowedSlot?.columnId != slot.columnId,
           liveStackDrop?.homeColumnId != slot.columnId
        {
            widenLiveSlot(slot, in: previous.workspaceId)
        }
        if let dropSpaceId = previous.dropSpaceId,
           liveColumnMove?.dropSpaceId != dropSpaceId,
           liveStackDrop?.dropSpaceId != dropSpaceId
        {
            removeLivePlaceholder(dropSpaceId, in: previous.workspaceId)
        }
        if liveColumnMove == nil, liveStackDrop?.homeColumnId != previous.homeColumnId {
            removeLivePlaceholder(previous.homeColumnId, in: previous.workspaceId)
        }
        if liveColumnMove == nil, liveStackDrop?.windowId != previous.windowId {
            if let kept = previous.keptWidths {
                kept.restore(in: ensureState(for: previous.workspaceId))
            }
            if let saved = previous.mateHeight,
               let mate = findNode(by: saved.windowId, in: previous.workspaceId) as? NiriWindow,
               mate.secondarySizing(orientation: saved.orientation) != saved.height
            {
                saved.apply(to: mate)
            }
        }
    }

    private func releaseLivePlaceholders(of previous: LiveColumnMove.StackDrop) {
        if liveStackDrop?.homeColumnId != previous.homeColumnId {
            removeLivePlaceholder(previous.homeColumnId, in: previous.workspaceId)
        }
        if let dropSpaceId = previous.dropSpaceId, liveStackDrop?.dropSpaceId != dropSpaceId {
            removeLivePlaceholder(dropSpaceId, in: previous.workspaceId)
        }
    }

    func isLiveStackDropPending(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        liveStackDrop?.workspaceId == workspaceId
    }

    func slideLiveWindows<Result>(
        in columns: [NiriContainer],
        skipping skipped: NiriWindow,
        context: NiriInteractionContext,
        _ change: () -> Result
    ) -> Result {
        let before = liveWindowPlaces(in: columns, context: context)
        let result = change()
        let after = liveWindowPlaces(in: columns, context: context)
        for (id, previous) in before where id != skipped.id {
            guard let current = after[id],
                  let node = findNode(by: id, in: context.workspaceId) as? NiriWindow
            else { continue }
            animateLiveWindow(node, from: previous, to: current, context: context)
        }
        return result
    }

    func isLiveHeldTab(_ token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let heldTabs = liveColumnMove?.heldTabs, !heldTabs.isEmpty,
              liveColumnMove?.workspaceId == workspaceId
        else { return false }
        for tab in heldTabs where tab.token == token {
            return true
        }
        return false
    }

    func liveHeldTabTokens(in workspaceId: WorkspaceDescriptor.ID) -> Set<WindowToken> {
        guard let move = liveColumnMove, move.workspaceId == workspaceId, !move.heldTabs.isEmpty else { return [] }
        return Set(move.heldTabs.map(\.token))
    }

    func joinHeldLiveTabs(
        after window: NiriWindow,
        in column: NiriContainer,
        move: LiveColumnMove,
        context: NiriInteractionContext
    ) {
        guard !move.heldTabs.isEmpty else { return }
        var previous = window
        for tab in move.heldTabs where tab !== window && findNode(for: tab.token, in: move.workspaceId) === tab {
            tab.detach()
            column.insertAfter(tab, reference: previous)
            tab.isHiddenInTabbedMode = column.isTabbed
            previous = tab
        }
        guard !column.isTabbed else { return }
        for member in column.windowNodes {
            member.setSecondarySizing(.default, orientation: context.orientation)
        }
    }

    func liveStackChoice(
        cursor: CGPoint,
        strip: [LiveColumnMove.StripColumn],
        move: LiveColumnMove,
        context: NiriInteractionContext
    ) -> LiveColumnMove.StackChoice {
        guard let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow else { return .keep }
        guard let column = liveColumn(in: strip, at: cursor, ignoring: liveDropSpace(for: move), context: context),
              column.id != move.homeColumnId || move.home == .stackSlot,
              projectedWindows(in: column, workspaceId: move.workspaceId).contains(where: { $0 !== window })
        else { return .home }

        if column.isTabbed {
            guard let shown = projectedActiveWindow(in: column, workspaceId: move.workspaceId),
                  shown !== window else { return .home }
            return .land(.init(columnId: column.id, targetWindowId: shown.id, above: false))
        }
        let spans = liveWindowSpans(in: column, context: context)
        let secondary = context.secondaryCoordinate(of: cursor)
        guard let nearest = spans.min(by: { $0.distance(toY: secondary) < $1.distance(toY: secondary) })
        else { return .home }
        if nearest.window === window {
            return .keep
        }
        let others = spans.filter { $0.window !== window }
        guard let hitIndex = others.firstIndex(where: { $0.window === nearest.window }) else { return .home }
        let hit = others[hitIndex]
        let above = secondary >= (hit.minY + hit.maxY) / 2
        guard !above, hitIndex > 0 else {
            return .land(.init(columnId: column.id, targetWindowId: hit.window.id, above: above))
        }
        return .land(.init(columnId: column.id, targetWindowId: others[hitIndex - 1].window.id, above: true))
    }

    func isLiveStackSuppressed(
        at cursor: CGPoint,
        strip: [LiveColumnMove.StripColumn],
        move: LiveColumnMove,
        context: NiriInteractionContext
    ) -> Bool {
        guard let hold = move.pointerHold,
              let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow,
              let column = window.parent as? NiriContainer,
              liveColumn(in: strip, at: cursor, ignoring: liveDropSpace(for: move), context: context) === column
        else { return false }
        return hold.holds(at: cursor)
    }

    func holdsLiveStackSuppression(
        _ move: inout LiveColumnMove,
        at cursor: CGPoint,
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> Bool {
        guard move.pointerHold != nil else { return false }
        if isLiveStackSuppressed(at: cursor, strip: strip, move: move, context: context) { return true }
        move.pointerHold = nil
        return false
    }

    func armLiveStackSuppression(_ move: inout LiveColumnMove, at cursor: CGPoint, context: NiriInteractionContext) {
        guard let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow,
              let column = window.parent as? NiriContainer,
              !column.isTabbed
        else { return }
        let secondary = context.secondaryCoordinate(of: cursor)
        let slot = liveWindowSpans(in: column, context: context).first { $0.window === window }
        if slot?.contains(y: secondary) != true {
            move.pointerHold = .init(point: cursor)
        }
    }

    func liveWindowPlaces(
        in columns: [NiriContainer],
        context: NiriInteractionContext
    ) -> [NodeId: CGRect] {
        var places: [NodeId: CGRect] = [:]
        for column in columns {
            let windows = projectedWindows(in: column, workspaceId: context.workspaceId)
            let tilesX = projectedTilesOrigin(displayMode: column.displayMode, visibleWindowCount: windows.count).x
            for span in liveWindowSpans(in: column, windows: windows, context: context) {
                places[span.window.id] = context.orientation == .horizontal
                    ? CGRect(x: tilesX, y: span.minY, width: 0, height: span.maxY - span.minY)
                    : CGRect(x: span.minY, y: 0, width: span.maxY - span.minY, height: 0)
            }
        }
        return places
    }

    func liveWindowFrame(
        of window: NiriWindow,
        in column: NiriContainer,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> CGRect? {
        let scale = displayScale(in: context.workspaceId)
        let strip = liveColumnStrip(context: context, state: state, pixelAlignedAt: scale)
        guard let placed = strip.first(where: { $0.column === column }),
              let place = liveWindowPlaces(in: [column], context: context)[window.id]
        else { return nil }
        let frame = context.orientation == .horizontal
            ? CGRect(x: placed.minX + place.minX, y: place.minY, width: placed.width - place.minX, height: place.height)
            : CGRect(x: place.minX, y: placed.minX, width: place.width, height: placed.width)
        return frame.roundedToPhysicalPixels(scale: scale)
    }

    func animateLiveViewShift(_ shift: CGFloat, context: NiriInteractionContext, state: inout ViewportState) {
        guard abs(shift) > 0.001 else { return }
        state.animateToOffset(
            state.viewOffset + shift,
            motion: context.motion,
            scale: displayScale(in: context.workspaceId)
        )
    }

    func animateLiveWindow(
        _ window: NiriWindow,
        from previous: CGRect,
        to current: CGRect,
        leavingColumnVertically: Bool = false,
        context: NiriInteractionContext
    ) {
        let displacement = CGPoint(x: previous.minX - current.minX, y: previous.minY - current.minY)
        let heightDelta = previous.height - current.height
        let moves = abs(displacement.x) > 0.001 || abs(displacement.y) > 0.001
        let resizesHeight = previous.height > 0 && abs(heightDelta) > 0.5
        let widthDelta = previous.width - current.width
        let resizesWidth = context.orientation == .vertical && previous.width > 0 && abs(widthDelta) > 0.5
        guard moves || resizesHeight || resizesWidth else { return }
        let config = context.motion.scaled(windowMovementAnimationConfig)
        let refreshRate = displayRefreshRate(in: context.workspaceId)
        if moves {
            window.animateMoveFrom(
                displacement: displacement,
                leavingColumnIn: leavingColumnVertically ? context.orientation : nil,
                clock: animationClock,
                config: config,
                displayRefreshRate: refreshRate,
                animated: context.motion.animationsEnabled
            )
        }
        if resizesHeight {
            window.animateHeightFrom(
                delta: heightDelta,
                clock: animationClock,
                config: config,
                displayRefreshRate: refreshRate,
                animated: context.motion.animationsEnabled
            )
        }
        if resizesWidth {
            window.animateWidthFrom(
                delta: widthDelta,
                clock: animationClock,
                config: config,
                displayRefreshRate: refreshRate,
                animated: context.motion.animationsEnabled
            )
        }
    }
}

extension NiriLayoutEngine {
    func liveInStackDecision(
        cursor: CGPoint,
        strip: [LiveColumnMove.StripColumn],
        move: inout LiveColumnMove,
        context: NiriInteractionContext
    ) -> LiveColumnMove.Action {
        guard let home = liveDraggedColumn(for: move),
              let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow,
              let placed = strip.first(where: { $0.column === home })
        else { return .nothing }

        if let leaving = liveStackLeaveSide(placed, at: context.primaryCoordinate(of: cursor), move: move) {
            return .leaveStack(towardTrailingSide: leaving == .after)
        }
        guard !holdsLiveStackSuppression(&move, at: cursor, strip: strip, context: context) else { return .nothing }
        guard let index = liveSlotTarget(at: cursor, in: home, window: window, context: context) else {
            return .nothing
        }
        return .moveInStack(window, home: home, index: index)
    }

    private func liveStackLeaveSide(
        _ placed: LiveColumnMove.StripColumn,
        at x: CGFloat,
        move: LiveColumnMove
    ) -> LiveColumnMove.Side? {
        let inset = !move.pullsTab
            ? placed.width * max(0, 0.5 - MoveConfiguration.liveStackLeaveOutsideShare)
            : 0
        if x >= placed.maxX - inset { return .after }
        if x < placed.minX + inset { return .before }
        return nil
    }

    func liveInStackEnd(
        releasedAt release: CGRect?,
        move: LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        endLiveColumnMove()
        guard let home = liveDraggedColumn(for: move),
              let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow,
              window.parent === home
        else { return true }
        settleLiveWindow(window, in: home, releasedAt: release, context: context, state: &state)
        return true
    }

    func restoreLiveOriginalSlot(_ move: inout LiveColumnMove, context: NiriInteractionContext) {
        let original = move.originalSlot
        guard let column = liveColumn(withId: original.columnId, in: move.workspaceId),
              let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow
        else { return }
        let current = liveDraggedColumn(for: move)
        if window.parent !== column || column.windowNodes.firstIndex(where: { $0 === window }) != original.index {
            column.insertChild(window, at: original.index)
            column.setCachedPrimarySpan(0, orientation: context.orientation)
        }
        original.windowSizing.apply(to: window)
        if column.displayMode != original.displayMode {
            column.displayMode = original.displayMode
            column.setCachedPrimarySpan(0, orientation: context.orientation)
        }
        column.setActiveTileIdx(original.activeTileIdx)
        updateTabbedColumnVisibility(column: column)
        if let current, current !== column, current.windowNodes.isEmpty {
            current.remove()
        }
        move.setHome(
            columnId: column.id,
            inStack: projectedWindows(in: column, workspaceId: move.workspaceId).count > 1 && !move.isWholeColumn
        )
        move.homeSlotIndex = original.index
        move.ownWindowSizing = original.windowSizing
    }

    func liveColumnMoveDetachTab(
        towardTrailingSide: Bool,
        cursor: CGPoint,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        guard var move = liveColumnMove, move.pullsTab, move.home == .stackSlot, move.workspaceId == context.workspaceId
        else { return false }
        defer { liveColumnMove = move }
        return leaveLiveStack(
            towardTrailingSide: towardTrailingSide,
            cursor: cursor,
            move: &move,
            context: context,
            state: &state
        )
    }

    func liveDraggedWindow(in workspaceId: WorkspaceDescriptor.ID) -> (token: WindowToken, floatingFrame: CGRect?)? {
        guard let move = liveColumnMove, move.workspaceId == workspaceId else { return nil }
        return (move.windowToken, move.floatingFrame)
    }

    func liveFloatingFrame(for token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> CGRect? {
        guard let move = liveColumnMove, move.windowToken == token, move.workspaceId == workspaceId else {
            return nil
        }
        return move.floatingFrame
    }

    private func liveSlotTarget(
        at cursor: CGPoint,
        in home: NiriContainer,
        window: NiriWindow,
        context: NiriInteractionContext
    ) -> Int? {
        guard !home.isTabbed else { return nil }
        let spans = liveWindowSpans(in: home, context: context)
        let secondary = context.secondaryCoordinate(of: cursor)
        guard !spans.contains(where: { $0.window === window && $0.contains(y: secondary) }),
              let mate = spans.first(where: { $0.window !== window && $0.contains(y: secondary) })
        else { return nil }
        return home.windowNodes.firstIndex { $0 === mate.window }
    }

    func moveLiveSlot(
        _ window: NiriWindow,
        in home: NiriContainer,
        to index: Int,
        context: NiriInteractionContext
    ) {
        slideLiveWindows(in: [home], skipping: window, context: context) {
            home.insertChild(window, at: index)
            activateWindow(window.id, in: context.workspaceId)
        }
    }

    func leaveLiveStack(
        towardTrailingSide: Bool,
        cursor: CGPoint,
        move: inout LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        guard let home = liveDraggedColumn(for: move),
              let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow,
              let root = root(for: move.workspaceId),
              let homeIndex = root.children.firstIndex(where: { $0 === home })
        else { return false }
        let screenBefore = liveScreenPositions(context: context, state: state)
        let positionsBefore = primaryPositions(context: context, state: state)
        let column = slideLiveWindows(in: [home], skipping: window, context: context) {
            detachLiveWindow(
                window,
                from: home,
                at: towardTrailingSide ? homeIndex + 1 : homeIndex,
                sizing: move.ownSizing,
                context: context
            )
        }
        let side: LiveColumnMove.Side = towardTrailingSide ? .after : .before
        move.setHome(columnId: column.id, inStack: false)
        move.homeSlotIndex = 0
        move.ownWindowSizing = .init(height: .default, windowWidth: .default)
        closeLivePlace(column, toward: side, move: &move, context: context)

        rebaseLiveView(from: positionsBefore, anchoredOn: column, context: context, state: &state)
        keepLiveColumnStill(home, screenBefore: screenBefore, context: context, state: &state)
        animateLiveColumns(from: screenBefore, skipping: column, context: context, state: state)
        move.endSideDwell()
        let strip = liveColumnStrip(context: context, state: state)
        let pin = liveDropSpacePin(
            leaving: column,
            beside: home,
            heading: move.heading,
            strip: strip,
            at: context.primaryCoordinate(of: cursor)
        )
        _ = applyLiveReorder(
            .init(
                dragged: column,
                target: home,
                side: side,
                pinned: pin.pinned,
                kind: .openDropSpace(existing: nil, beside: column)
            ),
            cursor: cursor,
            move: &move,
            context: context,
            state: &state
        )
        move.lockedTarget = liveTargetLock(under: pin.under, cursor: cursor, strip: strip, context: context)
        return true
    }

    private func detachLiveWindow(
        _ window: NiriWindow,
        from home: NiriContainer,
        at index: Int,
        sizing: NiriContainerSizingState,
        context: NiriInteractionContext
    ) -> NiriContainer {
        let column = NiriContainer()
        root(for: context.workspaceId)?.insertChild(column, at: index)
        initializeNewContainerSizing(column, in: context.workspaceId, initialState: sizing)
        moveWindowToColumn(window, from: home, to: column, in: context.workspaceId)
        if home.isTabbed, home.windowNodes.count == 1 {
            home.displayMode = .normal
            updateTabbedColumnVisibility(column: home)
        }
        home.setCachedPrimarySpan(0, orientation: context.orientation)
        return column
    }

    private func animateLiveColumns(
        from screenBefore: [NodeId: CGFloat],
        skipping skipped: NiriContainer,
        context: NiriInteractionContext,
        state: ViewportState
    ) {
        let screenAfter = liveScreenPositions(context: context, state: state)
        for column in columns(in: context.workspaceId) where column !== skipped {
            guard let previous = screenBefore[column.id], let current = screenAfter[column.id] else { continue }
            let displacement = previous - current
            guard abs(displacement) > 0.001 else { continue }
            animateReorderedColumn(column, displacement: displacement, context: context)
        }
    }

    private func keepLiveColumnStill(
        _ column: NiriContainer,
        screenBefore: [NodeId: CGFloat],
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        guard let previous = screenBefore[column.id],
              let current = liveScreenPositions(context: context, state: state)[column.id]
        else { return }
        state.rebaseOffset(by: current - previous)
    }

    private func liveScreenPositions(context: NiriInteractionContext, state: ViewportState) -> [NodeId: CGFloat] {
        Dictionary(
            liveColumnStrip(context: context, state: state).map { ($0.column.id, $0.minX) },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

extension NiriLayoutEngine {
    func widenLiveStackForDrop(
        _ column: NiriContainer,
        for window: NiriWindow,
        home: NiriContainer?,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let before = columnScreenSpan(column, context: context, state: state)
        window.deferredMinimumOrientation = nil
        guard let before else { return }
        let startWidth = before.upperBound - before.lowerBound
        let wanted = context.orientation == .horizontal
            ? projectedWidthBounds(for: column, workspaceId: context.workspaceId).min
            : projectedHeightBounds(for: column, workspaceId: context.workspaceId).min
        guard wanted > startWidth + 0.5 else { return }
        beginManualPrimarySpanResize(column, in: context.workspaceId, orientation: context.orientation)
        applyPrimarySpanResize(wanted, to: column, orientation: context.orientation)
        let finalWidth = column.cachedPrimarySpan(orientation: context.orientation)
        let after = columnScreenSpan(column, context: context, state: state)
        column.setCachedPrimarySpan(startWidth, orientation: context.orientation)
        if context.orientation == .horizontal {
            column.animateWidthTo(
                newWidth: finalWidth,
                clock: animationClock,
                config: context.motion.scaled(windowMovementAnimationConfig),
                displayRefreshRate: displayRefreshRate(in: context.workspaceId),
                animated: context.motion.animationsEnabled
            )
        } else {
            column.animateHeightTo(
                newHeight: finalWidth,
                clock: animationClock,
                config: context.motion.scaled(windowMovementAnimationConfig),
                displayRefreshRate: displayRefreshRate(in: context.workspaceId),
                animated: context.motion.animationsEnabled
            )
        }
        column.growsTowardLeadingEdge = liveStackGrowsTowardHome(column, home: home, in: context.workspaceId)
        guard let after, column.growsTowardLeadingEdge else { return }
        animateLiveViewShift(after.upperBound - before.upperBound, context: context, state: &state)
    }

    func anchoredToTrailingEdge(
        _ frame: CGRect,
        of window: NiriWindow,
        in column: NiriContainer,
        orientation: Monitor.Orientation
    ) -> CGRect {
        guard column.growsTowardLeadingEdge else { return frame }
        guard column.hasPrimarySpanAnimation(orientation: orientation) else {
            column.growsTowardLeadingEdge = false
            return frame
        }
        let minimum = window.constraints.normalized().minSize
        if orientation == .horizontal {
            guard minimum.width > frame.width + 0.5 else { return frame }
            return CGRect(x: frame.maxX - minimum.width, y: frame.minY, width: minimum.width, height: frame.height)
        }
        guard minimum.height > frame.height + 0.5 else { return frame }
        return CGRect(x: frame.minX, y: frame.maxY - minimum.height, width: frame.width, height: minimum.height)
    }

    private func liveStackGrowsTowardHome(
        _ column: NiriContainer,
        home: NiriContainer?,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let home,
              let homeIndex = columnIndex(of: home, in: workspaceId),
              let columnIndex = columnIndex(of: column, in: workspaceId)
        else { return false }
        return homeIndex < columnIndex
    }
}
