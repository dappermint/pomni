// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

extension NiriLayoutEngine {
    func requestAutoFit(in workspaceId: WorkspaceDescriptor.ID) {
        guard shrinkToFit else { return }
        ensureState(for: workspaceId).autoFitRequested = true
    }

    func autoFitIfRequested(
        context: NiriInteractionContext, projection: borrowing Span<NiriProjectedColumn>, state: inout ViewportState
    ) {
        assertSanctionedMutation()
        let paused = interactiveResize?.workspaceId == context.workspaceId
            || state.preservesGestureOffset || state.offsetTransition.kind == .deceleration
        var columnCount = 0
        for index in projection.indices where !projection[index].windows.isEmpty { columnCount += 1 }
        guard let request = pendingAutoFit(context: context, columnCount: columnCount, paused: paused) else { return }

        guard columnCount > 0 else { return }
        let projected = Self.admittedFitColumns(projection, count: columnCount)
        let active = projected[projectedActiveColumnIndex(state: state, columns: projected, in: context.workspaceId)]
        guard let focusIndex = projected.firstIndex(where: { $0.column === active.column }),
              let run = autoFitRun(
                  projected,
                  focusIndex: focusIndex,
                  visibleCount: request.visibleCount,
                  context: context,
                  state: state
              ),
              !run.contains(where: { isFullSpan($0.column, context: context) })
        else { return }

        let excess = autoFitExcess(run, usingFittedSpans: !request.basisChanged, context: context)
        let tolerance = 1 / displayScale(in: context.workspaceId)
        let fullRun = run.count == min(request.visibleCount, projected.count)
        if excess > tolerance || (!fullRun && abs(excess) > tolerance) {
            let workspace = ensureState(for: context.workspaceId)
            switch context.orientation {
            case .horizontal: workspace.manualWidthColumnCount = projected.count
            case .vertical: workspace.manualHeightColumnCount = projected.count
            }
            if run.count > 1 {
                shrinkVisibleColumnsToFit(around: active.column, onScreen: run, context: context, state: &state)
            } else {
                alignViewport(toFirstOf: run, context: context, state: &state)
            }
        } else if run.count > 1,
                  fullRun,
                  abs(excess) <= tolerance,
                  effectiveSettings(in: context.workspaceId).centerFocusedColumn != .always
        {
            alignViewport(toFirstOf: run, context: context, state: &state)
        }
    }

    private static func admittedFitColumns(
        _ projection: borrowing Span<NiriProjectedColumn>, count: Int
    ) -> [NiriProjectedColumn] {
        var columns: [NiriProjectedColumn] = []
        columns.reserveCapacity(count)
        for index in projection.indices where !projection[index].windows.isEmpty {
            columns.append(projection[index])
        }
        return columns
    }

    private func pendingAutoFit(
        context: NiriInteractionContext, columnCount: Int, paused: Bool
    ) -> (basisChanged: Bool, visibleCount: Int)? {
        let workspaceId = context.workspaceId
        if states[workspaceId] == nil { _ = ensureState(for: workspaceId) }
        let input = AutoFitInput(
            workspaceId: workspaceId,
            geometry: NiriShrinkToFitGeometry(
                context.workingFrame, gaps: context.gaps, orientation: context.orientation
            ),
            defaultVisibleCount: visibleContainerCount,
            columnCount: columnCount,
            paused: paused
        )
        return Self.takeAutoFitRequest(in: &states, monitors: &monitors, input: input)
    }

    private struct AutoFitInput {
        let workspaceId: WorkspaceDescriptor.ID
        let geometry: NiriShrinkToFitGeometry
        let defaultVisibleCount: Int
        let columnCount: Int
        let paused: Bool
    }

    private static func takeAutoFitRequest(
        in states: inout [WorkspaceDescriptor.ID: NiriWorkspaceState],
        monitors: inout [Monitor.ID: NiriMonitor],
        input: AutoFitInput
    ) -> (basisChanged: Bool, visibleCount: Int)? {
        guard let workspaceIndex = states.index(forKey: input.workspaceId) else { return nil }
        return takeAutoFitRequest(
            workspace: &states.values[workspaceIndex], monitors: &monitors, input: input
        )
    }

    private static func takeAutoFitRequest(
        workspace: inout NiriWorkspaceState,
        monitors: inout [Monitor.ID: NiriMonitor],
        input: AutoFitInput
    ) -> (basisChanged: Bool, visibleCount: Int)? {
        let visibleCount = if let monitorId = workspace.attachedMonitorId,
                              let monitorIndex = monitors.index(forKey: monitorId)
        {
            autoFitVisibleCount(on: &monitors.values[monitorIndex], input: input)
        } else {
            input.defaultVisibleCount
        }
        let basis = NiriAutoFitBasis(
            geometry: input.geometry,
            visibleCount: visibleCount,
            columnCount: input.columnCount
        )
        let basisChanged = workspace.autoFitBasis.map { $0 != basis } ?? false
        if workspace.autoFitBasis != basis {
            workspace.autoFitBasis = basis
            workspace.autoFitRequested = true
        }
        guard workspace.autoFitRequested, !input.paused else { return nil }
        workspace.autoFitRequested = false
        return (basisChanged, visibleCount)
    }

    private static func autoFitVisibleCount(on monitor: inout NiriMonitor, input: AutoFitInput) -> Int {
        guard monitor.containsWorkspace(input.workspaceId) else { return input.defaultVisibleCount }
        return monitor.resolvedSettings?.visibleContainerCount ?? input.defaultVisibleCount
    }

    private func autoFitRun(
        _ projected: [NiriProjectedColumn],
        focusIndex: Int,
        visibleCount: Int,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> [NiriProjectedColumn]? {
        let span = context.orientation == .horizontal ? context.workingFrame.width : context.workingFrame.height
        let tolerance = 1 / displayScale(in: context.workspaceId)
        let minimums = projected.map {
            constrainedProjectedPrimarySpan(
                0, for: $0, workingFrame: context.workingFrame, gap: context.gaps, orientation: context.orientation
            )
        }
        let viewStart = onScreenProjectedColumns(
            in: context.workspaceId,
            state: state,
            geometry: context.sizingGeometry
        )
        .first.flatMap { first in projected.firstIndex { $0.column === first.column } } ?? focusIndex
        for size in stride(from: min(visibleCount, projected.count), through: 1, by: -1) {
            let starts = max(0, focusIndex - size + 1) ... min(focusIndex, projected.count - size)
            let fitting = starts.filter { start in
                minimums[start ..< start + size].reduce(0, +) + CGFloat(size + 1) * context.gaps <= span + tolerance
            }
            if let start = fitting.min(by: { abs($0 - viewStart) < abs($1 - viewStart) }) {
                return Array(projected[start ..< start + size])
            }
        }
        return nil
    }

    private func autoFitExcess(
        _ run: [NiriProjectedColumn],
        usingFittedSpans: Bool,
        context: NiriInteractionContext
    ) -> CGFloat {
        let span = context.orientation == .horizontal ? context.workingFrame.width : context.workingFrame.height
        let used = run.reduce(CGFloat(0)) { total, column in
            let fitted = context.orientation == .horizontal ? column.column.fittedWidth : column.column.fittedHeight
            if usingFittedSpans, let fitted { return total + fitted }
            return total + constrainedProjectedPrimarySpan(
                rawProjectedPrimarySpan(
                    for: column,
                    workingFrame: context.workingFrame,
                    gap: context.gaps,
                    orientation: context.orientation
                ),
                for: column,
                workingFrame: context.workingFrame,
                gap: context.gaps,
                orientation: context.orientation
            )
        }
        return used + CGFloat(run.count + 1) * context.gaps - span
    }

    private func isFullSpan(_ column: NiriContainer, context: NiriInteractionContext) -> Bool {
        context.orientation == .horizontal ? column.isFullWidth : column.isFullHeight
    }
}

struct NiriAutoFitBasis: Equatable {
    let geometry: NiriShrinkToFitGeometry
    let visibleCount: Int
    let columnCount: Int
}

extension NiriLayoutEngine {
    func hasSettledAutoFit(context: NiriInteractionContext, admittedColumns: Int) -> Bool {
        guard shrinkToFit else { return true }
        guard let state = states[context.workspaceId], !state.autoFitRequested else { return false }
        let monitor = state.attachedMonitorId.flatMap { monitors[$0] }
        let count = monitor?.containsWorkspace(context.workspaceId) == true
            ? monitor?.resolvedSettings?.visibleContainerCount ?? visibleContainerCount
            : visibleContainerCount
        let expectedBasis = NiriAutoFitBasis(
            geometry: NiriShrinkToFitGeometry(
                context.workingFrame, gaps: context.gaps, orientation: context.orientation
            ),
            visibleCount: count,
            columnCount: admittedColumns
        )
        return state.autoFitBasis == expectedBasis
    }
}

struct ColumnStretch: Equatable {
    let span: CGFloat
    let keptSideShift: CGFloat
}

private struct StretchedStrip {
    let placed: ClosedRange<CGFloat>
    let start: CGFloat
    let end: CGFloat
    let towardTrailingEdge: Bool

    var lead: CGFloat {
        placed.lowerBound - start
    }

    var rest: CGFloat {
        end - start - (placed.upperBound - placed.lowerBound)
    }

    func keptStart(span: CGFloat) -> CGFloat {
        towardTrailingEdge ? start : placed.upperBound - span - lead
    }

    func reachesWhenPlaced(at target: CGFloat, context: NiriInteractionContext) -> (CGFloat, CGFloat) {
        if towardTrailingEdge {
            return (
                target - (context.primaryOrigin + context.gaps) - lead,
                2 * (target - context.primaryOrigin - lead) - (context.primarySpan - rest)
            )
        }
        return (
            context.primaryEnd - context.gaps - rest + lead - target,
            context.primarySpan - rest - 2 * (target - context.primaryOrigin - lead)
        )
    }
}

extension NiriLayoutEngine {
    func columnScreenSpan(
        _ column: NiriContainer,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> ClosedRange<CGFloat>? {
        liveColumnStrip(context: context, state: state)
            .first { $0.column === column }
            .map { $0.minX ... $0.maxX }
    }

    func columnStretchToScreenEdge(
        _ column: NiriContainer,
        towardTrailingEdge: Bool,
        context: NiriInteractionContext,
        state: ViewportState
    ) -> ColumnStretch? {
        let strip = liveColumnStrip(context: context, state: state)
        guard let placed = strip.first(where: { $0.column === column }),
              let first = strip.first,
              let last = strip.last
        else { return nil }
        let stretched = StretchedStrip(
            placed: placed.minX ... placed.maxX,
            start: first.minX,
            end: last.maxX,
            towardTrailingEdge: towardTrailingEdge
        )
        let lowest = context.primaryOrigin + context.gaps
        let highest = max(lowest, context.primaryEnd - context.gaps)
        let target = towardTrailingEdge ? highest : lowest
        let keptReach = towardTrailingEdge ? target - placed.minX : placed.maxX - target
        let horizontal = context.orientation == .horizontal
        let bounds = horizontal
            ? projectedWidthBounds(for: column, workspaceId: context.workspaceId)
            : projectedHeightBounds(for: column, workspaceId: context.workspaceId)
        let widest = min(context.primarySpan - 2 * context.gaps, bounds.max ?? .infinity)
        let reaches = stretched.reachesWhenPlaced(at: target, context: context)
        let candidates: InlineArray<3, CGFloat> = [keptReach, reaches.0, reaches.1]
        var requested = max(bounds.min, min(candidates[0], widest))
        var distance = abs(farEdge(of: stretched, span: requested, context: context) - target)
        for index in 1 ..< candidates.count {
            let candidate = max(bounds.min, min(candidates[index], widest))
            let candidateDistance = abs(farEdge(of: stretched, span: candidate, context: context) - target)
            if candidateDistance < distance - 0.5 {
                requested = candidate
                distance = candidateDistance
            }
        }
        let span = column.resolvedPrimarySpan(
            .fixed(requested),
            orientation: context.orientation,
            availableSpace: context.primarySpan,
            gaps: context.gaps,
            contentInset: horizontal ? tabContentInset(for: column) : 0
        )
        let settled = settledSpan(of: stretched, span: span, context: context)
        let moved = towardTrailingEdge ? placed.minX - settled.lowerBound : settled.upperBound - placed.maxX
        let overshoot = abs(moved) < 0.5 ? max(0, span - max(requested, keptReach)) : 0
        return ColumnStretch(span: span, keptSideShift: moved + overshoot)
    }

    private func farEdge(of stretched: StretchedStrip, span: CGFloat, context: NiriInteractionContext) -> CGFloat {
        let placed = settledSpan(of: stretched, span: span, context: context)
        return stretched.towardTrailingEdge ? placed.upperBound : placed.lowerBound
    }

    private func settledSpan(
        of stretched: StretchedStrip,
        span: CGFloat,
        context: NiriInteractionContext
    ) -> ClosedRange<CGFloat> {
        let stripSpan = stretched.rest + span
        var start = stretched.keptStart(span: span)
        if centresFittingStrip(in: context.workspaceId),
           let offset = ViewportState.centredStripOffset(
               stripSpan: stripSpan,
               viewSpan: context.primarySpan,
               gap: context.gaps,
               scale: displayScale(in: context.workspaceId)
           )
        {
            start = context.primaryOrigin - offset
        } else if !centresFocusedColumn(in: context.workspaceId),
                  ViewportState
                      .stripEndOffsets(stripSpan: stripSpan, viewSpan: context.primarySpan, gap: context.gaps) != nil
        {
            start = min(max(start, context.primaryEnd - context.gaps - stripSpan), context.primaryOrigin + context.gaps)
        }
        let minX = start + stretched.lead
        return minX ... minX + span
    }

    func stretchColumn(
        _ column: NiriContainer,
        to stretch: ColumnStretch,
        towardTrailingEdge: Bool,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard let before = columnScreenSpan(column, context: context, state: state) else { return }
        beginManualPrimarySpanResize(column, in: context.workspaceId, orientation: context.orientation)
        let horizontal = context.orientation == .horizontal
        let startSpan = horizontal ? column.cachedWidth : column.cachedHeight
        applyPrimarySpanResize(stretch.span, to: column, orientation: context.orientation)

        let landingDrift = columnScreenSpan(column, context: context, state: state).map { after in
            towardTrailingEdge ? after.lowerBound - before.lowerBound : after.upperBound - before.upperBound
        } ?? 0
        let drift = landingDrift + (towardTrailingEdge ? stretch.keptSideShift : -stretch.keptSideShift)

        if horizontal {
            column.cachedWidth = startSpan
            column.animateWidthTo(
                newWidth: stretch.span,
                clock: animationClock,
                config: context.motion.scaled(windowMovementAnimationConfig),
                displayRefreshRate: displayRefreshRate(in: context.workspaceId),
                animated: context.motion.animationsEnabled
            )
        } else {
            column.cachedHeight = startSpan
            column.animateHeightTo(
                newHeight: stretch.span,
                clock: animationClock,
                config: context.motion.scaled(windowMovementAnimationConfig),
                displayRefreshRate: displayRefreshRate(in: context.workspaceId),
                animated: context.motion.animationsEnabled
            )
        }
        if abs(drift) > 0.5 {
            animateViewDrift(drift, context: context, state: &state)
        }
    }

    private func animateViewDrift(_ drift: CGFloat, context: NiriInteractionContext, state: inout ViewportState) {
        state.animateToOffset(
            state.viewOffset + drift,
            motion: context.motion,
            config: windowMovementAnimationConfig,
            scale: displayScale(in: context.workspaceId)
        )
    }

    func centreColumn(
        _ column: NiriContainer,
        on centre: CGFloat,
        animated: Bool,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        let horizontal = context.orientation == .horizontal
        let span = horizontal ? column.settledWidth : column.settledHeight
        let cached = horizontal ? column.cachedWidth : column.cachedHeight
        if horizontal { column.cachedWidth = span } else { column.cachedHeight = span }
        let strip = liveColumnStrip(context: context, state: state)
        if horizontal { column.cachedWidth = cached } else { column.cachedHeight = cached }
        guard let after = strip.first(where: { $0.column === column }) else { return }
        let lowest = context.primaryOrigin + context.gaps
        let highest = max(lowest, max(lowest, context.primaryEnd - context.gaps) - span)
        var drift = after.minX - min(max(centre - span / 2, lowest), highest)
        if let centred = fittingStripDrift(strip, context: context) {
            drift = centred
        } else if !centresFocusedColumn(in: context.workspaceId),
                  let ends = keptStripEndsDrift(strip: strip, context: context)
        {
            drift = min(max(drift, ends.lowest), ends.highest)
        }
        guard abs(drift) > 0.5 else { return }
        if animated {
            animateViewDrift(drift, context: context, state: &state)
        } else {
            state.jumpOffset(to: state.viewOffset + drift)
        }
    }

    func centresFocusedColumn(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        let settings = effectiveSettings(in: workspaceId)
        return settings.centerFocusedColumn == .always
            || (settings.alwaysCenterSingleColumn && columns(in: workspaceId).count == 1)
    }
}

extension NiriLayoutEngine {
    func viewportEdgeRules(in workspaceId: WorkspaceDescriptor.ID) -> ViewportEdgeRules {
        ViewportEdgeRules(
            keepsStripEndsOnScreen: policies.keepsStripEndsOnScreen,
            centersFittingStrip: centresFittingStrip(in: workspaceId)
        )
    }
}

extension NiriLayoutEngine {
    @discardableResult
    func recoverSettledCoverage(
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        guard interactiveResize == nil, interactiveMove == nil else { return false }
        let settings = effectiveSettings(in: context.workspaceId)
        guard settings.centerFocusedColumn != .always else { return false }

        guard singleWindowLayoutContext(
                  in: context.workspaceId,
                  excluding: projectionExclusions(in: context.workspaceId)
              ) == nil,
              let sourceMonitor = monitorForWorkspace(context.workspaceId)
        else {
            return false
        }

        return withProjectedViewport(state: &state, context: context) { containers, projectedState in
            guard !centresWholeStrip(containers, context: context),
                  containers.count > 1,
                  containers.allSatisfy({ $0.effectiveSizingMode == .normal }),
                  let selectedNodeId = projectedState.selectedNodeId,
                  let selectedNode = findNode(by: selectedNodeId, in: context.workspaceId) as? NiriWindow,
                  !isExcludedFromProjection(selectedNode.token, in: context.workspaceId),
                  let selectedContainer = findColumn(containing: selectedNode, in: context.workspaceId),
                  selectedContainer.effectiveSizingMode == .normal,
                  let selectedIndex = containers.firstIndex(where: { $0 === selectedContainer }),
                  let spans = settledCoverageSpans(in: containers, orientation: context.orientation)
            else {
                return false
            }

            let activeIndex = projectedState.activeColumnIndex.clamped(to: 0 ... containers.count - 1)
            let offset = NiriSettledCoverageEvaluator.bestOffset(
                for: .init(
                    containerSpans: spans,
                    selectedIndex: selectedIndex,
                    activeIndex: activeIndex,
                    semanticOffset: projectedState.viewOffset,
                    gap: context.gaps,
                    workingFrame: context.workingFrame,
                    sourceMonitor: HiddenPlacementMonitorContext(sourceMonitor),
                    monitors: monitors.values.map(HiddenPlacementMonitorContext.init),
                    orientation: context.orientation,
                    scale: sourceMonitor.scale
                )
            )
            guard abs(offset - projectedState.viewOffset) > 0.0001 else { return false }

            projectedState.animateToOffset(offset, motion: context.motion, scale: sourceMonitor.scale)
            return true
        } ?? false
    }

    private func settledCoverageSpans(
        in containers: [NiriContainer],
        orientation: Monitor.Orientation
    ) -> [CGFloat]? {
        var spans: [CGFloat] = []
        spans.reserveCapacity(containers.count)
        for container in containers {
            let span: CGFloat = switch orientation {
            case .horizontal: container.settledWidth
            case .vertical: container.settledHeight
            }
            guard span > 0 else { return nil }
            spans.append(span)
        }
        return spans
    }
}

enum FusionDoubleClickZone: Equatable {
    case edge(ResizeEdge)
    case titleBar
}

struct FusionDoubleClickHit {
    let window: NiriWindow
    let zone: FusionDoubleClickZone
}

extension NiriLayoutEngine {
    static let doubleClickEdgeInset: CGFloat = 4
    static let doubleClickEdgeOutset: CGFloat = 6
    static let doubleClickTitleBarDepth: CGFloat = 52

    static func fusionDoubleClickZone(
        at point: CGPoint,
        in frame: CGRect,
        gap: CGFloat,
        bounds: CGRect
    ) -> FusionDoubleClickZone? {
        guard bounds.contains(point) else { return nil }
        let outset = min(doubleClickEdgeOutset, max(0, gap / 2))
        let reach = frame.insetBy(dx: -outset, dy: -outset)
        guard reach.contains(point) else { return nil }

        var edges: ResizeEdge = []
        if point.x < frame.minX + doubleClickEdgeInset { edges.insert(.left) }
        if point.x >= frame.maxX - doubleClickEdgeInset { edges.insert(.right) }
        if point.y < frame.minY + doubleClickEdgeInset { edges.insert(.bottom) }
        if point.y >= frame.maxY - doubleClickEdgeInset { edges.insert(.top) }

        switch edges {
        case []:
            return point.y >= frame.maxY - doubleClickTitleBarDepth ? .titleBar : nil
        case .left,
             .right,
             .top,
             .bottom:
            return .edge(edges)
        default:
            return nil
        }
    }

    func fusionDoubleClickHit(
        at point: CGPoint,
        in workspaceId: WorkspaceDescriptor.ID,
        gap: CGFloat,
        bounds: CGRect
    ) -> FusionDoubleClickHit? {
        for column in projectedColumns(in: workspaceId) {
            for window in column.windows {
                guard isProjectedFocusableWindow(window, in: workspaceId),
                      !window.isFullscreen,
                      let frame = window.renderedFrame ?? window.frame,
                      let zone = Self.fusionDoubleClickZone(at: point, in: frame, gap: gap, bounds: bounds)
                else { continue }
                return FusionDoubleClickHit(window: window, zone: zone)
            }
        }
        return nil
    }
}

extension NiriLayoutEngine {
    func singleWindowScrollRect(
        in workspaceId: WorkspaceDescriptor.ID,
        workingFrame: CGRect,
        gaps: LayoutGaps
    ) -> CGRect? {
        guard effectiveSettings(in: workspaceId).edgeOverscroll != .disabled,
              let single = singleWindowLayoutContext(in: workspaceId)
        else { return nil }
        // The stored frame is the rendered rect, placed in layout-area frames
        // that can differ from the interaction working frame (edgeGaps off).
        return single.container.frame ?? resolvedSingleWindowRect(
            for: single, in: workingFrame, scale: displayScale(in: workspaceId),
            gaps: gaps, orientation: monitorForWorkspace(workspaceId)?.orientation ?? .horizontal
        )
    }

    func singleWindowGestureOrigin(context: NiriInteractionContext) -> CGFloat {
        guard let rect = singleWindowScrollRect(
            in: context.workspaceId, workingFrame: context.workingFrame, gaps: LayoutGaps(
                horizontal: context.gaps,
                vertical: context.gaps
            )
        ) else { return 0 }
        return context.orientation == .horizontal
            ? context.workingFrame.minX - rect.minX
            : context.workingFrame.minY - rect.minY
    }

    @discardableResult
    func correctSingleWindowGestureOffset(
        context: NiriInteractionContext,
        state: inout ViewportState,
        workingArea: WorkingAreaContext
    ) -> Bool {
        guard state.preservesGestureOffset,
              let single = singleWindowLayoutContext(in: context.workspaceId)
        else { return false }
        let rect = resolvedSingleWindowRect(
            for: single,
            in: workingArea.singleWindowFrame,
            fullscreenLayoutFrame: workingArea.fullscreenLayoutFrame,
            scale: workingArea.scale,
            gaps: LayoutGaps(horizontal: context.gaps, vertical: context.gaps),
            orientation: context.orientation
        )
        let span = context.orientation == .horizontal ? rect.width : rect.height
        let viewportSpan = context.orientation == .horizontal
            ? context.workingFrame.width : context.workingFrame.height
        let originOffset = context.orientation == .horizontal
            ? context.workingFrame.minX - rect.minX : context.workingFrame.minY - rect.minY
        guard let bounds = effectiveSettings(in: context.workspaceId).edgeOverscroll.bounds(
            firstSpan: span, lastSpan: span, totalSpan: span, viewportSpan: viewportSpan, gap: context.gaps
        ) else { return false }
        let viewStart = state.viewOffset + originOffset
        let bounded = viewStart.clamped(to: bounds)
        guard abs(bounded - viewStart) > 0.5 else { return false }
        state.animateToOffset(bounded - originOffset, motion: context.motion)
        return true
    }

    private func centeredSingleWindowRect(
        in workingFrame: CGRect,
        size: CGSize,
        scale: CGFloat
    ) -> CGRect {
        CGRect(
            x: workingFrame.minX + (workingFrame.width - size.width) / 2,
            y: workingFrame.minY + (workingFrame.height - size.height) / 2,
            width: size.width,
            height: size.height
        ).roundedToPhysicalPixels(scale: scale)
    }

    private func rectExpandedToMinimum(_ rect: CGRect, minSize: CGSize) -> CGRect {
        var expanded = rect
        if expanded.width < minSize.width {
            expanded.origin.x -= (minSize.width - expanded.width) / 2
            expanded.size.width = minSize.width
        }
        if expanded.height < minSize.height {
            expanded.origin.y -= (minSize.height - expanded.height) / 2
            expanded.size.height = minSize.height
        }
        return expanded
    }

    func resolvedSingleWindowRect(
        for context: SingleWindowLayoutContext,
        in workingFrame: CGRect,
        fullscreenLayoutFrame: CGRect? = nil,
        scale: CGFloat,
        gaps: LayoutGaps,
        orientation: Monitor.Orientation
    ) -> CGRect {
        let minSize = context.window.constraints.normalized().minSize
        let hasManualPrimaryOverride = switch orientation {
        case .horizontal:
            context.container.hasManualSingleWindowWidthOverride
        case .vertical:
            context.container.hasManualSingleWindowHeightOverride
        }
        let hasManualSecondaryOverride = orientation == .vertical && context.window.windowWidth != .default
        guard hasManualPrimaryOverride || hasManualSecondaryOverride else {
            let baseFrame = context.fit.usesFullscreenLayoutFrame
                ? fullscreenLayoutFrame ?? workingFrame
                : workingFrame
            return rectExpandedToMinimum(context.fit.frame(in: baseFrame), minSize: minSize)
                .roundedToPhysicalPixels(scale: scale)
        }

        let boundedSize: CGSize
        switch orientation {
        case .horizontal:
            boundedSize = context.container.resolvedHorizontalSize(in: workingFrame, primaryGap: gaps.horizontal)
        case .vertical:
            let windowWidth = resolvedSingleWindowWidth(
                for: context,
                in: workingFrame,
                hasManualSecondaryOverride: hasManualSecondaryOverride,
                secondaryGap: gaps.horizontal
            )
            if context.container.cachedHeight <= 0 {
                context.container.resolveAndCacheHeight(
                    workingAreaHeight: workingFrame.height,
                    gaps: gaps.vertical
                )
            }
            let tabOffset: CGFloat = 0
            let containerWidth = hasManualSecondaryOverride
                ? context.window.constraints.clampWidth(windowWidth) + tabOffset
                : windowWidth
            boundedSize = CGSize(
                width: min(workingFrame.width, max(0, containerWidth)),
                height: min(workingFrame.height, max(0, context.container.cachedHeight))
            )
        }
        return rectExpandedToMinimum(
            centeredSingleWindowRect(in: workingFrame, size: boundedSize, scale: scale),
            minSize: minSize
        ).roundedToPhysicalPixels(scale: scale)
    }

    private func resolvedSingleWindowWidth(
        for context: SingleWindowLayoutContext,
        in workingFrame: CGRect,
        hasManualSecondaryOverride: Bool,
        secondaryGap: CGFloat
    ) -> CGFloat {
        let windowWidth: CGFloat
        if hasManualSecondaryOverride {
            windowWidth = switch context.window.windowWidth {
            case let .fixed(width):
                width
            case let .preset(index):
                resolvePresetSpan(
                    presetWindowSecondarySpans,
                    index: index,
                    availableSpace: workingFrame.width,
                    gap: secondaryGap
                ) ?? workingFrame.width
            case .auto:
                context.window.resolvedWidth ?? context.window.frame?.width ?? workingFrame.width
            }
        } else {
            windowWidth = workingFrame.width
        }
        return windowWidth
    }
}

extension NiriLayoutEngine.SingleWindowLayoutContext {
    func layoutPlacement(
        for canonicalRect: CGRect,
        workspaceOffset: CGFloat,
        scale: CGFloat,
        time: TimeInterval,
        orientation: Monitor.Orientation,
        viewportOffset: CGFloat = 0
    ) -> NiriContainerPlacement {
        let renderOffset = container.renderOffset(at: time)
        let renderedRect = canonicalRect
            .offsetBy(
                dx: workspaceOffset + renderOffset.x - (orientation == .horizontal ? viewportOffset : 0),
                dy: renderOffset.y - (orientation == .vertical ? viewportOffset : 0)
            )
            .roundedToPhysicalPixels(scale: scale)
        let tabOffset: CGFloat = 0
        let secondarySpanOverride: CGFloat? = if orientation == .vertical,
                                                 window.windowWidth != .default
        {
            max(0, canonicalRect.width - tabOffset)
        } else {
            nil
        }

        return NiriContainerPlacement(
            canonicalRect: canonicalRect,
            renderedRect: renderedRect,
            secondarySpanOverride: secondarySpanOverride
        )
    }
}
