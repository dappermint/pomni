// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

extension NiriLayoutEngine {
    func interactiveMoveBegin(
        windowId: NodeId,
        windowToken: WindowToken,
        startLocation: CGPoint,
        startFrame: CGRect? = nil,
        allowsInsertion: Bool = false,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        guard interactiveMove == nil else { return false }
        guard interactiveResize == nil else { return false }

        guard let windowNode = findNode(by: windowId, in: context.workspaceId) as? NiriWindow else { return false }
        guard let column = findColumn(containing: windowNode, in: context.workspaceId) else { return false }
        guard let colIdx = columnIndex(of: column, in: context.workspaceId) else { return false }

        if windowNode.isFullscreen {
            return false
        }

        interactiveMove = InteractiveMove(
            windowId: windowId,
            windowToken: windowToken,
            workspaceId: context.workspaceId,
            startMouseLocation: startLocation,
            startFrame: startFrame,
            floatingFrame: startFrame,
            allowsInsertion: allowsInsertion,
            orientation: context.orientation,
            currentHoverTarget: nil
        )

        let cols = columns(in: context.workspaceId)
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )
        let settings = effectiveSettings(in: context.workspaceId)
        state.transitionToColumn(
            colIdx,
            columns: cols,
            context: context,
            animate: false,
            centerMode: settings.centerFocusedColumn,
            alwaysCenterSingleColumn: settings.alwaysCenterSingleColumn,
            edges: viewportEdgeRules(in: context.workspaceId),
            scale: displayScale(in: context.workspaceId),
            viewFrame: monitorForWorkspace(context.workspaceId)?.frame
        )

        return true
    }

    func interactiveMoveUpdate(currentLocation: CGPoint) -> MoveHoverTarget? {
        guard let move = interactiveMove else { return nil }
        guard findNode(by: move.windowId, in: move.workspaceId) != nil else {
            interactiveMoveCancel()
            return nil
        }
        let hoverTarget = moveTarget(for: move, at: currentLocation)
        interactiveMove?.currentHoverTarget = hoverTarget
        return hoverTarget
    }

    func interactiveMoveTargetFrame() -> CGRect? {
        guard let move = interactiveMove,
              let target = move.currentHoverTarget,
              let window = findNode(by: target.nodeId, in: move.workspaceId) as? NiriWindow,
              let frame = window.renderedFrame ?? window.frame
        else { return nil }
        return WindowMoveGeometry.targetFrame(in: frame, direction: target.direction)
    }

    func interactiveMoveEnd(
        at location: CGPoint,
        motion: MotionSnapshot,
        state: inout ViewportState,
        workingFrame: CGRect,
        gaps: CGFloat
    ) -> Bool {
        assertSanctionedMutation()
        guard let move = interactiveMove else { return false }
        defer { interactiveMove = nil }

        guard let target = moveTarget(for: move, at: location) else {
            return false
        }

        let context = NiriInteractionContext(
            workspaceId: move.workspaceId,
            motion: motion,
            workingFrame: workingFrame,
            gaps: gaps,
            orientation: move.orientation
        )
        guard let direction = target.direction else {
            return swapWindowsByMove(
                sourceWindowId: move.windowId,
                targetWindowId: target.nodeId,
                context: context,
                state: &state
            )
        }
        if let step = direction.primaryStep(for: move.orientation) {
            return insertWindowInNewColumnByMove(
                sourceWindowId: move.windowId,
                targetWindowId: target.nodeId,
                after: step > 0,
                context: context,
                state: &state
            )
        }
        return stackWindowByMoveDrop(
            sourceWindowId: move.windowId,
            targetWindowId: target.nodeId,
            position: direction.secondaryStep(for: move.orientation) == 1 ? .after : .before,
            context: context,
            state: &state
        )
    }

    func interactiveMoveCancel() {
        interactiveMove = nil
    }

    func interactiveMoveClearTarget() {
        interactiveMove?.currentHoverTarget = nil
    }

    func hitTestMoveTarget(
        point: CGPoint,
        excludingWindowId: NodeId?,
        allowsInsertion: Bool = false,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> MoveHoverTarget? {
        guard let root = root(for: workspaceId) else { return nil }

        for column in root.columns {
            for child in column.children {
                guard let window = child as? NiriWindow,
                      window.id != excludingWindowId,
                      isProjectedFocusableWindow(window, in: workspaceId),
                      let frame = window.renderedFrame ?? window.frame,
                      frame.contains(point)
                else { continue }
                return MoveHoverTarget(
                    nodeId: window.id,
                    token: window.token,
                    direction: allowsInsertion ? WindowMoveGeometry.insertionDirection(at: point, in: frame) : nil
                )
            }
        }

        return nil
    }

    private func moveTarget(for move: InteractiveMove, at location: CGPoint) -> MoveHoverTarget? {
        let dragDistance = hypot(
            location.x - move.startMouseLocation.x,
            location.y - move.startMouseLocation.y
        )
        guard dragDistance >= moveConfiguration.dragThreshold else { return nil }
        return hitTestMoveTarget(
            point: location,
            excludingWindowId: move.windowId,
            allowsInsertion: move.allowsInsertion,
            in: move.workspaceId
        )
    }

    private func insertWindowInNewColumnByMove(
        sourceWindowId: NodeId,
        targetWindowId: NodeId,
        after: Bool,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        guard let sourceWindow = findNode(by: sourceWindowId, in: context.workspaceId) as? NiriWindow,
              let sourceColumn = findColumn(containing: sourceWindow, in: context.workspaceId),
              let sourceIndex = columnIndex(of: sourceColumn, in: context.workspaceId),
              let targetWindow = findNode(by: targetWindowId, in: context.workspaceId) as? NiriWindow,
              let targetColumn = findColumn(containing: targetWindow, in: context.workspaceId),
              let targetIndex = columnIndex(of: targetColumn, in: context.workspaceId)
        else {
            return false
        }
        let insertIndex = after ? targetIndex + 1 : targetIndex
        if sourceColumn.windowNodes.count == 1, insertIndex == sourceIndex || insertIndex == sourceIndex + 1 {
            return false
        }
        return insertWindowInNewColumn(sourceWindow, insertIndex: insertIndex, context: context, state: &state)
    }

    private func stackWindowByMoveDrop(
        sourceWindowId: NodeId,
        targetWindowId: NodeId,
        position: InsertPosition,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        guard let sourceWindow = findNode(by: sourceWindowId, in: context.workspaceId) as? NiriWindow,
              let sourceColumn = findColumn(containing: sourceWindow, in: context.workspaceId)
        else {
            return false
        }
        let (first, second) = position == .after
            ? (targetWindowId, sourceWindowId) : (sourceWindowId, targetWindowId)
        var previous: NodeId?
        for member in sourceColumn.windowNodes
            where !isExcludedFromProjection(member.token, in: context.workspaceId)
        {
            if member.id == second {
                if previous == first { return false }
                break
            }
            previous = member.id
        }
        guard insertWindowByMove(
            sourceWindowId: sourceWindowId,
            targetWindowId: targetWindowId,
            position: position,
            context: context,
            state: &state
        ) else {
            return false
        }
        if context.orientation == .vertical {
            sourceWindow.windowWidth = .default
        }
        if sourceColumn.isTabbed {
            updateTabbedColumnVisibility(column: sourceColumn)
        }
        activateWindow(sourceWindowId, in: context.workspaceId)
        return true
    }

    func swapWindowsByMove(
        sourceWindowId: NodeId,
        targetWindowId: NodeId,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        guard let sourceWindow = findNode(by: sourceWindowId, in: context.workspaceId) as? NiriWindow,
              let targetWindow = findNode(by: targetWindowId, in: context.workspaceId) as? NiriWindow
        else {
            return false
        }

        guard let sourceColumn = findColumn(containing: sourceWindow, in: context.workspaceId),
              let targetColumn = findColumn(containing: targetWindow, in: context.workspaceId)
        else {
            return false
        }

        if sourceColumn.id == targetColumn.id {
            sourceWindow.swapWith(targetWindow)

            if sourceColumn.isTabbed {
                sourceColumn.clampActiveTileIdx()
            }
        } else {
            guard let sourceIdx = sourceColumn.children.firstIndex(where: { $0.id == sourceWindowId }),
                  let targetIdx = targetColumn.children.firstIndex(where: { $0.id == targetWindowId })
            else {
                return false
            }

            guard columnCanAcceptTransfer(
                targetColumn,
                adding: sourceWindow,
                removing: targetWindow,
                in: context.workspaceId,
                geometry: context.sizingGeometry
            ), columnCanAcceptTransfer(
                sourceColumn,
                adding: targetWindow,
                removing: sourceWindow,
                in: context.workspaceId,
                geometry: context.sizingGeometry
            ) else {
                return false
            }

            swapColumnMembers(
                source: (sourceWindow, sourceColumn), target: (targetWindow, targetColumn),
                indices: (sourceIdx, targetIdx)
            )
        }

        ensureSelectionVisible(
            node: sourceWindow,
            context: context,
            state: &state
        )

        return true
    }

    private func swapColumnMembers(
        source: (window: NiriWindow, column: NiriContainer),
        target: (window: NiriWindow, column: NiriContainer),
        indices: (source: Int, target: Int)
    ) {
        let sourceSize = source.window.size
        let sourceHeight = source.window.height
        let targetSize = target.window.size
        let targetHeight = target.window.height

        source.window.detach()
        target.window.detach()

        source.column.insertChild(target.window, at: indices.source)
        target.column.insertChild(source.window, at: indices.target)

        source.window.size = targetSize
        source.window.height = targetHeight
        target.window.size = sourceSize
        target.window.height = sourceHeight

        if source.column.isTabbed {
            source.column.clampActiveTileIdx()
        }
        if target.column.isTabbed {
            target.column.clampActiveTileIdx()
        }
    }

    func insertWindowByMove(
        sourceWindowId: NodeId,
        targetWindowId: NodeId,
        position: InsertPosition,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        guard let sourceWindow = findNode(by: sourceWindowId, in: context.workspaceId) as? NiriWindow,
              let targetWindow = findNode(by: targetWindowId, in: context.workspaceId) as? NiriWindow
        else {
            return false
        }

        if let sourceColumn = findColumn(containing: sourceWindow, in: context.workspaceId),
           let targetColumn = findColumn(containing: targetWindow, in: context.workspaceId),
           sourceColumn.id != targetColumn.id,
           !columnCanAcceptTransfer(
               targetColumn,
               adding: sourceWindow,
               in: context.workspaceId,
               geometry: context.sizingGeometry
           )
        {
            return false
        }

        guard stackWindow(
            sourceWindow,
            beside: targetWindow,
            position: position,
            in: context.workspaceId
        ) else {
            return false
        }

        ensureSelectionVisible(
            node: sourceWindow,
            context: context,
            state: &state
        )

        return true
    }

    func stackWindow(
        _ sourceWindow: NiriWindow,
        beside targetWindow: NiriWindow,
        position: InsertPosition,
        removingEmptySource: Bool = true,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let sourceColumn = findColumn(containing: sourceWindow, in: workspaceId),
              let targetColumn = findColumn(containing: targetWindow, in: workspaceId)
        else {
            return false
        }

        guard let targetIdx = targetColumn.children.firstIndex(where: { $0.id == targetWindow.id }) else {
            return false
        }

        let sameColumn = sourceColumn.id == targetColumn.id
        let sourceColumnWillBeEmpty = sourceColumn.children.count == 1 && !sameColumn

        sourceWindow.detach()

        let insertIdx: Int
        if sameColumn {
            let currentTargetIdx = targetColumn.children.firstIndex(where: { $0.id == targetWindow.id }) ?? targetIdx
            insertIdx = position == .before ? currentTargetIdx : currentTargetIdx + 1
        } else {
            insertIdx = position == .before ? targetIdx : targetIdx + 1
        }

        targetColumn.insertChild(sourceWindow, at: insertIdx)

        sourceWindow.size = 1.0
        sourceWindow.height = .default

        finishMoveColumns(
            sourceColumn,
            target: targetColumn,
            removeSource: removingEmptySource && sourceColumnWillBeEmpty
        )

        return true
    }

    private func finishMoveColumns(
        _ sourceColumn: NiriContainer,
        target targetColumn: NiriContainer,
        removeSource: Bool
    ) {
        if removeSource {
            sourceColumn.remove()
        }

        if sourceColumn.isTabbed {
            sourceColumn.clampActiveTileIdx()
        }
        if targetColumn.isTabbed {
            targetColumn.clampActiveTileIdx()
        }
    }
}

extension NiriLayoutEngine {
    struct InteractiveResizeTarget {
        let workspaceId: WorkspaceDescriptor.ID
        let window: NiriWindow
        let column: NiriContainer
        let columnIndex: Int
    }

    func cancelInteractiveResize(
        for column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let resize = interactiveResize, resize.workspaceId == workspaceId else { return }
        guard let resizeWindow = findNode(by: resize.windowId, in: workspaceId) as? NiriWindow,
              let resizeColumn = findColumn(containing: resizeWindow, in: workspaceId),
              resizeColumn === column
        else {
            return
        }

        clearInteractiveResize()
    }

    func hitTestTiled(
        point: CGPoint,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriWindow? {
        guard let root = root(for: workspaceId) else { return nil }

        for column in root.columns {
            for child in column.children {
                guard let window = child as? NiriWindow,
                      isProjectedFocusableWindow(window, in: workspaceId),
                      let frame = window.renderedFrame ?? window.frame else { continue }

                if frame.contains(point) {
                    return window
                }
            }
        }

        return nil
    }

    func hitTestFocusableWindow(
        point: CGPoint,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriWindow? {
        guard let root = root(for: workspaceId) else { return nil }

        var firstVisibleMatch: NiriWindow?

        for column in root.columns {
            for child in column.children {
                guard let window = child as? NiriWindow,
                      isProjectedFocusableWindow(window, in: workspaceId),
                      let frame = window.renderedFrame ?? window.frame,
                      frame.contains(point)
                else {
                    continue
                }

                if window.isFullscreen {
                    return window
                }

                if firstVisibleMatch == nil {
                    firstVisibleMatch = window
                }
            }
        }

        return firstVisibleMatch
    }

    private func interactiveResizeStartWidth(
        for column: NiriContainer,
        window: NiriWindow,
        workspaceId: WorkspaceDescriptor.ID
    ) -> CGFloat {
        if column.cachedWidth > 0 {
            return column.cachedWidth
        }
        if let width = column.frame?.width, width > 0 {
            return width
        }
        if let width = column.renderedFrame?.width, width > 0 {
            return width
        }
        if let width = window.frame?.width, width > 0 {
            let tabOffset = projectedWindows(in: column, workspaceId: workspaceId).count > 1
                ? renderStyle.tabIndicatorWidth
                : 0
            return width + tabOffset
        }
        return projectedWidthBounds(for: column, workspaceId: workspaceId).min
    }

    private func interactiveResizeStartHeight(
        for column: NiriContainer,
        window: NiriWindow,
        workspaceId: WorkspaceDescriptor.ID
    ) -> CGFloat {
        if column.cachedHeight > 0 {
            return column.cachedHeight
        }
        if let height = column.frame?.height, height > 0 {
            return height
        }
        if let height = column.renderedFrame?.height, height > 0 {
            return height
        }
        if let height = window.frame?.height, height > 0 {
            return height
        }
        return projectedHeightBounds(for: column, workspaceId: workspaceId).min
    }

    func calculateHorizontalPixelsPerWeightUnit(
        column: NiriContainer,
        workspaceId: WorkspaceDescriptor.ID,
        monitorFrame: CGRect,
        gaps: LayoutGaps
    ) -> CGFloat {
        let windows = projectedWindows(in: column, workspaceId: workspaceId)
        guard !windows.isEmpty else { return 0 }

        let totalWeight = windows.reduce(CGFloat(0)) { $0 + $1.widthWeight }
        guard totalWeight > 0 else { return 0 }

        let tabOffset = column.isTabbed && windows.count > 1 ? renderStyle.tabIndicatorWidth : 0
        let totalGaps = CGFloat(windows.count + 1) * gaps.horizontal
        let usableWidth = monitorFrame.width - tabOffset - totalGaps

        return usableWidth / totalWeight
    }

    func interactiveResizeTarget(
        windowId: NodeId,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> InteractiveResizeTarget? {
        guard interactiveResize == nil, interactiveMove == nil,
              let window = findNode(by: windowId, in: workspaceId) as? NiriWindow,
              isProjectedFocusableWindow(window, in: workspaceId),
              !window.isFullscreen, !window.constraints.isFixed,
              let column = findColumn(containing: window, in: workspaceId),
              let columnIndex = columnIndex(of: column, in: workspaceId)
        else { return nil }

        return InteractiveResizeTarget(
            workspaceId: workspaceId, window: window, column: column, columnIndex: columnIndex
        )
    }

    func interactiveResizeBegin(
        windowId: NodeId,
        edges: ResizeEdge,
        startLocation: CGPoint,
        in workspaceId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation,
        viewOffset: CGFloat? = nil
    ) -> Bool {
        guard let target = interactiveResizeTarget(windowId: windowId, in: workspaceId) else { return false }
        beginInteractiveResize(
            target: target, edges: edges, startLocation: startLocation,
            orientation: orientation, viewOffset: viewOffset
        )
        return true
    }

    func beginInteractiveResize(
        target: borrowing InteractiveResizeTarget, edges: ResizeEdge, startLocation: CGPoint,
        orientation: Monitor.Orientation, viewOffset: CGFloat?
    ) {
        let workspaceId = target.workspaceId
        let columnIndex = target.columnIndex
        let windowNode = target.window
        let column = target.column

        let baseline = interactiveResizeBaseline(
            windowNode,
            column: column,
            edges: edges,
            workspaceId: workspaceId,
            orientation: orientation
        )
        let isLeadingPrimaryEdge = switch orientation {
        case .horizontal: edges.contains(.left)
        case .vertical: edges.contains(.bottom)
        }
        let workspace = ensureState(for: workspaceId)
        interactiveResize = InteractiveResize(
            windowId: windowNode.id,
            workspaceId: workspaceId,
            originalContainerSpan: baseline.containerSpan,
            originalWindowBaseline: baseline.window,
            edges: edges,
            startMouseLocation: startLocation,
            columnIndex: columnIndex,
            orientation: orientation,
            originalViewOffset: isLeadingPrimaryEdge ? viewOffset : nil,
            origin: .init(
                columnId: column.id,
                sizing: containerSizingState(for: column),
                fittedWidth: column.fittedWidth,
                fittedHeight: column.fittedHeight,
                secondary: windowNode.secondarySizing(orientation: orientation),
                manualCount: orientation == .horizontal ? workspace.manualWidthColumnCount : workspace
                    .manualHeightColumnCount,
                shrinkToFit: workspace.shrinkToFitColumnIds.contains(column.id)
            )
        )
    }

    private func interactiveResizeBaseline(
        _ windowNode: NiriWindow, column: NiriContainer, edges: ResizeEdge,
        workspaceId: WorkspaceDescriptor.ID, orientation: Monitor.Orientation
    ) -> (containerSpan: CGFloat?, window: InteractiveResize.WindowBaseline?) {
        let originalContainerSpan: CGFloat?
        let originalWindowBaseline: InteractiveResize.WindowBaseline?
        switch orientation {
        case .horizontal:
            originalContainerSpan = edges.hasHorizontal
                ? interactiveResizeStartWidth(for: column, window: windowNode, workspaceId: workspaceId)
                : nil
            originalWindowBaseline = edges.hasVertical ? .weight(windowNode.size) : nil
        case .vertical:
            originalContainerSpan = edges.hasVertical
                ? interactiveResizeStartHeight(for: column, window: windowNode, workspaceId: workspaceId)
                : nil
            if edges.hasHorizontal,
               let singleWindowContext = singleWindowLayoutContext(
                   in: workspaceId,
                   excluding: projectionExclusions(in: workspaceId)
               ),
               singleWindowContext.container === column
            {
                originalWindowBaseline = .fixedPixels(
                    windowNode.resolvedWidth
                        ?? windowNode.frame?.width
                        ?? windowNode.renderedFrame?.width
                        ?? windowNode.widthWeight
                )
            } else {
                originalWindowBaseline = edges.hasHorizontal ? .weight(windowNode.widthWeight) : nil
            }
        }
        return (originalContainerSpan, originalWindowBaseline)
    }

    func interactiveResizeUpdate(
        currentLocation: CGPoint,
        monitorFrame: CGRect,
        gaps: LayoutGaps,
        viewportState: ((inout ViewportState) -> Void) -> Void = { _ in }
    ) -> Bool {
        guard let resize = interactiveResize else { return false }

        guard let windowNode = findNode(by: resize.windowId, in: resize.workspaceId) as? NiriWindow else {
            clearInteractiveResize()
            return false
        }

        guard let column = findColumn(containing: windowNode, in: resize.workspaceId) else {
            clearInteractiveResize()
            return false
        }

        let delta = CGPoint(
            x: currentLocation.x - resize.startMouseLocation.x,
            y: currentLocation.y - resize.startMouseLocation.y
        )

        let context = ResizeUpdateContext(resize: resize, delta: delta, monitorFrame: monitorFrame, gaps: gaps)
        switch resize.orientation {
        case .horizontal:
            let widthChanged = resizeHorizontalColumn(column, context: context, viewportState: viewportState)
            let heightChanged = resizeHorizontalWindow(windowNode, column: column, context: context)
            return widthChanged || heightChanged
        case .vertical:
            let widthChanged = resizeVerticalWindow(windowNode, column: column, context: context)
            let heightChanged = resizeVerticalColumn(column, context: context, viewportState: viewportState)
            return widthChanged || heightChanged
        }
    }

    func projectedWidthBounds(
        for column: NiriContainer,
        workspaceId: WorkspaceDescriptor.ID
    ) -> (min: CGFloat, max: CGFloat?) {
        let windows = projectedWindows(in: column, workspaceId: workspaceId)
        var minimum: CGFloat = 1
        var maximum: CGFloat?
        for window in windows {
            let constraints = window.constraints.normalized()
            if window.deferredMinimumOrientation != .horizontal {
                minimum = max(minimum, constraints.minSize.width)
            }
            if constraints.hasMaxWidth {
                maximum = min(maximum ?? constraints.maxSize.width, constraints.maxSize.width)
            }
        }
        let contentInset = column.isTabbed && windows.count > 1 ? tabContentInset(for: column) : 0
        return (
            minimum + contentInset,
            maximum.map { max($0, minimum) + contentInset }
        )
    }

    func projectedHeightBounds(
        for column: NiriContainer,
        workspaceId: WorkspaceDescriptor.ID
    ) -> (min: CGFloat, max: CGFloat?) {
        let windows = projectedWindows(in: column, workspaceId: workspaceId)
        var minimum: CGFloat = 1
        var maximum: CGFloat?
        for window in windows {
            let constraints = window.constraints.normalized()
            if window.deferredMinimumOrientation != .vertical {
                minimum = max(minimum, constraints.minSize.height)
            }
            if constraints.hasMaxHeight {
                maximum = min(maximum ?? constraints.maxSize.height, constraints.maxSize.height)
            }
        }
        return (minimum, maximum.map { max($0, minimum) })
    }

    func rollBackInteractiveResize() -> CGFloat? {
        guard let resize = interactiveResize else { return nil }
        clearInteractiveResize()
        guard let origin = resize.origin,
              let window = findNode(by: resize.windowId, in: resize.workspaceId) as? NiriWindow,
              let column = findColumn(containing: window, in: resize.workspaceId),
              column.id == origin.columnId else { return nil }
        if resize.originalWindowBaseline != nil {
            window.setSecondarySizing(origin.secondary, orientation: resize.orientation)
        }
        guard let span = resize.originalContainerSpan else { return nil }
        let workspace = ensureState(for: resize.workspaceId)
        applyContainerSizingState(origin.sizing, to: column)
        column.setCachedPrimarySpan(span, orientation: resize.orientation)
        column.fittedWidth = origin.fittedWidth
        column.fittedHeight = origin.fittedHeight
        if resize.orientation == .horizontal {
            workspace.manualWidthColumnCount = origin.manualCount
        } else {
            workspace.manualHeightColumnCount = origin.manualCount
        }
        if origin.shrinkToFit { workspace.shrinkToFitColumnIds.insert(column.id) }
        return resize.originalViewOffset
    }

    func clearInteractiveResize() {
        interactiveResize = nil
    }

    func interactiveResizeEnd(
        windowId: NodeId? = nil,
        motion: MotionSnapshot,
        state: inout ViewportState,
        workingFrame: CGRect,
        gaps: CGFloat,
        preservesSelection: Bool = false
    ) {
        assertSanctionedMutation()
        guard let resize = interactiveResize else { return }

        if let windowId, windowId != resize.windowId {
            return
        }

        interactiveResize = nil
        guard let anchorId = preservesSelection ? state.selectedNodeId : resize.windowId,
              let anchor = findNode(by: anchorId, in: resize.workspaceId) as? NiriWindow,
              !preservesSelection || isProjectedFocusableWindow(anchor, in: resize.workspaceId)
        else { return }
        let context = NiriInteractionContext(
            workspaceId: resize.workspaceId, motion: motion, workingFrame: workingFrame,
            gaps: gaps, orientation: resize.orientation
        )
        ensureSelectionVisible(node: anchor, context: context, state: &state)
        if resize.originalContainerSpan != nil {
            recoverSettledCoverage(context: context, state: &state)
        }
    }
}

extension NiriLayoutEngine {
    func liveColumnMoveCanCarry(
        from source: NiriInteractionContext,
        to target: NiriInteractionContext
    ) -> Bool {
        guard let move = liveColumnMove,
              move.workspaceId == source.workspaceId,
              target.workspaceId != source.workspaceId
        else { return false }
        return findNode(by: move.windowId, in: source.workspaceId) is NiriWindow
    }

    func liveColumnMoveCarry(
        cursor: CGPoint,
        windowPrimarySpan: CGFloat?,
        from source: NiriInteractionContext,
        to target: NiriInteractionContext,
        viewports: inout [WorkspaceDescriptor.ID: ViewportState]
    ) -> [WindowToken] {
        assertSanctionedMutation()
        var sourceState = viewports[source.workspaceId] ?? ViewportState()
        var targetState = viewports[target.workspaceId] ?? ViewportState()
        defer {
            viewports[source.workspaceId] = sourceState
            viewports[target.workspaceId] = targetState
        }
        guard liveColumnMoveCanCarry(from: source, to: target),
              var move = liveColumnMove,
              let window = findNode(by: move.windowId, in: source.workspaceId) as? NiriWindow
        else { return [] }
        if move.landing != nil {
            _ = placeLiveLanding(nil, move: &move, context: source, state: &sourceState)
        }
        guard let column = window.parent as? NiriContainer else {
            replaceLiveColumnMove(with: move)
            return []
        }
        var carry = move.carry ?? .init(originalWorkspaceId: move.workspaceId, originalOwnSizing: move.ownSizing)
        let parked = leaveLiveStrip(window, move: move, context: source, state: &sourceState)
        restoreWidenedLiveColumn(carry.widenedColumn)
        if move.carry == nil {
            carry.parkedHomeColumn = parked
        }
        if target.workspaceId != carry.originalWorkspaceId,
           !carry.visitedStrips.contains(where: { $0.workspaceId == target.workspaceId })
        {
            carry.visitedStrips.append(liveVisitedStrip(in: target.workspaceId, viewport: targetState))
        }
        carry.widenedColumn = widenLoneLiveColumn(context: target, state: &targetState)
        let carried = liveCarriedColumn(for: window, from: column, wholeColumn: move.isWholeColumn)
        let inset = move.isWholeColumn && target.orientation == .horizontal ? tabContentInset(for: column) : 0
        let sizing = windowPrimarySpan.map { liveCarriedSizing(windowPrimarySpan: $0 + inset, context: target) }
            ?? move.ownSizing

        move.carry = carry
        move.forgetStrip()
        if source.orientation != target.orientation {
            move.heading = nil
            move.headingFromX = target.primaryCoordinate(of: cursor)
        }
        move.workspaceId = target.workspaceId
        move.homeSlotIndex = 0
        move.lockedTarget = nil
        move.ownWindowSizing = .init(height: .default, windowWidth: .default)
        move.ownSizing = sizing
        enterLiveStrip(carried, cursor: cursor, move: &move, context: target, state: &targetState)
        move.phase = .settling
        replaceLiveColumnMove(with: move)
        targetState.selectedNodeId = window.id
        return carried.windowNodes.map(\.token)
    }

    private func liveVisitedStrip(
        in workspaceId: WorkspaceDescriptor.ID,
        viewport: ViewportState
    ) -> LiveColumnMove.VisitedStrip {
        let columns = columns(in: workspaceId)
        return .init(
            workspaceId: workspaceId,
            viewport: viewport,
            activeColumnId: columns.indices.contains(viewport.activeColumnIndex)
                ? columns[viewport.activeColumnIndex].id
                : nil
        )
    }

    private func liveCarriedColumn(
        for window: NiriWindow,
        from column: NiriContainer,
        wholeColumn: Bool
    ) -> NiriContainer {
        guard !wholeColumn else { return column }
        let carried = NiriContainer()
        resetMovedWindowColumnLocalSizing(window)
        carried.appendChild(window)
        return carried
    }

    func liveColumnMoveReturnHome(
        contexts: [WorkspaceDescriptor.ID: NiriInteractionContext],
        viewports: inout [WorkspaceDescriptor.ID: ViewportState]
    ) -> [WindowToken] {
        assertSanctionedMutation()
        guard var move = liveColumnMove,
              let carry = move.carry,
              let current = contexts[move.workspaceId],
              let window = findNode(by: move.windowId, in: move.workspaceId) as? NiriWindow,
              window.parent is NiriContainer
        else { return [] }
        var currentState = viewports[current.workspaceId] ?? ViewportState()
        if move.landing != nil {
            _ = placeLiveLanding(nil, move: &move, context: current, state: &currentState)
        }
        guard let column = window.parent as? NiriContainer else {
            viewports[current.workspaceId] = currentState
            replaceLiveColumnMove(with: move)
            return []
        }
        _ = leaveLiveStrip(window, move: move, context: current, state: &currentState)
        restoreWidenedLiveColumn(carry.widenedColumn)
        viewports[current.workspaceId] = currentState
        restoreLiveVisitedStrips(carry.visitedStrips, contexts: contexts, viewports: &viewports)
        let home = rebuildLiveHome(
            wholeColumn: move.isWholeColumn,
            originalColumnId: move.originalSlot.columnId,
            carry: carry,
            from: column,
            window: window
        )

        move.carry = nil
        move.forgetStrip()
        move.workspaceId = carry.originalWorkspaceId
        move.setHome(columnId: home.id, inStack: home.windowNodes.count > 1 && !move.isWholeColumn)
        move.homeSlotIndex = home.windowNodes.count - 1
        move.ownSizing = carry.originalOwnSizing
        move.lockedTarget = nil
        replaceLiveColumnMove(with: move)
        return move.isWholeColumn ? home.windowNodes.map(\.token) : [window.token]
    }

    private func restoreLiveVisitedStrips(
        _ visitedStrips: [LiveColumnMove.VisitedStrip],
        contexts: [WorkspaceDescriptor.ID: NiriInteractionContext],
        viewports: inout [WorkspaceDescriptor.ID: ViewportState]
    ) {
        for visited in visitedStrips {
            guard let context = contexts[visited.workspaceId], var state = viewports[visited.workspaceId] else {
                continue
            }
            restoreLiveVisitedStrip(visited, context: context, state: &state)
            viewports[visited.workspaceId] = state
        }
    }

    private func rebuildLiveHome(
        wholeColumn: Bool,
        originalColumnId: NodeId,
        carry: LiveColumnMove.Carry,
        from column: NiriContainer,
        window: NiriWindow
    ) -> NiriContainer {
        let originalWorkspaceId = carry.originalWorkspaceId
        let workspaceState = ensureState(for: originalWorkspaceId)
        let home: NiriContainer
        if wholeColumn {
            column.isLiveHomeSpot = false
            workspaceState.root.appendChild(column)
            home = column
        } else if let parked = carry.parkedHomeColumn {
            workspaceState.root.appendChild(parked)
            home = parked
        } else if let column = liveColumn(withId: originalColumnId, in: originalWorkspaceId) {
            home = column
        } else {
            home = NiriContainer()
            workspaceState.root.appendChild(home)
            initializeNewContainerSizing(home, in: originalWorkspaceId, initialState: carry.originalOwnSizing)
        }
        if wholeColumn {
            for node in home.windowNodes {
                workspaceState.index(node)
            }
        } else {
            home.appendChild(window)
            workspaceState.index(window)
        }
        return home
    }

    func liveCarriedSizing(windowPrimarySpan: CGFloat, context: NiriInteractionContext) -> NiriContainerSizingState {
        let available = context.primarySpan - context.gaps
        let proportion = available > 0 ? (windowPrimarySpan + context.gaps) / available : 1
        return initialContainerSizingState(for: proportion.clamped(to: 0.05 ... 1.0))
    }

    func restoreWidenedLiveColumn(_ widened: LiveColumnMove.WidenedColumn?) {
        guard let widened, let column = liveColumn(withId: widened.columnId, in: widened.workspaceId) else { return }
        restoreLiveSizing(widened.sizing, to: column)
    }

    private func widenLoneLiveColumn(
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> LiveColumnMove.WidenedColumn? {
        guard let single = singleWindowLayoutContext(in: context.workspaceId),
              let shown = single.window.frame
        else { return nil }
        let column = single.container
        let widened = LiveColumnMove.WidenedColumn(
            workspaceId: context.workspaceId,
            columnId: column.id,
            sizing: containerSizingState(for: column)
        )
        if context.orientation == .horizontal {
            column.width = .fixed(shown.width)
            column.isFullWidth = false
            column.cachedWidth = 0
            column.widthAnimation = nil
            column.targetWidth = nil
        } else {
            column.height = .fixed(shown.height)
            column.isFullHeight = false
            column.cachedHeight = 0
            column.heightAnimation = nil
            column.targetHeight = nil
        }
        let shownStart = context.primaryStart(of: shown)
        if let placed = liveColumnStrip(context: context, state: state).first(where: { $0.column === column }) {
            state.rebaseOffset(by: placed.minX - shownStart)
        }
        return widened
    }

    private func liveStripAnchor(
        _ column: NiriContainer,
        leaving: Bool,
        in root: NiriRoot
    ) -> NiriContainer? {
        let columns = root.columns.filter { !$0.isLiveDropSpace }
        guard let index = columns.firstIndex(where: { $0 === column }) else { return nil }
        guard leaving else { return column }
        if index > 0 { return columns[index - 1] }
        return columns.indices.contains(index + 1) ? columns[index + 1] : nil
    }

    private func leaveLiveStrip(
        _ window: NiriWindow,
        move: LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriContainer? {
        guard let root = root(for: context.workspaceId),
              let column = window.parent as? NiriContainer
        else { return nil }
        let anchor = liveStripAnchor(
            column,
            leaving: move.isWholeColumn || column.windowNodes.count == 1,
            in: root
        )
        if let anchor {
            retargetActiveColumn(to: anchor, context: context, state: &state)
        }
        let before = primaryPositions(context: context, state: state)
        liveDropSpace(for: move)?.remove()
        var parked: NiriContainer?
        if move.isWholeColumn {
            column.detach()
            for node in column.windowNodes {
                states[context.workspaceId]?.unindex(node)
            }
        } else {
            window.detach()
            states[context.workspaceId]?.unindex(window)
        }
        if move.isWholeColumn {
            column.isLiveHomeSpot = false
        } else if column.windowNodes.isEmpty {
            column.detach()
            if move.carry == nil, column.id == move.originalSlot.columnId {
                parked = column
            }
        } else {
            if column.isTabbed, column.windowNodes.count == 1 {
                column.displayMode = .normal
            }
            column.setActiveTileIdx(min(column.activeTileIdx, column.windowNodes.count - 1))
            updateTabbedColumnVisibility(column: column)
            column.setCachedPrimarySpan(0, orientation: context.orientation)
        }
        if let anchor {
            animateLiveColumnChange(from: before, anchoredOn: anchor, context: context, state: &state)
            state.selectedNodeId = anchor.windowNodes.first?.id
        } else {
            state.activeColumnIndex = 0
            state.selectedNodeId = nil
        }
        if let slot = move.narrowedSlot, slot.columnId == column.id {
            restoreLiveSlotWidth(slot, of: column)
        }
        return parked
    }

    private func enterLiveStrip(
        _ column: NiriContainer,
        cursor: CGPoint,
        move: inout LiveColumnMove,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let workspaceState = ensureState(for: context.workspaceId)
        let strip = liveColumnStrip(context: context, state: state).filter { !$0.column.windowNodes.isEmpty }
        let primary = context.primaryCoordinate(of: cursor)
        let under = strip.first { $0.contains(x: primary) }?.column
            ?? strip.min { abs($0.midX - primary) < abs($1.midX - primary) }?.column
        let side = under.map {
            liveTargetSide($0, cursor: cursor, strip: strip, awayFromHome: false, context: context)
        } ?? .after
        if let under {
            retargetActiveColumn(to: under, context: context, state: &state)
        }
        let before = primaryPositions(context: context, state: state)
        move.originalViewPosition = liveViewPosition(positions: before, context: context, state: state)
            ?? state.viewOffset

        placeLiveColumn(column, beside: under, side: side, sizing: move.ownSizing, in: workspaceState)
        if context.orientation == .horizontal { column.fittedWidth = nil }
        else { column.fittedHeight = nil }
        move.setHome(columnId: column.id, inStack: false)
        closeLivePlace(column, toward: side, move: &move, context: context)
        guard let under else {
            state.activeColumnIndex = columnIndex(of: column, in: context.workspaceId) ?? 0
            return
        }
        let entered = liveColumnStrip(context: context, state: state)
        let pin = liveDropSpacePin(
            leaving: column,
            beside: under,
            heading: move.heading,
            strip: entered,
            at: primary
        )
        _ = applyLiveReorder(
            .init(
                dragged: column,
                target: under,
                side: side,
                pinned: pin.pinned,
                kind: .openDropSpace(existing: nil, beside: column)
            ),
            cursor: cursor,
            move: &move,
            context: context,
            state: &state
        )
        move.lockedTarget = liveTargetLock(under: pin.under, cursor: cursor, strip: entered, context: context)
    }

    private func placeLiveColumn(
        _ column: NiriContainer,
        beside under: NiriContainer?,
        side: LiveColumnMove.Side,
        sizing: NiriContainerSizingState,
        in workspaceState: NiriWorkspaceState
    ) {
        let root = workspaceState.root
        if under == nil {
            for empty in root.columns where empty.windowNodes.isEmpty {
                empty.remove()
            }
        }
        if let under, let index = root.children.firstIndex(where: { $0 === under }) {
            root.insertChild(column, at: side == .before ? index : index + 1)
        } else {
            root.appendChild(column)
        }
        applyContainerSizingState(sizing, to: column)
        for node in column.windowNodes {
            workspaceState.index(node)
        }
        updateTabbedColumnVisibility(column: column)
    }

    private func restoreLiveVisitedStrip(
        _ visited: LiveColumnMove.VisitedStrip,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        if let activeId = visited.activeColumnId,
           let active = columns(in: context.workspaceId).first(where: { $0.id == activeId })
        {
            retargetActiveColumn(to: active, context: context, state: &state)
        }
        state.animateToOffset(
            visited.viewport.viewOffset,
            motion: context.motion,
            scale: displayScale(in: context.workspaceId)
        )
        state.selectedNodeId = visited.viewport.selectedNodeId
    }
}

extension LiveColumnMove {
    mutating func forgetStrip() {
        narrowedSlot = nil
        dropSpaceId = nil
        dwell = nil
        landing = nil
        mateHeight = nil
        pointerHold = nil
        edgeScrollSide = nil
        pulledStripEnd = nil
        originClosedToward = nil
    }
}

extension NiriLayoutEngine {
    func liveColumnOrStripEnd(
        in strip: [LiveColumnMove.StripColumn],
        at cursor: CGPoint,
        ignoring dropSpace: NiriContainer?,
        closedHome: NiriContainer?,
        context: NiriInteractionContext
    ) -> NiriContainer? {
        let primary = context.primaryCoordinate(of: cursor)
        if let match = strip.first(where: {
            $0.column !== dropSpace && $0.column !== closedHome && $0.contains(x: primary)
        }) {
            return match.column
        }
        guard primary >= context.primaryOrigin, primary <= context.primaryEnd else { return nil }
        if let last = strip.last(where: { $0.column !== dropSpace && $0.column !== closedHome }), primary >= last.maxX {
            return last.column
        }
        if let first = strip.first(where: { $0.column !== dropSpace && $0.column !== closedHome }),
           primary < first.minX
        {
            return first.column
        }
        return nil
    }
}
