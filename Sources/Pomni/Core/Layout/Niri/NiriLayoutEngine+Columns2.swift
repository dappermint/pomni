// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

enum NiriStackResult: Equatable {
    case changed
    case lacksRoom(neighbor: Int)
    case unchanged
}

extension NiriLayoutEngine {
    func consumeOrExpelWindow(
        _ window: NiriWindow,
        direction: Direction,
        context: NiriInteractionContext,
        state: inout ViewportState,
        allowEdgeWrap: Bool = true
    ) -> NiriStackResult {
        assertSanctionedMutation()
        guard direction == .left || direction == .right else { return .unchanged }
        guard !isExcludedFromProjection(window.token, in: context.workspaceId) else { return .unchanged }

        guard let currentColumn = findColumn(containing: window, in: context.workspaceId)
        else {
            return .unchanged
        }

        let visibleMembers = projectedWindows(in: currentColumn, workspaceId: context.workspaceId)
        if visibleMembers.count > 1 {
            return expelWindow(window, to: direction, context: context, state: &state) ? .changed : .unchanged
        }

        let projectedColumns = projectedColumns(in: context.workspaceId)
        guard let currentIdx = projectedColumns.firstIndex(where: { $0.column === currentColumn }) else {
            return .unchanged
        }
        let step = (direction == .right) ? 1 : -1
        let neighborIdx: Int
        if allowEdgeWrap {
            guard let wrappedIdx = wrapIndex(
                currentIdx + step,
                total: projectedColumns.count,
                in: context.workspaceId
            ) else {
                return .unchanged
            }
            neighborIdx = wrappedIdx
        } else {
            let adjacentIdx = currentIdx + step
            guard projectedColumns.indices.contains(adjacentIdx) else {
                return .unchanged
            }
            neighborIdx = adjacentIdx
        }

        let neighbor = projectedColumns[neighborIdx]
        guard neighborIdx != currentIdx, neighbor.column.id != currentColumn.id else { return .unchanged }
        guard columnCanAcceptTransfer(
            neighbor.column, adding: window, in: context.workspaceId, geometry: context.sizingGeometry
        ) else {
            return .lacksRoom(neighbor: neighbor.durableIndex)
        }

        transferConsumedWindow(
            window, from: (currentColumn, projectedColumns[currentIdx].durableIndex),
            into: (neighbor.column, direction), context: context, state: &state
        )
        return .changed
    }

    func columnCanAcceptTransfer(
        _ column: NiriContainer,
        adding window: NiriWindow,
        addingConstraints: WindowSizeConstraints? = nil,
        removing removedWindow: NiriWindow? = nil,
        in workspaceId: WorkspaceDescriptor.ID,
        geometry: NiriSizingGeometry
    ) -> Bool {
        let workingFrame = geometry.workingFrame
        let gaps = geometry.gaps
        let orientation = geometry.orientation
        guard !column.isTabbed else { return true }
        let axisSpace = orientation == .horizontal ? workingFrame.height : workingFrame.width
        func axisMinimum(_ constraints: WindowSizeConstraints) -> CGFloat {
            let minSize = constraints.normalized().minSize
            return orientation == .horizontal ? minSize.height : minSize.width
        }
        let remaining = projectedWindows(in: column, workspaceId: workspaceId).filter { $0 !== removedWindow }
        let minSum = remaining.reduce(axisMinimum(addingConstraints ?? window.constraints)) {
            $0 + axisMinimum($1.constraints)
        }
        let gapSum = gaps * CGFloat(remaining.count + 2)
        return minSum + gapSum <= axisSpace + 0.5
    }

    @discardableResult
    func consumeWindow(
        _ window: NiriWindow,
        into targetColumn: NiriContainer,
        enteringFrom direction: Direction,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        guard let source = consumptionSource(window, target: targetColumn, context: context) else { return false }
        transferConsumedWindow(window, from: source, into: (targetColumn, direction), context: context, state: &state)
        return true
    }

    private func transferConsumedWindow(
        _ window: NiriWindow,
        from source: (column: NiriContainer, index: Int),
        into target: (column: NiriContainer, enteringFrom: Direction),
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let (currentColumn, currentIdx) = source
        let targetColumn = target.column

        let targetInsertionPolicy: TargetColumnInsertionPolicy = target.enteringFrom == .down ? .append : .visualBottom

        let snapshot = prepareColumnMutation(context: context)
        let cols = columns(in: context.workspaceId)
        let selectionAnchor = columnSelectionAnchor(
            state: state,
            columns: cols,
            geometry: snapshot.geometry,
            context: context
        )
        let now = animationClock?.now() ?? CACurrentMediaTime()
        let sourceSample = sampleColumnPosition(
            in: (currentColumn, currentIdx), columns: cols, state: state,
            sampling: ColumnRenderSampling(geometry: snapshot.geometry, time: now, context: context)
        )

        let transfer = moveWindowToColumn(
            window,
            from: currentColumn,
            to: targetColumn,
            in: context.workspaceId,
            targetInsertionPolicy: targetInsertionPolicy,
            activateInsertedWindowInTarget: true
        )

        state.selectedNodeId = window.id

        cleanUpConsumedColumn(currentColumn, transfer: transfer, snapshot: snapshot, context: context, state: &state)

        let currentGeometry = completeColumnMutation(from: snapshot, context: context)
        animateConsumedWindow(
            window, from: currentColumn, target: (targetColumn, transfer.targetColumnIndexAfterInsert),
            sample: WindowTransferAnimationSample(
                source: sourceSample, geometry: currentGeometry, time: now, context: context
            ), state: state
        )

        ensureSelectionVisible(
            node: window,
            context: context,
            state: &state,
            fromContainerIndex: selectionAnchor.index,
            previousActiveContainerPosition: selectionAnchor.position,
            previousProjectedAnchor: selectionAnchor.projected
        )
    }

    private func consumptionSource(
        _ window: NiriWindow,
        target targetColumn: NiriContainer,
        context: NiriInteractionContext
    ) -> (NiriContainer, Int)? {
        guard let currentColumn = findColumn(containing: window, in: context.workspaceId),
              let currentIdx = columnIndex(of: currentColumn, in: context.workspaceId),
              currentColumn.id != targetColumn.id
        else {
            return nil
        }

        guard columnCanAcceptTransfer(
            targetColumn,
            adding: window,
            in: context.workspaceId,
            geometry: context.sizingGeometry
        ) else {
            return nil
        }

        return (currentColumn, currentIdx)
    }

    private struct ColumnSelectionAnchor {
        let index: Int
        let position: CGFloat
        let projected: NiriProjectedViewportAnchor?
    }

    private func columnSelectionAnchor(
        state: ViewportState,
        columns: [NiriContainer],
        geometry: NiriProjectedGeometrySnapshot,
        context: NiriInteractionContext
    ) -> ColumnSelectionAnchor {
        let projected = projectedViewportAnchor(state: state, geometry: geometry, in: context.workspaceId)
        let index = state.activeColumnIndex
        let position = state.containerPosition(
            at: index, containers: columns, gap: context.gaps,
            sizeKeyPath: primarySizeKeyPath(for: context.orientation)
        )
        return ColumnSelectionAnchor(index: index, position: position, projected: projected)
    }

    func consumeWindowIntoColumn(
        focusedColumn targetColumn: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriStackResult {
        assertSanctionedMutation()
        let projectedColumns = projectedColumns(in: context.workspaceId)
        guard let targetProjectedIndex = projectedColumns.firstIndex(where: { $0.column === targetColumn }),
              projectedColumns.indices.contains(targetProjectedIndex + 1)
        else {
            return .unchanged
        }

        let sourceProjectedColumn = projectedColumns[targetProjectedIndex + 1]
        let sourceColumn = sourceProjectedColumn.column
        let sourceColumnIdx = sourceProjectedColumn.durableIndex
        let targetColumnIdx = projectedColumns[targetProjectedIndex].durableIndex
        let cols = columns(in: context.workspaceId)
        guard let window = sourceProjectedColumn.windows.last else {
            return .unchanged
        }

        guard columnCanAcceptTransfer(
            targetColumn,
            adding: window,
            in: context.workspaceId,
            geometry: context.sizingGeometry
        ) else {
            return .lacksRoom(neighbor: sourceColumnIdx)
        }

        let snapshot = prepareColumnMutation(context: context)
        let now = animationClock?.now() ?? CACurrentMediaTime()
        let sourceSample = sampleColumnPosition(
            in: (sourceColumn, sourceColumnIdx), columns: cols, state: state,
            sampling: ColumnRenderSampling(geometry: snapshot.geometry, time: now, context: context)
        )

        let transfer = moveWindowToColumn(
            window,
            from: sourceColumn,
            to: targetColumn,
            in: context.workspaceId,
            targetInsertionPolicy: .visualBottom
        )

        cleanUpConsumedColumn(sourceColumn, transfer: transfer, snapshot: snapshot, context: context, state: &state)

        let currentGeometry = completeColumnMutation(from: snapshot, context: context)
        animateConsumedWindow(
            window, from: sourceColumn, target: (targetColumn, targetColumnIdx),
            sample: WindowTransferAnimationSample(
                source: sourceSample, geometry: currentGeometry, time: now, context: context
            ), state: state
        )

        return .changed
    }
}

extension NiriLayoutEngine {
    func expandContainerToAvailablePrimarySpan(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        switch context.orientation {
        case .horizontal:
            guard !column.isFullWidth else { return }
        case .vertical:
            guard !column.isFullHeight else { return }
        }
        guard column.windowNodes.allSatisfy({ $0.sizingMode == .normal }) else { return }

        if centerFocusedColumn == .always || context.orientation == .vertical {
            toggleContainerFullPrimarySpan(
                column,
                context: context,
                state: &state
            )
            return
        }

        var resultingWidth: CGFloat?
        _ = withProjectedViewport(
            state: &state,
            context: context
        ) { columns, projectedState in
            guard let plan = NiriColumnExpansionPlan(
                column: column,
                columns: columns,
                state: projectedState,
                context: context,
                scale: displayScale(in: context.workspaceId)
            ) else { return }
            resultingWidth = applyColumnExpansion(
                plan, to: column, context: context, state: &projectedState
            )
        }
        if let resultingWidth {
            column.cachedWidth = resultingWidth
        }
    }

    private func applyColumnExpansion(
        _ plan: NiriColumnExpansionPlan,
        to column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> CGFloat? {
        if !plan.countedNonActiveColumn {
            toggleContainerFullPrimarySpan(
                column, context: context, state: &state
            )
            return column.cachedWidth
        }

        guard let leftmostColX = plan.leftmostColumnX, let activeColX = plan.activeColumnX else { return nil }
        let targetWidth = (column.cachedWidth + plan.availableWidth).clamped(to: 1 ... NiriSizeChange.maxPixels)
        beginManualPrimarySpanResize(column, in: context.workspaceId, orientation: context.orientation)
        applyColumnWidth(
            column,
            width: .fixed(targetWidth),
            presetIndex: nil,
            context: context,
            state: &state,
            recoversSettledCoverage: false
        )
        let resultingWidth = column.cachedWidth
        let targetOffset = leftmostColX - context.gaps - activeColX
        state.animateToOffset(
            targetOffset,
            motion: context.motion,
            scale: displayScale(in: context.workspaceId)
        )
        recoverSettledCoverage(
            context: context,
            state: &state
        )
        return resultingWidth
    }
}

extension NiriLayoutEngine {
    func expelWindowFromColumn(
        focusedColumn sourceColumn: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        let visibleWindows = projectedWindows(in: sourceColumn, workspaceId: context.workspaceId)
        guard visibleWindows.count > 1,
              let root = root(for: context.workspaceId),
              let sourceColumnIdx = columnIndex(of: sourceColumn, in: context.workspaceId),
              let window = visibleWindows.first
        else {
            return false
        }

        let snapshot = prepareColumnMutation(context: context)
        let now = animationClock?.now() ?? CACurrentMediaTime()
        let cols = columns(in: context.workspaceId)
        let sourceSample = sampleColumnPosition(
            in: (sourceColumn, sourceColumnIdx), columns: cols, state: state,
            sampling: ColumnRenderSampling(geometry: snapshot.geometry, time: now, context: context)
        )
        let replacementSelectionId = visibleWindows.dropFirst().first?.id
        let selectedExpelledWindow = state.selectedNodeId == window.id

        let newColumn = NiriContainer()
        copyContainerSizingState(from: sourceColumn, to: newColumn)
        root.insertAfter(newColumn, reference: sourceColumn)

        _ = moveWindowToColumn(
            window,
            from: sourceColumn,
            to: newColumn,
            in: context.workspaceId
        )

        animateInsertedColumn(newColumn, snapshot: snapshot, context: context, state: state)

        let currentGeometry = completeColumnMutation(from: snapshot, context: context)
        animateExpelledWindow(
            window, from: sourceColumn, into: newColumn,
            sample: WindowTransferAnimationSample(
                source: sourceSample, geometry: currentGeometry, time: now, context: context
            ), state: state
        )

        if selectedExpelledWindow {
            state.selectedNodeId = replacementSelectionId
        }

        return true
    }

    func expelWindow(
        _ window: NiriWindow,
        to direction: Direction,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        guard direction == .left || direction == .right else { return false }
        return expelWindow(window, into: direction == .right ? .after : .before, context: context, state: &state)
    }

    func expelWindow(
        _ window: NiriWindow,
        toProjectedPosition position: Int,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        expelWindow(window, into: .position(position), context: context, state: &state)
    }

    private enum ExpelSlot {
        case before
        case after
        case position(Int)
    }

    private func expelWindow(
        _ window: NiriWindow,
        into slot: ExpelSlot,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        guard let currentColumn = findColumn(containing: window, in: context.workspaceId),
              let root = root(for: context.workspaceId),
              let currentColIdx = columnIndex(of: currentColumn, in: context.workspaceId)
        else {
            return false
        }

        let snapshot = prepareColumnMutation(context: context)
        let previousProjectedAnchor = projectedViewportAnchor(
            state: state, geometry: snapshot.geometry, in: context.workspaceId
        )
        let now = animationClock?.now() ?? CACurrentMediaTime()
        let cols = columns(in: context.workspaceId)

        let sourceSample = sampleColumnPosition(
            in: (currentColumn, currentColIdx), columns: cols, state: state,
            sampling: ColumnRenderSampling(geometry: snapshot.geometry, time: now, context: context)
        )

        let selectedColumn = state.selectedNodeId.flatMap { findNode(by: $0, in: context.workspaceId) }
            .flatMap { $0 === window ? nil : column(of: $0) }
        let wasTabbed = currentColumn.displayMode == .tabbed
        let newColumn = expelIntoNewColumn(
            window, from: currentColumn, root: root, slot: slot, workspaceId: context.workspaceId
        )
        state.fullscreenViewportRestore = nil
        if let selectedColumn, let index = columnIndex(of: selectedColumn, in: context.workspaceId) {
            state.activeColumnIndex = index
            state.activatePrevColumnOnRemoval = nil
        }

        animateInsertedColumn(newColumn, snapshot: snapshot, context: context, state: state)

        let currentGeometry = completeColumnMutation(from: snapshot, context: context)
        animateExpelledWindow(
            window, from: currentColumn, into: newColumn,
            sample: WindowTransferAnimationSample(
                source: sourceSample, geometry: currentGeometry, time: now, context: context
            ), state: state
        )

        if wasTabbed, !currentColumn.children.isEmpty {
            currentColumn.clampActiveTileIdx()
            updateTabbedColumnVisibility(column: currentColumn)
        }

        cleanupEmptyColumn(currentColumn, in: context.workspaceId, state: &state)

        if selectedColumn == nil {
            ensureSelectionVisible(
                node: window,
                context: context,
                state: &state,
                previousProjectedAnchor: previousProjectedAnchor
            )
        }

        return true
    }

    private func expelIntoNewColumn(
        _ window: NiriWindow,
        from currentColumn: NiriContainer,
        root: NiriRoot,
        slot: ExpelSlot,
        workspaceId: WorkspaceDescriptor.ID
    ) -> NiriContainer {
        currentColumn.adjustActiveTileIdxForRemoval(of: window)

        let newColumn = NiriContainer()
        copyContainerSizingState(from: currentColumn, to: newColumn)

        window.detach()
        switch slot {
        case .before:
            root.insertBefore(newColumn, reference: currentColumn)
        case .after:
            root.insertAfter(newColumn, reference: currentColumn)
        case let .position(position):
            insertColumn(newColumn, at: .position(position), in: workspaceId)
        }

        newColumn.appendChild(window)
        resetMovedWindowColumnLocalSizing(window)
        window.isHiddenInTabbedMode = false

        return newColumn
    }
}

extension NiriLayoutEngine {
    func updateTabIndicatorWidth(_ width: CGFloat, motion: MotionSnapshot) {
        assertSanctionedMutation()
        guard renderStyle.tabIndicatorWidth != width else { return }
        renderStyle.tabIndicatorWidth = width

        for (workspaceId, state) in states {
            for column in state.root.columns where column.isTabbed {
                cancelResizeForDisplayChange(column)
                let previousWidth = column.cachedWidth
                if previousWidth > 0 {
                    column.cachedWidth = column.clampedToWidthBounds(previousWidth, contentInset: width)
                }
                if let target = column.targetWidth {
                    let clampedTarget = column.clampedToWidthBounds(target, contentInset: width)
                    if clampedTarget != target || column.cachedWidth != previousWidth {
                        column.animateWidthTo(
                            newWidth: clampedTarget,
                            clock: animationClock,
                            config: motion.scaled(windowMovementAnimationConfig),
                            displayRefreshRate: displayRefreshRate(in: workspaceId),
                            animated: motion.animationsEnabled
                        )
                    }
                }
            }
        }
    }

    @discardableResult
    func toggleColumnTabbed(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot,
        orientation: Monitor.Orientation,
        animateWindowMovement: Bool = true
    ) -> Bool {
        assertSanctionedMutation()
        let newMode: ColumnDisplay = column.displayMode == .normal ? .tabbed : .normal
        return setColumnDisplay(
            newMode,
            for: column,
            in: workspaceId,
            motion: motion,
            orientation: orientation,
            animateWindowMovement: animateWindowMovement
        )
    }

    @discardableResult
    func setColumnDisplay(
        _ mode: ColumnDisplay,
        for column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot,
        orientation: Monitor.Orientation,
        gaps: CGFloat = 0,
        animateWindowMovement: Bool = true
    ) -> Bool {
        guard column.displayMode != mode else { return false }

        cancelResizeForDisplayChange(column)

        let windows = projectedWindows(in: column, workspaceId: workspaceId)
        guard !windows.isEmpty else {
            column.displayMode = mode
            return true
        }

        let prevOrigin = projectedTilesOrigin(
            displayMode: column.displayMode,
            visibleWindowCount: windows.count
        )

        column.displayMode = mode
        let newOrigin = projectedTilesOrigin(
            displayMode: column.displayMode,
            visibleWindowCount: windows.count
        )
        let originDelta = CGPoint(x: prevOrigin.x - newOrigin.x, y: prevOrigin.y - newOrigin.y)

        if windows.count > 1, motion.animationsEnabled, animateWindowMovement {
            let tileOffsets = projectedSecondaryOffsets(
                for: windows,
                effectiveTabbed: false,
                gaps: gaps,
                orientation: orientation
            )

            for (idx, window) in windows.enumerated() {
                let delta = tabTransitionDelta(
                    tileOffset: idx < tileOffsets.count ? tileOffsets[idx] : 0,
                    prevOrigin: prevOrigin, originDelta: originDelta, mode: mode, orientation: orientation
                )
                if delta.x != 0 || delta.y != 0 {
                    window.animateMoveFrom(
                        displacement: delta,
                        clock: animationClock,
                        config: motion.scaled(windowMovementAnimationConfig),
                        displayRefreshRate: displayRefreshRate(in: workspaceId),
                        animated: motion.animationsEnabled
                    )
                }
            }
        } else if !motion.animationsEnabled {
            for window in windows where window.hasMoveAnimationsRunning {
                window.stopMoveAnimations()
            }
        }

        clampTabbedColumnWidth(column, in: workspaceId, motion: motion)
        updateTabbedColumnVisibility(column: column)

        return true
    }

    private func tabTransitionDelta(
        tileOffset: CGFloat, prevOrigin: CGPoint, originDelta: CGPoint,
        mode: ColumnDisplay, orientation: Monitor.Orientation
    ) -> CGPoint {
        let previousSecondaryOrigin = switch orientation {
        case .horizontal: prevOrigin.y
        case .vertical: prevOrigin.x
        }
        var secondaryDelta = tileOffset
        secondaryDelta -= previousSecondaryOrigin

        if mode == .normal {
            secondaryDelta *= -1
        }

        return switch orientation {
        case .horizontal:
            CGPoint(x: originDelta.x, y: originDelta.y + secondaryDelta)
        case .vertical:
            CGPoint(x: originDelta.x + secondaryDelta, y: originDelta.y)
        }
    }

    private func cancelResizeForDisplayChange(_ column: NiriContainer) {
        if let resize = interactiveResize,
           let resizeWindow = findNode(by: resize.windowId, in: resize.workspaceId) as? NiriWindow,
           let resizeColumn = findColumn(containing: resizeWindow, in: resize.workspaceId),
           resizeColumn.id == column.id
        {
            clearInteractiveResize()
        }
    }

    private func clampTabbedColumnWidth(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot
    ) {
        let currentTarget = column.settledWidth
        if currentTarget > 0 {
            let clampedTarget = column.clampedToWidthBounds(
                currentTarget,
                contentInset: tabContentInset(for: column)
            )
            if clampedTarget != currentTarget {
                column.animateWidthTo(
                    newWidth: clampedTarget,
                    clock: animationClock,
                    config: motion.scaled(windowMovementAnimationConfig),
                    displayRefreshRate: displayRefreshRate(in: workspaceId),
                    animated: motion.animationsEnabled
                )
            }
        }
    }

    func updateTabbedColumnVisibility(column: NiriContainer) {
        assertSanctionedMutation()
        let windows = column.windowNodes
        guard !windows.isEmpty else { return }

        column.clampActiveTileIdx()

        if column.displayMode == .tabbed {
            for (idx, window) in windows.enumerated() {
                let isActive = idx == column.activeTileIdx
                window.isHiddenInTabbedMode = !isActive
            }
        } else {
            for window in windows {
                window.isHiddenInTabbedMode = false
            }
        }
    }
}

enum NiriStackPlace {
    case alone
    case top
    case middle
    case bottom
}

extension NiriLayoutEngine {
    func stackPlace(
        of window: NiriWindow,
        frame: CGRect,
        in column: NiriContainer,
        workspaceId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation
    ) -> NiriStackPlace {
        let others = projectedWindows(in: column, workspaceId: workspaceId)
            .filter { $0 !== window }
            .compactMap { $0.renderedFrame ?? $0.frame }
        if others.isEmpty { return .alone }
        if others
            .allSatisfy({ orientation == .horizontal ? $0.maxY < frame.maxY : $0.maxX < frame.maxX }) { return .top }
        if others
            .allSatisfy({ orientation == .horizontal ? $0.minY > frame.minY : $0.minX > frame.minX }) { return .bottom }
        return .middle
    }
}
