// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

struct OffsetTransition: Equatable {
    enum Kind: Equatable {
        case jump
        case spring(SpringConfig)
        case navigationSpring(SpringConfig)
        case deceleration
        case edgeScroll(speed: CGFloat)
    }

    var rebaseDelta: CGFloat = 0
    var kind: Kind?
}

struct NiriFullscreenViewportRestore: Equatable {
    let token: WindowToken
    let offset: CGFloat
    let geometry: NiriSizingGeometry
}

enum NiriExplicitAlignment: Equatable {
    case edge
    case center(stripStart: CGFloat, columnIndex: Int)
}

struct ViewportState: Equatable {
    var activeColumnIndex: Int = 0

    var viewOffset: CGFloat = 0.0

    var preservesGestureOffset = false

    var offsetTransition = OffsetTransition()

    var selectedNodeId: NodeId? {
        didSet {
            if fullscreenViewportRestore != nil || explicitAlignment != nil, selectedNodeId != oldValue {
                fullscreenViewportRestore = nil
                explicitAlignment = nil
            }
        }
    }

    var clickFocusedNodeId: NodeId?

    var explicitAlignment: NiriExplicitAlignment?

    var fullscreenViewportRestore: NiriFullscreenViewportRestore?

    var activatePrevColumnOnRemoval: CGFloat?

    var displayRefreshRate: Double = 60.0
}

extension ViewportState {
    var hasExplicitAlignment: Bool {
        explicitAlignment != nil
    }

    var hasPendingOffsetAnimation: Bool {
        switch offsetTransition.kind {
        case .spring,
             .navigationSpring,
             .deceleration,
             .edgeScroll: true
        default: false
        }
    }

    mutating func rebaseOffset(by delta: CGFloat) {
        viewOffset += delta
        offsetTransition.rebaseDelta += delta
    }

    mutating func jumpOffset(to offset: CGFloat) {
        offsetTransition.rebaseDelta += offset - viewOffset
        viewOffset = offset
        offsetTransition.kind = .jump
    }

    mutating func springOffset(to offset: CGFloat, config: SpringConfig? = nil) {
        viewOffset = offset
        offsetTransition.kind = .spring(config ?? .niriHorizontalViewMovement)
    }

    mutating func decelerateOffset(to offset: CGFloat) {
        viewOffset = offset
        offsetTransition.kind = .deceleration
    }

    mutating func edgeScrollOffset(to limit: CGFloat, speed: CGFloat) {
        viewOffset = limit
        offsetTransition.kind = .edgeScroll(speed: speed)
    }

    mutating func clearOffsetTransition() {
        offsetTransition = OffsetTransition()
    }
}

extension ViewportState {
    func viewPosPixels(columns: [NiriContainer], gap: CGFloat) -> CGFloat {
        columnX(at: activeColumnIndex, columns: columns, gap: gap) + viewOffset
    }

    mutating func animateToOffset(
        _ offset: CGFloat,
        motion: MotionSnapshot,
        config: SpringConfig? = nil,
        scale: CGFloat = 2.0
    ) {
        guard motion.animationsEnabled else {
            jumpOffset(to: offset)
            return
        }

        let pixel: CGFloat = 1.0 / scale
        let toDiff = offset - viewOffset
        if abs(toDiff) < pixel {
            rebaseOffset(by: toDiff)
            return
        }

        springOffset(to: offset, config: motion.scaled(config ?? .niriHorizontalViewMovement))
    }

    mutating func cancelAnimation() {
        jumpOffset(to: viewOffset)
    }

    mutating func reset() {
        preservesGestureOffset = false
        explicitAlignment = nil
        activeColumnIndex = 0
        jumpOffset(to: 0.0)
        selectedNodeId = nil
    }

    mutating func offsetViewport(by delta: CGFloat) {
        jumpOffset(to: viewOffset + delta)
    }

    mutating func animateViewOffsetRestore(_ offset: CGFloat, motion: MotionSnapshot) {
        if motion.animationsEnabled {
            springOffset(to: offset, config: motion.scaled(.niriHorizontalViewMovement))
        } else {
            jumpOffset(to: offset)
        }
    }
}

extension ViewportState {
    mutating func transitionToColumn(
        _ newIndex: Int,
        columns: [NiriContainer],
        context: NiriInteractionContext,
        animate: Bool,
        centerMode: CenterFocusedColumn,
        alwaysCenterSingleColumn: Bool = false,
        fromColumnIndex: Int? = nil,
        edges: ViewportEdgeRules = .init(),
        scale: CGFloat = 2.0,
        viewFrame: CGRect? = nil
    ) {
        preservesGestureOffset = false
        explicitAlignment = nil
        guard !columns.isEmpty else { return }
        let clampedIndex = newIndex.clamped(to: 0 ... (columns.count - 1))

        let oldActivePosition = containerPosition(
            at: activeColumnIndex,
            containers: columns,
            gap: context.gaps,
            sizeKeyPath: context.orientation.renderedSpanKeyPath
        )

        let prevActiveColumn = activeColumnIndex
        activeColumnIndex = clampedIndex

        let newActivePosition = containerPosition(
            at: clampedIndex,
            containers: columns,
            gap: context.gaps,
            sizeKeyPath: context.orientation.renderedSpanKeyPath
        )
        let offsetDelta = oldActivePosition - newActivePosition

        rebaseOffset(by: offsetDelta)

        let settledActivePosition = containerPosition(
            at: clampedIndex,
            containers: columns,
            gap: context.gaps,
            sizeKeyPath: context.orientation.settledSpanKeyPath
        )
        let targetOffset = computeVisibleOffset(
            containerIndex: clampedIndex,
            containers: columns,
            context: context,
            currentViewStart: settledActivePosition + viewOffset,
            centerMode: centerMode,
            alwaysCenterSingleColumn: alwaysCenterSingleColumn,
            fromContainerIndex: fromColumnIndex ?? prevActiveColumn,
            edges: edges,
            scale: scale,
            viewFrame: viewFrame
        )

        applyColumnTransition(targetOffset: targetOffset, motion: context.motion, animate: animate, scale: scale)
    }

    private mutating func applyColumnTransition(
        targetOffset: CGFloat,
        motion: MotionSnapshot,
        animate: Bool,
        scale: CGFloat
    ) {
        let pixel: CGFloat = 1.0 / max(scale, 1.0)
        let toDiff = targetOffset - viewOffset
        if abs(toDiff) < pixel {
            rebaseOffset(by: toDiff)
            activatePrevColumnOnRemoval = nil
            fullscreenViewportRestore = nil
            return
        }

        if animate {
            animateToOffset(targetOffset, motion: motion)
        } else {
            jumpOffset(to: targetOffset)
        }

        activatePrevColumnOnRemoval = nil
        fullscreenViewportRestore = nil
    }

    mutating func ensureContainerVisible(
        containerIndex: Int,
        containers: [NiriContainer],
        context: NiriInteractionContext,
        animate: Bool = true,
        centerMode: CenterFocusedColumn = .never,
        alwaysCenterSingleColumn: Bool = false,
        animationConfig: SpringConfig? = nil,
        fromContainerIndex: Int? = nil,
        edges: ViewportEdgeRules = .init(),
        scale: CGFloat = 2.0,
        viewFrame: CGRect? = nil
    ) {
        preservesGestureOffset = false
        explicitAlignment = nil
        guard !containers.isEmpty, containerIndex >= 0, containerIndex < containers.count else { return }

        let sizeKeyPath = context.orientation.settledSpanKeyPath
        let stationaryOffset = viewOffset
        let activePos = containerPosition(
            at: activeColumnIndex,
            containers: containers,
            gap: context.gaps,
            sizeKeyPath: sizeKeyPath
        )
        let stationaryViewStart = activePos + stationaryOffset

        let targetOffset = computeVisibleOffset(
            containerIndex: containerIndex,
            containers: containers,
            context: context,
            currentViewStart: stationaryViewStart,
            centerMode: centerMode,
            alwaysCenterSingleColumn: alwaysCenterSingleColumn,
            fromContainerIndex: fromContainerIndex,
            edges: edges,
            scale: scale,
            viewFrame: viewFrame
        )

        guard let targetOffset = Self.visibilityCorrection(from: stationaryOffset, to: targetOffset, scale: scale)
        else { return }

        if animate {
            animateToOffset(
                targetOffset,
                motion: context.motion,
                config: animationConfig,
                scale: scale
            )
        } else {
            jumpOffset(to: targetOffset)
        }
    }
}

extension ViewportState {
    mutating func retargetColumn(
        to targetIndex: Int,
        columns: [NiriContainer],
        gap: CGFloat,
        orientation: Monitor.Orientation,
        previousPosition: CGFloat? = nil
    ) {
        let oldActivePosition = previousPosition
            ?? containerPosition(
                at: activeColumnIndex,
                containers: columns,
                gap: gap,
                sizeKeyPath: orientation.renderedSpanKeyPath
            )
        let newActivePosition = containerPosition(
            at: targetIndex,
            containers: columns,
            gap: gap,
            sizeKeyPath: orientation.renderedSpanKeyPath
        )
        rebaseOffset(by: oldActivePosition - newActivePosition)
        if activeColumnIndex != targetIndex {
            fullscreenViewportRestore = nil
        }
        activeColumnIndex = targetIndex
        activatePrevColumnOnRemoval = nil
    }
}

struct ViewportColumnTarget {
    let index: Int
    let position: CGFloat
    let span: CGFloat
    let mode: SizingMode
    var columnCount = 0
}

struct ViewportFittingAreas {
    let working: CGRect
    let parent: CGRect
    let orientation: Monitor.Orientation
    let scale: CGFloat

    var viewSpan: CGFloat {
        span(of: parent)
    }

    func span(of rect: CGRect) -> CGFloat {
        switch orientation {
        case .horizontal:
            rect.width
        case .vertical:
            rect.height
        }
    }

    func origin(of rect: CGRect) -> CGFloat {
        switch orientation {
        case .horizontal:
            rect.minX
        case .vertical:
            rect.minY
        }
    }

    func area(for mode: SizingMode) -> CGRect {
        mode.isMaximized ? parent : working
    }
}

extension ViewportFittingAreas {
    init(geometry: NiriViewportGeometry) {
        let orientation = geometry.orientation
        let crossSpan: CGFloat = switch orientation {
        case .horizontal:
            geometry.workingArea?.height ?? geometry.viewFrame?.height ?? 0
        case .vertical:
            geometry.workingArea?.width ?? geometry.viewFrame?.width ?? 0
        }
        let fallbackParentFrame: CGRect = switch orientation {
        case .horizontal:
            CGRect(x: 0, y: 0, width: geometry.viewportSpan, height: crossSpan)
        case .vertical:
            CGRect(x: 0, y: 0, width: crossSpan, height: geometry.viewportSpan)
        }
        let parentFrame = geometry.viewFrame ?? geometry.workingArea ?? fallbackParentFrame

        let localWorking = CGRect(origin: .zero, size: geometry.workingArea?.size ?? parentFrame.size)

        let parent: CGRect
        if let workingArea = geometry.workingArea {
            parent = CGRect(
                x: parentFrame.minX - workingArea.minX,
                y: parentFrame.minY - workingArea.minY,
                width: parentFrame.width,
                height: parentFrame.height
            )
        } else {
            parent = CGRect(
                origin: .zero,
                size: parentFrame.size
            )
        }

        let fallbackLocalSize = geometry.workingArea?.size ?? fallbackParentFrame.size
        let fallbackLocalFrame = CGRect(origin: .zero, size: fallbackLocalSize)
        let primarySpan: (CGRect) -> CGFloat = { rect in
            switch orientation {
            case .horizontal:
                rect.width
            case .vertical:
                rect.height
            }
        }

        self.init(
            working: primarySpan(localWorking) > 0 ? localWorking : fallbackLocalFrame,
            parent: primarySpan(parent) > 0 ? parent : fallbackLocalFrame,
            orientation: orientation,
            scale: geometry.scale
        )
    }

    private func computeFitOffset(
        currentViewPos: CGFloat,
        viewSpan: CGFloat,
        targetPos: CGFloat,
        targetSpan: CGFloat,
        gap: CGFloat
    ) -> CGFloat {
        let pixelEpsilon: CGFloat = 1.0 / max(scale, 1.0)

        if viewSpan <= targetSpan + pixelEpsilon {
            return 0
        }

        let padding = ((viewSpan - targetSpan) / 2).clamped(to: 0 ... gap)
        let preferredStart = targetPos - padding
        let targetEnd = targetPos + targetSpan
        let preferredEnd = targetEnd + padding

        if currentViewPos - pixelEpsilon <= preferredStart
            && preferredEnd <= currentViewPos + viewSpan + pixelEpsilon
        {
            return currentViewPos - targetPos
        }

        let distToStart = abs(currentViewPos - preferredStart)
        let distToEnd = abs((currentViewPos + viewSpan) - preferredEnd)

        if distToStart <= distToEnd {
            return -padding
        } else {
            return -(viewSpan - padding - targetSpan)
        }
    }

    func fitOffset(
        currentViewStart: CGFloat,
        target: ViewportColumnTarget,
        gap: CGFloat
    ) -> CGFloat {
        if target.mode.isFullscreen {
            return 0
        }

        let area = area(for: target.mode)
        let areaStart = origin(of: area)
        let padding = target.mode.isMaximized ? 0 : gap
        let newOffset = computeFitOffset(
            currentViewPos: currentViewStart + areaStart,
            viewSpan: span(of: area),
            targetPos: target.position,
            targetSpan: target.span,
            gap: padding
        )
        return newOffset - areaStart
    }

    func alignedOffset(
        _ alignment: ColumnAlignment,
        currentViewStart: CGFloat,
        target: ViewportColumnTarget,
        gap: CGFloat
    ) -> CGFloat {
        if target.mode.isFullscreen {
            return fitOffset(
                currentViewStart: currentViewStart,
                target: target,
                gap: gap
            )
        }

        let area = self.area(for: target.mode)
        let areaSpan = span(of: area)
        let areaStart = origin(of: area)
        if areaSpan <= target.span {
            return fitOffset(
                currentViewStart: currentViewStart,
                target: target,
                gap: gap
            )
        }

        let slack = areaSpan - target.span
        let padding = target.mode.isMaximized ? 0 : min(gap, slack / 2)
        return switch alignment {
        case .left: -padding - areaStart
        case .center: -slack / 2 - areaStart
        case .right: -(slack - padding) - areaStart
        }
    }
}

extension SizingMode {
    var isMaximized: Bool {
        self == .maximized
    }

    var isFullscreen: Bool {
        self == .fullscreen
    }
}

extension Monitor.Orientation {
    var renderedSpanKeyPath: KeyPath<NiriContainer, CGFloat> {
        switch self {
        case .horizontal: \.cachedWidth
        case .vertical: \.cachedHeight
        }
    }

    var settledSpanKeyPath: KeyPath<NiriContainer, CGFloat> {
        switch self {
        case .horizontal: \.settledWidth
        case .vertical: \.settledHeight
        }
    }
}

extension NiriContainer {
    var effectiveSizingMode: SizingMode {
        Self.effectiveSizingMode(of: windowNodes)
    }

    @inline(__always)
    static func effectiveSizingMode(of windows: borrowing [NiriWindow]) -> SizingMode {
        var anyFullscreen = false
        var anyMaximized = false
        for index in windows.indices {
            switch windows[index].sizingMode {
            case .normal:
                continue
            case .maximized:
                anyMaximized = true
            case .fullscreen:
                anyFullscreen = true
            }
        }

        if anyFullscreen {
            return .fullscreen
        } else if anyMaximized {
            return .maximized
        } else {
            return .normal
        }
    }
}

extension ViewportState {
    func columnX(at index: Int, columns: [NiriContainer], gap: CGFloat) -> CGFloat {
        containerPosition(at: index, containers: columns, gap: gap, sizeKeyPath: \.cachedWidth)
    }

    func containerPosition(
        at index: Int,
        containers: [NiriContainer],
        gap: CGFloat,
        sizeKeyPath: KeyPath<NiriContainer, CGFloat>
    ) -> CGFloat {
        containerPosition(at: min(index, containers.count), gap: gap) { containers[$0][keyPath: sizeKeyPath] }
    }

    private func containerPosition(at index: Int, gap: CGFloat, spanAt: (Int) -> CGFloat) -> CGFloat {
        var position: CGFloat = 0
        for i in 0 ..< index {
            position += spanAt(i) + gap
        }
        return position
    }

    func totalSpan(containers: [NiriContainer], gap: CGFloat, sizeKeyPath: KeyPath<NiriContainer, CGFloat>) -> CGFloat {
        guard !containers.isEmpty else { return 0 }
        let sizeSum = containers.reduce(0) { $0 + $1[keyPath: sizeKeyPath] }
        let gapSum = CGFloat(max(0, containers.count - 1)) * gap
        return sizeSum + gapSum
    }

    func computeAlignedOffset(
        _ alignment: ColumnAlignment,
        containerIndex: Int,
        containers: [NiriContainer],
        context: NiriInteractionContext,
        viewFrame: CGRect? = nil,
        scale: CGFloat = 2.0
    ) -> CGFloat {
        guard !containers.isEmpty, containerIndex >= 0, containerIndex < containers.count else { return 0 }

        let sizeKeyPath = context.orientation.settledSpanKeyPath
        let viewportSpan: CGFloat = switch context.orientation {
        case .horizontal: context.workingFrame.width
        case .vertical: context.workingFrame.height
        }
        let areas = ViewportFittingAreas(geometry: NiriViewportGeometry(
            gap: context.gaps,
            viewportSpan: viewportSpan,
            orientation: context.orientation,
            workingArea: context.workingFrame,
            viewFrame: viewFrame,
            scale: scale
        ))
        let target = ViewportColumnTarget(
            index: containerIndex,
            position: containerPosition(
                at: containerIndex,
                containers: containers,
                gap: context.gaps,
                sizeKeyPath: sizeKeyPath
            ),
            span: containers[containerIndex][keyPath: sizeKeyPath],
            mode: containers[containerIndex].effectiveSizingMode,
            columnCount: containers.count
        )

        return areas.alignedOffset(
            alignment,
            currentViewStart: target.position,
            target: target,
            gap: context.gaps
        )
    }

    func computeVisibleOffset(
        containerIndex: Int,
        containers: [NiriContainer],
        context: NiriInteractionContext,
        currentViewStart: CGFloat,
        centerMode: CenterFocusedColumn,
        alwaysCenterSingleColumn: Bool = false,
        fromContainerIndex: Int? = nil,
        edges: ViewportEdgeRules = .init(),
        scale: CGFloat = 2.0,
        viewFrame: CGRect? = nil
    ) -> CGFloat {
        guard !containers.isEmpty, containerIndex >= 0, containerIndex < containers.count else { return 0 }

        let columns = containers.span
        let horizontal = context.orientation == .horizontal
        func span(at index: Int) -> CGFloat {
            horizontal ? columns[index].settledWidth : columns[index].settledHeight
        }

        let geometry = NiriViewportGeometry(
            gap: context.gaps,
            viewportSpan: context.primarySpan,
            orientation: context.orientation,
            workingArea: context.workingFrame,
            viewFrame: viewFrame,
            scale: scale
        )
        let position = containerPosition(at: containerIndex, gap: context.gaps, spanAt: span)
        return geometry.visibleOffset(
            NiriViewportVisibility(
                index: containerIndex, count: columns.count, position: position, fromIndex: fromContainerIndex,
                viewStart: currentViewStart,
                centerMode: alwaysCenterSingleColumn && columns.count == 1 ? .always : centerMode,
                edges: edges
            ),
            mode: columns[containerIndex].effectiveSizingMode,
            positionAt: { containerPosition(at: $0, gap: context.gaps, spanAt: span) },
            spanAt: span
        )
    }

    static func centredStripStart(
        of containers: [NiriContainer],
        context: NiriInteractionContext,
        scale: CGFloat
    ) -> CGFloat? {
        guard !containers.isEmpty else { return nil }
        let sizeKeyPath = context.orientation.settledSpanKeyPath
        let viewportSpan = switch context.orientation {
        case .horizontal: context.workingFrame.width
        case .vertical: context.workingFrame.height
        }
        let stripSpan = containers.reduce(0) { $0 + $1[keyPath: sizeKeyPath] }
            + CGFloat(containers.count - 1) * context.gaps
        return centredStripOffset(stripSpan: stripSpan, viewSpan: viewportSpan, gap: context.gaps, scale: scale)
    }

    static func centredStripOffset(stripSpan: CGFloat, viewSpan: CGFloat, gap: CGFloat, scale: CGFloat) -> CGFloat? {
        guard stripSpan + gap * 2 <= viewSpan + FrameTolerance.screenMatch else { return nil }
        return ((stripSpan - viewSpan) / 2).roundedToPhysicalPixel(scale: scale)
    }

    static func stripEndOffsets(stripSpan: CGFloat, viewSpan: CGFloat, gap: CGFloat) -> ClosedRange<CGFloat>? {
        let earliest = -gap
        let latest = stripSpan + gap - viewSpan
        guard latest >= earliest - FrameTolerance.screenMatch else { return nil }
        return earliest ... max(earliest, latest)
    }
}

struct ViewportEdgeRules: Equatable {
    var keepsStripEndsOnScreen = false
    var centersFittingStrip = false
}

extension ViewportState {
    mutating func endGesture(
        currentOffset: Double,
        projectedOffset: Double,
        columns: [NiriContainer],
        geometry: NiriViewportGeometry,
        motion: MotionSnapshot,
        snapToColumn: Bool = true,
        centerMode: CenterFocusedColumn = .never,
        alwaysCenterSingleColumn: Bool = false
    ) {
        explicitAlignment = nil
        if currentOffset != Double(viewOffset) || projectedOffset != Double(viewOffset) {
            fullscreenViewportRestore = nil
        }
        guard !columns.isEmpty else {
            endGestureWithoutSnap(currentOffset: currentOffset)
            return
        }

        let sizeKeyPath = geometry.orientation.renderedSpanKeyPath
        let totalContentSpan = Double(totalSpan(containers: columns, gap: geometry.gap, sizeKeyPath: sizeKeyPath))
        guard totalContentSpan.isFinite, totalContentSpan > 0 else {
            endGestureWithoutSnap(currentOffset: currentOffset)
            return
        }

        guard snapToColumn else {
            endGestureWithMomentum(
                projectedOffset: projectedOffset,
                columns: columns,
                geometry: geometry,
                totalContentSpan: totalContentSpan,
                motion: motion
            )
            return
        }

        let activeContainerPosition = containerPosition(
            at: activeColumnIndex,
            containers: columns,
            gap: geometry.gap,
            sizeKeyPath: sizeKeyPath
        )
        let snapGeometry = NiriGestureSnapPlan.Geometry(
            viewport: geometry,
            centerMode: centerMode,
            alwaysCenterSingleColumn: alwaysCenterSingleColumn,
            columnCount: columns.count
        )

        let result = findSnapPointsAndTarget(
            initialViewPos: Double(activeContainerPosition + viewOffset),
            currentViewPos: Double(activeContainerPosition) + currentOffset,
            projectedViewPos: Double(activeContainerPosition) + projectedOffset,
            columns: columns,
            plan: NiriGestureSnapPlan(geometry: snapGeometry)
        )

        applyGestureSnap(
            result: result,
            columns: columns,
            previousPosition: activeContainerPosition,
            geometry: snapGeometry,
            motion: motion
        )
    }

    private mutating func applyGestureSnap(
        result: NiriGestureSnapPlan.Point,
        columns: [NiriContainer],
        previousPosition: CGFloat,
        geometry: NiriGestureSnapPlan.Geometry,
        motion: MotionSnapshot
    ) {
        let newContainerPosition = containerPosition(
            at: result.columnIndex,
            containers: columns,
            gap: geometry.gap,
            sizeKeyPath: geometry.sizeKeyPath
        )
        let offsetDelta = previousPosition - newContainerPosition

        let previousActiveColumnIndex = activeColumnIndex
        activeColumnIndex = result.columnIndex
        if previousActiveColumnIndex != result.columnIndex {
            fullscreenViewportRestore = nil
        }

        let snapTargetOffset = result.viewPos - Double(newContainerPosition)
        let correctedTargetOffset = result.isOverscrollBoundary ? snapTargetOffset : correctedGestureTargetOffset(
            result: result,
            columns: columns,
            geometry: geometry
        )
        let pixel = 1.0 / Double(max(geometry.areas.scale, 1.0))
        let targetOffset = abs(correctedTargetOffset - snapTargetOffset) < pixel
            ? snapTargetOffset
            : correctedTargetOffset

        guard motion.animationsEnabled else {
            jumpOffset(to: CGFloat(targetOffset))
            activatePrevColumnOnRemoval = nil
            return
        }

        rebaseOffset(by: offsetDelta)
        springOffset(to: CGFloat(targetOffset), config: motion.scaled(.niriHorizontalViewMovement))

        activatePrevColumnOnRemoval = nil
    }

    private func findSnapPointsAndTarget(
        initialViewPos: Double,
        currentViewPos: Double,
        projectedViewPos: Double,
        columns: [NiriContainer],
        plan: consuming NiriGestureSnapPlan
    ) -> NiriGestureSnapPlan.Point {
        guard !columns.isEmpty else { return NiriGestureSnapPlan.Point(viewPos: 0, columnIndex: 0) }
        var plan = consume plan
        let bounds = plan.geometry.isCentering ? nil : gestureSnapBounds(columns: columns, plan: &plan)
        if let bounds {
            plan.appendBoundedPoints(in: columns, bounds: bounds)
        } else {
            plan.appendCenteredPoints(in: columns)
        }
        if let overscrollBounds = plan.geometry.viewport.overscrollBounds(columns: columns) {
            plan.appendPoint(Double(overscrollBounds.lowerBound), columnIndex: 0, isOverscrollBoundary: true)
            plan.appendPoint(
                Double(overscrollBounds.upperBound),
                columnIndex: columns.count - 1,
                isOverscrollBoundary: true
            )
        }
        guard let closest = plan.closestPoint(to: projectedViewPos) else {
            return NiriGestureSnapPlan.Point(viewPos: 0, columnIndex: 0)
        }
        let target = if closest.isOverscrollBoundary || plan.geometry.isCentering {
            closest
        } else {
            NiriGestureSnapPlan.Point(
                viewPos: closest.viewPos,
                columnIndex: projectedViewPos >= currentViewPos
                    ? forwardGestureSnapColumn(closest: closest, columns: columns, geometry: plan.geometry)
                    : backwardGestureSnapColumn(closest: closest, columns: columns, geometry: plan.geometry)
            )
        }
        guard projectedViewPos != currentViewPos else { return target }
        return limitFlickSnap(
            target, viewPositions: (initialViewPos, currentViewPos),
            columns: columns, geometry: plan.geometry, bounds: bounds
        )
    }

    private func limitFlickSnap(
        _ target: NiriGestureSnapPlan.Point,
        viewPositions: (initial: Double, current: Double),
        columns: [NiriContainer],
        geometry: NiriGestureSnapPlan.Geometry,
        bounds: (leading: Double, trailing: Double)?
    ) -> NiriGestureSnapPlan.Point {
        guard columns.indices.contains(activeColumnIndex),
              abs(target.columnIndex - activeColumnIndex) > 1
        else { return target }

        let step = target.columnIndex > activeColumnIndex ? 1 : -1
        let span = geometry.sizeKeyPath
        var remainingDrag = (viewPositions.current - viewPositions.initial) * Double(step)
        var index = activeColumnIndex
        while index != target.columnIndex {
            let next = index + step
            let combinedSpan = columns[index][keyPath: span] + columns[next][keyPath: span]
            remainingDrag -= Double(combinedSpan) / 2 + geometry.gaps
            index = next
            if remainingDrag < 0 { break }
        }
        guard index != target.columnIndex else { return target }

        let position = Double(containerPosition(
            at: index,
            containers: columns,
            gap: geometry.gap,
            sizeKeyPath: span
        ))
        let column = columns[index]
        guard let bounds else {
            let viewPos = geometry.centeredViewPosition(containerPosition: position, column: column)
            return NiriGestureSnapPlan.Point(viewPos: viewPos, columnIndex: index)
        }
        let pair = geometry.snapPair(
            containerPosition: position,
            column: column,
            previousContainerSpan: index > 0 ? Double(columns[index - 1][keyPath: span]) : nil,
            nextContainerSpan: index + 1 < columns.count ? Double(columns[index + 1][keyPath: span]) : nil
        )
        let trailingViewPos = pair.trailing - geometry.viewSpan
        let alignment = if trailingViewPos <= pair.leading {
            viewPositions.initial.clamped(to: trailingViewPos ... pair.leading)
        } else {
            step > 0 ? trailingViewPos : pair.leading
        }
        let viewPos = max(bounds.leading, min(alignment, bounds.trailing))
        return NiriGestureSnapPlan.Point(viewPos: viewPos, columnIndex: index)
    }

    private func gestureSnapBounds(
        columns: [NiriContainer],
        plan: inout NiriGestureSnapPlan
    ) -> (leading: Double, trailing: Double) {
        let leadingSnap = plan.geometry.snapPair(
            containerPosition: 0,
            column: columns[0],
            previousContainerSpan: nil,
            nextContainerSpan: columns.dropFirst().first.map { Double($0[keyPath: plan.geometry.sizeKeyPath]) }
        ).leading
        let lastColIdx = columns.count - 1
        let lastContainerPosition = Double(containerPosition(
            at: lastColIdx,
            containers: columns,
            gap: plan.geometry.gap,
            sizeKeyPath: plan.geometry.sizeKeyPath
        ))
        let trailingSnap = plan.geometry.snapPair(
            containerPosition: lastContainerPosition,
            column: columns[lastColIdx],
            previousContainerSpan: lastColIdx > 0
                ? Double(columns[lastColIdx - 1][keyPath: plan.geometry.sizeKeyPath])
                : nil,
            nextContainerSpan: nil
        ).trailing - plan.geometry.viewSpan

        plan.appendPoint(leadingSnap, columnIndex: 0)
        plan.appendPoint(trailingSnap, columnIndex: lastColIdx)
        return (leadingSnap, trailingSnap)
    }

    private func forwardGestureSnapColumn(
        closest: NiriGestureSnapPlan.Point,
        columns: [NiriContainer],
        geometry: NiriGestureSnapPlan.Geometry
    ) -> Int {
        var newColIdx = closest.columnIndex
        for idx in (newColIdx + 1) ..< columns.count {
            let containerPosition = Double(containerPosition(
                at: idx,
                containers: columns,
                gap: geometry.gap,
                sizeKeyPath: geometry.sizeKeyPath
            ))
            let containerSpan = Double(columns[idx][keyPath: geometry.sizeKeyPath])
            let mode = columns[idx].effectiveSizingMode
            let area = geometry.areas.area(for: mode)

            if mode.isFullscreen {
                if closest.viewPos + geometry.viewSpan < containerPosition + containerSpan {
                    break
                }
            } else {
                let areaSpan = Double(geometry.areas.span(of: area))
                let leadingStrut = Double(geometry.areas.origin(of: area))
                let padding = mode.isMaximized
                    ? 0
                    : ((areaSpan - containerSpan) / 2.0).clamped(to: 0 ... geometry.gaps)
                if closest.viewPos + leadingStrut + areaSpan
                    < containerPosition + containerSpan + padding
                {
                    break
                }
            }

            newColIdx = idx
        }
        return newColIdx
    }

    private func backwardGestureSnapColumn(
        closest: NiriGestureSnapPlan.Point,
        columns: [NiriContainer],
        geometry: NiriGestureSnapPlan.Geometry
    ) -> Int {
        var newColIdx = closest.columnIndex
        for idx in stride(from: newColIdx - 1, through: 0, by: -1) {
            let containerPosition = Double(containerPosition(
                at: idx,
                containers: columns,
                gap: geometry.gap,
                sizeKeyPath: geometry.sizeKeyPath
            ))
            let containerSpan = Double(columns[idx][keyPath: geometry.sizeKeyPath])
            let mode = columns[idx].effectiveSizingMode
            let area = geometry.areas.area(for: mode)

            if mode.isFullscreen {
                if containerPosition < closest.viewPos {
                    break
                }
            } else {
                let areaSpan = Double(geometry.areas.span(of: area))
                let leadingStrut = Double(geometry.areas.origin(of: area))
                let padding = mode.isMaximized
                    ? 0
                    : ((areaSpan - containerSpan) / 2.0).clamped(to: 0 ... geometry.gaps)
                if containerPosition - padding < closest.viewPos + leadingStrut {
                    break
                }
            }

            newColIdx = idx
        }
        return newColIdx
    }

    private func correctedGestureTargetOffset(
        result: NiriGestureSnapPlan.Point,
        columns: [NiriContainer],
        geometry: NiriGestureSnapPlan.Geometry
    ) -> Double {
        guard columns.indices.contains(result.columnIndex) else { return 0 }
        let containerPosition = Double(containerPosition(
            at: result.columnIndex,
            containers: columns,
            gap: geometry.gap,
            sizeKeyPath: geometry.sizeKeyPath
        ))
        let containerSpan = Double(columns[result.columnIndex][keyPath: geometry.sizeKeyPath])
        let mode = columns[result.columnIndex].effectiveSizingMode

        let currentViewStart = CGFloat(result.viewPos)
        let target = ViewportColumnTarget(
            index: result.columnIndex,
            position: CGFloat(containerPosition),
            span: CGFloat(containerSpan),
            mode: mode
        )
        let offset = if geometry.isCentering {
            geometry.areas.alignedOffset(
                .center,
                currentViewStart: currentViewStart,
                target: target,
                gap: geometry.gap
            )
        } else {
            geometry.areas.fitOffset(
                currentViewStart: currentViewStart,
                target: target,
                gap: geometry.gap
            )
        }
        return Double(offset)
    }

    private mutating func endGestureWithMomentum(
        projectedOffset: Double,
        columns: [NiriContainer],
        geometry: NiriViewportGeometry,
        totalContentSpan: Double,
        motion: MotionSnapshot
    ) {
        let padding = Double(geometry.gap)
        let sizeKeyPath = geometry.orientation.renderedSpanKeyPath
        let oldActivePosition = containerPosition(
            at: activeColumnIndex,
            containers: columns,
            gap: geometry.gap,
            sizeKeyPath: sizeKeyPath
        )

        let viewStartBounds = geometry.overscrollBounds(columns: columns).map {
            Double($0.lowerBound) ... Double($0.upperBound)
        } ?? (-padding ... max(-padding, totalContentSpan - Double(geometry.viewportSpan) + padding))

        guard let landing = NiriGestureMomentumPlan(
            columns: columns,
            gap: geometry.gap,
            viewportSpan: Double(geometry.viewportSpan),
            totalContentSpan: totalContentSpan,
            sizeKeyPath: sizeKeyPath,
            viewStartBounds: viewStartBounds
        )?.landing(
            columns: columns,
            activeIndex: activeColumnIndex,
            currentOffset: projectedOffset
        ) else {
            jumpOffset(to: CGFloat(projectedOffset))
            activatePrevColumnOnRemoval = nil
            return
        }
        let preserved = landing

        let newActivePosition = containerPosition(
            at: preserved.normalizedActiveColumn,
            containers: columns,
            gap: geometry.gap,
            sizeKeyPath: sizeKeyPath
        )
        let offsetDelta = oldActivePosition - newActivePosition

        if activeColumnIndex != preserved.normalizedActiveColumn {
            fullscreenViewportRestore = nil
        }
        activeColumnIndex = preserved.normalizedActiveColumn

        let overscrolled = !viewStartBounds.contains(Double(oldActivePosition) + projectedOffset)

        applyMomentumLanding(
            finalOffset: preserved.finalOffset, offsetDelta: offsetDelta, overscrolled: overscrolled, motion: motion
        )
    }

    private mutating func applyMomentumLanding(
        finalOffset: Double,
        offsetDelta: CGFloat,
        overscrolled: Bool,
        motion: MotionSnapshot
    ) {
        guard motion.animationsEnabled else {
            jumpOffset(to: CGFloat(finalOffset))
            activatePrevColumnOnRemoval = nil
            return
        }

        rebaseOffset(by: offsetDelta)
        if overscrolled {
            springOffset(to: CGFloat(finalOffset), config: motion.scaled(.niriHorizontalViewMovement))
        } else {
            decelerateOffset(to: CGFloat(finalOffset))
        }
        activatePrevColumnOnRemoval = nil
    }

    private mutating func endGestureWithoutSnap(currentOffset: Double) {
        jumpOffset(to: CGFloat(currentOffset))
        activatePrevColumnOnRemoval = nil
        fullscreenViewportRestore = nil
    }
}
