// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

extension NiriLayoutEngine {
    private func cachedWidthForResizeStart(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        workingFrame: CGRect,
        gaps: CGFloat
    ) -> CGFloat {
        if column.cachedWidth <= 0 {
            if let singleWindowContext = singleWindowLayoutContext(in: workspaceId),
               singleWindowContext.container === column
            {
                column.cachedWidth = resolvedSingleWindowRect(
                    for: singleWindowContext,
                    in: workingFrame,
                    scale: 1.0,
                    gaps: .init(horizontal: gaps, vertical: 0),
                    orientation: .horizontal
                ).width
            } else {
                column.resolveAndCacheWidth(
                    workingAreaWidth: workingFrame.width,
                    gaps: gaps,
                    contentInset: tabContentInset(for: column)
                )
            }
        }

        return column.cachedWidth
    }

    func tabContentInset(for column: NiriContainer) -> CGFloat {
        column.isTabbed ? renderStyle.tabIndicatorWidth : 0
    }

    func isViewportAnchor(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState
    ) -> Bool {
        if let selectedId = state.selectedNodeId,
           column.windowNodes.contains(where: { $0.id == selectedId })
        {
            return true
        }
        return columnIndex(of: column, in: workspaceId) == state.activeColumnIndex
    }

    func applyColumnWidth(
        _ column: NiriContainer,
        width newWidth: ProportionalSize,
        presetIndex: Int?,
        context: NiriInteractionContext,
        state: inout ViewportState,
        recoversSettledCoverage: Bool = true,
        rechecksObservedWidth: Bool = false
    ) {
        cancelInteractiveResize(for: column, in: context.workspaceId)

        column.width = newWidth
        column.presetWidthIdx = presetIndex
        column.isFullWidth = false
        column.savedWidth = nil
        column.hasManualSingleWindowWidthOverride = true
        column.centreCycle = nil
        column.widthPresetRecheck = rechecksObservedWidth ? .init(workspaceId: context.workspaceId) : nil
        if rechecksObservedWidth {
            widthPresetRecheckWorkspaces.insert(context.workspaceId)
        }

        let targetPixels = column.resolvedWidthPixels(
            newWidth,
            availableSpan: context.workingFrame.width,
            gaps: context.gaps,
            contentInset: tabContentInset(for: column)
        )

        column.animateWidthTo(
            newWidth: targetPixels,
            clock: animationClock,
            config: context.motion.scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: context.workspaceId),
            animated: context.motion.animationsEnabled
        )

        guard isViewportAnchor(column, in: context.workspaceId, state: state) else { return }
        if context.orientation == .horizontal {
            ensureContainerSelectionVisible(column, context: context, state: &state)
        }
        if recoversSettledCoverage {
            recoverSettledCoverage(
                context: context,
                state: &state
            )
        }
    }

    private func ensureContainerSelectionVisible(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        guard let window = column.activeWindow ?? column.windowNodes.first else { return }
        ensureSelectionVisible(node: window, context: context, state: &state)
    }

    private func applyContainerHeight(
        _ column: NiriContainer,
        height newHeight: ProportionalSize,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        cancelInteractiveResize(for: column, in: context.workspaceId)

        column.height = newHeight
        column.isFullHeight = false
        column.savedHeight = nil
        column.hasManualSingleWindowHeightOverride = true
        column.animateHeightTo(
            newHeight: column.resolvedHeightPixels(
                newHeight,
                availableSpan: context.workingFrame.height,
                gaps: context.gaps
            ),
            clock: animationClock,
            config: context.motion.scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: context.workspaceId),
            animated: context.motion.animationsEnabled
        )

        let verticalContext = context.oriented(.vertical)
        guard isViewportAnchor(column, in: context.workspaceId, state: state) else { return }
        ensureContainerSelectionVisible(column, context: verticalContext, state: &state)
        recoverSettledCoverage(context: verticalContext, state: &state)
    }

    private func toggleContainerHeight(
        _ column: NiriContainer,
        forwards: Bool,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let currentHeight = column.currentHeightForSizing(
            workingAreaHeight: context.workingFrame.height,
            gaps: context.gaps
        )
        let nextIndex = column.nextHeightPresetIndex(
            forwards: forwards,
            currentHeight: currentHeight,
            presets: presetContainerPrimarySpans,
            availableSpan: context.workingFrame.height,
            gaps: context.gaps
        )

        let newHeight = NiriSizeChange(presetContainerPrimarySpans[nextIndex]).primarySpanSpec(
            currentPixels: currentHeight,
            axisSpan: context.workingFrame.height,
            gaps: context.gaps
        )
        applyContainerHeight(
            column,
            height: newHeight,
            context: context,
            state: &state
        )
    }

    private func toggleFullHeight(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState,
        restore: NiriFullSpanViewportRestore?
    ) {
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: .vertical
        )
        let containers = columns(in: context.workspaceId)
        let activeIndex = state.activeColumnIndex.clamped(to: 0 ... max(0, containers.count - 1))
        func activePosition(in viewport: borrowing ViewportState) -> CGFloat {
            viewport.containerPosition(
                at: activeIndex, containers: containers, gap: context.gaps, sizeKeyPath: \.settledHeight
            )
        }
        let previousActivePosition = activePosition(in: state)
        let previousHeight = column.currentHeightForSizing(
            workingAreaHeight: context.workingFrame.height,
            gaps: context.gaps
        )
        cancelInteractiveResize(for: column, in: context.workspaceId)
        let effectiveHeight = column.toggleFullHeightSpec()
        let newHeight = column.resolvedHeightPixels(
            effectiveHeight,
            availableSpan: context.workingFrame.height,
            gaps: context.gaps
        )

        guard abs(newHeight - previousHeight) > 0.001 else { return }
        column.animateHeightTo(
            newHeight: newHeight,
            clock: animationClock,
            config: context.motion.scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: context.workspaceId),
            animated: context.motion.animationsEnabled
        )

        guard isViewportAnchor(column, in: context.workspaceId, state: state) else { return }
        if let restore, restoreFullSpanViewport(restore, for: column, context: context, state: &state) {
            return
        }
        let settings = effectiveSettings(in: context.workspaceId)
        if settings.centerFocusedColumn == .always
            || (settings.alwaysCenterSingleColumn && containers.count == 1)
        {
            ensureContainerSelectionVisible(column, context: context, state: &state)
        } else {
            let currentActivePosition = activePosition(in: state)
            state.rebaseOffset(by: previousActivePosition - currentActivePosition)
        }
        recoverSettledCoverage(context: context, state: &state)
    }

    func toggleContainerPrimarySpan(
        _ column: NiriContainer,
        forwards: Bool,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard !presetContainerPrimarySpans.isEmpty else { return }
        beginManualPrimarySpanResize(column, in: context.workspaceId, orientation: context.orientation)
        if context.orientation == .vertical {
            toggleContainerHeight(
                column,
                forwards: forwards,
                context: context,
                state: &state
            )
            return
        }

        let previousWidth = cachedWidthForResizeStart(
            column,
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps
        )

        let nextIdx = nextContainerWidthPresetIndex(
            column,
            currentPixels: previousWidth,
            forwards: forwards,
            context: context
        )

        let newWidth = NiriSizeChange(presetContainerPrimarySpans[nextIdx]).primarySpanSpec(
            currentPixels: previousWidth,
            axisSpan: context.workingFrame.width,
            gaps: context.gaps
        )

        applyColumnWidth(
            column,
            width: newWidth,
            presetIndex: nextIdx,
            context: context,
            state: &state,
            rechecksObservedWidth: true
        )
    }

    func setContainerPrimarySpan(
        _ column: NiriContainer,
        to span: ProportionalSize,
        presetIndex: Int?,
        context: NiriInteractionContext,
        state: inout ViewportState,
        rechecksObservedWidth: Bool = false
    ) {
        assertSanctionedMutation()
        beginManualPrimarySpanResize(column, in: context.workspaceId, orientation: context.orientation)
        switch context.orientation {
        case .horizontal:
            applyColumnWidth(
                column, width: span, presetIndex: presetIndex, context: context, state: &state,
                rechecksObservedWidth: rechecksObservedWidth
            )
        case .vertical:
            applyContainerHeight(column, height: span, context: context, state: &state)
        }
    }

    private func nextContainerWidthPresetIndex(
        _ column: NiriContainer,
        currentPixels: CGFloat,
        forwards: Bool,
        context: NiriInteractionContext
    ) -> Int {
        let presetCount = presetContainerPrimarySpans.count
        let contentInset = tabContentInset(for: column)
        func resolvedWidth(_ width: ProportionalSize) -> CGFloat {
            column.resolvedWidthPixels(
                width,
                availableSpan: context.workingFrame.width,
                gaps: context.gaps,
                contentInset: contentInset
            )
        }
        let currentTile: CGFloat
        if let singleWindowContext = singleWindowLayoutContext(in: context.workspaceId),
           singleWindowContext.container === column,
           !column.hasManualSingleWindowWidthOverride
        {
            currentTile = resolvedWidth(column.width)
        } else {
            currentTile = currentPixels
        }

        let nextIdx: Int
        if !column.isFullWidth, let currentIdx = column.presetWidthIdx,
           presetContainerPrimarySpans.indices.contains(currentIdx)
        {
            let nextStop = (currentIdx + (forwards ? 1 : presetCount - 1)) % presetCount
            nextIdx = firstDistinctPresetIndex(
                startingAt: nextStop,
                forwards: forwards,
                for: column,
                differingFrom: column.targetWidth ?? currentTile,
                context: context
            ) ?? nextStop
        } else {
            if forwards {
                nextIdx = presetContainerPrimarySpans.firstIndex { preset in
                    currentTile + 1 < resolvedWidth(preset.asProportionalSize)
                } ?? 0
            } else {
                let matchingIndex = presetContainerPrimarySpans.lastIndex { preset in
                    resolvedWidth(preset.asProportionalSize) + 1 < currentTile
                }
                nextIdx = matchingIndex ?? (presetCount - 1)
            }
        }
        return nextIdx
    }

    func setContainerPrimarySpan(
        _ column: NiriContainer,
        change: NiriSizeChange,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        beginManualPrimarySpanResize(column, in: context.workspaceId, orientation: context.orientation)
        let horizontal = context.orientation == .horizontal
        let currentSpec = horizontal
            ? (column.isFullWidth ? .proportion(1) : column.width)
            : (column.isFullHeight ? .proportion(1) : column.height)
        let axisSpan = horizontal ? context.workingFrame.width : context.workingFrame.height
        let contentInset = horizontal ? tabContentInset(for: column) : 0
        let currentPixels: CGFloat
        if case .adjustProportion = change, currentSpec.isProportion {
            currentPixels = column.resolvedPrimarySpan(
                currentSpec,
                orientation: context.orientation,
                availableSpace: axisSpan,
                gaps: context.gaps,
                contentInset: contentInset,
                applyingPackingHints: false
            )
        } else if horizontal {
            currentPixels = column.resolvedWidthPixels(
                currentSpec,
                availableSpan: axisSpan,
                gaps: context.gaps,
                contentInset: contentInset
            )
        } else {
            currentPixels = column.currentHeightForSizing(workingAreaHeight: axisSpan, gaps: context.gaps)
        }
        let newSpan = change.primarySpanSpec(
            currentPixels: currentPixels,
            axisSpan: axisSpan,
            gaps: context.gaps
        )
        if horizontal {
            applyColumnWidth(
                column, width: newSpan, presetIndex: nil, context: context, state: &state
            )
        } else {
            applyContainerHeight(column, height: newSpan, context: context, state: &state)
        }
    }

    func toggleContainerFullPrimarySpan(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState,
        restoresViewport: Bool = true
    ) {
        assertSanctionedMutation()
        beginManualPrimarySpanResize(column, in: context.workspaceId, orientation: context.orientation)
        if !restoresViewport { discardFullSpanViewportRestore(in: context.workspaceId) }
        let restore = restoresViewport ? prepareFullSpanViewportRestore(for: column, context: context, state: state) :
            nil
        if context.orientation == .vertical {
            toggleFullHeight(
                column,
                context: context,
                state: &state,
                restore: restore
            )
            return
        }

        cancelInteractiveResize(for: column, in: context.workspaceId)
        let targetSpec = column.toggleFullWidthSpec()
        let targetPixels = column.resolvedWidthPixels(
            targetSpec,
            availableSpan: context.workingFrame.width,
            gaps: context.gaps,
            contentInset: tabContentInset(for: column)
        )

        column.animateWidthTo(
            newWidth: targetPixels,
            clock: animationClock,
            config: context.motion.scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: context.workspaceId),
            animated: context.motion.animationsEnabled
        )

        guard isViewportAnchor(column, in: context.workspaceId, state: state) else { return }
        if let restore,
           restoreFullSpanViewport(restore, for: column, context: context, state: &state)
        {
            return
        }
        ensureContainerSelectionVisible(column, context: context, state: &state)
        recoverSettledCoverage(
            context: context,
            state: &state
        )
    }
}

extension NiriLayoutEngine {
    struct ResizeUpdateContext {
        let resize: InteractiveResize
        let delta: CGPoint
        let monitorFrame: CGRect
        let gaps: LayoutGaps
    }

    func resizeHorizontalColumn(
        _ column: NiriContainer, context: ResizeUpdateContext,
        viewportState: ((inout ViewportState) -> Void) -> Void
    ) -> Bool {
        guard context.resize.edges.hasHorizontal else { return false }
        return resizeColumnPrimarySpan(column, context: context, viewportState: viewportState)
    }

    func resizeHorizontalWindow(
        _ windowNode: NiriWindow, column: NiriContainer, context: ResizeUpdateContext
    ) -> Bool {
        let resize = context.resize
        let delta = context.delta
        let monitorFrame = context.monitorFrame
        let gaps = context.gaps
        var changed = false
        if resize.edges.hasVertical,
           case let .weight(originalHeight)? = resize.originalWindowBaseline
        {
            var dy = delta.y

            if resize.edges.contains(.bottom) {
                dy = -dy
            }

            let pixelsPerWeight = calculateVerticalPixelsPerWeightUnit(
                column: column,
                workspaceId: resize.workspaceId,
                monitorFrame: monitorFrame,
                gaps: gaps
            )

            if pixelsPerWeight > 0 {
                let weightDelta = dy / pixelsPerWeight
                let newWeight = originalHeight + weightDelta
                windowNode.size = newWeight.clamped(
                    to: resizeConfiguration.minWindowWeight ... resizeConfiguration.maxWindowWeight
                )
                changed = true
            }
        }
        return changed
    }

    func resizeVerticalWindow(
        _ windowNode: NiriWindow, column: NiriContainer, context: ResizeUpdateContext
    ) -> Bool {
        let resize = context.resize
        let delta = context.delta
        let monitorFrame = context.monitorFrame
        let gaps = context.gaps
        var changed = false
        if resize.edges.hasHorizontal, let windowBaseline = resize.originalWindowBaseline {
            var dx = delta.x

            if resize.edges.contains(.left) {
                dx = -dx
            }

            switch windowBaseline {
            case let .fixedPixels(originalWidth):
                let constraints = windowNode.constraints.normalized()
                let minWidth = constraints.minSize.width
                let viewportMaxWidth = monitorFrame.width - 2 * gaps.horizontal
                let constrainedMaxWidth = constraints.hasMaxWidth
                    ? constraints.maxSize.width
                    : viewportMaxWidth
                let maxWidth = max(minWidth, min(viewportMaxWidth, constrainedMaxWidth))
                let newWidth = (originalWidth + dx).clamped(to: minWidth ... maxWidth)
                windowNode.windowWidth = .fixed(newWidth)
                changed = true
            case let .weight(originalWidthWeight):
                let pixelsPerWeight = calculateHorizontalPixelsPerWeightUnit(
                    column: column,
                    workspaceId: resize.workspaceId,
                    monitorFrame: monitorFrame,
                    gaps: gaps
                )

                if pixelsPerWeight > 0 {
                    let weightDelta = dx / pixelsPerWeight
                    let newWeight = (originalWidthWeight + weightDelta).clamped(
                        to: resizeConfiguration.minWindowWeight ... resizeConfiguration.maxWindowWeight
                    )
                    let constrainedWidth = windowNode.constraints.clampWidth(
                        newWeight * pixelsPerWeight
                    )
                    windowNode.windowWidth = .auto(weight: constrainedWidth / pixelsPerWeight)
                    changed = true
                }
            }
        }
        return changed
    }

    func resizeVerticalColumn(
        _ column: NiriContainer, context: ResizeUpdateContext,
        viewportState: ((inout ViewportState) -> Void) -> Void
    ) -> Bool {
        guard context.resize.edges.hasVertical else { return false }
        return resizeColumnPrimarySpan(column, context: context, viewportState: viewportState)
    }

    private func resizeColumnPrimarySpan(
        _ column: NiriContainer, context: ResizeUpdateContext,
        viewportState: ((inout ViewportState) -> Void) -> Void
    ) -> Bool {
        let resize = context.resize
        guard let originalSpan = resize.originalContainerSpan else { return false }
        let horizontal = resize.orientation == .horizontal
        let leadingEdge = horizontal ? resize.edges.contains(.left) : resize.edges.contains(.bottom)
        let delta = horizontal ? context.delta.x : context.delta.y
        let gap = horizontal ? context.gaps.horizontal : context.gaps.vertical
        let workingSpan = horizontal ? context.monitorFrame.width : context.monitorFrame.height
        let bounds = horizontal
            ? projectedWidthBounds(for: column, workspaceId: resize.workspaceId)
            : projectedHeightBounds(for: column, workspaceId: resize.workspaceId)
        let viewportMaxSpan = workingSpan - 2 * gap
        let maximumSpan = max(bounds.min, min(viewportMaxSpan, bounds.max ?? viewportMaxSpan))
        let requestedSpan = originalSpan + (leadingEdge ? -delta : delta)
        let span = constrainedProjectedPrimarySpan(
            requestedSpan.clamped(to: bounds.min ... maximumSpan),
            for: NiriProjectedColumn(
                column: column,
                windows: projectedWindows(in: column, workspaceId: resize.workspaceId),
                durableIndex: resize.columnIndex
            ),
            workingFrame: context.monitorFrame,
            gap: gap,
            orientation: resize.orientation
        )
        let currentSpan = horizontal ? column.cachedWidth : column.cachedHeight
        guard span != currentSpan else { return false }
        beginManualPrimarySpanResize(column, in: resize.workspaceId, orientation: resize.orientation)
        applyPrimarySpanResize(span, to: column, orientation: resize.orientation)
        if leadingEdge, let originalOffset = resize.originalViewOffset {
            viewportState { state in
                state.jumpOffset(to: originalOffset + span - originalSpan)
            }
        }
        return true
    }

    func applyPrimarySpanResize(
        _ span: CGFloat, to column: NiriContainer, orientation: Monitor.Orientation
    ) {
        switch orientation {
        case .horizontal:
            column.widthAnimation = nil
            column.targetWidth = nil
            column.cachedWidth = span
            column.width = .fixed(span)
            column.presetWidthIdx = nil
            column.isFullWidth = false
            column.savedWidth = nil
            column.hasManualSingleWindowWidthOverride = true
        case .vertical:
            column.heightAnimation = nil
            column.targetHeight = nil
            column.cachedHeight = span
            column.height = .fixed(span)
            column.isFullHeight = false
            column.savedHeight = nil
            column.hasManualSingleWindowHeightOverride = true
        }
    }
}

extension NiriLayoutEngine {
    func reconcilePrimarySpanFit(
        in workspaceId: WorkspaceDescriptor.ID,
        workingFrame: CGRect,
        gaps: CGFloat,
        orientation: Monitor.Orientation,
        motion: MotionSnapshot?
    ) {
        let columns = columns(in: workspaceId)
        let workspace = ensureState(for: workspaceId)
        let manualCountKey: ReferenceWritableKeyPath<NiriWorkspaceState, Int?> = orientation == .horizontal
            ? \.manualWidthColumnCount : \.manualHeightColumnCount
        let hasPreviousFit = columns.contains {
            orientation == .horizontal ? $0.fittedWidth != nil : $0.fittedHeight != nil
        }
        let settings = workspace.attachedMonitorId.map(effectiveSettings(for:)) ?? effectiveSettings(in: workspaceId)
        let keepsSpans = !settings.fitsVisibleContainerCount
        if keepsSpans, !hasPreviousFit, workspace.shrinkToFitColumnIds.isEmpty { return }
        let visibleCount = settings.visibleContainerCount
        let exclusions = projectionExclusions(in: workspaceId)
        if exclusions.isEmpty, columns.count >= visibleCount, !hasPreviousFit,
           workspace.manualWidthColumnCount == nil, workspace.manualHeightColumnCount == nil,
           workspace.shrinkToFitColumnIds.isEmpty
        {
            return
        }

        let projected = projectedColumns(in: workspaceId).filter { !$0.windows.isEmpty }
        let count = projected.count
        if workspace.manualWidthColumnCount != count { workspace.manualWidthColumnCount = nil }
        if workspace.manualHeightColumnCount != count { workspace.manualHeightColumnCount = nil }
        dropStaleShrinkToFit(columns, in: workspace, .init(workingFrame, gaps: gaps, orientation: orientation))
        let isSingleWindow = count == 1 && projected[0].windows.count == 1
        let manual = workspace[keyPath: manualCountKey] != nil && !isSingleWindow
        let canFit = !keepsSpans && !manual && count > 0 && count < visibleCount && !isSingleWindow
        guard canFit || hasPreviousFit else { return }

        clearExcludedPrimarySpanFits(columns, excluding: exclusions, orientation: orientation)
        let rawSpans = projected.map {
            rawProjectedPrimarySpan(for: $0, workingFrame: workingFrame, gap: gaps, orientation: orientation)
        }
        let rawTotal = rawSpans.reduce(0, +)
        let workingSpan = orientation == .horizontal ? workingFrame.width : workingFrame.height
        let availableSpan = workingSpan - CGFloat(count + 1) * gaps
        let fits = canFit && rawTotal > 0 && rawTotal < availableSpan
        let context = NiriInteractionContext(
            workspaceId: workspaceId,
            motion: isSingleWindow ? .disabled : motion ?? .disabled,
            workingFrame: workingFrame,
            gaps: gaps,
            orientation: orientation
        )
        let targets = fits
            ? primarySpanFitTargets(projected, rawSpans: rawSpans, availableSpan: availableSpan, context: context)
            : rawSpans
        applyPrimarySpanFitTargets(projected, targets: targets, fits: fits, manual: manual, context: context)
    }

    private func applyPrimarySpanFitTargets(
        _ projected: [NiriProjectedColumn],
        targets: [CGFloat],
        fits: Bool,
        manual: Bool,
        context: NiriInteractionContext
    ) {
        for index in projected.indices {
            let column = projected[index].column
            let previousFit = context.orientation == .horizontal ? column.fittedWidth : column.fittedHeight
            guard fits || previousFit != nil else { continue }
            let retainedFit = manual ? previousFit : nil
            let target = retainedFit.map {
                constrainedProjectedPrimarySpan(
                    $0, for: projected[index], workingFrame: context.workingFrame, gap: context.gaps,
                    orientation: context.orientation
                )
            } ?? targets[index]
            let fitted = fits || retainedFit != nil
            switch context.orientation {
            case .horizontal:
                applyPrimarySpanFitWidth(
                    target,
                    fitted: fitted,
                    to: column,
                    in: context.workspaceId,
                    motion: context.motion
                )
            case .vertical:
                applyPrimarySpanFitHeight(
                    target,
                    fitted: fitted,
                    to: column,
                    in: context.workspaceId,
                    motion: context.motion
                )
            }
        }
    }

    func holdPrimarySpans(on monitorId: Monitor.ID) {
        assertSanctionedMutation()
        guard let monitor = monitors[monitorId] else { return }
        let manualCountKey: ReferenceWritableKeyPath<NiriWorkspaceState, Int?> = monitor.orientation == .horizontal
            ? \.manualWidthColumnCount : \.manualHeightColumnCount
        for workspaceId in monitor.workspaceRoots.keys {
            ensureState(for: workspaceId)[keyPath: manualCountKey] = projectedColumns(in: workspaceId)
                .count { !$0.windows.isEmpty }
        }
    }

    func beginManualPrimarySpanResize(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation
    ) {
        let workspace = ensureState(for: workspaceId)
        releaseShrinkToFit(column, in: workspace)
        switch orientation {
        case .horizontal:
            if workspace.manualWidthColumnCount == nil {
                workspace.manualWidthColumnCount = projectedColumns(in: workspaceId).count
            }
            if let fittedWidth = column.fittedWidth {
                column.width = .fixed(column.settledWidth > 0 ? column.settledWidth : fittedWidth)
                column.presetWidthIdx = nil
                column.fittedWidth = nil
            }
        case .vertical:
            if workspace.manualHeightColumnCount == nil {
                workspace.manualHeightColumnCount = projectedColumns(in: workspaceId).count
            }
            if let fittedHeight = column.fittedHeight {
                column.height = .fixed(column.cachedHeight > 0 ? column.cachedHeight : fittedHeight)
                column.fittedHeight = nil
            }
        }
    }

    func primarySpanFitTargets(
        _ projected: [NiriProjectedColumn],
        rawSpans: [CGFloat],
        availableSpan: CGFloat,
        context: NiriInteractionContext
    ) -> [CGFloat] {
        let maximums = primarySpanFitMaximums(projected, orientation: context.orientation)
        var targets = proportionalPrimarySpanFit(
            rawSpans, maximums: maximums, availableSpan: availableSpan
        )
        for index in projected.indices {
            targets[index] = constrainedProjectedPrimarySpan(
                targets[index],
                for: projected[index],
                workingFrame: context.workingFrame,
                gap: context.gaps,
                orientation: context.orientation
            )
        }
        return targets
    }

    func primarySpanFitMaximums(
        _ projected: [NiriProjectedColumn], orientation: Monitor.Orientation
    ) -> [CGFloat?] {
        projected.map { column -> CGFloat? in
            let inset = orientation == .horizontal && column.windows.count > 1
                ? tabContentInset(for: column.column) : 0
            return projectedPrimaryBounds(
                of: column.windows, orientation: orientation, contentInset: inset
            ).max
        }
    }

    private func clearExcludedPrimarySpanFits(
        _ columns: [NiriContainer],
        excluding exclusions: Set<WindowToken>,
        orientation: Monitor.Orientation
    ) {
        guard !exclusions.isEmpty else { return }
        for column in columns where column.windowNodes.allSatisfy({ exclusions.contains($0.token) }) {
            let wasFitted = orientation == .horizontal
                ? column.fittedWidth != nil
                : column.fittedHeight != nil
            if wasFitted {
                column.invalidateCachedPrimarySpan(orientation: orientation)
                switch orientation {
                case .horizontal: column.fittedWidth = nil
                case .vertical: column.fittedHeight = nil
                }
            }
        }
    }

    func proportionalPrimarySpanFit(
        _ spans: [CGFloat],
        maximums: [CGFloat?],
        availableSpan: CGFloat
    ) -> [CGFloat] {
        var targets = spans
        var remainingSpan = availableSpan
        var remainingWeight = spans.reduce(0, +)
        var capped = Array(repeating: false, count: spans.count)
        for _ in spans.indices {
            guard remainingWeight > 0 else { break }
            let scale = remainingSpan / remainingWeight
            var foundCap = false
            for index in spans.indices where !capped[index] {
                if let maximum = maximums[index], spans[index] * scale > maximum {
                    targets[index] = maximum
                    remainingSpan -= maximum
                    remainingWeight -= spans[index]
                    capped[index] = true
                    foundCap = true
                }
            }
            if !foundCap {
                for index in spans.indices where !capped[index] {
                    targets[index] = spans[index] * scale
                }
                return targets
            }
        }
        return targets
    }

    func applyPrimarySpanFitWidth(
        _ target: CGFloat,
        fitted: Bool,
        to column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot?
    ) {
        let wasFitted = column.fittedWidth != nil
        let changed = abs(column.settledWidth - target) > 0.0001
        let animated = changed && column.cachedWidth > 0 && motion?.animationsEnabled == true
        column.fittedWidth = fitted || (wasFitted && (animated || column.widthAnimation != nil)) ? target : nil
        guard changed else { return }
        column.animateWidthTo(
            newWidth: target,
            clock: animationClock,
            config: (motion ?? .disabled).scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: workspaceId),
            animated: animated
        )
    }

    func applyPrimarySpanFitHeight(
        _ target: CGFloat,
        fitted: Bool,
        to column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot?
    ) {
        let wasFitted = column.fittedHeight != nil
        let changed = abs(column.settledHeight - target) > 0.0001
        let animated = changed && column.cachedHeight > 0 && motion?.animationsEnabled == true
        column.fittedHeight = fitted || (wasFitted && (animated || column.heightAnimation != nil)) ? target : nil
        guard changed else { return }
        column.animateHeightTo(
            newHeight: target,
            clock: animationClock,
            config: (motion ?? .disabled).scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: workspaceId),
            animated: animated
        )
    }
}

extension NiriLayoutEngine {
    func rawProjectedPrimarySpan(
        for projectedColumn: borrowing NiriProjectedColumn,
        workingFrame: CGRect,
        gap: CGFloat,
        orientation: Monitor.Orientation
    ) -> CGFloat {
        rawProjectedPrimarySpan(
            of: projectedColumn.column, windows: projectedColumn.windows.span,
            geometry: NiriSizingGeometry(workingFrame: workingFrame, gaps: gap, orientation: orientation)
        )
    }

    func rawProjectedPrimarySpan(
        of column: borrowing NiriContainer, windows: borrowing Span<NiriWindow>, geometry: NiriSizingGeometry
    ) -> CGFloat {
        let orientation = geometry.orientation
        let availableSpace = orientation == .horizontal ? geometry.workingFrame.width : geometry.workingFrame.height
        let gap = geometry.gaps
        let spec: ProportionalSize
        let isFull: Bool
        switch orientation {
        case .horizontal:
            spec = column.width
            isFull = column.isFullWidth
        case .vertical:
            spec = column.height
            isFull = column.isFullHeight
        }

        let effectiveSpec = isFull ? ProportionalSize.proportion(1) : spec
        let rawSpan: CGFloat = switch effectiveSpec {
        case let .proportion(proportion):
            (availableSpace - gap) * proportion - gap
        case let .fixed(fixed):
            fixed
        }

        return constrainedProjectedPrimarySpan(rawSpan, of: column, windows: windows, geometry: geometry)
    }

    func projectedPrimaryBounds(
        of windows: borrowing [NiriWindow], orientation: Monitor.Orientation, contentInset: CGFloat
    ) -> (min: CGFloat, max: CGFloat?) {
        projectedPrimaryBounds(of: windows.span, orientation: orientation, contentInset: contentInset)
    }

    private func projectedPrimaryBounds(
        of windows: borrowing Span<NiriWindow>,
        orientation: Monitor.Orientation,
        contentInset: CGFloat
    ) -> (min: CGFloat, max: CGFloat?) {
        var minimum: CGFloat = 1
        var maximum: CGFloat?
        for index in windows.indices {
            let constraints = windows[index].constraints.normalized()
            switch orientation {
            case .horizontal:
                if windows[index].deferredMinimumOrientation != .horizontal {
                    minimum = max(minimum, constraints.minSize.width)
                }
                if constraints.hasMaxWidth {
                    maximum = min(maximum ?? constraints.maxSize.width, constraints.maxSize.width)
                }
            case .vertical:
                if windows[index].deferredMinimumOrientation != .vertical {
                    minimum = max(minimum, constraints.minSize.height)
                }
                if constraints.hasMaxHeight {
                    maximum = min(maximum ?? constraints.maxSize.height, constraints.maxSize.height)
                }
            }
        }
        return (minimum + contentInset, maximum.map { max($0, minimum) + contentInset })
    }

    func constrainedProjectedPrimarySpan(
        _ span: CGFloat,
        for projectedColumn: borrowing NiriProjectedColumn,
        workingFrame: CGRect,
        gap: CGFloat,
        orientation: Monitor.Orientation
    ) -> CGFloat {
        constrainedProjectedPrimarySpan(
            span, of: projectedColumn.column, windows: projectedColumn.windows.span,
            geometry: NiriSizingGeometry(workingFrame: workingFrame, gaps: gap, orientation: orientation)
        )
    }

    private func constrainedProjectedPrimarySpan(
        _ span: CGFloat, of column: borrowing NiriContainer,
        windows: borrowing Span<NiriWindow>, geometry: NiriSizingGeometry
    ) -> CGFloat {
        let orientation = geometry.orientation
        let availableSpace = orientation == .horizontal ? geometry.workingFrame.width : geometry.workingFrame.height
        let contentInset = orientation == .horizontal && windows.count > 1 ? tabContentInset(for: column) : 0
        let bounds = projectedPrimaryBounds(of: windows, orientation: orientation, contentInset: contentInset)
        let clamped = NiriContainer.packedPrimarySpan(
            max(span, bounds.min),
            windows: windows,
            orientation: orientation,
            limit: availableSpace - geometry.gaps * 2,
            contentInset: contentInset
        )
        return bounds.max.map { min(clamped, $0) } ?? clamped
    }
}

extension NiriLayoutEngine {
    func onScreenProjectedColumns(
        in workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        geometry: NiriSizingGeometry
    ) -> [NiriProjectedColumn] {
        let projected = projectedColumns(in: workspaceId)
        let relations = viewportRelations(of: projected, in: workspaceId, state: state, geometry: geometry)
        var onScreen: [NiriProjectedColumn] = []
        onScreen.reserveCapacity(projected.count)
        for index in projected.indices where relations[index] == .intersecting && !projected[index].windows.isEmpty {
            onScreen.append(projected[index])
        }
        return onScreen
    }

    func visibleColumnsForShrinkToFit(
        around resized: NiriContainer,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> [NiriProjectedColumn] {
        guard shrinkToFit else { return [] }
        var onScreen = onScreenProjectedColumns(
            in: context.workspaceId, state: state, geometry: context.sizingGeometry
        )
        let count = effectiveVisibleContainerCount(in: context.workspaceId)
        guard onScreen.count > 1, let index = onScreen.firstIndex(where: { $0.column === resized }) else { return [] }
        guard count > 0, onScreen.count > count else { return onScreen }
        let start = min(max(0, index - count + 1), onScreen.count - count)
        onScreen.removeSubrange((start + count)...)
        onScreen.removeSubrange(..<start)
        return onScreen
    }

    func shrinkVisibleColumnsToFit(
        around resized: NiriContainer,
        onScreen: [NiriProjectedColumn],
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard onScreen.count > 1,
              let resizedIndex = onScreen.firstIndex(where: { $0.column === resized }),
              let targets = shrinkToFitTargets(onScreen, resizedIndex: resizedIndex, context: context)
        else { return }

        let workspace = ensureState(for: context.workspaceId)
        let resizedSpan = rawProjectedPrimarySpan(
            for: onScreen[resizedIndex],
            workingFrame: context.workingFrame,
            gap: context.gaps,
            orientation: context.orientation
        )
        for index in onScreen.indices {
            let column = onScreen[index].column
            if index == resizedIndex, targets[index] >= resizedSpan { continue }
            applyShrinkToFitSpan(targets[index], to: column, context: context)
            workspace.shrinkToFitColumnIds.insert(column.id)
        }
        workspace.shrinkToFitGeometry = NiriShrinkToFitGeometry(
            context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )
        alignViewport(toFirstOf: onScreen, context: context, state: &state)
    }

    func shrinkToFitTargets(
        _ onScreen: [NiriProjectedColumn],
        resizedIndex: Int,
        context: NiriInteractionContext
    ) -> [CGFloat]? {
        let workingSpan = context.orientation == .horizontal ? context.workingFrame.width : context.workingFrame.height
        let available = workingSpan - CGFloat(onScreen.count + 1) * context.gaps
        let constrained = { (span: CGFloat, index: Int) -> CGFloat in
            self.constrainedProjectedPrimarySpan(
                span,
                for: onScreen[index],
                workingFrame: context.workingFrame,
                gap: context.gaps,
                orientation: context.orientation
            )
        }
        let raw = onScreen.indices.map { index in
            rawProjectedPrimarySpan(
                for: onScreen[index],
                workingFrame: context.workingFrame,
                gap: context.gaps,
                orientation: context.orientation
            )
        }
        let others = onScreen.indices.filter { $0 != resizedIndex }
        let othersMinimum = others.reduce(CGFloat(0)) { $0 + constrained(0, $1) }
        var targets = raw
        targets[resizedIndex] = constrained(min(raw[resizedIndex], available - othersMinimum), resizedIndex)

        var free = others
        var budget = available - targets[resizedIndex]
        for _ in others.indices {
            let weight = free.reduce(CGFloat(0)) { $0 + raw[$1] }
            guard weight > 0 else { break }
            let pinned = free.filter { constrained(raw[$0] * budget / weight, $0) != raw[$0] * budget / weight }
            guard !pinned.isEmpty else {
                for index in free {
                    targets[index] = raw[index] * budget / weight
                }
                free = []
                break
            }
            for index in pinned {
                targets[index] = constrained(raw[index] * budget / weight, index)
                budget -= targets[index]
            }
            free.removeAll { pinned.contains($0) }
        }
        guard free.isEmpty else { return nil }
        let overflow = targets.reduce(0, +) - available
        if overflow > 0 {
            targets[resizedIndex] = constrained(targets[resizedIndex] - overflow, resizedIndex)
        }
        let tolerance = available.ulp * CGFloat(onScreen.count * 4)
        guard targets.reduce(0, +) <= available + tolerance else { return nil }
        return targets
    }

    func dropStaleShrinkToFit(
        _ columns: [NiriContainer],
        in workspace: NiriWorkspaceState,
        _ geometry: NiriShrinkToFitGeometry
    ) {
        guard !workspace.shrinkToFitColumnIds.isEmpty else { return }
        let stored = workspace.shrinkToFitGeometry
        let manualCount = geometry.orientation == .horizontal
            ? workspace.manualWidthColumnCount
            : workspace.manualHeightColumnCount
        if manualCount != nil, stored == geometry { return }
        if let stored, manualCount != nil || stored.orientation != geometry.orientation {
            for column in columns where workspace.shrinkToFitColumnIds.contains(column.id) {
                column.invalidateCachedPrimarySpan(orientation: stored.orientation)
                switch stored.orientation {
                case .horizontal: column.fittedWidth = nil
                case .vertical: column.fittedHeight = nil
                }
            }
        }
        workspace.shrinkToFitColumnIds.removeAll()
        workspace.shrinkToFitGeometry = nil
    }

    @discardableResult
    func releaseShrinkToFit(_ column: NiriContainer, in workspace: NiriWorkspaceState) -> Bool {
        guard workspace.shrinkToFitColumnIds.remove(column.id) != nil,
              let geometry = workspace.shrinkToFitGeometry
        else { return false }
        let proportionalSpan = geometry.span - geometry.gaps
        switch geometry.orientation {
        case .horizontal:
            if let fittedWidth = column.fittedWidth, proportionalSpan > 0, !column.isFullWidth {
                column.width = .proportion((fittedWidth + geometry.gaps) / proportionalSpan)
            }
            column.fittedWidth = nil
        case .vertical:
            if let fittedHeight = column.fittedHeight, proportionalSpan > 0, !column.isFullHeight {
                column.height = .proportion((fittedHeight + geometry.gaps) / proportionalSpan)
            }
            column.fittedHeight = nil
        }
        return true
    }

    private func applyShrinkToFitSpan(_ span: CGFloat, to column: NiriContainer, context: NiriInteractionContext) {
        switch context.orientation {
        case .horizontal:
            applyPrimarySpanFitWidth(
                span, fitted: true, to: column, in: context.workspaceId, motion: context.motion
            )
        case .vertical:
            applyPrimarySpanFitHeight(
                span, fitted: true, to: column, in: context.workspaceId, motion: context.motion
            )
        }
    }

    func alignViewport(
        toFirstOf onScreen: [NiriProjectedColumn],
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let scale = displayScale(in: context.workspaceId)
        _ = withProjectedViewport(state: &state, context: context) { columns, projectedState in
            guard let firstIndex = columns.firstIndex(where: { $0 === onScreen.first?.column }) else { return }
            let keyPath = context.orientation.settledSpanKeyPath
            let firstPosition = projectedState.containerPosition(
                at: firstIndex, containers: columns, gap: context.gaps, sizeKeyPath: keyPath
            )
            let activePosition = projectedState.containerPosition(
                at: projectedState.activeColumnIndex, containers: columns, gap: context.gaps, sizeKeyPath: keyPath
            )
            projectedState.animateToOffset(
                firstPosition - context.gaps - activePosition,
                motion: context.motion,
                scale: scale
            )
        }
    }
}
