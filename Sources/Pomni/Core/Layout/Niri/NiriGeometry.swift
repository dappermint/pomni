// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

struct NiriLayoutGeometry {
    private enum Area {
        case working(WorkingAreaContext)
        case monitor(workingFrame: CGRect, viewFrame: CGRect?, scale: CGFloat)
    }

    private let area: Area
    let gaps: LayoutGaps
    let orientation: Monitor.Orientation

    init(workingArea: WorkingAreaContext, gaps: LayoutGaps, orientation: Monitor.Orientation) {
        area = .working(workingArea)
        self.gaps = gaps
        self.orientation = orientation
    }

    init(
        monitorFrame: CGRect,
        screenFrame: CGRect?,
        scale: CGFloat,
        gaps: LayoutGaps,
        orientation: Monitor.Orientation
    ) {
        area = .monitor(workingFrame: monitorFrame, viewFrame: screenFrame, scale: scale)
        self.gaps = gaps
        self.orientation = orientation
    }

    func resolveWorkingArea() -> WorkingAreaContext {
        switch area {
        case let .working(workingArea):
            workingArea
        case let .monitor(workingFrame, viewFrame, scale):
            WorkingAreaContext(
                workingFrame: workingFrame,
                viewFrame: viewFrame ?? workingFrame,
                scale: scale
            )
        }
    }

    func axisGaps() -> (primary: CGFloat, secondary: CGFloat) {
        switch orientation {
        case .horizontal: (gaps.horizontal, gaps.vertical)
        case .vertical: (gaps.vertical, gaps.horizontal)
        }
    }
}

struct NiriPreparedLayoutColumn {
    let span: CGFloat
    let renderOffset: CGPoint
    let position: CGFloat
}

struct NiriColumnVisibility {
    let canonicalRect: CGRect
    let visibleRect: CGRect
    let state: ContainerVisibilityState
    let isEdgeHidden: Bool
}

struct NiriLayoutViewport {
    static let minimumNativeBottomVisibility: CGFloat = 32

    private let area: WorkingAreaContext
    private let orientation: Monitor.Orientation
    private let workspaceOffset: CGFloat
    private let settledViewPosition: CGFloat?
    private let revealMargin: CGFloat

    init(
        area: WorkingAreaContext,
        orientation: Monitor.Orientation,
        workspaceOffset: CGFloat,
        settledViewPosition: CGFloat? = nil,
        revealMargin: CGFloat
    ) {
        self.area = area
        self.orientation = orientation
        self.workspaceOffset = workspaceOffset
        self.settledViewPosition = settledViewPosition
        self.revealMargin = revealMargin
    }

    func columnVisibility(
        for column: NiriPreparedLayoutColumn,
        at selection: (index: Int, isActive: Bool),
        viewPosition viewPos: CGFloat,
        hiddenPlacementMonitor: HiddenPlacementMonitorContext?,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext]
    ) -> NiriColumnVisibility {
        let canonicalContainerRect = area.canonicalContainerRect(
            position: column.position, span: column.span, orientation: orientation
        )
        let visibilityRect = area.visibleRenderedContainerRect(
            canonicalRect: canonicalContainerRect,
            viewPosition: viewPos,
            workspaceOffset: workspaceOffset,
            renderOffset: column.renderOffset,
            orientation: orientation
        )
        let sampled = sampledContainerVisibilityState(
            rects: (visibilityRect, canonicalContainerRect), renderOffset: column.renderOffset,
            fallback: selection.index == 0 ? .minimum : .maximum,
            hiddenPlacementMonitor: hiddenPlacementMonitor, hiddenPlacementMonitors: hiddenPlacementMonitors
        )
        let visibilityState: ContainerVisibilityState
        switch sampled {
        case .visible:
            if let edge = nativeOverflowEdge(
                visibilityRect, monitor: hiddenPlacementMonitor, monitors: hiddenPlacementMonitors
            ) {
                visibilityState = .hidden(edge)
            } else {
                visibilityState = .visible
            }
        case .hidden:
            visibilityState = sampled
        }
        return NiriColumnVisibility(
            canonicalRect: canonicalContainerRect, visibleRect: visibilityRect,
            state: visibilityState, isEdgeHidden: false
        )
    }

    private func nativeOverflowEdge(
        _ rect: CGRect, monitor: HiddenPlacementMonitorContext?, monitors: [HiddenPlacementMonitorContext]
    ) -> AxisHideEdge? {
        let clamped = NiriMonitorPlaneGeometry.clampedFrame(
            rect, screenClampRect: area.viewFrame, orientation: orientation
        )
        return NiriMonitorPlaneGeometry.overflowEdgeIntersectingNeighboringMonitor(
            clamped, viewportFrame: area.workingFrame, orientation: orientation,
            hiddenPlacementMonitor: monitor, hiddenPlacementMonitors: monitors
        )
    }

    private func sampledContainerVisibilityState(
        rects: (visible: CGRect, canonical: CGRect), renderOffset: CGPoint,
        fallback: AxisHideEdge,
        hiddenPlacementMonitor: HiddenPlacementMonitorContext?,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext]
    ) -> ContainerVisibilityState {
        func visibility(_ rect: CGRect) -> ContainerVisibilityState {
            containerVisibilityState(
                for: rect, fallback: fallback, hiddenPlacementMonitor: hiddenPlacementMonitor,
                hiddenPlacementMonitors: hiddenPlacementMonitors
            )
        }
        let current = visibility(rects.visible)
        guard case .hidden = current, let settledViewPosition else { return current }
        return visibility(area.visibleRenderedContainerRect(
            canonicalRect: rects.canonical, viewPosition: settledViewPosition,
            workspaceOffset: workspaceOffset, renderOffset: renderOffset, orientation: orientation
        ))
    }

    private func containerVisibilityState(
        for renderedRect: CGRect,
        fallback: AxisHideEdge,
        hiddenPlacementMonitor: HiddenPlacementMonitorContext?,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext]
    ) -> ContainerVisibilityState {
        let defaultHideEdge = area.hiddenEdge(
            for: renderedRect,
            fallback: fallback,
            orientation: orientation
        )
        let revealViewport = switch orientation {
        case .horizontal: area.workingFrame.insetBy(dx: -revealMargin, dy: 0)
        case .vertical: area.workingFrame.insetBy(dx: 0, dy: -revealMargin)
        }
        guard containerIntersectsViewport(
            renderedRect,
            viewportFrame: revealViewport
        ) else {
            return .hidden(defaultHideEdge)
        }
        if let overflowEdge = NiriMonitorPlaneGeometry.overflowEdgeIntersectingNeighboringMonitor(
            renderedRect,
            viewportFrame: area.workingFrame,
            orientation: orientation,
            hiddenPlacementMonitor: hiddenPlacementMonitor,
            hiddenPlacementMonitors: hiddenPlacementMonitors
        ) {
            return .hidden(overflowEdge)
        }
        return .visible
    }

    private func containerIntersectsViewport(
        _ containerRect: CGRect,
        viewportFrame: CGRect
    ) -> Bool {
        switch orientation {
        case .horizontal:
            containerRect.maxX > viewportFrame.minX && containerRect.minX < viewportFrame.maxX
        case .vertical:
            containerRect.maxY > viewportFrame.minY && containerRect.minY < viewportFrame.maxY
        }
    }
}

struct NiriLayoutFrames {
    let scale: CGFloat
    let viewFrame: CGRect
    let orientation: Monitor.Orientation
    let canonicalMaximizedRect: CGRect
    let renderedMaximizedRect: CGRect
    let canonicalFullscreenRect: CGRect
    let renderedFullscreenRect: CGRect

    init(area: WorkingAreaContext, workspaceOffset: CGFloat, orientation: Monitor.Orientation) {
        scale = area.scale
        canonicalMaximizedRect = area.fullscreenLayoutFrame.roundedToPhysicalPixels(scale: area.scale)
        renderedMaximizedRect = canonicalMaximizedRect
            .offsetBy(dx: workspaceOffset, dy: 0)
            .roundedToPhysicalPixels(scale: area.scale)
        canonicalFullscreenRect = area.fullscreenLayoutFrame.roundedToPhysicalPixels(scale: area.scale)
        renderedFullscreenRect = canonicalFullscreenRect
            .offsetBy(dx: workspaceOffset, dy: 0)
            .roundedToPhysicalPixels(scale: area.scale)
        viewFrame = area.viewFrame
        self.orientation = orientation
    }
}

struct NiriContainerLayoutFrames {
    let canonicalRect: CGRect
    let renderedRect: CGRect
    let contentRect: CGRect
    let viewFrame: CGRect
    let scale: CGFloat
    let orientation: Monitor.Orientation

    init(
        canonicalRect: CGRect,
        renderedRect: CGRect,
        tabOffset: CGFloat,
        layoutFrames: NiriLayoutFrames
    ) {
        self.canonicalRect = canonicalRect
        self.renderedRect = renderedRect
        contentRect = CGRect(
            x: canonicalRect.origin.x + tabOffset,
            y: canonicalRect.origin.y,
            width: max(0, canonicalRect.width - tabOffset),
            height: canonicalRect.height
        )
        viewFrame = layoutFrames.viewFrame
        scale = layoutFrames.scale
        orientation = layoutFrames.orientation
    }

    func secondaryAxis(gap: CGFloat, isTabbed: Bool) -> NiriAxisLayout {
        NiriAxisLayout(availableSpace: secondarySpan(), gap: gap, isTabbed: isTabbed, orientation: orientation)
    }

    func secondarySpan() -> CGFloat {
        switch orientation {
        case .horizontal: contentRect.height
        case .vertical: contentRect.width
        }
    }

    func secondaryStart(gap: CGFloat) -> CGFloat {
        var pos: CGFloat = switch orientation {
        case .horizontal: contentRect.origin.y
        case .vertical: contentRect.origin.x
        }
        pos += gap
        return pos
    }

    func windowLayout(
        for sizingMode: SizingMode,
        position pos: CGFloat,
        span: CGFloat,
        layoutFrames: NiriLayoutFrames
    ) -> NiriWindowLayout {
        let frame: CGRect
        let renderedBaseFrame: CGRect
        let resolvedSpan: CGFloat
        switch sizingMode {
        case .fullscreen:
            frame = layoutFrames.canonicalFullscreenRect.roundedToPhysicalPixels(scale: layoutFrames.scale)
            renderedBaseFrame = layoutFrames.renderedFullscreenRect
            resolvedSpan = switch orientation {
            case .horizontal: frame.height
            case .vertical: frame.width
            }
        case .maximized:
            frame = layoutFrames.canonicalMaximizedRect.roundedToPhysicalPixels(scale: layoutFrames.scale)
            renderedBaseFrame = layoutFrames.renderedMaximizedRect
            resolvedSpan = switch orientation {
            case .horizontal: frame.height
            case .vertical: frame.width
            }
        case .normal:
            switch orientation {
            case .horizontal:
                frame = CGRect(
                    x: contentRect.origin.x,
                    y: pos,
                    width: contentRect.width,
                    height: span
                ).roundedToPhysicalPixels(scale: layoutFrames.scale)
            case .vertical:
                frame = CGRect(
                    x: pos,
                    y: contentRect.origin.y,
                    width: span,
                    height: contentRect.height
                ).roundedToPhysicalPixels(scale: layoutFrames.scale)
            }
            renderedBaseFrame = frame.offsetBy(
                dx: renderedRect.origin.x - canonicalRect.origin.x,
                dy: renderedRect.origin.y - canonicalRect.origin.y
            )
            .roundedToPhysicalPixels(scale: layoutFrames.scale)
            resolvedSpan = span
        }
        return NiriWindowLayout(frame: frame, renderedBaseFrame: renderedBaseFrame, resolvedSpan: resolvedSpan)
    }
}

struct NiriAxisLayout {
    let availableSpace: CGFloat
    let gap: CGFloat
    let isTabbed: Bool
    let orientation: Monitor.Orientation
}

struct NiriWindowLayout {
    let frame: CGRect
    let renderedBaseFrame: CGRect
    let resolvedSpan: CGFloat
}

struct NiriProjectedViewportAnchor {
    let columnId: NodeId
    let projectedIndex: Int
    let primaryPosition: CGFloat
}

struct NiriProjectedColumnGeometry {
    let projectedColumn: NiriProjectedColumn
    let primaryPosition: CGFloat
}

struct NiriProjectedGeometrySnapshot {
    let columns: [NiriProjectedColumnGeometry]

    func column(containing column: NiriContainer) -> NiriProjectedColumnGeometry? {
        columns.first { $0.projectedColumn.column === column }
    }
}

extension NiriLayoutEngine {
    func projectedGeometrySnapshot(
        in workspaceId: WorkspaceDescriptor.ID,
        workingFrame: CGRect,
        gaps: CGFloat,
        orientation: Monitor.Orientation
    ) -> NiriProjectedGeometrySnapshot {
        let projectedColumns = projectedColumns(in: workspaceId)
        var primaryPosition: CGFloat = 0
        var geometry: [NiriProjectedColumnGeometry] = []
        geometry.reserveCapacity(projectedColumns.count)

        for projectedColumn in projectedColumns {
            geometry.append(NiriProjectedColumnGeometry(
                projectedColumn: projectedColumn,
                primaryPosition: primaryPosition
            ))
            primaryPosition += projectedPrimarySpan(
                for: projectedColumn,
                workingFrame: workingFrame,
                gap: gaps,
                orientation: orientation
            ) + gaps
        }

        return NiriProjectedGeometrySnapshot(columns: geometry)
    }

    func projectedViewportAnchor(
        state: ViewportState,
        geometry: NiriProjectedGeometrySnapshot,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriProjectedViewportAnchor? {
        let projectedColumns = geometry.columns.map(\.projectedColumn)
        guard !projectedColumns.isEmpty else { return nil }
        let index = projectedActiveColumnIndex(
            state: state,
            columns: projectedColumns,
            in: workspaceId
        )
        guard geometry.columns.indices.contains(index) else { return nil }
        let column = geometry.columns[index]
        return NiriProjectedViewportAnchor(
            columnId: column.projectedColumn.column.id,
            projectedIndex: index,
            primaryPosition: column.primaryPosition
        )
    }

    func projectedSecondaryOffsets(
        for windows: [NiriWindow],
        effectiveTabbed: Bool,
        gaps: CGFloat,
        orientation: Monitor.Orientation
    ) -> [CGFloat] {
        guard !windows.isEmpty else { return [] }
        if effectiveTabbed {
            return Array(repeating: gaps, count: windows.count)
        }

        var offsets: [CGFloat] = []
        offsets.reserveCapacity(windows.count)
        var position = gaps
        for window in windows {
            offsets.append(position)
            let span = switch orientation {
            case .horizontal: window.resolvedHeight ?? window.frame?.height ?? 0
            case .vertical: window.resolvedWidth ?? window.frame?.width ?? 0
            }
            position += span + gaps
        }
        return offsets
    }

    func projectedTilesOrigin(
        displayMode: ColumnDisplay,
        visibleWindowCount: Int
    ) -> CGPoint {
        let xOffset = displayMode == .tabbed && visibleWindowCount > 1
            ? renderStyle.tabIndicatorWidth
            : 0
        return CGPoint(x: xOffset, y: 0)
    }
}

extension NiriMonitorPlaneGeometry {
    static func crossAxisClipped(
        _ rect: CGRect,
        to displayFrame: CGRect,
        orientation: Monitor.Orientation
    ) -> CGRect? {
        var clipped = rect
        switch orientation {
        case .horizontal:
            clipped.origin.y = max(rect.minY, displayFrame.minY)
            clipped.size.height = min(rect.maxY, displayFrame.maxY) - clipped.minY
            return clipped.size.height > 0 ? clipped : nil
        case .vertical:
            clipped.origin.x = max(rect.minX, displayFrame.minX)
            clipped.size.width = min(rect.maxX, displayFrame.maxX) - clipped.minX
            return clipped.size.width > 0 ? clipped : nil
        }
    }
}

enum ContainerVisibilityState {
    case visible
    case hidden(AxisHideEdge)
}

extension WorkingAreaContext {
    func settledRenderedContainerRect(
        _ rect: CGRect,
        contentFrame: CGRect,
        orientation: Monitor.Orientation
    ) -> CGRect {
        var frame = rect
        switch orientation {
        case .horizontal:
            if frame.maxX <= contentFrame.minX {
                frame.origin.x += viewFrame.minX - frame.maxX
            } else if frame.minX >= contentFrame.maxX {
                frame.origin.x += viewFrame.maxX - frame.minX
            } else {
                return frame
            }
        case .vertical:
            if frame.maxY <= contentFrame.minY {
                frame.origin.y += viewFrame.minY - frame.maxY
            } else if frame.minY >= contentFrame.maxY {
                frame.origin.y += viewFrame.maxY - frame.minY
            } else {
                return frame
            }
        }
        return NiriMonitorPlaneGeometry.clampedFrame(
            frame,
            screenClampRect: viewFrame,
            orientation: orientation
        )
    }

    func canonicalContainerRect(
        position: CGFloat,
        span: CGFloat,
        orientation: Monitor.Orientation
    ) -> CGRect {
        let start = roundedStripPosition(position)
        let end = roundedStripPosition(position + span)
        return switch orientation {
        case .horizontal:
            CGRect(
                x: roundedStripPosition(workingFrame.origin.x) + start,
                y: workingFrame.origin.y.roundedToPhysicalPixel(scale: scale),
                width: end - start,
                height: workingFrame.height.roundedToPhysicalPixel(scale: scale)
            )
        case .vertical:
            CGRect(
                x: workingFrame.origin.x.roundedToPhysicalPixel(scale: scale),
                y: roundedStripPosition(workingFrame.origin.y) + start,
                width: workingFrame.width.roundedToPhysicalPixel(scale: scale),
                height: end - start
            )
        }
    }

    private func roundedStripPosition(_ position: CGFloat) -> CGFloat {
        floor(position * scale + 0.5) / scale
    }

    func visibleRenderedContainerRect(
        canonicalRect: CGRect,
        viewPosition: CGFloat,
        workspaceOffset: CGFloat,
        renderOffset: CGPoint,
        orientation: Monitor.Orientation
    ) -> CGRect {
        let translation: CGPoint = switch orientation {
        case .horizontal:
            CGPoint(
                x: -roundedStripPosition(viewPosition - workspaceOffset - renderOffset.x),
                y: renderOffset.y
            )
        case .vertical:
            CGPoint(
                x: workspaceOffset + renderOffset.x,
                y: -roundedStripPosition(viewPosition - renderOffset.y)
            )
        }
        return canonicalRect.offsetBy(dx: translation.x, dy: translation.y)
            .roundedToPhysicalPixels(scale: scale)
    }

    func hiddenEdge(
        for renderedRect: CGRect,
        fallback: AxisHideEdge,
        orientation: Monitor.Orientation
    ) -> AxisHideEdge {
        switch orientation {
        case .horizontal:
            let leftOverflow = workingFrame.minX - renderedRect.minX
            let rightOverflow = renderedRect.maxX - workingFrame.maxX
            if leftOverflow > rightOverflow, leftOverflow > 0 {
                return .minimum
            }
            if rightOverflow > leftOverflow, rightOverflow > 0 {
                return .maximum
            }
        case .vertical:
            let topOverflow = workingFrame.minY - renderedRect.minY
            let bottomOverflow = renderedRect.maxY - workingFrame.maxY
            if topOverflow > bottomOverflow, topOverflow > 0 {
                return .minimum
            }
            if bottomOverflow > topOverflow, bottomOverflow > 0 {
                return .maximum
            }
        }
        return fallback
    }

    func hiddenRenderedContainerRect(
        canonicalRect: CGRect,
        edge: AxisHideEdge,
        orientation: Monitor.Orientation,
        hiddenPlacementMonitor: HiddenPlacementMonitorContext?,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext]
    ) -> CGRect {
        if let hiddenPlacementMonitor {
            let orthogonalOrigin: CGFloat = switch orientation {
            case .horizontal: canonicalRect.minY
            case .vertical: canonicalRect.minX
            }
            return HiddenWindowPlacementResolver(
                monitor: hiddenPlacementMonitor,
                monitors: hiddenPlacementMonitors
            ).placement(
                for: canonicalRect.size,
                requestedEdge: edge,
                orthogonalOrigin: orthogonalOrigin,
                baseReveal: 1.0,
                orientation: orientation
            )
            .frame(for: canonicalRect.size)
            .roundedToPhysicalPixels(scale: scale)
        }

        switch orientation {
        case .horizontal:
            return hiddenColumnRect(
                canonicalRect,
                edge: edge,
                edgeFrame: viewFrame,
                scale: scale
            ).roundedToPhysicalPixels(scale: scale)
        case .vertical:
            return hiddenRowRect(
                canonicalRect,
                edge: edge,
                edgeFrame: viewFrame,
                scale: scale
            ).roundedToPhysicalPixels(scale: scale)
        }
    }

    private func hiddenRowRect(
        _ rect: CGRect,
        edge: AxisHideEdge,
        edgeFrame: CGRect,
        scale: CGFloat
    ) -> CGRect {
        let edgeReveal = 1.0 / max(1.0, scale)
        let y: CGFloat
        switch edge {
        case .minimum:
            y = edgeFrame.minY - rect.height + edgeReveal
        case .maximum:
            y = edgeFrame.maxY - edgeReveal
        }
        let origin = CGPoint(x: rect.minX, y: y)
        return CGRect(origin: origin, size: CGSize(width: rect.width, height: rect.height))
    }

    private func hiddenColumnRect(
        _ rect: CGRect,
        edge: AxisHideEdge,
        edgeFrame: CGRect,
        scale: CGFloat
    ) -> CGRect {
        let edgeReveal = 1.0 / max(1.0, scale)
        let x: CGFloat
        switch edge {
        case .minimum:
            x = edgeFrame.minX - rect.width + edgeReveal
        case .maximum:
            x = edgeFrame.maxX - edgeReveal
        }
        let origin = CGPoint(x: x, y: rect.minY)
        return CGRect(origin: origin, size: CGSize(width: rect.width, height: rect.height))
    }
}

struct NiriViewportGeometry {
    let gap: CGFloat
    let viewportSpan: CGFloat
    let orientation: Monitor.Orientation
    let workingArea: CGRect?
    let viewFrame: CGRect?
    let scale: CGFloat
    let edgeOverscroll: NiriEdgeOverscroll

    init(
        gap: CGFloat,
        viewportSpan: CGFloat,
        orientation: Monitor.Orientation,
        workingArea: CGRect? = nil,
        viewFrame: CGRect? = nil,
        scale: CGFloat = 2.0,
        edgeOverscroll: NiriEdgeOverscroll = .disabled
    ) {
        self.gap = gap
        self.viewportSpan = viewportSpan
        self.orientation = orientation
        self.workingArea = workingArea
        self.viewFrame = viewFrame
        self.scale = scale
        self.edgeOverscroll = edgeOverscroll
    }

    func overscrollBounds(columns: [NiriContainer]) -> ClosedRange<CGFloat>? {
        overscrollBounds(columns: columns, using: orientation.renderedSpanKeyPath)
    }

    func overscrollBounds(
        columns: [NiriContainer], using span: KeyPath<NiriContainer, CGFloat>
    ) -> ClosedRange<CGFloat>? {
        guard let first = columns.first, let last = columns.last else { return nil }
        let total = columns.reduce(CGFloat.zero) { $0 + $1[keyPath: span] } + CGFloat(columns.count - 1) * gap
        return edgeOverscroll.bounds(
            firstSpan: first[keyPath: span], lastSpan: last[keyPath: span], totalSpan: total,
            viewportSpan: viewportSpan, gap: gap
        )
    }
}

struct NiriViewportVisibility {
    let index: Int
    let count: Int
    let position: CGFloat
    let fromIndex: Int?
    let viewStart: CGFloat
    let centerMode: CenterFocusedColumn
    let edges: ViewportEdgeRules
}

extension NiriViewportGeometry {
    @inline(__always)
    func visibleOffset(
        _ request: NiriViewportVisibility,
        mode: @autoclosure () -> SizingMode,
        positionAt: (Int) -> CGFloat,
        spanAt: (Int) -> CGFloat
    ) -> CGFloat {
        if request.edges.centersFittingStrip, let start = ViewportState.centredStripOffset(
            stripSpan: stripSpan(count: request.count, spanAt: spanAt), viewSpan: viewportSpan, gap: gap, scale: scale
        ) {
            return start - request.position
        }
        let target = ViewportColumnTarget(
            index: request.index, position: request.position, span: spanAt(request.index), mode: mode(),
            columnCount: request.count
        )
        let areas = ViewportFittingAreas(geometry: self)
        let shouldCenter = switch request.centerMode {
        case .always: true
        case .never: false
        case .onOverflow: shouldCenterAdjacentPair(
                target, fromIndex: request.fromIndex, workingSpan: areas.span(of: areas.working),
                positionAt: positionAt, spanAt: spanAt
            )
        }
        var offset = shouldCenter
            ? areas.alignedOffset(.center, currentViewStart: request.viewStart, target: target, gap: gap)
            : areas.fitOffset(currentViewStart: request.viewStart, target: target, gap: gap)
        guard target.mode == .normal else { return offset }
        if request.edges.keepsStripEndsOnScreen, request.centerMode != .always,
           let range = ViewportState.stripEndOffsets(
               stripSpan: stripSpan(count: request.count, spanAt: spanAt),
               viewSpan: viewportSpan,
               gap: gap
           )
        {
            offset = (request.position + offset).clamped(to: range) - request.position
        }
        return offset
    }

    @inline(__always)
    func stripSpan(count: Int, spanAt: (Int) -> CGFloat) -> CGFloat {
        var span: CGFloat = 0
        for index in 0 ..< count {
            span += spanAt(index)
        }
        return span + CGFloat(max(count - 1, 0)) * gap
    }

    @inline(__always)
    private func shouldCenterAdjacentPair(
        _ target: ViewportColumnTarget, fromIndex: Int?, workingSpan: CGFloat,
        positionAt: (Int) -> CGFloat, spanAt: (Int) -> CGFloat
    ) -> Bool {
        guard let fromIndex, fromIndex != target.index, (0 ..< target.columnCount).contains(fromIndex)
        else { return false }
        let sourceIndex = fromIndex > target.index ? target.index + 1 : target.index - 1
        let sourcePosition = positionAt(sourceIndex)
        let sourceSpan = spanAt(sourceIndex)
        let pairSpan = if sourcePosition < target.position {
            target.position - sourcePosition + target.span
        } else {
            sourcePosition - target.position + sourceSpan
        }
        return (pairSpan + gap * 2).roundedToPhysicalPixel(scale: scale)
            > workingSpan.roundedToPhysicalPixel(scale: scale)
    }
}

struct NiriViewportSettle {
    let activePosition: CGFloat
    let viewStart: CGFloat
    let viewportSpan: CGFloat
    let gap: CGFloat
    let centerMode: CenterFocusedColumn
    let keepsStripEndsOnScreen: Bool
    let preservesCenteredView: Bool

    @inline(__always)
    func correction(
        overscrollBounds: ClosedRange<CGFloat>?,
        centersStrip: @autoclosure () -> Bool,
        stripSpan: () -> CGFloat,
        adjacentPairOverflows: () -> Bool,
        visibleOffset: (_ proposedStart: CGFloat, _ mode: CenterFocusedColumn, _ usesEdges: Bool) -> CGFloat
    ) -> CGFloat? {
        if let overscrollBounds {
            let bounded = viewStart.clamped(to: overscrollBounds)
            return abs(bounded - viewStart) > 0.5 ? bounded - activePosition : nil
        }
        if centerMode == .always || centersStrip() {
            return changedOffset(visibleOffset(viewStart, centerMode, true))
        }

        let contentEdge = stripSpan() - viewportSpan + gap
        let clampedStart = viewStart.clamped(to: min(-gap, contentEdge) ... max(-gap, contentEdge))
        guard abs(clampedStart - viewStart) > 0.5 else { return nil }
        if !keepsStripEndsOnScreen, preservesCenteredView || (centerMode == .onOverflow && adjacentPairOverflows()),
           abs(activePosition + visibleOffset(viewStart, .always, false) - viewStart) <= 0.5
        {
            return nil
        }
        return changedOffset(visibleOffset(clampedStart, .never, false))
    }

    private func changedOffset(_ offset: CGFloat) -> CGFloat? {
        abs(activePosition + offset - viewStart) > 0.5 ? offset : nil
    }
}

extension ViewportState {
    static func visibilityCorrection(from offset: CGFloat, to target: CGFloat, scale: CGFloat) -> CGFloat? {
        abs(target - offset) <= 1 / max(scale, 1) ? nil : target
    }
}

extension NiriResolvedScrollStrip {
    func scrollTarget(
        _ offset: CGFloat, geometry: NiriViewportGeometry, settings: ResolvedNiriSettings,
        edges: ViewportEdgeRules, reconcile: NiriScrollReconcile
    ) -> CGFloat? {
        let span = geometry.stripSpan(count: columns.count, spanAt: { columns[$0].span })
        let active = columns[activeIndex]
        let bounds = geometry.edgeOverscroll.bounds(
            firstSpan: columns[0].span, lastSpan: columns[columns.count - 1].span, totalSpan: span,
            viewportSpan: geometry.viewportSpan, gap: geometry.gap
        )
        let ends = -geometry.gap ... max(-geometry.gap, span - geometry.viewportSpan + geometry.gap)
        let clampedStart = (active.position + offset).clamped(to: bounds ?? ends)
        let target = clampedStart - active.position
        if settings.edgeOverscroll == .disabled, !reconcile.keepsClickedSelectionOffscreen {
            let visible = visibleOffset(
                from: clampedStart, in: geometry, centerMode: settings.centerFocusedColumn, edges: edges,
                centersSingleColumn: settings.alwaysCenterSingleColumn
            )
            if ViewportState.visibilityCorrection(from: target, to: visible, scale: geometry.scale) != nil {
                return nil
            }
        }
        guard reconcile.settlesUnprojectedStrip else { return target }
        let settle = NiriViewportSettle(
            activePosition: active.position, viewStart: clampedStart,
            viewportSpan: geometry.viewportSpan, gap: geometry.gap,
            centerMode: settings.centerFocusedColumn, keepsStripEndsOnScreen: edges.keepsStripEndsOnScreen,
            preservesCenteredView: true
        )
        let correction = settle.correction(
            overscrollBounds: bounds,
            centersStrip: settings.alwaysCenterSingleColumn && (columns.count == 1 || edges.centersFittingStrip
                && ViewportState.centredStripOffset(
                    stripSpan: span, viewSpan: geometry.viewportSpan, gap: geometry.gap, scale: geometry.scale
                ) != nil),
            stripSpan: { span },
            adjacentPairOverflows: { false },
            visibleOffset: { start, mode, usesEdges in
                visibleOffset(
                    from: start, in: geometry, centerMode: mode, edges: usesEdges ? edges : .init(),
                    centersSingleColumn: usesEdges && settings.alwaysCenterSingleColumn
                )
            }
        )
        return correction == nil ? target : nil
    }

    private func visibleOffset(
        from viewStart: CGFloat, in geometry: NiriViewportGeometry, centerMode: CenterFocusedColumn,
        edges: ViewportEdgeRules, centersSingleColumn: Bool
    ) -> CGFloat {
        geometry.visibleOffset(
            .init(
                index: activeIndex, count: columns.count, position: columns[activeIndex].position,
                fromIndex: activeIndex, viewStart: viewStart,
                centerMode: centersSingleColumn && columns.count == 1 ? .always : centerMode, edges: edges
            ),
            mode: activeMode,
            positionAt: { columns[$0].position },
            spanAt: { columns[$0].span }
        )
    }
}

struct NiriScrollReconcile {
    let keepsClickedSelectionOffscreen: Bool
    let settlesUnprojectedStrip: Bool
}

enum NiriEdgeOverscroll: Equatable {
    case disabled
    case enabled(visibleFraction: CGFloat)

    init(allowed: Bool, visibleStripPercent: Int) {
        self = allowed ? .enabled(visibleFraction: CGFloat(visibleStripPercent) / 100) : .disabled
    }

    func bounds(
        firstSpan: CGFloat,
        lastSpan: CGFloat,
        totalSpan: CGFloat,
        viewportSpan: CGFloat,
        gap: CGFloat
    ) -> ClosedRange<CGFloat>? {
        guard case let .enabled(fraction) = self else { return nil }
        let firstVisible = min(firstSpan, viewportSpan) * fraction
        let lastVisible = min(lastSpan, viewportSpan) * fraction
        let padding = min(gap, max(0, viewportSpan - max(firstVisible, lastVisible)))
        let lower = firstVisible + padding - viewportSpan
        let upper = totalSpan - lastVisible - padding
        return min(lower, upper) ... max(lower, upper)
    }
}

struct NiriStripPolicies: Equatable {
    var fitsVisibleContainerCount = true
    var opensNewWindowsAtAppWidth = false
    var keepsSizeOnUnstack = false
    var keepsSizesOnDisplayMove = false
    var keepsStripEndsOnScreen = false
}
