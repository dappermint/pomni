// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

extension NiriLayoutEngine {
    struct ColumnRenderPosition {
        let primaryPosition: CGFloat
        let renderOffset: CGPoint

        func displacement(to target: Self, orientation: Monitor.Orientation) -> CGPoint {
            let shift = primaryPosition - target.primaryPosition
            switch orientation {
            case .horizontal:
                return CGPoint(x: shift + renderOffset.x - target.renderOffset.x, y: 0)
            case .vertical:
                return CGPoint(x: 0, y: shift + renderOffset.y - target.renderOffset.y)
            }
        }
    }

    struct ColumnTransferResult {
        let sourceBecameEmpty: Bool
        let sourceColumnIndexBeforeCleanup: Int
        let targetColumnIndexAfterInsert: Int
    }

    enum TargetColumnInsertionPolicy {
        case append
        case visualBottom

        func insertionIndex(in targetColumn: NiriContainer) -> Int {
            switch self {
            case .append:
                targetColumn.children.count
            case .visualBottom:
                visualBottomInsertionIndex(in: targetColumn)
            }
        }

        private func visualBottomInsertionIndex(in _: NiriContainer) -> Int {
            // Current child ordering renders index 0 at the visual bottom of a column.
            0
        }
    }

    func resetMovedWindowColumnLocalSizing(_ window: NiriWindow) {
        window.height = .default
        window.windowWidth = .default
        window.resolvedHeight = nil
        window.resolvedWidth = nil
        window.heightFixedByConstraint = false
        window.widthFixedByConstraint = false
    }

    func primarySizeKeyPath(
        for orientation: Monitor.Orientation
    ) -> KeyPath<NiriContainer, CGFloat> {
        switch orientation {
        case .horizontal: \.cachedWidth
        case .vertical: \.cachedHeight
        }
    }

    func primaryDisplacement(
        _ primary: CGFloat,
        secondary: CGFloat = 0,
        orientation: Monitor.Orientation
    ) -> CGPoint {
        switch orientation {
        case .horizontal: CGPoint(x: primary, y: secondary)
        case .vertical: CGPoint(x: secondary, y: primary)
        }
    }

    func animateTransferredWindow(
        _ window: NiriWindow,
        from source: ColumnRenderPosition,
        to target: ColumnRenderPosition,
        context: NiriInteractionContext
    ) {
        guard context.motion.animationsEnabled else {
            window.stopMoveAnimations()
            return
        }
        let displacement = source.displacement(to: target, orientation: context.orientation)
        if displacement.x != 0 || displacement.y != 0 {
            let monitor = monitorForWorkspace(context.workspaceId)
            window.animateMoveFrom(
                displacement: displacement,
                yContainmentFrame: context.predictsVerticalTransfer ? monitor?.frame : nil,
                clock: animationClock,
                config: context.motion.scaled(windowMovementAnimationConfig),
                displayRefreshRate: monitor?.refreshRate ?? Self.fallbackDisplayRefreshRate,
                animated: true
            )
        }
    }

    @discardableResult
    func moveWindowToColumn(
        _ node: NiriWindow,
        from sourceColumn: NiriContainer,
        to targetColumn: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        targetInsertionPolicy: TargetColumnInsertionPolicy = .append,
        activateInsertedWindowInTarget: Bool = false
    ) -> ColumnTransferResult {
        let sourceColumnIndexBeforeCleanup = columnIndex(of: sourceColumn, in: workspaceId) ?? 0
        let sourceWasTabbed = sourceColumn.displayMode == .tabbed
        let targetActiveTileIdxBeforeInsert = targetColumn.activeTileIdx
        sourceColumn.adjustActiveTileIdxForRemoval(of: node)

        node.detach()
        let insertedIndex = targetInsertionPolicy
            .insertionIndex(in: targetColumn)
            .clamped(to: 0 ... targetColumn.children.count)
        targetColumn.insertChild(node, at: insertedIndex)
        resetMovedWindowColumnLocalSizing(node)

        if sourceWasTabbed, !sourceColumn.children.isEmpty {
            sourceColumn.clampActiveTileIdx()
            updateTabbedColumnVisibility(column: sourceColumn)
        }

        if activateInsertedWindowInTarget {
            targetColumn.setActiveTileIdx(insertedIndex)
        } else if insertedIndex <= targetActiveTileIdxBeforeInsert {
            targetColumn.setActiveTileIdx(targetActiveTileIdxBeforeInsert + 1)
        }

        if targetColumn.displayMode == .tabbed {
            updateTabbedColumnVisibility(column: targetColumn)
        } else {
            node.isHiddenInTabbedMode = false
        }

        return ColumnTransferResult(
            sourceBecameEmpty: sourceColumn.children.isEmpty,
            sourceColumnIndexBeforeCleanup: sourceColumnIndexBeforeCleanup,
            targetColumnIndexAfterInsert: columnIndex(of: targetColumn, in: workspaceId) ??
                sourceColumnIndexBeforeCleanup
        )
    }

    func insertWindowInNewColumn(
        _ window: NiriWindow,
        insertIndex: Int,
        context: NiriInteractionContext,
        state: inout ViewportState,
        sizingPolicy: NewContainerSizingPolicy = .workspaceDefault
    ) -> Bool {
        assertSanctionedMutation()
        guard let root = root(for: context.workspaceId) else { return false }
        guard let sourceColumn = findColumn(containing: window, in: context.workspaceId) else { return false }

        let sourceWasTabbed = sourceColumn.displayMode == .tabbed
        sourceColumn.adjustActiveTileIdxForRemoval(of: window)

        let newColumn = NiriContainer()
        switch sizingPolicy {
        case .workspaceDefault where policies.keepsSizeOnUnstack:
            copyContainerSizingState(from: sourceColumn, to: newColumn)
        case .workspaceDefault:
            initializeNewContainerSizing(newColumn, in: context.workspaceId)
        case .inheritSource:
            copyContainerSizingState(from: sourceColumn, to: newColumn)
        }

        let cols = columns(in: context.workspaceId)
        let clampedIndex = insertIndex.clamped(to: 0 ... cols.count)
        if clampedIndex >= cols.count {
            root.appendChild(newColumn)
        } else {
            root.insertBefore(newColumn, reference: cols[clampedIndex])
        }

        if let newColIdx = columnIndex(of: newColumn, in: context.workspaceId) {
            animateColumnsForAddition(
                columnIndex: newColIdx,
                context: context,
                state: state
            )
        }

        window.detach()
        newColumn.appendChild(window)
        window.isHiddenInTabbedMode = false

        if sourceWasTabbed, !sourceColumn.children.isEmpty {
            sourceColumn.clampActiveTileIdx()
            updateTabbedColumnVisibility(column: sourceColumn)
        }

        cleanupEmptyColumn(sourceColumn, in: context.workspaceId, state: &state)

        ensureSelectionVisible(
            node: window,
            context: context,
            state: &state
        )

        return true
    }

    func cleanupEmptyColumn(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        guard column.children.isEmpty else { return }

        // Window-close removals use removeWindows(...); this is structural cleanup for move/consume paths.
        column.remove()
    }

    private func clampedSpan(
        _ span: CGFloat,
        to bounds: (min: CGFloat, max: CGFloat?)
    ) -> CGFloat {
        let lowerBounded = max(span, bounds.min)
        return bounds.max.map { min(lowerBounded, $0) } ?? lowerBounded
    }

    @discardableResult
    func balanceSizes(
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot,
        workingFrame: CGRect,
        gaps: CGFloat,
        orientation: Monitor.Orientation
    ) -> Bool {
        assertSanctionedMutation()
        let columns = projectedColumns(in: workspaceId)
        guard !columns.isEmpty else { return false }

        for projectedColumn in columns {
            beginManualPrimarySpanResize(projectedColumn.column, in: workspaceId, orientation: orientation)
        }

        let resolvedWidth = configuredContainerResetPrimarySpan(in: workspaceId)
        switch orientation {
        case .horizontal:
            let targetPixels = (workingFrame.width - gaps) * resolvedWidth.proportion - gaps
            for projectedColumn in columns {
                let column = projectedColumn.column
                column.width = .proportion(resolvedWidth.proportion)
                column.isFullWidth = false
                column.savedWidth = nil
                column.presetWidthIdx = resolvedWidth.presetWidthIdx
                column.hasManualSingleWindowWidthOverride = false

                column.animateWidthTo(
                    newWidth: clampedSpan(
                        targetPixels,
                        to: projectedWidthBounds(for: column, workspaceId: workspaceId)
                    ),
                    clock: animationClock,
                    config: motion.scaled(windowMovementAnimationConfig),
                    displayRefreshRate: displayRefreshRate(in: workspaceId),
                    animated: motion.animationsEnabled
                )

                for window in projectedColumn.windows {
                    window.size = 1.0
                }
            }
        case .vertical:
            balanceColumnHeights(
                columns,
                proportion: resolvedWidth.proportion,
                targetPixels: (workingFrame.height - gaps) * resolvedWidth.proportion - gaps,
                in: workspaceId,
                motion: motion
            )
        }
        return true
    }

    private func balanceColumnHeights(
        _ columns: [NiriProjectedColumn],
        proportion: CGFloat,
        targetPixels: CGFloat,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot
    ) {
        for projectedColumn in columns {
            let column = projectedColumn.column
            column.height = .proportion(proportion)
            column.isFullHeight = false
            column.savedHeight = nil
            column.hasManualSingleWindowHeightOverride = false
            column.animateHeightTo(
                newHeight: clampedSpan(
                    targetPixels,
                    to: projectedHeightBounds(for: column, workspaceId: workspaceId)
                ),
                clock: animationClock,
                config: motion.scaled(windowMovementAnimationConfig),
                displayRefreshRate: displayRefreshRate(in: workspaceId),
                animated: motion.animationsEnabled
            )

            for window in projectedColumn.windows {
                window.windowWidth = .auto(weight: 1)
            }
        }
    }

    func ensureColumnVisible(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState,
        animationConfig: SpringConfig? = nil,
        fromContainerIndex: Int? = nil,
        previousProjectedAnchor: NiriProjectedViewportAnchor? = nil
    ) {
        if let firstWindow = projectedWindows(in: column, workspaceId: context.workspaceId).first {
            ensureSelectionVisible(
                node: firstWindow,
                context: context,
                state: &state,
                animationConfig: animationConfig,
                fromContainerIndex: fromContainerIndex,
                previousProjectedAnchor: previousProjectedAnchor
            )
        }
    }
}

extension NiriLayoutEngine {
    func settledKeyboardFocusFrame(
        for token: WindowToken,
        selection: NiriViewportSelection,
        area: WorkingAreaContext,
        gap: CGFloat,
        orientation: Monitor.Orientation
    ) -> CGRect? {
        let workspaceId = selection.workspaceId
        let state = selection.state
        guard excludedTokensByWorkspace[workspaceId]?.isEmpty != false,
              interactiveMove?.workspaceId != workspaceId,
              interactiveResize?.workspaceId != workspaceId,
              liveColumnMove?.workspaceId != workspaceId,
              liveStackDrop?.workspaceId != workspaceId,
              let selectedNodeId = state.selectedNodeId
        else { return nil }

        let secondary = Self.keyboardFocusSecondaryAxis(area: area, gap: gap, orientation: orientation)
        let configurationRevision = axisSolveConfigurationRevision
        @inline(__always)
        func read(in workspaces: borrowing [WorkspaceDescriptor.ID: NiriWorkspaceState])
            -> (column: NiriPreparedLayoutColumn, tile: NiriContainer.KeyboardTileSlot)?
        {
            guard let workspace = workspaces[workspaceId], !workspace.autoFitRequested else { return nil }

            return workspace.root.withCachedColumns { columns in
                let columns = columns.span
                guard let column = Self.settledKeyboardColumn(
                          columns: columns, activeIndex: state.activeColumnIndex, gap: gap, orientation: orientation
                      ),
                      let tile = columns[state.activeColumnIndex].cachedSecondarySlot(
                          for: token, at: secondary.start,
                          configurationRevision: configurationRevision, axis: secondary.axis
                      )
                else { return nil }
                return (column, tile)
            }
        }
        guard let placement = read(in: states), placement.tile.nodeId == selectedNodeId else { return nil }
        return Self.keyboardFocusFrame(
            column: placement.column, tile: placement.tile, viewOffset: state.viewOffset,
            area: area, orientation: orientation
        )
    }

    private static func keyboardFocusSecondaryAxis(
        area: WorkingAreaContext, gap: CGFloat, orientation: Monitor.Orientation
    ) -> (axis: NiriAxisLayout, start: CGFloat) {
        let (origin, span) = switch orientation {
        case .horizontal: (area.workingFrame.origin.y, area.workingFrame.height)
        case .vertical: (area.workingFrame.origin.x, area.workingFrame.width)
        }
        return (
            NiriAxisLayout(
                availableSpace: span.roundedToPhysicalPixel(scale: area.scale),
                gap: gap, isTabbed: false, orientation: orientation
            ),
            origin.roundedToPhysicalPixel(scale: area.scale) + gap
        )
    }

    @inline(__always)
    private static func settledKeyboardColumn(
        columns: borrowing Span<NiriContainer>,
        activeIndex: Int,
        gap: CGFloat,
        orientation: Monitor.Orientation
    ) -> NiriPreparedLayoutColumn? {
        guard columns.count > 1, columns.indices.contains(activeIndex),
              let span = stableKeyboardColumnSpan(columns[activeIndex], orientation: orientation),
              !columns[activeIndex].hasMoveAnimationRunning,
              !columns[activeIndex].growsTowardLeadingEdge
        else { return nil }

        var position: CGFloat = 0
        for index in 0 ..< activeIndex {
            guard let preceding = stableKeyboardColumnSpan(columns[index], orientation: orientation) else {
                return nil
            }
            position += preceding + gap
        }
        return NiriPreparedLayoutColumn(span: span, renderOffset: .zero, position: position)
    }

    private static func keyboardFocusFrame(
        column: NiriPreparedLayoutColumn,
        tile: NiriContainer.KeyboardTileSlot,
        viewOffset: CGFloat,
        area: WorkingAreaContext,
        orientation: Monitor.Orientation
    ) -> CGRect? {
        let canonicalRect = area.canonicalContainerRect(
            position: column.position, span: column.span, orientation: orientation
        )
        let renderedRect = area.visibleRenderedContainerRect(
            canonicalRect: canonicalRect, viewPosition: column.position + viewOffset,
            workspaceOffset: 0, renderOffset: column.renderOffset, orientation: orientation
        )
        let fitsViewport = switch orientation {
        case .horizontal:
            renderedRect.minX >= area.workingFrame.minX && renderedRect.maxX <= area.workingFrame.maxX
        case .vertical:
            renderedRect.minY >= area.workingFrame.minY && renderedRect.maxY <= area.workingFrame.maxY
        }
        guard fitsViewport else { return nil }

        let layoutFrames = NiriLayoutFrames(area: area, workspaceOffset: 0, orientation: orientation)
        let containerFrames = NiriContainerLayoutFrames(
            canonicalRect: canonicalRect, renderedRect: renderedRect, tabOffset: 0, layoutFrames: layoutFrames
        )
        let frame = containerFrames.windowLayout(
            for: .normal, position: tile.position, span: tile.span, layoutFrames: layoutFrames
        ).renderedBaseFrame
        guard renderedRect.contains(frame) else { return nil }
        return NiriMonitorPlaneGeometry.clampedFrame(
            frame, screenClampRect: area.viewFrame, orientation: orientation
        ).roundedToPhysicalPixels(scale: area.scale)
    }

    @inline(__always)
    private static func stableKeyboardColumnSpan(
        _ column: borrowing NiriContainer, orientation: Monitor.Orientation
    ) -> CGFloat? {
        let span = column.cachedPrimarySpan(orientation: orientation)
        guard span > 0, !column.isTabbed, !column.hasPrimarySpanAnimation(orientation: orientation),
              column.liveSlotSpan == nil
        else { return nil }
        return span
    }

    func layoutSingleWindow(
        _ single: SingleWindowLayoutContext,
        context: NiriCalculationContext,
        result: inout LayoutResult,
        viewportOffset: CGFloat = 0
    ) {
        if context.recordsPresentationGeometry { single.container.edgeHiddenFrame = nil }
        let layoutArea = context.area
        let orientation = context.orientation
        let time = context.time
        let canonicalRect = resolvedSingleWindowRect(
            for: single,
            in: layoutArea.singleWindowFrame,
            fullscreenLayoutFrame: layoutArea.fullscreenLayoutFrame,
            scale: layoutArea.scale,
            gaps: context.geometry.gaps,
            orientation: orientation
        )
        let placement = single.layoutPlacement(
            for: canonicalRect,
            workspaceOffset: 0,
            scale: layoutArea.scale,
            time: time,
            orientation: orientation,
            viewportOffset: viewportOffset
        )
        layoutContainer(
            container: single.container,
            windows: [single.window],
            placement: placement,
            context: NiriContainerLayoutContext(frames: context.frames, secondaryGap: 0, time: time),
            result: &result.frames
        )
    }

    func layoutProjectedColumns(
        _ columns: [NiriProjectedColumn],
        selection: NiriViewportSelection,
        context: NiriCalculationContext,
        sampling: NiriViewportSampling,
        result: inout LayoutResult
    ) {
        let prepared = prepareLayoutColumns(
            columns, area: context.area, primaryGap: context.primaryGap,
            time: context.time, orientation: context.orientation
        )
        let (pass, parksFullWidthNeighbors) = columnLayoutPass(
            selection: selection, columns: columns, prepared: prepared, context: context, sampling: sampling
        )
        result.parksFullWidthNeighbors = parksFullWidthNeighbors
        for index in columns.indices {
            layoutProjectedColumn(columns[index], prepared: prepared[index], at: index, pass: pass, result: &result)
        }
    }

    func columnLayoutPass(
        selection: NiriViewportSelection,
        columns: [NiriProjectedColumn],
        prepared: borrowing [NiriPreparedLayoutColumn],
        context: NiriCalculationContext,
        sampling: NiriViewportSampling
    ) -> (pass: NiriColumnLayoutPass, parksFullWidthNeighbors: Bool) {
        let activeIndex = projectedActiveColumnIndex(
            state: selection.state,
            columns: columns,
            in: selection.workspaceId
        )
        let activeColumn = prepared[activeIndex]
        let activePosition = activeColumn.position
        let viewPosition = activePosition + sampling.viewOffset
        let parksFullWidthNeighbors = switch (context.orientation, sampling.edgeTuck) {
        case (.horizontal, .parkFullWidthNeighbors):
            activeColumn.span >= context.area.workingFrame.width - 2 * context.primaryGap
        default: false
        }
        let revealMargin: CGFloat = switch context.orientation {
        case .horizontal: parksFullWidthNeighbors ? 0 : context.area.workingFrame.width * 0.25
        case .vertical: context.area.workingFrame.height * 0.25
        }
        let pass = NiriColumnLayoutPass(
            context: context,
            viewport: NiriLayoutViewport(
                area: context.area, orientation: context.orientation, workspaceOffset: 0,
                settledViewPosition: sampling.settledVisibilityOffset.map { activePosition + $0 },
                revealMargin: revealMargin
            ),
            activeIndex: activeIndex,
            viewPosition: viewPosition,
            selectedNodeId: selection.state.selectedNodeId,
            isSettled: sampling.isSettled,
            tuckContentFrame: sampling.isSettled || sampling.edgeTuck.permitsTuck(orientation: context.orientation)
                ? settledContentFrame(context: context, activeSpan: activeColumn.span) : nil
        )
        return (pass, parksFullWidthNeighbors)
    }

    private func settledContentFrame(context: NiriCalculationContext, activeSpan: CGFloat) -> CGRect {
        let area = context.area.workingFrame
        switch context.orientation {
        case .horizontal:
            return area.insetBy(
                dx: settledContentInset(viewportSpan: area.width, activeSpan: activeSpan, gap: context.primaryGap),
                dy: 0
            )
        case .vertical:
            return area.insetBy(
                dx: 0,
                dy: settledContentInset(viewportSpan: area.height, activeSpan: activeSpan, gap: context.primaryGap)
            )
        }
    }

    func settledContentInset(viewportSpan: CGFloat, activeSpan: CGFloat, gap: CGFloat) -> CGFloat {
        ((viewportSpan - activeSpan) / 2).clamped(to: 0 ... gap)
    }

    func layoutProjectedColumn(
        _ column: NiriProjectedColumn,
        prepared: NiriPreparedLayoutColumn,
        at index: Int,
        pass: NiriColumnLayoutPass,
        result: inout LayoutResult
    ) {
        let visibility = pass.viewport.columnVisibility(
            for: prepared, at: (index: index, isActive: index == pass.activeIndex), viewPosition: pass.viewPosition,
            hiddenPlacementMonitor: pass.context.hiddenPlacementMonitor,
            hiddenPlacementMonitors: pass.context.hiddenPlacementMonitors
        )
        if pass.context.recordsPresentationGeometry {
            column.column.edgeHiddenFrame = visibility.isEdgeHidden ? visibility.visibleRect : nil
            if case .hidden = visibility.state {
                column.column.isParked = true
            } else {
                column.column.isParked = false
            }
        }
        let renderedRect = renderedColumnFrame(column, at: index, visibility: visibility, pass: pass, result: &result)
        layoutContainer(
            container: column.column,
            windows: column.windows,
            placement: NiriContainerPlacement(
                canonicalRect: visibility.canonicalRect,
                renderedRect: renderedRect,
                secondarySpanOverride: nil
            ),
            context: NiriContainerLayoutContext(
                frames: pass.context.frames,
                secondaryGap: pass.context.secondaryGap,
                time: pass.context.time
            ),
            result: &result.frames
        )
        if visibility.isEdgeHidden {
            recordEdgeHiddenFrames(column, visibility: visibility, pass: pass, result: &result.edgeHiddenFrames)
        }
    }

    private func recordEdgeHiddenFrames(
        _ column: NiriProjectedColumn,
        visibility: NiriColumnVisibility,
        pass: NiriColumnLayoutPass,
        result: inout [WindowToken: CGRect]
    ) {
        let activeTab = column.column.isTabbed ? projectedActiveWindow(in: column) : nil
        for window in column.windows {
            guard window.sizingMode == .normal,
                  activeTab == nil || window === activeTab,
                  let canonicalFrame = window.frame
            else { continue }
            let baseFrame = canonicalFrame.offsetBy(
                dx: visibility.visibleRect.minX - visibility.canonicalRect.minX,
                dy: visibility.visibleRect.minY - visibility.canonicalRect.minY
            )
            let frame = window.animatedFrame(
                from: baseFrame,
                within: visibility.visibleRect,
                at: pass.context.time,
                orientation: pass.context.orientation
            ).roundedToPhysicalPixels(scale: pass.context.area.scale)
            guard NiriMonitorPlaneGeometry.overlaps(frame, pass.context.area.viewFrame) else { continue }
            result[window.token] = frame
        }
    }

    private func renderedColumnFrame(
        _ projectedColumn: NiriProjectedColumn,
        at idx: Int,
        visibility: NiriColumnVisibility,
        pass: NiriColumnLayoutPass,
        result: inout LayoutResult
    ) -> CGRect {
        let layoutArea = pass.context.area
        let orientation = pass.context.orientation
        let visibilityRect = visibility.visibleRect
        let renderedContainerRect: CGRect
        switch visibility.state {
        case .visible:
            if let tuckContentFrame = pass.tuckContentFrame,
               idx != pass.activeIndex,
               Self.parksOutsideContent(projectedColumn.windows.span, selected: pass.selectedNodeId)
            {
                renderedContainerRect = layoutArea.settledRenderedContainerRect(
                    visibilityRect,
                    contentFrame: tuckContentFrame,
                    orientation: orientation
                )
            } else {
                renderedContainerRect = visibilityRect
            }
            if projectedColumn.column.isTabbed, projectedColumn.windows.count > 1 {
                let parkEdge = layoutArea.hiddenEdge(
                    for: visibilityRect,
                    fallback: idx == 0 ? .minimum : .maximum,
                    orientation: orientation
                )
                let activeWindow = projectedActiveWindow(in: projectedColumn)
                let windowSpan = projectedColumn.windows.span
                for index in windowSpan.indices where windowSpan[index] !== activeWindow {
                    result.hiddenHandles[windowSpan[index].token] = parkEdge.encodedHideSide
                }
            }
        case let .hidden(hiddenEdge):
            let windowSpan = projectedColumn.windows.span
            for index in windowSpan.indices {
                result.hiddenHandles[windowSpan[index].token] = hiddenEdge.encodedHideSide
            }
            renderedContainerRect = layoutArea.hiddenRenderedContainerRect(
                canonicalRect: visibility.canonicalRect,
                edge: hiddenEdge,
                orientation: orientation,
                hiddenPlacementMonitor: pass.context.hiddenPlacementMonitor,
                hiddenPlacementMonitors: pass.context.hiddenPlacementMonitors
            )
        }
        return renderedContainerRect
    }
}

enum NiriColumnMoveTarget: Equatable {
    case direction(Direction)
    case first
    case last
    case index(Int)
}

extension NiriLayoutEngine {
    func moveColumn(
        _ column: NiriContainer,
        direction: Direction,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        moveColumn(column, target: .direction(direction), context: context, state: &state)
    }

    func moveColumnToFirst(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        moveColumn(column, target: .first, context: context, state: &state)
    }

    func moveColumnToLast(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        moveColumn(column, target: .last, context: context, state: &state)
    }

    func moveColumnToIndex(
        _ column: NiriContainer,
        _ oneBasedIndex: Int,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        moveColumn(column, target: .index(oneBasedIndex), context: context, state: &state)
    }

    func moveColumn(
        _ column: NiriContainer,
        target: NiriColumnMoveTarget,
        context: NiriInteractionContext,
        state: inout ViewportState,
        preservingViewport: Bool = false
    ) -> Bool {
        assertSanctionedMutation()
        guard let targetIdx = durableMoveTargetIndex(for: column, target: target, context: context) else {
            return false
        }
        return moveColumn(
            column,
            to: targetIdx,
            context: context,
            state: &state,
            preservingViewport: preservingViewport
        )
    }

    func moveColumnPreservingFocus(
        _ column: NiriContainer,
        target: NiriColumnMoveTarget,
        focused: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        if column === focused {
            return moveColumn(column, target: target, context: context, state: &state)
        }
        guard let targetIdx = durableMoveTargetIndex(for: column, target: target, context: context),
              let currentIdx = columnIndex(of: column, in: context.workspaceId),
              targetIdx != currentIdx,
              let root = root(for: context.workspaceId)
        else { return false }

        let previousPositions = primaryPositions(context: context, state: state)
        cancelInteractiveResizeForMovedColumn(column, in: context.workspaceId)
        root.insertChild(column, at: targetIdx)
        if let focusedIdx = columnIndex(of: focused, in: context.workspaceId) {
            state.activeColumnIndex = focusedIdx
        }
        state.activatePrevColumnOnRemoval = nil
        state.fullscreenViewportRestore = nil
        let currentPositions = primaryPositions(context: context, state: state)

        if let previousFocused = previousPositions[focused.id], let currentFocused = currentPositions[focused.id] {
            let focusedShift = currentFocused - previousFocused
            for movedColumn in columns(in: context.workspaceId) {
                guard let previous = previousPositions[movedColumn.id],
                      let current = currentPositions[movedColumn.id]
                else { continue }
                let displacement = previous - current + focusedShift
                guard abs(displacement) > 0.001 else { continue }
                animateReorderedColumn(movedColumn, displacement: displacement, context: context)
            }
        }
        return true
    }

    private func durableMoveTargetIndex(
        for column: NiriContainer,
        target: NiriColumnMoveTarget,
        context: NiriInteractionContext
    ) -> Int? {
        let projectedColumns = projectedColumns(in: context.workspaceId)
        guard let currentProjectedIndex = projectedColumns.firstIndex(where: { $0.column === column }) else {
            return nil
        }
        let targetProjectedIndex: Int
        switch target {
        case let .direction(direction):
            guard let step = direction.primaryStep(for: context.orientation) else { return nil }
            targetProjectedIndex = currentProjectedIndex + step
        case .first:
            targetProjectedIndex = 0
        case .last:
            targetProjectedIndex = projectedColumns.count - 1
        case let .index(oneBasedIndex):
            targetProjectedIndex = min(oneBasedIndex <= 1 ? 0 : oneBasedIndex - 1, projectedColumns.count - 1)
        }
        guard projectedColumns.indices.contains(targetProjectedIndex) else { return nil }
        return projectedColumns[targetProjectedIndex].durableIndex
    }

    func primaryPositions(
        context: NiriInteractionContext,
        state: ViewportState
    ) -> [NodeId: CGFloat] {
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )
        if !projectionExclusions(in: context.workspaceId).isEmpty {
            let geometry = projectedGeometrySnapshot(
                in: context.workspaceId,
                workingFrame: context.workingFrame,
                gaps: context.gaps,
                orientation: context.orientation
            )
            return Dictionary(
                uniqueKeysWithValues: geometry.columns.map { ($0.projectedColumn.column.id, $0.primaryPosition) }
            )
        }
        let cols = columns(in: context.workspaceId)
        let sizeKeyPath = primarySizeKeyPath(for: context.orientation)
        return Dictionary(uniqueKeysWithValues: cols.indices.map { index in
            (
                cols[index].id,
                state.containerPosition(at: index, containers: cols, gap: context.gaps, sizeKeyPath: sizeKeyPath)
            )
        })
    }

    func swapColumn(
        _ column: NiriContainer,
        withColumnAt targetIdx: Int,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        let cols = columns(in: context.workspaceId)
        guard let currentIdx = columnIndex(of: column, in: context.workspaceId),
              cols.indices.contains(targetIdx), targetIdx != currentIdx
        else { return false }

        let target = cols[targetIdx]
        let snapshot = columnReorderSnapshot(
            column,
            currentIdx: currentIdx,
            columns: cols,
            context: context,
            state: state
        )
        cancelInteractiveResizeForMovedColumn(column, in: context.workspaceId)
        cancelInteractiveResizeForMovedColumn(target, in: context.workspaceId)
        column.swapWith(target)

        if let previousGeometry = snapshot.geometry {
            animateProjectedColumns(
                from: previousGeometry,
                to: projectedGeometrySnapshot(
                    in: context.workspaceId, workingFrame: context.workingFrame,
                    gaps: context.gaps, orientation: context.orientation
                ),
                in: context.workspaceId, motion: context.motion, orientation: context.orientation
            )
        } else {
            animateDurableColumnSwap(
                from: snapshot, columns: cols, swapped: (currentIdx, targetIdx), context: context, state: &state
            )
        }
        ensureColumnVisible(
            column,
            context: context,
            state: &state,
            animationConfig: windowMovementAnimationConfig,
            fromContainerIndex: currentIdx,
            previousProjectedAnchor: snapshot.projectedAnchor
        )
        return true
    }

    private func moveColumn(
        _ column: NiriContainer,
        to targetIdx: Int,
        context: NiriInteractionContext,
        state: inout ViewportState,
        preservingViewport: Bool
    ) -> Bool {
        let cols = columns(in: context.workspaceId)
        guard let currentIdx = columnIndex(of: column, in: context.workspaceId),
              cols.indices.contains(targetIdx)
        else { return false }
        if targetIdx == currentIdx { return false }

        let snapshot = columnReorderSnapshot(
            column,
            currentIdx: currentIdx,
            columns: cols,
            context: context,
            state: state
        )
        guard let root = root(for: context.workspaceId) else { return false }
        cancelInteractiveResizeForMovedColumn(column, in: context.workspaceId)
        root.insertChild(column, at: targetIdx)

        let projectedGeometry = animateColumnReorder(
            column, from: snapshot, to: targetIdx, context: context, state: &state
        )

        guard preservingViewport else {
            ensureColumnVisible(
                column,
                context: context,
                state: &state,
                animationConfig: windowMovementAnimationConfig,
                fromContainerIndex: currentIdx,
                previousProjectedAnchor: snapshot.projectedAnchor
            )
            return true
        }
        if let projectedGeometry {
            if let anchor = snapshot.projectedAnchor, let destination = projectedGeometry.column(containing: column) {
                state.rebaseOffset(by: anchor.primaryPosition - destination.primaryPosition)
                state.activeColumnIndex = targetIdx
                state.activatePrevColumnOnRemoval = nil
                state.fullscreenViewportRestore = nil
            }
        } else {
            state.retargetColumn(
                to: targetIdx, columns: columns(in: context.workspaceId),
                gap: context.gaps, orientation: context.orientation
            )
        }
        return true
    }

    private struct ColumnReorderSnapshot {
        let index: Int
        let position: CGFloat
        let nextPosition: CGFloat
        let activeIndex: Int
        let activePosition: CGFloat
        let geometry: NiriProjectedGeometrySnapshot?
        let projectedAnchor: NiriProjectedViewportAnchor?
    }

    private func columnReorderSnapshot(
        _ column: NiriContainer,
        currentIdx: Int,
        columns cols: [NiriContainer],
        context: NiriInteractionContext,
        state: ViewportState
    ) -> ColumnReorderSnapshot {
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )
        let previousGeometry = if projectionExclusions(in: context.workspaceId).isEmpty {
            Optional<NiriProjectedGeometrySnapshot>.none
        } else {
            projectedGeometrySnapshot(
                in: context.workspaceId,
                workingFrame: context.workingFrame,
                gaps: context.gaps,
                orientation: context.orientation
            )
        }
        let previousProjectedAnchor = previousGeometry.flatMap {
            projectedViewportAnchor(state: state, geometry: $0, in: context.workspaceId)
        }
        let sizeKeyPath = primarySizeKeyPath(for: context.orientation)
        let currentPosition = state.containerPosition(
            at: currentIdx,
            containers: cols,
            gap: context.gaps,
            sizeKeyPath: sizeKeyPath
        )
        let nextPosition = currentIdx + 1 < cols.count
            ? state.containerPosition(
                at: currentIdx + 1,
                containers: cols,
                gap: context.gaps,
                sizeKeyPath: sizeKeyPath
            )
            : currentPosition + (
                column[keyPath: sizeKeyPath] > 0
                    ? column[keyPath: sizeKeyPath]
                    : (context.orientation == .horizontal ? context.workingFrame.width : context.workingFrame.height)
                    / CGFloat(effectiveVisibleContainerCount(in: context.workspaceId))
            ) + context.gaps

        let activePosition = state.containerPosition(
            at: state.activeColumnIndex,
            containers: cols,
            gap: context.gaps,
            sizeKeyPath: sizeKeyPath
        )

        return ColumnReorderSnapshot(
            index: currentIdx, position: currentPosition, nextPosition: nextPosition,
            activeIndex: state.activeColumnIndex, activePosition: activePosition,
            geometry: previousGeometry, projectedAnchor: previousProjectedAnchor
        )
    }

    private func animateColumnReorder(
        _ column: NiriContainer,
        from snapshot: ColumnReorderSnapshot,
        to targetIdx: Int,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> NiriProjectedGeometrySnapshot? {
        guard let previousGeometry = snapshot.geometry else {
            animateDurableColumnReorder(column, from: snapshot, to: targetIdx, context: context, state: &state)
            return nil
        }
        let currentGeometry = projectedGeometrySnapshot(
            in: context.workspaceId, workingFrame: context.workingFrame,
            gaps: context.gaps, orientation: context.orientation
        )
        animateProjectedColumns(
            from: previousGeometry, to: currentGeometry, in: context.workspaceId,
            motion: context.motion, orientation: context.orientation
        )
        return currentGeometry
    }

    private func animateDurableColumnReorder(
        _ column: NiriContainer,
        from snapshot: ColumnReorderSnapshot,
        to targetIdx: Int,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let newCols = columns(in: context.workspaceId)
        let sizeKeyPath = primarySizeKeyPath(for: context.orientation)
        let positionAtActiveIndex = state.containerPosition(
            at: snapshot.activeIndex, containers: newCols, gap: context.gaps, sizeKeyPath: sizeKeyPath
        )
        state.offsetViewport(by: snapshot.activePosition - positionAtActiveIndex)
        let newPosition = state.containerPosition(
            at: targetIdx, containers: newCols, gap: context.gaps, sizeKeyPath: sizeKeyPath
        )
        animateReorderedColumn(column, displacement: snapshot.position - newPosition, context: context)
        let othersOffset = snapshot.nextPosition - snapshot.position
        let affectedIndices = snapshot.index < targetIdx ? snapshot
            .index ..< targetIdx : (targetIdx + 1) ..< (snapshot.index + 1)
        let displacement = snapshot.index < targetIdx ? othersOffset : -othersOffset
        for index in affectedIndices where newCols[index].id != column.id {
            animateReorderedColumn(newCols[index], displacement: displacement, context: context)
        }
    }

    private func animateDurableColumnSwap(
        from snapshot: ColumnReorderSnapshot,
        columns cols: [NiriContainer],
        swapped indices: (Int, Int),
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let newCols = columns(in: context.workspaceId)
        let sizeKeyPath = primarySizeKeyPath(for: context.orientation)
        state.offsetViewport(by: snapshot.activePosition - state.containerPosition(
            at: snapshot.activeIndex, containers: newCols, gap: context.gaps, sizeKeyPath: sizeKeyPath
        ))
        let lower = min(indices.0, indices.1)
        let upper = max(indices.0, indices.1)
        var distance: CGFloat = 0
        for index in lower ..< upper {
            distance += cols[index][keyPath: sizeKeyPath] + context.gaps
        }
        let spanDelta = cols[upper][keyPath: sizeKeyPath] - cols[lower][keyPath: sizeKeyPath]
        for index in lower ... upper {
            let displacement = switch index {
            case lower: distance
            case upper: -distance - spanDelta
            default: -spanDelta
            }
            guard displacement != 0 else { continue }
            animateReorderedColumn(newCols[index], displacement: displacement, context: context)
        }
    }

    func animateReorderedColumn(
        _ column: NiriContainer,
        displacement: CGFloat,
        context: NiriInteractionContext
    ) {
        column.animateMoveFrom(
            displacement: primaryDisplacement(displacement, orientation: context.orientation),
            clock: animationClock, config: context.motion.scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: context.workspaceId),
            animated: context.motion.animationsEnabled
        )
    }

    private func cancelInteractiveResizeForMovedColumn(
        _ column: NiriContainer,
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
}

extension NiriLayoutEngine {
    func removeColumnByIdx(
        _ removedIdx: Int,
        context: NiriInteractionContext,
        state: inout ViewportState,
        batch: RemovalBatch
    ) -> TileRemovalStep {
        let cols = columns(in: context.workspaceId)
        guard removedIdx >= 0, removedIdx < cols.count else { return TileRemovalStep() }

        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )

        let column = cols[removedIdx]
        let removedWindows = column.windowNodes
        let removedTokens = Set(removedWindows.map(\.token)).intersection(batch.tokens)
        let removedNodeIds = Set(removedWindows.map(\.id))
        let activeIdx = state.activeColumnIndex.clamped(to: 0 ... max(0, cols.count - 1))
        let postRemovalCount = cols.count - 1
        let primarySpan = switch context.orientation {
        case .horizontal: column.cachedWidth
        case .vertical: column.cachedHeight
        }
        let offset = primarySpan + context.gaps

        animateColumnsAroundRemoval(
            columns: cols,
            removedIdx: removedIdx,
            activeIdx: activeIdx,
            offset: offset,
            context: context
        )

        cancelInteractions(for: Set(removedWindows.map(\.id)), in: context.workspaceId)

        let pendingPreviousOffset = state.activatePrevColumnOnRemoval
        if removedIdx + 1 == activeIdx {
            state.activatePrevColumnOnRemoval = nil
        }
        if removedIdx == activeIdx {
            state.fullscreenViewportRestore = nil
        }

        for window in removedWindows {
            states[context.workspaceId]?.unindex(window)
            window.detach()
        }
        column.remove()

        var step = TileRemovalStep(
            removedTokens: removedTokens, removedNodeIds: removedNodeIds, removedColumnIndexBefore: removedIdx
        )
        updateViewportForColumnRemoval(
            ColumnRemovalTransition(
                removedIndex: removedIdx, activeIndex: activeIdx, remainingCount: postRemovalCount,
                offset: offset, previousOffset: pendingPreviousOffset
            ), batch: batch, context: context, state: &state, step: &step
        )
        return step
    }

    private struct ColumnRemovalTransition {
        let removedIndex: Int
        let activeIndex: Int
        let remainingCount: Int
        let offset: CGFloat
        let previousOffset: CGFloat?
    }

    private func updateViewportForColumnRemoval(
        _ transition: ColumnRemovalTransition, batch: RemovalBatch,
        context: NiriInteractionContext, state: inout ViewportState, step: inout TileRemovalStep
    ) {
        if transition.remainingCount <= 0 {
            state.activeColumnIndex = 0
            state.activatePrevColumnOnRemoval = nil
            state.selectedNodeId = nil
        } else if transition.removedIndex < transition.activeIndex {
            state.activeColumnIndex = transition.activeIndex - 1
            state.rebaseOffset(by: transition.offset)
            state.activatePrevColumnOnRemoval = nil
            step.viewportNeedsRecalc = true
            step.fallbackSelectionId = fallbackSelectionFromActiveColumn(
                in: context.workspaceId,
                activeIndex: state.activeColumnIndex,
                excluding: batch.nodeIds
            )
        } else if transition.removedIndex == transition.activeIndex,
                  let previousOffset = transition.previousOffset,
                  transition.removedIndex > 0
        {
            state.activeColumnIndex = transition.activeIndex - 1
            state.activatePrevColumnOnRemoval = nil
            state.jumpOffset(to: previousOffset)
            step.viewportNeedsRecalc = true
            step.fallbackSelectionId = fallbackSelectionFromActiveColumn(
                in: context.workspaceId,
                activeIndex: state.activeColumnIndex,
                excluding: batch.nodeIds
            )
            step.visibilityWasCorrected = revealRemovalFallback(
                step.fallbackSelectionId,
                context: context,
                state: &state
            )
        } else if transition.removedIndex == transition.activeIndex {
            state.activeColumnIndex = min(transition.activeIndex, transition.remainingCount - 1)
            state.activatePrevColumnOnRemoval = nil
            step.viewportNeedsRecalc = true
            step.fromIndexForVisibility = transition.removedIndex
            step.fallbackSelectionId = fallbackSelectionFromActiveColumn(
                in: context.workspaceId,
                activeIndex: state.activeColumnIndex,
                excluding: batch.nodeIds
            )
        } else {
            state.activatePrevColumnOnRemoval = nil
        }
    }

    private func revealRemovalFallback(
        _ selectionId: NodeId?, context: NiriInteractionContext, state: inout ViewportState
    ) -> Bool {
        guard let selectionId,
              let selectedNode = findNode(by: selectionId, in: context.workspaceId)
        else { return false }
        state.selectedNodeId = selectionId
        ensureSelectionVisible(
            node: selectedNode, context: context, state: &state,
            fromContainerIndex: state.activeColumnIndex
        )
        return true
    }

    func fallbackSelectionInColumn(
        _ column: NiriContainer,
        excluding removedNodeIds: Set<NodeId>
    ) -> NodeId? {
        if let activeWindow = column.activeWindow,
           !removedNodeIds.contains(activeWindow.id)
        {
            return activeWindow.id
        }

        return column.windowNodes.first(where: { !removedNodeIds.contains($0.id) })?.id
    }

    func fallbackSelectionFromActiveColumn(
        in workspaceId: WorkspaceDescriptor.ID,
        activeIndex: Int,
        excluding removedNodeIds: Set<NodeId>
    ) -> NodeId? {
        let cols = columns(in: workspaceId)
        guard !cols.isEmpty else { return nil }
        let idx = activeIndex.clamped(to: 0 ... (cols.count - 1))
        return fallbackSelectionInColumn(cols[idx], excluding: removedNodeIds)
    }
}
