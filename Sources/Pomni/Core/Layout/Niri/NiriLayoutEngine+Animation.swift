// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

extension NiriLayoutEngine {
    struct ColumnRemovalResult {
        let fallbackSelectionId: NodeId?
        let restorePreviousViewOffset: CGFloat?
    }

    func animateColumnsForRemoval(
        columnIndex removedIdx: Int,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> ColumnRemovalResult {
        let cols = columns(in: context.workspaceId)
        guard removedIdx >= 0, removedIdx < cols.count else {
            return ColumnRemovalResult(
                fallbackSelectionId: nil,
                restorePreviousViewOffset: nil
            )
        }

        let activeIdx = state.activeColumnIndex
        let primarySpan = switch context.orientation {
        case .horizontal: cols[removedIdx].cachedWidth
        case .vertical: cols[removedIdx].cachedHeight
        }
        let viewportOffset = primarySpan + context.gaps
        let postRemovalCount = cols.count - 1

        animateColumnsAroundRemoval(
            columns: cols,
            removedIdx: removedIdx,
            activeIdx: activeIdx,
            offset: viewportOffset,
            context: context
        )

        let removingNode = cols[removedIdx].windowNodes.first
        let fallback = removingNode.flatMap { fallbackSelectionOnRemoval(removing: $0.id, in: context.workspaceId) }

        var restorePreviousViewOffset: CGFloat?
        if removedIdx < activeIdx {
            state.activeColumnIndex = activeIdx - 1
            state.rebaseOffset(by: viewportOffset)
        } else if removedIdx == activeIdx,
                  let prevOffset = state.activatePrevColumnOnRemoval
        {
            let newActiveIdx = max(0, activeIdx - 1)
            state.activeColumnIndex = newActiveIdx
            restorePreviousViewOffset = prevOffset
        } else if removedIdx == activeIdx {
            let newActiveIdx = min(activeIdx, max(0, postRemovalCount - 1))
            state.activeColumnIndex = newActiveIdx
        }
        state.activatePrevColumnOnRemoval = nil
        return ColumnRemovalResult(
            fallbackSelectionId: fallback,
            restorePreviousViewOffset: restorePreviousViewOffset
        )
    }

    func animateColumnsAroundRemoval(
        columns cols: [NiriContainer],
        removedIdx: Int,
        activeIdx: Int,
        offset: CGFloat,
        context: NiriInteractionContext
    ) {
        guard removedIdx >= 0, removedIdx < cols.count else { return }

        guard context.motion.animationsEnabled else {
            resetColumnMoveAnimations(cols, in: context.workspaceId)
            return
        }

        let animatedColumns: ArraySlice<NiriContainer>
        let displacement: CGFloat
        if activeIdx <= removedIdx {
            guard removedIdx + 1 < cols.count else { return }
            animatedColumns = cols[(removedIdx + 1)...]
            displacement = offset
        } else {
            animatedColumns = cols[..<removedIdx]
            displacement = -offset
        }

        shiftColumns(animatedColumns, by: displacement, context: context)
    }

    func animateColumnsForAddition(
        columnIndex addedIdx: Int,
        context: NiriInteractionContext,
        state: ViewportState
    ) {
        let cols = columns(in: context.workspaceId)
        guard addedIdx >= 0, addedIdx < cols.count else { return }

        let addedCol = cols[addedIdx]
        let activeIdx = state.activeColumnIndex

        let primarySpan = addedColumnSpan(addedCol, context: context)

        guard context.motion.animationsEnabled else {
            resetColumnMoveAnimations(cols, in: context.workspaceId)
            return
        }

        let offset = primarySpan + context.gaps

        let animatedColumns: ArraySlice<NiriContainer>
        let displacement: CGFloat
        if activeIdx <= addedIdx {
            animatedColumns = cols[(addedIdx + 1)...]
            displacement = -offset
        } else {
            animatedColumns = cols[..<addedIdx]
            displacement = offset
        }
        shiftColumns(animatedColumns, by: displacement, context: context)
    }

    private func shiftColumns(
        _ columns: borrowing ArraySlice<NiriContainer>,
        by displacement: CGFloat,
        context: NiriInteractionContext
    ) {
        guard !columns.isEmpty else { return }
        let timing = SpringAnimation.UnitDecay(
            startTime: animationClock?.now() ?? CACurrentMediaTime(),
            config: context.motion.scaled(windowMovementAnimationConfig)
        )
        for index in columns.indices {
            columns[index].shift(by: displacement, orientation: context.orientation, timing: timing)
        }
    }

    private func addedColumnSpan(_ addedCol: NiriContainer, context: NiriInteractionContext) -> CGFloat {
        switch context.orientation {
        case .horizontal:
            if addedCol.cachedWidth <= 0 {
                addedCol.resolveAndCacheWidth(
                    workingAreaWidth: context.workingFrame.width,
                    gaps: context.gaps,
                    contentInset: tabContentInset(for: addedCol)
                )
            }
            return addedCol.cachedWidth
        case .vertical:
            if addedCol.cachedHeight <= 0 {
                addedCol.resolveAndCacheHeight(workingAreaHeight: context.workingFrame.height, gaps: context.gaps)
            }
            return addedCol.cachedHeight
        }
    }

    private func resetColumnMoveAnimations(_ columns: [NiriContainer], in workspaceId: WorkspaceDescriptor.ID) {
        for col in columns {
            col.animateMoveFrom(
                displacement: .zero,
                clock: animationClock,
                config: windowMovementAnimationConfig,
                displayRefreshRate: displayRefreshRate(in: workspaceId),
                animated: false
            )
        }
    }

    func tickAllColumnAnimations(in workspaceId: WorkspaceDescriptor.ID, at time: TimeInterval) -> Bool {
        guard let root = root(for: workspaceId) else { return false }
        return Self.tickColumnAnimations(ContiguousArray(root.columns), at: time)
    }

    private static func tickColumnAnimations(_ columns: ContiguousArray<NiriContainer>, at time: TimeInterval) -> Bool {
        var anyRunning = false
        for column in columns {
            if column.tickMoveAnimation(at: time) { anyRunning = true }
            if column.isParked { column.finishWidthAnimation() }
            if column.tickWidthAnimation(at: time) { anyRunning = true }
            if column.tickHeightAnimation(at: time) { anyRunning = true }
        }
        return anyRunning
    }

    func hasAnyColumnAnimationsRunning(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let root = root(for: workspaceId) else { return false }
        return root.columns.contains {
            $0.hasMoveAnimationRunning || $0.hasWidthAnimationRunning || $0.hasHeightAnimationRunning
        }
    }

    @discardableResult
    func cancelAnimations(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let root = root(for: workspaceId) else { return false }
        var hadAnimations = false
        for column in root.columns {
            hadAnimations = hadAnimations || column.hasMoveAnimationRunning || column.hasWidthAnimationRunning
                || column.hasHeightAnimationRunning
            column.stopAnimations()
        }
        for window in root.allWindows {
            hadAnimations = hadAnimations || window.hasMoveAnimationsRunning
            window.stopMoveAnimations()
        }
        return hadAnimations
    }

    func calculateCombinedLayoutWithVisibility(
        in workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        gaps: LayoutGaps,
        state: ViewportState,
        workingArea: WorkingAreaContext? = nil,
        animationTime: TimeInterval? = nil,
        viewOffsetOverride: CGFloat? = nil,
        settledVisibilityOffset: CGFloat? = nil,
        isSettled: Bool = false,
        excludedTokens: Set<WindowToken>? = nil
    ) -> LayoutResult {
        let area = workingArea ?? WorkingAreaContext(
            workingFrame: monitor.visibleFrame,
            fullscreenLayoutFrame: monitor.visibleFrame,
            viewFrame: monitor.frame,
            scale: 2.0
        )
        let hiddenPlacementMonitor = HiddenPlacementMonitorContext(monitor)
        let hiddenPlacementMonitors = monitors.values.map(HiddenPlacementMonitorContext.init)

        let orientation = self.monitor(for: monitor.id)?.orientation ?? monitor.autoOrientation

        return calculateLayoutWithVisibility(
            state: state,
            workspaceId: workspaceId,
            monitorFrame: monitor.visibleFrame,
            screenFrame: monitor.frame,
            gaps: gaps.asTuple,
            scale: area.scale,
            workingArea: area,
            orientation: orientation,
            animationTime: animationTime,
            hiddenPlacementMonitor: hiddenPlacementMonitor,
            hiddenPlacementMonitors: hiddenPlacementMonitors,
            viewOffsetOverride: viewOffsetOverride,
            settledVisibilityOffset: settledVisibilityOffset,
            isSettled: isSettled,
            excludedTokens: excludedTokens
        )
    }

    func calculateCombinedLayoutUsingPools(
        in workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        gaps: LayoutGaps,
        state: ViewportState,
        workingArea: WorkingAreaContext? = nil,
        animationTime: TimeInterval? = nil,
        fitSpans: Bool = false,
        viewOffsetOverride: CGFloat? = nil,
        settledVisibilityOffset: CGFloat? = nil,
        isSettled: Bool = false,
        edgeTuck: NiriEdgeTuck = .settledOnly,
        excludedTokens: Set<WindowToken>? = nil,
        recordsPresentationGeometry: Bool = false,
        projection: consuming [NiriProjectedColumn]? = nil
    ) -> (frames: [WindowToken: CGRect], hiddenHandles: [WindowToken: HideSide]) {
        layoutPool.frames.removeAll(keepingCapacity: true)
        layoutPool.hiddenHandles.removeAll(keepingCapacity: true)

        let area = workingArea ?? WorkingAreaContext(
            workingFrame: monitor.visibleFrame,
            fullscreenLayoutFrame: monitor.visibleFrame,
            viewFrame: monitor.frame,
            scale: 2.0
        )
        let hiddenPlacementMonitor = HiddenPlacementMonitorContext(monitor)
        let hiddenPlacementMonitors = monitors.values.map(HiddenPlacementMonitorContext.init)

        let orientation = self.monitor(for: monitor.id)?.orientation ?? monitor.autoOrientation

        calculateLayoutInto(
            result: &layoutPool,
            state: state,
            workspaceId: workspaceId,
            geometry: NiriLayoutGeometry(workingArea: area, gaps: gaps, orientation: orientation),
            animationTime: animationTime,
            fitSpans: fitSpans,
            hiddenPlacementMonitor: hiddenPlacementMonitor,
            hiddenPlacementMonitors: hiddenPlacementMonitors,
            viewOffsetOverride: viewOffsetOverride,
            settledVisibilityOffset: settledVisibilityOffset,
            isSettled: isSettled, edgeTuck: edgeTuck,
            excludedTokens: excludedTokens,
            recordsPresentationGeometry: recordsPresentationGeometry,
            projection: consume projection
        )

        return (layoutPool.frames, layoutPool.hiddenHandles)
    }

    func captureWindowFrames(
        in workspaceId: WorkspaceDescriptor.ID,
        excluding excludedTokens: Set<WindowToken> = []
    ) -> [WindowToken: CGRect] {
        guard let root = root(for: workspaceId) else { return [:] }
        var frames: [WindowToken: CGRect] = [:]
        for window in root.allWindows where !excludedTokens.contains(window.token) {
            if let frame = window.renderedFrame ?? window.frame {
                frames[window.token] = frame
            }
        }
        return frames
    }

    func triggerMoveAnimations(
        in workspaceId: WorkspaceDescriptor.ID,
        oldFrames: [WindowToken: CGRect],
        newFrames: [WindowToken: CGRect],
        motion: MotionSnapshot,
        yContainmentFrame: CGRect? = nil,
        threshold: CGFloat = 1.0
    ) -> Bool {
        guard let root = root(for: workspaceId) else { return false }
        var anyAnimationStarted = false

        for window in root.allWindows {
            guard let oldFrame = oldFrames[window.token],
                  let newFrame = newFrames[window.token]
            else {
                continue
            }

            let dx = oldFrame.origin.x - newFrame.origin.x
            let dy = oldFrame.origin.y - newFrame.origin.y

            if abs(dx) > threshold || abs(dy) > threshold {
                window.animateMoveFrom(
                    displacement: CGPoint(x: dx, y: dy),
                    yContainmentFrame: yContainmentFrame,
                    clock: animationClock,
                    config: motion.scaled(windowMovementAnimationConfig),
                    displayRefreshRate: displayRefreshRate(in: workspaceId),
                    animated: motion.animationsEnabled
                )
                anyAnimationStarted = true
            }
        }

        return anyAnimationStarted
    }

    @discardableResult
    func animateFilledSizeChanges(
        in workspaceId: WorkspaceDescriptor.ID,
        oldFrames: [WindowToken: CGRect],
        newFrames: [WindowToken: CGRect],
        motion: MotionSnapshot,
        orientation: Monitor.Orientation,
        threshold: CGFloat = 1.0
    ) -> Bool {
        guard let root = root(for: workspaceId) else { return false }
        var anyAnimationStarted = false
        for window in root.allWindows {
            guard let oldFrame = oldFrames[window.token], let newFrame = newFrames[window.token] else { continue }
            if oldFrame.height > 0, abs(oldFrame.height - newFrame.height) > threshold {
                window.animateHeightFrom(
                    delta: oldFrame.height - newFrame.height,
                    clock: animationClock,
                    config: motion.scaled(windowMovementAnimationConfig),
                    displayRefreshRate: displayRefreshRate(in: workspaceId),
                    animated: motion.animationsEnabled
                )
                anyAnimationStarted = true
            }
            if orientation == .vertical, oldFrame.width > 0, abs(oldFrame.width - newFrame.width) > threshold {
                window.animateWidthFrom(
                    delta: oldFrame.width - newFrame.width,
                    clock: animationClock,
                    config: motion.scaled(windowMovementAnimationConfig),
                    displayRefreshRate: displayRefreshRate(in: workspaceId),
                    animated: motion.animationsEnabled
                )
                anyAnimationStarted = true
            }
        }
        return anyAnimationStarted
    }

    func hasAnyWindowAnimationsRunning(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let root = root(for: workspaceId) else { return false }
        return root.allWindows.contains { $0.hasMoveAnimationsRunning }
    }

    func windowAnimationAxes(
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriWindow.AnimationAxes {
        guard let root = root(for: workspaceId) else { return [] }
        let windows = root.allWindows
        let span = windows.span
        var axes: NiriWindow.AnimationAxes = []
        for index in span.indices {
            axes.formUnion(span[index].animationAxes)
            if axes.contains([.horizontal, .vertical]) { break }
        }
        return axes
    }

    func tickAllWindowAnimations(in workspaceId: WorkspaceDescriptor.ID, at time: TimeInterval) -> Bool {
        !advanceWindowAnimations(in: workspaceId, at: time).isEmpty
    }

    func advanceWindowAnimations(
        in workspaceId: WorkspaceDescriptor.ID, at time: TimeInterval
    ) -> NiriWindow.AnimationAxes {
        guard let root = root(for: workspaceId) else { return [] }
        return Self.advanceWindowAnimations(ContiguousArray(root.allWindows), at: time)
    }

    private static func advanceWindowAnimations(
        _ windows: ContiguousArray<NiriWindow>, at time: TimeInterval
    ) -> NiriWindow.AnimationAxes {
        var axes: NiriWindow.AnimationAxes = []
        for window in windows {
            axes.formUnion(window.advanceMoveAnimations(at: time))
        }
        return axes
    }

    func animateProjectedColumns(
        from previous: NiriProjectedGeometrySnapshot,
        to current: NiriProjectedGeometrySnapshot,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot,
        orientation: Monitor.Orientation
    ) {
        for geometry in current.columns {
            let column = geometry.projectedColumn.column
            guard motion.animationsEnabled else {
                column.animateMoveFrom(
                    displacement: .zero,
                    clock: animationClock,
                    config: windowMovementAnimationConfig,
                    displayRefreshRate: displayRefreshRate(in: workspaceId),
                    animated: false
                )
                continue
            }
            guard let previousGeometry = previous.column(containing: column) else { continue }
            let displacement = switch orientation {
            case .horizontal:
                CGPoint(x: previousGeometry.primaryPosition - geometry.primaryPosition, y: 0)
            case .vertical:
                CGPoint(x: 0, y: previousGeometry.primaryPosition - geometry.primaryPosition)
            }
            guard displacement != .zero else { continue }
            column.animateMoveFrom(
                displacement: displacement,
                clock: animationClock,
                config: motion.scaled(windowMovementAnimationConfig),
                displayRefreshRate: displayRefreshRate(in: workspaceId),
                animated: motion.animationsEnabled
            )
        }
    }
}

extension NiriLayoutEngine {
    func animateDisplayChange(
        of column: NiriContainer,
        from previousPlaces: [NodeId: CGRect],
        onlyMoving shown: NiriWindow? = nil,
        context: NiriInteractionContext
    ) {
        let places = liveWindowPlaces(in: [column], context: context)
        for window in projectedWindows(in: column, workspaceId: context.workspaceId) {
            guard let previous = previousPlaces[window.id], let current = places[window.id] else { continue }
            window.stopMoveAnimations()
            if let shown, window !== shown { continue }
            animateLiveWindow(window, from: previous, to: current, context: context)
        }
    }
}

struct StripGlide: Equatable {
    let frame: CGRect
}

extension NiriLayoutEngine {
    func noteStripGlide(for token: WindowToken, from frame: CGRect) {
        stripGlides[token] = .init(frame: frame)
    }

    func glideIntoStrip(_ tokens: [WindowToken], context: NiriInteractionContext, state: ViewportState) {
        guard !stripGlides.isEmpty else { return }
        let placedNow = Set(tokens)
        for token in stripGlides.keys
            where !placedNow.contains(token) && findNode(for: token, in: context.workspaceId) != nil
        {
            stripGlides.removeValue(forKey: token)
        }
        guard context.orientation == .horizontal else {
            for token in tokens {
                stripGlides.removeValue(forKey: token)
            }
            return
        }
        for token in tokens {
            guard let glide = stripGlides.removeValue(forKey: token),
                  let window = findNode(for: token, in: context.workspaceId),
                  let column = findColumn(containing: window, in: context.workspaceId),
                  let landed = liveWindowFrame(of: window, in: column, context: context, state: state)
            else { continue }
            animateLiveWindow(window, from: glide.frame, to: landed, context: context)
        }
    }
}

extension NiriLayoutEngine {
    struct WindowTransferAnimationSample {
        let source: ColumnRenderPosition
        let sampling: ColumnRenderSampling

        init(
            source: ColumnRenderPosition,
            geometry: NiriProjectedGeometrySnapshot,
            time: TimeInterval,
            context: NiriInteractionContext
        ) {
            self.source = source
            sampling = ColumnRenderSampling(geometry: geometry, time: time, context: context)
        }
    }

    func animateConsumedWindow(
        _ window: NiriWindow,
        from source: NiriContainer,
        target: (column: NiriContainer, fallbackIndex: Int),
        sample: WindowTransferAnimationSample,
        state: ViewportState
    ) {
        let context = sample.sampling.context
        let columns = columns(in: context.workspaceId)
        let index = columnIndex(of: target.column, in: context.workspaceId) ?? target.fallbackIndex
        let destination = sampleColumnPosition(
            in: (target.column, index), columns: columns, state: state, sampling: sample.sampling
        )
        animateTransferredWindow(window, from: sample.source, to: destination, context: context)
        coordinateTransfer(window, source: source, target: target.column, sample: sample, entering: true)
    }

    func animateExpelledWindow(
        _ window: NiriWindow,
        from source: NiriContainer,
        into column: NiriContainer,
        sample: WindowTransferAnimationSample,
        state: ViewportState
    ) {
        let context = sample.sampling.context
        let columns = columns(in: context.workspaceId)
        guard let index = columnIndex(of: column, in: context.workspaceId) else { return }
        let destination = sampleColumnPosition(
            in: (column, index), columns: columns, state: state, sampling: sample.sampling
        )
        animateTransferredWindow(window, from: sample.source, to: destination, context: context)
        coordinateTransfer(window, source: source, target: column, sample: sample, entering: false)
    }

    private func coordinateTransfer(
        _ window: NiriWindow,
        source: NiriContainer,
        target: NiriContainer,
        sample: WindowTransferAnimationSample,
        entering: Bool
    ) {
        let context = sample.sampling.context
        guard context.motion.animationsEnabled else { return }
        let start = sample.sampling.time
        let primary = context.orientation == .horizontal
            ? window.moveXAnimation?.transferTiming(since: start)
            : window.moveYAnimation?.transferTiming(since: start)
        let timing = primary
            ?? source.moveAnimation?.transferTiming(since: start)
            ?? target.moveAnimation?.transferTiming(since: start)
            ?? SpringAnimation.UnitDecay(startTime: start, config: context.motion.scaled(windowMovementAnimationConfig))

        let columns = sample.sampling.geometry.columns
        var sourceIndex: Int?
        var targetIndex: Int?
        for i in columns.indices {
            if columns[i].projectedColumn.column === source { sourceIndex = i }
            if columns[i].projectedColumn.column === target { targetIndex = i }
        }
        let (curve, crossing) = entering ? (CGFloat(1), nil) : expelCurve(
            for: window, columns: columns, from: sourceIndex, to: targetIndex, context: context
        )
        if let sourceIndex {
            beginTransferResize(
                in: columns[sourceIndex].projectedColumn.windows,
                timing: timing,
                curve: entering ? -1 : curve,
                orientation: context.orientation, crossing: crossing
            )
        }
        if let targetIndex {
            beginTransferResize(
                in: columns[targetIndex].projectedColumn.windows,
                timing: timing,
                curve: curve,
                orientation: context.orientation, crossing: crossing
            )
        }
    }

    private func expelCurve(
        for window: NiriWindow,
        columns: [NiriProjectedColumnGeometry],
        from source: Int?,
        to target: Int?,
        context: NiriInteractionContext
    ) -> (CGFloat, NiriWindow.TransferCrossing?) {
        guard let source, let target, let previous = window.renderedFrame,
              let peer = columns[source].projectedColumn.windows.first,
              let sibling = peer.renderedFrame else { return (-1, nil) }
        let start = context.primaryStart(of: previous) - context.primaryStart(of: sibling)
        guard start != 0 else { return (-1, nil) }
        let end = columns[target].primaryPosition - columns[source].primaryPosition
        let distance = abs(start) + abs(end)
        guard start * end < 0, columns[source].projectedColumn.windows.count == 1,
              let movedFrame = window.frame, let peerFrame = peer.frame,
              context.primaryStart(of: movedFrame) == context.primaryStart(of: peerFrame)
        else { return ((abs(start) - abs(end)) / distance, nil) }
        let first = columns[source].projectedColumn.durableIndex
        let second = columns[target].projectedColumn.durableIndex
        let crossing = NiriWindow.TransferCrossing(
            leadingIndex: min(first, second), trailingIndex: max(first, second),
            distance: distance, turn: abs(end) / distance
        )
        return (0, crossing)
    }

    func synchronizeCrossing(
        _ crossing: NiriWindow.TransferCrossing,
        in workspace: WorkspaceDescriptor.ID,
        config: SpringConfig,
        at time: TimeInterval
    ) {
        crossing.synchronize(in: columns(in: workspace), config: config, at: time)
    }

    private func beginTransferResize(
        in members: [NiriWindow],
        timing: SpringAnimation.UnitDecay,
        curve: CGFloat,
        orientation: Monitor.Orientation,
        crossing: NiriWindow.TransferCrossing?
    ) {
        for i in members.indices {
            members[i].beginTransferResize(timing: timing, curve: curve, orientation: orientation, crossing: crossing)
        }
    }

    func animateInsertedColumn(
        _ column: NiriContainer,
        snapshot: ColumnMutationSnapshot,
        context: NiriInteractionContext,
        state: ViewportState
    ) {
        if !snapshot.hasProjectionExclusions,
           let index = columnIndex(of: column, in: context.workspaceId)
        {
            animateColumnsForAddition(columnIndex: index, context: context.columnTransferContext, state: state)
        }
    }
}

extension NiriInteractionContext {
    var columnTransferContext: Self {
        guard predictsVerticalTransfer else { return self }
        return Self(
            workspaceId: workspaceId, motion: .disabled, workingFrame: workingFrame, gaps: gaps,
            orientation: orientation
        )
    }
}

extension NiriWindow.TransferCrossing {
    @inline(never)
    fileprivate func synchronize(in columns: borrowing [NiriContainer], config: SpringConfig, at time: TimeInterval) {
        guard columns.indices.contains(trailingIndex) else { return }
        let columnVelocity = (columns[leadingIndex].moveAnimation?.speed(at: time) ?? 0)
            - (columns[trailingIndex].moveAnimation?.speed(at: time) ?? 0)
        synchronize(
            leading: columns[leadingIndex].windowNodes, trailing: columns[trailingIndex].windowNodes,
            columnVelocity: columnVelocity, config: config, at: time
        )
    }

    @inline(never)
    private func synchronize(
        leading: borrowing [NiriWindow],
        trailing: borrowing [NiriWindow],
        columnVelocity: CGFloat,
        config: SpringConfig,
        at time: TimeInterval
    ) {
        guard let first = leading.firstIndex(where: { $0.transferResize?.crossing != nil }),
              let second = trailing.firstIndex(where: { $0.transferResize?.crossing != nil }) else { return }
        synchronize(
            leading: leading[first], trailing: trailing[second], columnVelocity: columnVelocity,
            config: config, at: time
        )
    }

    private func synchronize(
        leading: NiriWindow,
        trailing: NiriWindow,
        columnVelocity: CGFloat,
        config: SpringConfig,
        at time: TimeInterval
    ) {
        guard let start = leading.transferResize?.timing.startTime,
              start == trailing.transferResize?.timing.startTime else { return }
        let relative = columnVelocity + leading.transferSpeed(at: time) - trailing.transferSpeed(at: time)
        let timing = SpringAnimation.UnitDecay(startTime: time, config: config, initialVelocity: relative / distance)
        leading.updateCrossingTiming(timing)
        trailing.updateCrossingTiming(timing)
    }
}

extension NiriWindow {
    fileprivate func transferSpeed(at time: TimeInterval) -> CGFloat {
        if transferResize?.orientation == .horizontal {
            return moveXAnimation?.speed(at: time) ?? 0
        }
        return moveYAnimation?.speed(at: time) ?? 0
    }
}

extension MoveAnimation {
    fileprivate func speed(at time: TimeInterval) -> CGFloat {
        fromOffset * currentVelocity(at: time)
    }

    fileprivate func transferTiming(since start: TimeInterval) -> SpringAnimation.UnitDecay? {
        guard animation.startTime >= start else { return nil }
        return SpringAnimation.UnitDecay(animation)
    }
}

extension NiriLayoutEngine {
    struct ColumnMutationSnapshot {
        let geometry: NiriProjectedGeometrySnapshot
        let hasProjectionExclusions: Bool
    }

    struct ColumnRenderSampling {
        let geometry: NiriProjectedGeometrySnapshot
        let time: TimeInterval
        let context: NiriInteractionContext
    }

    func prepareColumnMutation(context: NiriInteractionContext) -> ColumnMutationSnapshot {
        resolvePrimaryContainerSpans(
            in: context.workspaceId, workingFrame: context.workingFrame,
            gaps: context.gaps, orientation: context.orientation
        )
        let hasProjectionExclusions = !projectionExclusions(in: context.workspaceId).isEmpty
        let geometry = projectedGeometrySnapshot(
            in: context.workspaceId, workingFrame: context.workingFrame,
            gaps: context.gaps, orientation: context.orientation
        )
        return ColumnMutationSnapshot(geometry: geometry, hasProjectionExclusions: hasProjectionExclusions)
    }

    func completeColumnMutation(
        from snapshot: ColumnMutationSnapshot,
        context: NiriInteractionContext
    ) -> NiriProjectedGeometrySnapshot {
        resolvePrimaryContainerSpans(
            in: context.workspaceId, workingFrame: context.workingFrame,
            gaps: context.gaps, orientation: context.orientation, motion: context.motion
        )
        let geometry = projectedGeometrySnapshot(
            in: context.workspaceId, workingFrame: context.workingFrame,
            gaps: context.gaps, orientation: context.orientation
        )
        if snapshot.hasProjectionExclusions {
            animateProjectedColumns(
                from: snapshot.geometry, to: geometry, in: context.workspaceId,
                motion: context.motion, orientation: context.orientation
            )
        }
        return geometry
    }

    func sampleColumnPosition(
        in columnAtIndex: (column: NiriContainer, index: Int),
        columns: [NiriContainer],
        state: ViewportState,
        sampling: ColumnRenderSampling
    ) -> ColumnRenderPosition {
        let column = columnAtIndex.column
        let context = sampling.context
        let position = sampling.geometry.column(containing: column)?.primaryPosition
            ?? state.containerPosition(
                at: columnAtIndex.index, containers: columns, gap: context.gaps,
                sizeKeyPath: primarySizeKeyPath(for: context.orientation)
            )
        return ColumnRenderPosition(primaryPosition: position, renderOffset: column.renderOffset(at: sampling.time))
    }

    func cleanUpConsumedColumn(
        _ column: NiriContainer,
        transfer: ColumnTransferResult,
        snapshot: ColumnMutationSnapshot,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        if transfer.sourceBecameEmpty {
            if !snapshot.hasProjectionExclusions {
                _ = animateColumnsForRemoval(
                    columnIndex: transfer.sourceColumnIndexBeforeCleanup,
                    context: context.columnTransferContext, state: &state
                )
            }
            cleanupEmptyColumn(column, in: context.workspaceId, state: &state)
        }
    }
}

extension NiriLayoutEngine {
    func liveColumnStrip(
        context: NiriInteractionContext,
        state: ViewportState,
        pixelAlignedAt scale: CGFloat? = nil
    ) -> [LiveColumnMove.StripColumn] {
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )
        let columns = projectedColumns(in: context.workspaceId)
        let active = projectedActiveColumnIndex(state: state, columns: columns, in: context.workspaceId)
        guard columns.indices.contains(active) else { return [] }

        var anchorPosition: CGFloat = 0
        var strip = columns.enumerated().map { index, column in
            let span = projectedPrimarySpan(
                for: column, workingFrame: context.workingFrame, gap: context.gaps, orientation: context.orientation
            )
            if index < active { anchorPosition += span + context.gaps }
            return LiveColumnMove.StripColumn(column: column.column, minX: 0, maxX: span)
        }
        let viewPosition = anchorPosition + state.viewOffset
        let pixelArea = scale.map {
            WorkingAreaContext(workingFrame: context.workingFrame, viewFrame: context.workingFrame, scale: $0)
        }
        let origin = context.workingFrame.origin
        let size = context.workingFrame.size
        let unalignedOrigin = context.orientation == .horizontal
            ? origin.x + min(.zero, size.width)
            : origin.y + min(.zero, size.height)
        var primaryPosition: CGFloat = 0
        var intervals = strip.mutableSpan
        for index in intervals.indices {
            let span = intervals[index].width
            if let pixelArea {
                let canonical = pixelArea.canonicalContainerRect(
                    position: primaryPosition, span: span, orientation: context.orientation
                )
                let rendered = pixelArea.visibleRenderedContainerRect(
                    canonicalRect: canonical, viewPosition: viewPosition,
                    workspaceOffset: 0, renderOffset: .zero, orientation: context.orientation
                )
                intervals[index].minX = context.primaryStart(of: rendered)
                intervals[index].maxX = context.primaryEnd(of: rendered)
            } else {
                let minX = unalignedOrigin + primaryPosition - viewPosition
                intervals[index].minX = minX
                intervals[index].maxX = minX + span
            }
            primaryPosition += span + context.gaps
        }
        return strip
    }

    func liveColumn(
        in strip: [LiveColumnMove.StripColumn],
        at cursor: CGPoint,
        ignoring dropSpace: NiriContainer?,
        context: NiriInteractionContext
    ) -> NiriContainer? {
        let primary = context.primaryCoordinate(of: cursor)
        return strip.first { $0.column !== dropSpace && $0.contains(x: primary) }?.column
    }

    func liveTargetSide(
        _ target: NiriContainer,
        cursor: CGPoint,
        strip: [LiveColumnMove.StripColumn],
        awayFromHome: Bool,
        context: NiriInteractionContext
    ) -> LiveColumnMove.Side {
        guard let placed = strip.first(where: { $0.column === target }) else { return .after }
        if awayFromHome, let ahead = liveColumnMove?.edgeScrollSide {
            return ahead
        }
        let visibleMinX = max(placed.minX, context.primaryOrigin)
        let visibleMaxX = min(placed.maxX, context.primaryEnd)
        let middle = visibleMaxX > visibleMinX ? (visibleMinX + visibleMaxX) / 2 : placed.midX
        return context.primaryCoordinate(of: cursor) < middle ? .before : .after
    }

    func liveDraggedColumn(for move: LiveColumnMove) -> NiriContainer? {
        guard findNode(by: move.windowId, in: move.workspaceId) is NiriWindow else { return nil }
        return liveColumn(withId: move.homeColumnId, in: move.workspaceId)
    }

    func liveColumn(withId id: NodeId, in workspaceId: WorkspaceDescriptor.ID) -> NiriContainer? {
        findNode(by: id, in: workspaceId) as? NiriContainer
    }

    func removeLivePlaceholder(_ columnId: NodeId, in workspaceId: WorkspaceDescriptor.ID) {
        guard let column = liveColumn(withId: columnId, in: workspaceId),
              column.windowNodes.isEmpty,
              column.isLiveDropSpace || column.isLiveHomeSpot
        else { return }
        column.remove()
    }

    func liveEdgeScrollLimit(
        towardTrailingEdge: Bool,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> CGFloat? {
        let limits = liveEdgeScrollLimits(
            strip: liveColumnStrip(context: context, state: state),
            context: context,
            state: state
        )
        return towardTrailingEdge ? limits.trailing : limits.leading
    }

    func liveEdgeScrollLimits(
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext,
        state: ViewportState
    ) -> (leading: CGFloat?, trailing: CGFloat?) {
        guard isLiveColumnMoveActive(in: context.workspaceId),
              let range = liveStripScrollRange(strip: strip, context: context)
        else { return (nil, nil) }
        let pixel = 1.0 / displayScale(in: context.workspaceId)
        func limit(_ shift: CGFloat) -> CGFloat? {
            abs(shift) >= pixel ? state.viewOffset + shift : nil
        }
        return (limit(range.lowerBound), limit(range.upperBound))
    }

    func animateLiveColumnChange(
        from before: [NodeId: CGFloat],
        anchoredOn anchor: NiriContainer,
        animatingAnchorFrom anchorStart: CGFloat? = nil,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let after = rebaseLiveView(from: before, anchoredOn: anchor, context: context, state: &state)
        for column in columns(in: context.workspaceId) {
            let start = column === anchor ? anchorStart ?? before[column.id] : before[column.id]
            guard let previous = start, let current = after[column.id] else { continue }
            let displacement = previous - current
            guard abs(displacement) > 0.001 else { continue }
            animateReorderedColumn(column, displacement: displacement, context: context)
        }
    }

    @discardableResult
    func rebaseLiveView(
        from before: [NodeId: CGFloat],
        anchoredOn anchor: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> [NodeId: CGFloat] {
        if let index = columnIndex(of: anchor, in: context.workspaceId) {
            state.activeColumnIndex = index
        }
        let after = primaryPositions(context: context, state: state)
        if let previous = before[anchor.id], let current = after[anchor.id] {
            state.rebaseOffset(by: previous - current)
        }
        return after
    }

    func retargetActiveColumn(
        to column: NiriContainer,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        guard let index = columnIndex(of: column, in: context.workspaceId) else { return }
        let columns = columns(in: context.workspaceId)
        let positions = primaryPositions(context: context, state: state)
        if columns.indices.contains(state.activeColumnIndex),
           let previous = positions[columns[state.activeColumnIndex].id],
           let current = positions[column.id]
        {
            state.rebaseOffset(by: previous - current)
        }
        state.activeColumnIndex = index
    }

    func liveEdgeRevealShift(
        showing column: NiriContainer,
        checking edges: [LiveColumnMove.Side],
        slack: CGFloat,
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> CGFloat {
        guard let placed = strip.first(where: { $0.column === column }),
              let range = liveStripScrollRange(strip: strip, context: context)
        else { return 0 }
        for edge in edges {
            switch edge {
            case .before:
                let overshoot = placed.minX - (context.primaryOrigin + context.gaps)
                if overshoot < -slack {
                    return overshoot.clamped(to: range)
                }
            case .after:
                let overshoot = placed.maxX - (context.primaryEnd - context.gaps)
                if overshoot > slack {
                    return overshoot.clamped(to: range)
                }
            }
        }
        return 0
    }

    func liveStripScrollRange(
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> ClosedRange<CGFloat>? {
        guard let drift = stripEndsDrift(strip: strip, context: context) else { return nil }
        return min(0, drift.lowest) ... max(0, drift.highest)
    }

    func keptStripEndsDrift(
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> (lowest: CGFloat, highest: CGFloat)? {
        guard let first = strip.first, let last = strip.last,
              ViewportState.stripEndOffsets(
                  stripSpan: last.maxX - first.minX,
                  viewSpan: context.primarySpan,
                  gap: context.gaps
              ) != nil
        else { return nil }
        return stripEndsDrift(strip: strip, context: context)
    }

    func stripEndsDrift(
        strip: [LiveColumnMove.StripColumn],
        context: NiriInteractionContext
    ) -> (lowest: CGFloat, highest: CGFloat)? {
        guard let first = strip.first, let last = strip.last else { return nil }
        return (
            first.minX - (context.primaryOrigin + context.gaps),
            last.maxX - (context.primaryEnd - context.gaps)
        )
    }
}
