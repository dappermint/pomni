// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

extension NiriLayoutEngine {
    @discardableResult
    func alignColumn(
        _ alignment: ColumnAlignment, context: NiriInteractionContext, state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )
        let scale = displayScale(in: context.workspaceId)
        let viewFrame = monitorForWorkspace(context.workspaceId)?.frame
        return withProjectedViewport(
            state: &state,
            context: context
        ) { columns, projectedState in
            guard alignment == .center
                || singleWindowLayoutContext(in: context.workspaceId) == nil
                && !centresWholeStrip(columns, context: context)
            else { return false }
            let singleOrigin = singleWindowGestureOrigin(context: context)
            projectedState.rebaseOffset(by: singleOrigin)
            defer { projectedState.rebaseOffset(by: -singleOrigin) }
            let activeIndex = projectedState.activeColumnIndex.clamped(to: 0 ... columns.count - 1)
            projectedState.activeColumnIndex = activeIndex
            cancelInteractiveResize(for: columns[activeIndex], in: context.workspaceId)
            let targetOffset = projectedState.computeAlignedOffset(
                alignment,
                containerIndex: activeIndex,
                containers: columns,
                context: context,
                viewFrame: viewFrame,
                scale: scale
            )
            projectedState.preservesGestureOffset = false
            if targetOffset != projectedState.viewOffset {
                projectedState.fullscreenViewportRestore = nil
            }
            projectedState.explicitAlignment = projectedState.selectedNodeId == nil ? nil : alignmentToPreserve(
                alignment, columns: columns, activeIndex: activeIndex, context: context
            )
            projectedState.animateToOffset(
                targetOffset,
                motion: context.motion,
                scale: scale
            )
            return true
        } ?? false
    }

    private func alignmentToPreserve(
        _ alignment: ColumnAlignment, columns: [NiriContainer], activeIndex: Int, context: NiriInteractionContext
    ) -> NiriExplicitAlignment? {
        if alignment == .center {
            guard let start = fittingStripStart(columns, context: context) else { return nil }
            return .center(stripStart: start, columnIndex: activeIndex)
        }
        return effectiveSettings(in: context.workspaceId).centerFocusedColumn == .always ? .edge : nil
    }

    @discardableResult
    func centerVisibleColumns(context: NiriInteractionContext, state: inout ViewportState) -> Bool {
        assertSanctionedMutation()
        let settings = effectiveSettings(in: context.workspaceId)
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )
        let scale = displayScale(in: context.workspaceId)
        let viewFrame = monitorForWorkspace(context.workspaceId)?.frame
        return withProjectedViewport(
            state: &state,
            context: context
        ) { columns, projectedState in
            let singleOrigin = singleWindowGestureOrigin(context: context)
            projectedState.rebaseOffset(by: singleOrigin)
            defer { projectedState.rebaseOffset(by: -singleOrigin) }
            guard projectedState.preservesGestureOffset
                || (settings.centerFocusedColumn != .always
                    && (!settings.alwaysCenterSingleColumn || columns.count > 1))
            else {
                return false
            }

            let activeIndex = projectedState.activeColumnIndex.clamped(to: 0 ... columns.count - 1)
            projectedState.activeColumnIndex = activeIndex
            guard let targetOffset = centeredVisibleColumnsTarget(
                columns: columns, state: projectedState, context: context, viewFrame: viewFrame, scale: scale
            ) else { return false }
            cancelInteractiveResize(for: columns[activeIndex], in: context.workspaceId)

            if targetOffset != projectedState.viewOffset {
                projectedState.fullscreenViewportRestore = nil
            }
            projectedState.animateToOffset(targetOffset, motion: context.motion, scale: scale)
            projectedState.ensureContainerVisible(
                containerIndex: activeIndex,
                containers: columns,
                context: context,
                centerMode: settings.centerFocusedColumn,
                alwaysCenterSingleColumn: settings.alwaysCenterSingleColumn,
                scale: scale,
                viewFrame: viewFrame
            )
            return true
        } ?? false
    }

    private func centeredVisibleColumnsTarget(
        columns: [NiriContainer],
        state: ViewportState,
        context: NiriInteractionContext,
        viewFrame: CGRect?,
        scale: CGFloat
    ) -> CGFloat? {
        let viewportSpan: CGFloat = switch context.orientation {
        case .horizontal: context.workingFrame.width
        case .vertical: context.workingFrame.height
        }

        if let target = centeredVisibleColumnsOffset(
            columns: columns,
            state: state,
            geometry: NiriViewportGeometry(
                gap: context.gaps,
                viewportSpan: viewportSpan,
                orientation: context.orientation,
                workingArea: context.workingFrame,
                viewFrame: viewFrame,
                scale: scale
            )
        ) {
            return target
        }
        guard state.preservesGestureOffset else { return nil }
        return state.computeAlignedOffset(
            .center,
            containerIndex: state.activeColumnIndex,
            containers: columns,
            context: context,
            viewFrame: viewFrame,
            scale: scale
        )
    }

    private func centeredVisibleColumnsOffset(
        columns: [NiriContainer],
        state: ViewportState,
        geometry: NiriViewportGeometry
    ) -> CGFloat? {
        let areas = ViewportFittingAreas(geometry: geometry)
        let gap = geometry.gap
        let sizeKeyPath = areas.orientation.settledSpanKeyPath
        let activePosition = state.containerPosition(
            at: state.activeColumnIndex,
            containers: columns,
            gap: gap,
            sizeKeyPath: sizeKeyPath
        )
        let viewStart = activePosition + state.viewOffset
        let workingStart = areas.origin(of: areas.working)
        let workingSpan = areas.span(of: areas.working)

        var spanTaken: CGFloat = 0
        var firstVisiblePosition: CGFloat?
        var activeContainerPosition: CGFloat?

        for (idx, column) in columns.enumerated() {
            let position = state.containerPosition(
                at: idx,
                containers: columns,
                gap: gap,
                sizeKeyPath: sizeKeyPath
            )
            if position < viewStart + workingStart + gap {
                continue
            }

            if firstVisiblePosition == nil {
                firstVisiblePosition = position
            }

            let span = column[keyPath: sizeKeyPath]
            if viewStart + workingStart + workingSpan < position + span + gap {
                break
            }

            if idx == state.activeColumnIndex {
                activeContainerPosition = position
            }

            spanTaken += span + gap
        }

        guard let firstVisiblePosition, let activeContainerPosition else { return nil }
        let freeSpace = workingSpan - spanTaken + gap
        let newViewStart = firstVisiblePosition - freeSpace / 2 - workingStart
        return newViewStart - activeContainerPosition
    }
}

extension NiriLayoutEngine {
    func focusTarget(
        direction: Direction,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        if direction.primaryStep(for: context.orientation) != nil {
            return moveSelectionCrossContainer(
                direction: direction,
                currentSelection: currentSelection,
                context: context,
                state: &state,
                orientation: context.orientation
            )
        }

        let target = moveSelectionWithinContainer(
            direction: direction,
            currentSelection: currentSelection,
            orientation: context.orientation,
            workspaceId: context.workspaceId
        )

        if let target {
            ensureSelectionVisible(
                node: target,
                context: context,
                state: &state
            )
        }
        return target
    }

    private func focusCombined(
        verticalDirection: Direction,
        horizontalDirection: Direction,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState,
        targetRowIndex: Int? = nil
    ) -> NiriNode? {
        if let target = moveSelectionVertical(
            direction: verticalDirection,
            currentSelection: currentSelection,
            in: context.workspaceId
        ) {
            ensureSelectionVisible(
                node: target,
                context: context,
                state: &state
            )
            return target
        }

        return moveSelectionHorizontal(
            direction: horizontalDirection,
            currentSelection: currentSelection,
            context: context,
            state: &state,
            targetRowIndex: targetRowIndex
        )
    }

    func focusDownOrLeft(
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        return focusCombined(
            verticalDirection: .down,
            horizontalDirection: .left,
            currentSelection: currentSelection,
            context: context,
            state: &state,
            targetRowIndex: Int.max
        )
    }

    func focusUpOrRight(
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        return focusCombined(
            verticalDirection: .up,
            horizontalDirection: .right,
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    private func focusColumnByIndex(
        _ targetIndex: Int,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        let columns = projectedColumns(in: context.workspaceId)
        guard columns.indices.contains(targetIndex) else { return nil }

        if let currentWindow = currentSelection as? NiriWindow,
           !isExcludedFromProjection(currentWindow.token, in: context.workspaceId),
           let currentColumn = column(of: currentSelection)
        {
            updateActiveTileIdx(for: currentSelection.id, in: currentColumn)
        }

        state.activatePrevColumnOnRemoval = nil

        let targetColumn = columns[targetIndex]
        let windows = targetColumn.windows
        guard !windows.isEmpty else { return nil }

        let target = projectedActiveWindow(in: targetColumn) ?? windows[0]
        ensureSelectionVisible(
            node: target,
            context: context,
            state: &state
        )
        return target
    }

    func focusColumnFirst(
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        return focusColumnByIndex(
            0,
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    func focusColumnLast(
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        let columns = projectedColumns(in: context.workspaceId)
        guard !columns.isEmpty else { return nil }
        return focusColumnByIndex(
            columns.count - 1,
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    func focusColumn(
        _ columnIndex: Int,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        return focusColumnByIndex(
            columnIndex,
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    func focusWindowInColumn(
        _ windowIndex: Int,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        return focusWindowAtNiriIndex(
            windowIndex,
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    func focusWindowTop(
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        return focusWindowAtVisualIndex(
            0,
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    func focusWindowBottom(
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        return focusWindowAtVisualIndex(
            Int.max,
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    func focusWindowDownOrTop(
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        if let target = moveSelectionVertical(
            direction: .down,
            currentSelection: currentSelection,
            in: context.workspaceId
        ) {
            ensureSelectionVisible(
                node: target,
                context: context,
                state: &state
            )
            return target
        }

        return focusWindowTop(
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    func focusWindowUpOrBottom(
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        assertSanctionedMutation()
        if let target = moveSelectionVertical(
            direction: .up,
            currentSelection: currentSelection,
            in: context.workspaceId
        ) {
            ensureSelectionVisible(
                node: target,
                context: context,
                state: &state
            )
            return target
        }

        return focusWindowBottom(
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    private func focusWindowAtNiriIndex(
        _ oneBasedWindowIndex: Int,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        let visualIndex = oneBasedWindowIndex <= 1 ? 0 : oneBasedWindowIndex - 1
        return focusWindowAtVisualIndex(
            visualIndex,
            currentSelection: currentSelection,
            context: context,
            state: &state
        )
    }

    private func focusWindowAtVisualIndex(
        _ visualIndex: Int,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriNode? {
        guard let currentColumn = column(of: currentSelection) else { return nil }

        let windows = projectedWindows(in: currentColumn, workspaceId: context.workspaceId)
        guard !windows.isEmpty else { return nil }

        let clampedVisualIndex = min(max(visualIndex, 0), windows.count - 1)
        let projectedStorageIndex = windows.count - 1 - clampedVisualIndex
        let target = windows[projectedStorageIndex]
        guard let durableStorageIndex = currentColumn.windowNodes.firstIndex(where: { $0 === target }) else {
            return nil
        }
        currentColumn.setActiveTileIdx(durableStorageIndex)
        if currentColumn.isTabbed {
            updateTabbedColumnVisibility(column: currentColumn)
        }

        ensureSelectionVisible(
            node: target,
            context: context,
            state: &state
        )
        return target
    }

    func focusPrevious(
        currentNodeId: NodeId?,
        context: NiriInteractionContext,
        state: inout ViewportState,
        limitToWorkspace: Bool = true
    ) -> NiriWindow? {
        assertSanctionedMutation()
        let searchWorkspaceId = limitToWorkspace ? context.workspaceId : nil
        guard let previousWindow = findMostRecentlyFocusedWindow(
            excluding: currentNodeId,
            in: searchWorkspaceId
        ) else {
            return nil
        }

        state.activatePrevColumnOnRemoval = nil

        ensureSelectionVisible(
            node: previousWindow,
            context: context,
            state: &state
        )

        return previousWindow
    }
}

struct ColumnCentreCycle {
    static let nearPresetShare: CGFloat = 0.02

    let orientation: Monitor.Orientation
    let centre: CGFloat
    let columnIndex: Int?
    let followedPresetIndex: Int?
    var presetStop: Int?
    var spec: ProportionalSize
    var presetIndex: Int?
    var isFullSpan: Bool
    var span: ClosedRange<CGFloat>?
    var widthRecheckMidpoint: CGFloat?

    func continues(
        _ column: NiriContainer, at index: Int?, span current: ClosedRange<CGFloat>, orientation: Monitor.Orientation
    ) -> Bool {
        guard self.orientation == orientation, let span,
              abs(span.lowerBound - current.lowerBound) < 2,
              abs(span.upperBound - current.upperBound) < 2
        else { return false }
        let horizontal = orientation == .horizontal
        return (horizontal ? column.width : column.height) == spec
            && (horizontal ? column.presetWidthIdx : nil) == presetIndex
            && (horizontal ? column.isFullWidth : column.isFullHeight) == isFullSpan && index == columnIndex
    }

    func nextPresetStop(forwards: Bool, presetCount: Int) -> Int {
        if let presetStop {
            return (presetStop + (forwards ? 1 : presetCount - 1)) % presetCount
        }
        guard let followedPresetIndex else { return forwards ? 0 : presetCount - 1 }
        return forwards ? (followedPresetIndex + 1) % presetCount : followedPresetIndex
    }
}

struct ColumnSpanBeforeFull: Equatable {
    let orientation: Monitor.Orientation
    let spec: ProportionalSize
    let presetIndex: Int?
    let hadManualSpan: Bool
    let centre: CGFloat?

    func restoreManualOverride(on column: NiriContainer) {
        if orientation == .horizontal {
            column.hasManualSingleWindowWidthOverride = hadManualSpan
        } else {
            column.hasManualSingleWindowHeightOverride = hadManualSpan
        }
    }
}

extension NiriLayoutEngine {
    @discardableResult
    func toggleColumnFullSpanAndBack(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        let horizontal = context.orientation == .horizontal
        let spec = horizontal ? column.width : column.height
        let presetIndex = horizontal ? column.presetWidthIdx : nil
        let isFull = horizontal ? column.isFullWidth : column.isFullHeight
        let full = ProportionalSize.proportion(1)
        if let before = column.spanBeforeFull, before.orientation == context.orientation, spec == full,
           presetIndex == nil, !isFull
        {
            column.centreCycle = nil
            setContainerPrimarySpan(
                column,
                to: before.spec,
                presetIndex: before.presetIndex,
                context: context,
                state: &state
            )
            before.restoreManualOverride(on: column)
            if let centre = before.centre {
                centreAfterSpanToggle(column, on: centre, context: context, state: &state)
            }
            return true
        }
        let settled = horizontal ? column.settledWidth : column.settledHeight
        let pixels = settled > 0 ? settled : spanPixels(
            spec,
            for: column,
            context: context
        )
        guard !isFull, spec != full,
              pixels < spanPixels(full, for: column, context: context) - 1
        else { return false }
        let centre = settledScreenSpan(of: column, context: context, state: state)
            .map { ($0.lowerBound + $0.upperBound) / 2 }
        let before = ColumnSpanBeforeFull(
            orientation: context.orientation,
            spec: spec,
            presetIndex: presetIndex,
            hadManualSpan: horizontal
                ? column.hasManualSingleWindowWidthOverride : column.hasManualSingleWindowHeightOverride,
            centre: centre
        )
        column.centreCycle = nil
        setContainerPrimarySpan(column, to: full, presetIndex: nil, context: context, state: &state)
        column.spanBeforeFull = before
        if let centre {
            centreAfterSpanToggle(column, on: centre, context: context, state: &state)
        }
        return true
    }

    private func centreAfterSpanToggle(
        _ column: NiriContainer,
        on centre: CGFloat,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        guard !(isViewportAnchor(column, in: context.workspaceId, state: state)
            && centresFocusedColumn(in: context.workspaceId))
        else { return }
        centreColumn(column, on: centre, animated: true, context: context, state: &state)
    }
}

extension NiriLayoutEngine {
    func cycleColumnSpanAroundCentre(
        _ column: NiriContainer,
        forwards: Bool = true,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        guard !presetContainerPrimarySpans.isEmpty,
              let before = settledScreenSpan(of: column, context: context, state: state)
        else {
            column.centreCycle = nil
            toggleContainerPrimarySpan(
                column, forwards: forwards, context: context, state: &state
            )
            return
        }
        let index = columnIndex(of: column, in: context.workspaceId)
        var cycle = column.centreCycle.flatMap { $0.continues(
            column,
            at: index,
            span: before,
            orientation: context.orientation
        ) ? $0 : nil }
            ?? startCentreCycle(column, centre: (before.lowerBound + before.upperBound) / 2, index: index, context)
        let horizontal = context.orientation == .horizontal
        let stop = cycle.nextPresetStop(forwards: forwards, presetCount: presetContainerPrimarySpans.count)
        let next = horizontal
            ? firstDistinctPresetIndex(
                startingAt: stop,
                forwards: forwards,
                for: column,
                differingFrom: before.upperBound - before.lowerBound,
                context: context
            ) ?? stop
            : stop
        setContainerPrimarySpan(
            column,
            to: presetSpec(next, for: column, context: context),
            presetIndex: next,
            context: context,
            state: &state,
            rechecksObservedWidth: true
        )
        cycle.presetStop = next
        cycle.spec = horizontal ? column.width : column.height
        cycle.presetIndex = horizontal ? column.presetWidthIdx : nil
        cycle.isFullSpan = horizontal ? column.isFullWidth : column.isFullHeight
        cycle.widthRecheckMidpoint = nil
        if !(isViewportAnchor(column, in: context.workspaceId, state: state)
            && centresFocusedColumn(in: context.workspaceId))
        {
            centreColumn(column, on: cycle.centre, animated: true, context: context, state: &state)
        }
        cycle.span = settledScreenSpan(of: column, context: context, state: state)
        column.centreCycle = cycle
    }

    func selectedColumnAwaitingCentredWidthRecheck(
        context: NiriInteractionContext, state: ViewportState
    ) -> NodeId? {
        guard context.orientation == .horizontal, interactiveMove == nil, interactiveResize == nil,
              let selected = state.selectedNodeId,
              let window = findNode(by: selected, in: context.workspaceId),
              let column = window.parent as? NiriContainer,
              let cycle = column.centreCycle, cycle.widthRecheckMidpoint != nil,
              let span = settledScreenSpan(of: column, context: context, state: state),
              cycle.continues(
                  column, at: columnIndex(of: column, in: context.workspaceId),
                  span: span, orientation: context.orientation
              )
        else { return nil }
        return column.id
    }

    func centreColumnAfterWidthRecheck(
        _ columnId: NodeId, context: NiriInteractionContext, state: inout ViewportState
    ) {
        guard let column = findNode(by: columnId, in: context.workspaceId) as? NiriContainer,
              var cycle = column.centreCycle, let previous = cycle.span, let midpoint = cycle.widthRecheckMidpoint,
              column.settledWidth + FrameTolerance.frameWrite < previous.upperBound - previous.lowerBound
        else { return }
        cycle.widthRecheckMidpoint = nil
        guard let selected = state.selectedNodeId, column.windowNodes.contains(where: { $0.id == selected }) else {
            column.centreCycle = nil
            return
        }
        if !centresFocusedColumn(in: context.workspaceId) {
            centreColumn(column, on: midpoint, animated: false, context: context, state: &state)
        }
        cycle.span = settledScreenSpan(of: column, context: context, state: state)
        column.centreCycle = cycle
    }

    private func settledScreenSpan(
        of column: NiriContainer,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> ClosedRange<CGFloat>? {
        let horizontal = context.orientation == .horizontal
        let cached = horizontal ? column.cachedWidth : column.cachedHeight
        if horizontal { column.cachedWidth = column.settledWidth } else { column.cachedHeight = column.settledHeight }
        defer {
            if horizontal { column.cachedWidth = cached } else { column.cachedHeight = cached }
        }
        return columnScreenSpan(column, context: context, state: state)
    }

    private func startCentreCycle(
        _ column: NiriContainer,
        centre: CGFloat,
        index: Int?,
        _ context: NiriInteractionContext
    ) -> ColumnCentreCycle {
        let horizontal = context.orientation == .horizontal
        let settled = horizontal ? column.settledWidth : column.settledHeight
        let spec = horizontal ? column.width : column.height
        let isFull = horizontal ? column.isFullWidth : column.isFullHeight
        let pixels = settled > 0 ? settled : spanPixels(isFull ? .proportion(1) : spec, for: column, context: context)
        var nearest: Int?
        var nearestDistance = CGFloat.infinity
        var widestNarrower: Int?
        var widestSpan = -CGFloat.infinity
        for presetIndex in presetContainerPrimarySpans.indices {
            let span = spanPixels(presetSpec(presetIndex, for: column, context: context), for: column, context: context)
            let distance = abs(span - pixels)
            if distance < nearestDistance {
                nearest = presetIndex
                nearestDistance = distance
            }
            if span < pixels, span > widestSpan {
                widestNarrower = presetIndex
                widestSpan = span
            }
        }
        return ColumnCentreCycle(
            orientation: context.orientation,
            centre: centre,
            columnIndex: index,
            followedPresetIndex: widestNarrower,
            presetStop: nearestDistance <= context.primarySpan * ColumnCentreCycle.nearPresetShare ? nearest : nil,
            spec: spec,
            presetIndex: horizontal ? column.presetWidthIdx : nil,
            isFullSpan: isFull,
            span: nil
        )
    }

    private func presetSpec(
        _ presetIndex: Int,
        for column: NiriContainer,
        context: NiriInteractionContext
    ) -> ProportionalSize {
        NiriSizeChange(presetContainerPrimarySpans[presetIndex]).primarySpanSpec(
            currentPixels: context.orientation == .horizontal ? column.settledWidth : column.settledHeight,
            axisSpan: context.primarySpan,
            gaps: context.gaps
        )
    }

    private func spanPixels(
        _ spec: ProportionalSize,
        for column: NiriContainer,
        context: NiriInteractionContext
    ) -> CGFloat {
        column.resolvedPrimarySpan(
            spec,
            orientation: context.orientation,
            availableSpace: context.primarySpan,
            gaps: context.gaps,
            contentInset: context.orientation == .horizontal ? tabContentInset(for: column) : 0
        )
    }

    func firstDistinctPresetIndex(
        startingAt start: Int,
        forwards: Bool,
        for column: NiriContainer,
        differingFrom currentSpan: CGFloat,
        context: NiriInteractionContext
    ) -> Int? {
        guard column.liveSlotSpan?.orientation != context.orientation,
              !column.isTabbed || column.windowNodes.count > 1,
              !column.windowNodes.contains(where: { isExcludedFromProjection($0.token, in: context.workspaceId) })
        else { return nil }
        let presetCount = presetContainerPrimarySpans.count
        let step = forwards ? 1 : presetCount - 1
        var candidate = start
        for _ in 0 ..< presetCount {
            let span = spanPixels(presetSpec(candidate, for: column, context: context), for: column, context: context)
            if abs(span - currentSpan) > 1 { return candidate }
            candidate = (candidate + step) % presetCount
        }
        return nil
    }
}

extension NiriLayoutEngine {
    func centresFittingStrip(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        effectiveSettings(in: workspaceId).alwaysCenterSingleColumn
            && !isLiveColumnMoveActive(in: workspaceId)
    }

    func centresWholeStrip(_ columns: [NiriContainer], context: NiriInteractionContext) -> Bool {
        if columns.count == 1 { return effectiveSettings(in: context.workspaceId).alwaysCenterSingleColumn }
        return fittingStripStart(columns, context: context) != nil
    }

    func fittingStripStart(_ columns: [NiriContainer], context: NiriInteractionContext) -> CGFloat? {
        guard columns.count > 1, centresFittingStrip(in: context.workspaceId) else { return nil }
        return ViewportState.centredStripStart(
            of: columns, context: context, scale: displayScale(in: context.workspaceId)
        )
    }

    func fittingStripDrift(_ strip: [LiveColumnMove.StripColumn], context: NiriInteractionContext) -> CGFloat? {
        guard centresFittingStrip(in: context.workspaceId),
              let first = strip.first,
              let last = strip.last
        else { return nil }
        guard let offset = ViewportState.centredStripOffset(
            stripSpan: last.maxX - first.minX,
            viewSpan: context.primarySpan,
            gap: context.gaps,
            scale: displayScale(in: context.workspaceId)
        ) else { return nil }
        return first.minX - (context.primaryOrigin - offset)
    }
}

struct NiriFullSpanViewportRestore {
    let columnId: NodeId
    let orientation: Monitor.Orientation
    let offset: CGFloat
    let preservesOverscroll: Bool
}

extension NiriLayoutEngine {
    func prepareFullSpanViewportRestore(
        for column: NiriContainer, context: NiriInteractionContext, state: borrowing ViewportState
    ) -> NiriFullSpanViewportRestore? {
        guard let workspace = states[context.workspaceId] else { return nil }
        let columns = workspace.root.columns
        let activeIndex = state.activeColumnIndex
        let selection = state.selectedNodeId
        let isAnchor = columns.count > 1 && columns.indices.contains(activeIndex)
            && columns[activeIndex] === column
            && (selection == nil || column.windowNodes.contains { $0.id == selection })
        let isFullSpan = context.orientation == .horizontal ? column.isFullWidth : column.isFullHeight
        if isFullSpan {
            guard let restore = workspace.fullSpanViewportRestore, restore.columnId == column.id,
                  restore.orientation == context.orientation
            else { return nil }
            workspace.fullSpanViewportRestore = nil
            fullSpanViewportRestoreCount -= 1
            return isAnchor ? restore : nil
        }
        if isAnchor {
            if workspace.fullSpanViewportRestore == nil { fullSpanViewportRestoreCount += 1 }
            workspace.fullSpanViewportRestore = NiriFullSpanViewportRestore(
                columnId: column.id, orientation: context.orientation, offset: state.viewOffset,
                preservesOverscroll: state.preservesGestureOffset
            )
        }
        return nil
    }

    func discardFullSpanViewportRestore(in workspaceId: WorkspaceDescriptor.ID) {
        guard fullSpanViewportRestoreCount > 0, let workspace = states[workspaceId],
              workspace.fullSpanViewportRestore != nil
        else { return }
        workspace.fullSpanViewportRestore = nil
        fullSpanViewportRestoreCount -= 1
    }

    func restoreFullSpanViewport(
        _ restore: NiriFullSpanViewportRestore, for column: NiriContainer,
        context: NiriInteractionContext, state: inout ViewportState
    ) -> Bool {
        let settings = effectiveSettings(in: context.workspaceId)
        let scale = displayScale(in: context.workspaceId)
        let viewFrame = monitorForWorkspace(context.workspaceId)?.frame
        let edges = viewportEdgeRules(in: context.workspaceId)
        return withProjectedViewport(state: &state, context: context) { columns, projected in
            let activeIndex = projected.activeColumnIndex
            guard columns.indices.contains(activeIndex), columns[activeIndex] === column else { return false }
            let span = context.orientation.settledSpanKeyPath
            let position = projected.containerPosition(
                at: activeIndex, containers: columns, gap: context.gaps, sizeKeyPath: span
            )
            let start = position + restore.offset
            let target: CGFloat
            if restore.preservesOverscroll, let bounds = NiriViewportGeometry(
                gap: context.gaps, viewportSpan: context.primarySpan, orientation: context.orientation,
                edgeOverscroll: settings.edgeOverscroll
            ).overscrollBounds(columns: columns, using: span) {
                projected.preservesGestureOffset = true
                target = start.clamped(to: bounds) - position
            } else {
                projected.preservesGestureOffset = false
                let leading = -context.gaps
                let total = projected.totalSpan(containers: columns, gap: context.gaps, sizeKeyPath: span)
                let trailing = total - context.primarySpan + context.gaps
                target = projected.computeVisibleOffset(
                    containerIndex: activeIndex, containers: columns, context: context,
                    currentViewStart: start.clamped(to: min(leading, trailing) ... max(leading, trailing)),
                    centerMode: settings.centerFocusedColumn,
                    alwaysCenterSingleColumn: settings.alwaysCenterSingleColumn,
                    edges: edges, scale: scale, viewFrame: viewFrame
                )
            }
            projected.animateToOffset(target, motion: context.motion, scale: scale)
            return true
        } ?? false
    }
}

extension NiriLayoutEngine {
    func correctViewportAfterColumnRemoval(
        context: NiriInteractionContext,
        state: inout ViewportState,
        preservesCenteredView: Bool = false
    ) -> Bool {
        let cols = columns(in: context.workspaceId)
        guard !cols.isEmpty else { return false }

        resolvePrimaryContainerSpans(
            in: context.workspaceId, workingFrame: context.workingFrame, gaps: context.gaps,
            orientation: context.orientation, motion: context.motion
        )
        let sizeKeyPath = context.orientation.settledSpanKeyPath
        let activeIdx = state.activeColumnIndex.clamped(to: 0 ... (cols.count - 1))
        state.activeColumnIndex = activeIdx
        if preservesCenteredView, retainsExplicitCenter(cols, context: context, state: &state) { return false }
        let monitor = monitorForWorkspace(context.workspaceId)
        let activePosition = state.containerPosition(
            at: activeIdx, containers: cols, gap: context.gaps, sizeKeyPath: sizeKeyPath
        )
        let settings = effectiveSettings(in: context.workspaceId)
        let bounds = state.preservesGestureOffset ? NiriViewportGeometry(
            gap: context.gaps, viewportSpan: context.primarySpan, orientation: context.orientation,
            edgeOverscroll: settings.edgeOverscroll
        ).overscrollBounds(columns: cols, using: sizeKeyPath) : nil
        let viewStart = activePosition + state.viewOffset
        let settle = NiriViewportSettle(
            activePosition: activePosition, viewStart: viewStart, viewportSpan: context.primarySpan, gap: context.gaps,
            centerMode: preservesCenteredView && state.hasExplicitAlignment ? .never : settings.centerFocusedColumn,
            keepsStripEndsOnScreen: policies.keepsStripEndsOnScreen, preservesCenteredView: preservesCenteredView
        )
        let scale = bounds == nil ? displayScale(in: context.workspaceId) : 2.0
        let offset = settle.correction(
            overscrollBounds: bounds,
            centersStrip: centresWholeStrip(cols, context: context),
            stripSpan: { state.totalSpan(containers: cols, gap: context.gaps, sizeKeyPath: sizeKeyPath) },
            adjacentPairOverflows: {
                let activeSpan = cols[activeIdx][keyPath: sizeKeyPath]
                return activeIdx > 0 && cols[activeIdx - 1][keyPath: sizeKeyPath] + activeSpan + context.gaps * 3
                    > context.primarySpan
                    || activeIdx + 1 < cols.count && activeSpan + cols[activeIdx + 1][keyPath: sizeKeyPath] + context
                    .gaps * 3
                    > context.primarySpan
            },
            visibleOffset: { proposedStart, mode, usesEdges in
                state.computeVisibleOffset(
                    containerIndex: activeIdx, containers: cols, context: context, currentViewStart: proposedStart,
                    centerMode: mode, alwaysCenterSingleColumn: usesEdges && settings.alwaysCenterSingleColumn,
                    edges: usesEdges ? viewportEdgeRules(in: context.workspaceId) : .init(),
                    scale: scale, viewFrame: monitor?.frame
                )
            }
        )
        guard let offset else { return false }
        state.animateToOffset(offset, motion: context.motion, scale: scale)
        return true
    }

    private func retainsExplicitCenter(
        _ columns: [NiriContainer], context: NiriInteractionContext, state: inout ViewportState
    ) -> Bool {
        guard case let .center(start, index) = state.explicitAlignment else { return false }
        if state.activeColumnIndex == index, fittingStripStart(columns, context: context) == start { return true }
        state.explicitAlignment = nil
        return false
    }
}
