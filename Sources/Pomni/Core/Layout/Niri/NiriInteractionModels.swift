// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

struct InteractiveMove {
    let windowId: NodeId
    var windowToken: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
    let startMouseLocation: CGPoint
    let startFrame: CGRect?
    var floatingFrame: CGRect?
    let allowsInsertion: Bool
    let orientation: Monitor.Orientation

    var currentHoverTarget: MoveHoverTarget?
}

struct MoveHoverTarget: Equatable {
    let nodeId: NodeId
    let token: WindowToken
    let direction: Direction?
}

enum InsertPosition: Equatable {
    case before
    case after
    case swap
}

struct MoveConfiguration {
    var dragThreshold: CGFloat = 10.0

    static let `default` = MoveConfiguration()

    static let liveHoverDelay: TimeInterval = 0.2
    static let liveSlowDownWindow: TimeInterval = 0.06
    static let liveSlowDownDistance: CGFloat = 6.0
    static let liveDropSpaceShare: CGFloat = 0.05
    static let liveDropSpaceMaximumWidth: CGFloat = 200.0
    static let liveEdgeZoneShare: CGFloat = 0.03
    static let liveEdgeZoneMinimumWidth: CGFloat = 40.0
    static let liveEdgeScrollDelay: TimeInterval = 0.3
    static let liveEdgeScrollSpeed: CGFloat = 1000.0
    static let liveEdgeHopInterval: TimeInterval = 0.5
    static let liveStackSuppressDistance: CGFloat = 30.0
    static let liveCentreMinimumWidth: CGFloat = 300.0
    static let liveStackLeaveOutsideShare: CGFloat = 0.4
    static let liveCentreStackDelay: TimeInterval = 0.2
    static let liveCentreExitMargin: CGFloat = 20.0
    static let liveLandingHintShare: CGFloat = 0.05
    static let liveLandingHintSingleWindowShare: CGFloat = 0.15
    static let liveLandingHintMinimumHeight: CGFloat = 40.0

    static func liveEdgeZoneWidth(forDisplayWidth displayWidth: CGFloat) -> CGFloat {
        max(displayWidth * liveEdgeZoneShare, liveEdgeZoneMinimumWidth)
    }
}

struct ResizeEdge: OptionSet, Hashable, CustomStringConvertible {
    let rawValue: UInt32

    private static let diagonalAccessibilityDescription = "Resize diagonally"

    static let top = ResizeEdge(rawValue: 0b0001)
    static let bottom = ResizeEdge(rawValue: 0b0010)
    static let left = ResizeEdge(rawValue: 0b0100)
    static let right = ResizeEdge(rawValue: 0b1000)
    static let all: ResizeEdge = [.top, .bottom, .left, .right]

    var description: String {
        let names: [(ResizeEdge, String)] = [(.left, "left"), (.right, "right"), (.top, "top"), (.bottom, "bottom")]
        let present = names.filter { contains($0.0) }.map(\.1)
        return present.isEmpty ? "none" : present.joined(separator: "+")
    }

    var hasHorizontal: Bool {
        !intersection([.left, .right]).isEmpty
    }

    var hasVertical: Bool {
        !intersection([.top, .bottom]).isEmpty
    }

    @MainActor
    var cursor: NSCursor {
        let hasLeft = contains(.left)
        let hasRight = contains(.right)
        let hasTop = contains(.top)
        let hasBottom = contains(.bottom)

        if (hasTop && hasLeft) || (hasBottom && hasRight) {
            return Self.makeDiagonalNWSECursor()
        }
        if (hasTop && hasRight) || (hasBottom && hasLeft) {
            return Self.makeDiagonalNESWCursor()
        }

        if hasLeft || hasRight {
            return NSCursor.resizeLeftRight
        }
        if hasTop || hasBottom {
            return NSCursor.resizeUpDown
        }

        return NSCursor.arrow
    }

    @MainActor
    private static func makeDiagonalNWSECursor() -> NSCursor {
        if let image = NSImage(
            systemSymbolName: "arrow.up.left.and.arrow.down.right",
            accessibilityDescription: diagonalAccessibilityDescription
        ) {
            return NSCursor(image: image, hotSpot: NSPoint(x: 8, y: 8))
        }
        return NSCursor.crosshair
    }

    @MainActor
    private static func makeDiagonalNESWCursor() -> NSCursor {
        if let image = NSImage(
            systemSymbolName: "arrow.up.right.and.arrow.down.left",
            accessibilityDescription: diagonalAccessibilityDescription
        ) {
            return NSCursor(image: image, hotSpot: NSPoint(x: 8, y: 8))
        }
        return NSCursor.crosshair
    }
}

struct InteractiveResize {
    struct Origin {
        let columnId: NodeId
        let sizing: NiriContainerSizingState
        let fittedWidth: CGFloat?
        let fittedHeight: CGFloat?
        let secondary: WeightedSize
        let manualCount: Int?
        let shrinkToFit: Bool
    }

    enum WindowBaseline {
        case fixedPixels(CGFloat)
        case weight(CGFloat)
    }

    let windowId: NodeId

    let workspaceId: WorkspaceDescriptor.ID

    let originalContainerSpan: CGFloat?

    let originalWindowBaseline: WindowBaseline?

    let edges: ResizeEdge

    let startMouseLocation: CGPoint

    let columnIndex: Int

    let orientation: Monitor.Orientation

    let originalViewOffset: CGFloat?

    var origin: Origin?
}

struct ResizeConfiguration {
    var edgeThreshold: CGFloat = 8.0
    var minWindowWeight: CGFloat = 0.3
    var maxWindowWeight: CGFloat = 3.0

    static let `default` = ResizeConfiguration()
}

struct LayoutGaps {
    var horizontal: CGFloat
    var vertical: CGFloat

    init(horizontal: CGFloat = 8.0, vertical: CGFloat = 8.0) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    var asTuple: (horizontal: CGFloat, vertical: CGFloat) {
        (horizontal: horizontal, vertical: vertical)
    }
}

struct LiveColumnMove {
    enum Phase: Equatable {
        case dragging
        case settling
    }

    struct StripColumn {
        let column: NiriContainer
        var minX: CGFloat
        var maxX: CGFloat

        var midX: CGFloat {
            (minX + maxX) / 2
        }

        var width: CGFloat {
            maxX - minX
        }

        func contains(x: CGFloat) -> Bool {
            minX <= x && x < maxX
        }

        func isFullyVisible(in context: NiriInteractionContext) -> Bool {
            minX >= context.primaryOrigin - 0.5 && maxX <= context.primaryEnd + 0.5
        }
    }

    enum Step: Equatable {
        case unchanged
        case hovering(until: TimeInterval)
        case changed
        case changedWhileHovering(until: TimeInterval)

        var changesLayout: Bool {
            switch self {
            case .changed,
                 .changedWhileHovering: true
            case .unchanged,
                 .hovering: false
            }
        }

        var hoverDeadline: TimeInterval? {
            switch self {
            case let .hovering(until),
                 let .changedWhileHovering(until): until
            case .unchanged,
                 .changed: nil
            }
        }
    }

    enum Side: Equatable {
        case before
        case after
    }

    struct SlotSpan {
        let minX: CGFloat
        let width: CGFloat
        let closedToward: Side?
    }

    struct SlotResize {
        let home: NiriContainer
        let placed: StripColumn
        let minX: CGFloat
        let width: CGFloat
    }

    enum ReorderKind {
        case closeDropSpace(NiriContainer, revealsHome: Bool)
        case openDropSpace(existing: NiriContainer?, beside: NiriContainer)
    }

    struct Reorder {
        let dragged: NiriContainer
        let target: NiriContainer
        let side: Side
        let pinned: NiriContainer
        let kind: ReorderKind
    }

    enum Action {
        case nothing
        case hovering(until: TimeInterval)
        case leaveStack(towardTrailingSide: Bool)
        case moveInStack(NiriWindow, home: NiriContainer, index: Int)
        case closeHint
        case showHint(LandingSlot)
        case switchHint(columnId: NodeId, dwellSince: TimeInterval?)
        case reorder(Reorder)

        var passiveStep: Step? {
            switch self {
            case .nothing: .unchanged
            case let .hovering(until): .hovering(until: until)
            case .leaveStack,
                 .moveInStack,
                 .closeHint,
                 .showHint,
                 .switchHint,
                 .reorder: nil
            }
        }
    }

    struct Decision {
        var move: LiveColumnMove
        let pointer: Pointer
        let strip: [StripColumn]
        var closing: SlotResize?
        var action: Action = .nothing

        var passiveStep: Step? {
            guard closing == nil else { return nil }
            return action.passiveStep
        }
    }

    enum DwellRegion: Equatable {
        case side(Side)
        case centre
    }

    struct Dwell: Equatable {
        let columnId: NodeId
        let region: DwellRegion
        let since: TimeInterval

        func start(on columnId: NodeId, in region: DwellRegion) -> TimeInterval? {
            self.columnId == columnId && self.region == region ? since : nil
        }
    }

    struct TargetLock: Equatable {
        let columnId: NodeId
        let side: Side
    }

    struct NarrowedSlot: Equatable {
        let columnId: NodeId
        let fullWidth: CGFloat
        let orientation: Monitor.Orientation
        var leftCut: CGFloat
    }

    struct KeptWidths: Equatable {
        let manualColumnCount: Int?
        let orientation: Monitor.Orientation

        func restore(in workspace: NiriWorkspaceState) {
            if orientation == .horizontal {
                workspace.manualWidthColumnCount = manualColumnCount
            } else {
                workspace.manualHeightColumnCount = manualColumnCount
            }
        }
    }

    struct LandingSlot: Equatable {
        let columnId: NodeId
        let targetWindowId: NodeId
        let above: Bool
    }

    enum Home: Equatable {
        case origin
        case stackSlot
    }

    struct PointerHold: Equatable {
        let point: CGPoint

        func holds(at cursor: CGPoint) -> Bool {
            hypot(cursor.x - point.x, cursor.y - point.y) < MoveConfiguration.liveStackSuppressDistance
        }
    }

    struct StackDrop: Equatable {
        let workspaceId: WorkspaceDescriptor.ID
        let windowId: NodeId
        let homeColumnId: NodeId
        let dropSpaceId: NodeId?
        let targetColumnId: NodeId
        var originalViewPosition: CGFloat?
    }

    struct WindowSpan {
        let window: NiriWindow
        let minY: CGFloat
        let maxY: CGFloat

        func contains(y: CGFloat) -> Bool {
            minY <= y && y < maxY
        }

        func distance(toY y: CGFloat) -> CGFloat {
            max(minY - y, y - maxY, 0)
        }
    }

    struct MateHeight: Equatable {
        let windowId: NodeId
        let height: WeightedSize
        let orientation: Monitor.Orientation

        func apply(to window: NiriWindow) {
            if orientation == .horizontal {
                window.height = height
            } else {
                window.windowWidth = height
            }
        }
    }

    enum StackChoice: Equatable {
        case keep
        case home
        case land(LandingSlot)
    }

    struct Pointer {
        let cursor: CGPoint
        let time: TimeInterval?
        var slowed = false
    }

    struct WindowSizing: Equatable {
        let height: WeightedSize
        let windowWidth: WeightedSize

        func apply(to window: NiriWindow) {
            window.height = height
            window.windowWidth = windowWidth
        }
    }

    struct OriginalSlot: Equatable {
        let columnId: NodeId
        let index: Int
        let displayMode: ColumnDisplay
        let activeTileIdx: Int
        let windowSizing: WindowSizing
    }

    struct VisitedStrip {
        let workspaceId: WorkspaceDescriptor.ID
        let viewport: ViewportState
        let activeColumnId: NodeId?
    }

    struct WidenedColumn {
        let workspaceId: WorkspaceDescriptor.ID
        let columnId: NodeId
        let sizing: NiriContainerSizingState
    }

    struct Carry {
        let originalWorkspaceId: WorkspaceDescriptor.ID
        let originalOwnSizing: NiriContainerSizingState
        var parkedHomeColumn: NiriContainer?
        var visitedStrips: [VisitedStrip] = []
        var widenedColumn: WidenedColumn?
    }

    let windowId: NodeId
    let windowToken: WindowToken
    var workspaceId: WorkspaceDescriptor.ID
    var homeColumnId: NodeId
    let isWholeColumn: Bool
    let pullsTab: Bool
    var home: Home
    var homeSlotIndex: Int
    let originalSlot: OriginalSlot
    var ownSizing: NiriContainerSizingState
    var ownWindowSizing: WindowSizing
    let originalColumnOrder: [NodeId]
    let originalViewport: ViewportState
    let originalActiveColumnId: NodeId
    var originalViewPosition: CGFloat
    var phase: Phase = .dragging
    var dwell: Dwell?
    var dropSpaceId: NodeId?
    var heading: Side?
    var headingFromX: CGFloat?
    var lockedTarget: TargetLock?
    var edgeScrollSide: Side?
    var pointerInEdgeZone = false
    var heldTabs: [NiriWindow] = []
    var pulledStripEnd: Side?
    var originClosedToward: Side?
    var landing: LandingSlot?
    var mateHeight: MateHeight?
    var keptWidths: KeptWidths?
    var pointerHold: PointerHold?
    var floatingFrame: CGRect?
    var narrowedSlot: NarrowedSlot?
    var carry: Carry?

    mutating func endSideDwell() {
        if dwell?.region != .centre {
            dwell = nil
        }
    }

    mutating func endCentreDwell() {
        if dwell?.region == .centre {
            dwell = nil
        }
    }

    mutating func setHome(columnId: NodeId, inStack: Bool) {
        homeColumnId = columnId
        home = inStack ? .stackSlot : .origin
    }
}

extension LiveColumnMove.OriginalSlot {
    init(of column: NiriContainer, at index: Int, windowSizing: LiveColumnMove.WindowSizing) {
        self.init(
            columnId: column.id,
            index: index,
            displayMode: column.displayMode,
            activeTileIdx: column.activeTileIdx,
            windowSizing: windowSizing
        )
    }
}

struct NiriInteractionContext {
    let workspaceId: WorkspaceDescriptor.ID
    let motion: MotionSnapshot
    let workingFrame: CGRect
    let gaps: CGFloat
    let orientation: Monitor.Orientation

    var predictsVerticalTransfer = false

    var primaryOrigin: CGFloat {
        orientation == .horizontal ? workingFrame.minX : workingFrame.minY
    }

    var primaryEnd: CGFloat {
        orientation == .horizontal ? workingFrame.maxX : workingFrame.maxY
    }

    var primarySpan: CGFloat {
        orientation == .horizontal ? workingFrame.width : workingFrame.height
    }

    var secondarySpan: CGFloat {
        orientation == .horizontal ? workingFrame.height : workingFrame.width
    }

    func primaryCoordinate(of point: CGPoint) -> CGFloat {
        orientation == .horizontal ? point.x : point.y
    }

    func secondaryCoordinate(of point: CGPoint) -> CGFloat {
        orientation == .horizontal ? point.y : point.x
    }

    func point(primary: CGFloat, secondary: CGFloat) -> CGPoint {
        orientation == .horizontal
            ? CGPoint(x: primary, y: secondary)
            : CGPoint(x: secondary, y: primary)
    }

    func primaryStart(of frame: CGRect) -> CGFloat {
        orientation == .horizontal ? frame.minX : frame.minY
    }

    func primaryEnd(of frame: CGRect) -> CGFloat {
        orientation == .horizontal ? frame.maxX : frame.maxY
    }

    func primarySpan(of frame: CGRect) -> CGFloat {
        orientation == .horizontal ? frame.width : frame.height
    }

    var sizingGeometry: NiriSizingGeometry {
        NiriSizingGeometry(workingFrame: workingFrame, gaps: gaps, orientation: orientation)
    }

    func oriented(_ orientation: Monitor.Orientation) -> NiriInteractionContext {
        NiriInteractionContext(
            workspaceId: workspaceId,
            motion: motion,
            workingFrame: workingFrame,
            gaps: gaps,
            orientation: orientation
        )
    }
}

struct NiriWorkspaceDestination {
    let workspaceId: WorkspaceDescriptor.ID
    let orientation: Monitor.Orientation
}

struct NiriGestureMomentumPlan {
    struct Landing {
        let finalOffset: Double
        let normalizedActiveColumn: Int
    }

    private let positions: [Double]
    private let viewportSpan: Double
    private let viewStartBounds: ClosedRange<Double>
    private let sizeKeyPath: KeyPath<NiriContainer, CGFloat>

    init?(
        columns: [NiriContainer],
        gap: CGFloat,
        viewportSpan: Double,
        totalContentSpan: Double,
        sizeKeyPath: KeyPath<NiriContainer, CGFloat>,
        viewStartBounds: ClosedRange<Double>? = nil
    ) {
        guard !columns.isEmpty,
              totalContentSpan.isFinite,
              totalContentSpan > 0,
              viewportSpan.isFinite,
              viewportSpan > 0
        else {
            return nil
        }

        let gap = Double(gap)
        var positions: [Double] = []
        positions.reserveCapacity(columns.count)
        var runningPosition = 0.0
        for column in columns {
            positions.append(runningPosition)
            runningPosition += Double(column[keyPath: sizeKeyPath]) + gap
        }
        self.positions = positions
        self.viewportSpan = viewportSpan
        self.viewStartBounds = viewStartBounds ?? (0 ... max(0, totalContentSpan - viewportSpan))
        self.sizeKeyPath = sizeKeyPath
    }

    func landing(columns: [NiriContainer], activeIndex: Int, currentOffset: Double) -> Landing {
        let previousActiveColumn = activeIndex.clamped(to: 0 ... columns.count - 1)
        let previousActivePosition = positions[previousActiveColumn]
        let rawViewStart = previousActivePosition + currentOffset
        let viewStart = rawViewStart.clamped(to: viewStartBounds)
        let viewEnd = viewStart + viewportSpan

        let currentContainerSpan = max(0, Double(columns[previousActiveColumn][keyPath: sizeKeyPath]))
        let currentColumnOverlap = visibleOverlap(
            start: previousActivePosition,
            end: previousActivePosition + currentContainerSpan,
            viewStart: viewStart,
            viewEnd: viewEnd
        )
        let normalizedActiveColumn: Int
        if currentContainerSpan > 0, currentColumnOverlap + 0.001 >= currentContainerSpan / 2.0 {
            normalizedActiveColumn = previousActiveColumn
        } else {
            normalizedActiveColumn = bestVisibleColumn(
                columns: columns,
                previousActiveColumn: previousActiveColumn,
                viewStart: viewStart,
                viewEnd: viewEnd
            )
        }

        let normalizedActivePosition = positions[normalizedActiveColumn]
        return Landing(
            finalOffset: viewStart - normalizedActivePosition,
            normalizedActiveColumn: normalizedActiveColumn
        )
    }

    private func bestVisibleColumn(
        columns: [NiriContainer],
        previousActiveColumn: Int,
        viewStart: Double,
        viewEnd: Double
    ) -> Int {
        let viewportCenter = viewStart + viewportSpan / 2.0
        var bestIndex = previousActiveColumn
        var bestOverlap = -Double.infinity
        var bestCenterDistance = Double.infinity

        for (index, column) in columns.enumerated() {
            let columnStart = positions[index]
            let columnSpan = max(0, Double(column[keyPath: sizeKeyPath]))
            let columnEnd = columnStart + columnSpan
            let overlap = visibleOverlap(
                start: columnStart,
                end: columnEnd,
                viewStart: viewStart,
                viewEnd: viewEnd
            )
            let centerDistance = abs((columnStart + columnEnd) / 2.0 - viewportCenter)

            if overlap > bestOverlap + 0.001 ||
                (abs(overlap - bestOverlap) <= 0.001 && centerDistance < bestCenterDistance)
            {
                bestIndex = index
                bestOverlap = overlap
                bestCenterDistance = centerDistance
            }
        }
        return bestIndex
    }

    private func visibleOverlap(
        start: Double,
        end: Double,
        viewStart: Double,
        viewEnd: Double
    ) -> Double {
        max(0, min(end, viewEnd) - max(start, viewStart))
    }
}

struct NiriGestureSnapPlan {
    struct Point {
        let viewPos: Double
        let columnIndex: Int
        var isOverscrollBoundary = false
    }

    struct Geometry {
        let areas: ViewportFittingAreas
        let gap: CGFloat
        let gaps: Double
        let viewSpan: Double
        let sizeKeyPath: KeyPath<NiriContainer, CGFloat>
        let isCentering: Bool
        let viewport: NiriViewportGeometry
        private let centerOnOverflow: Bool

        init(
            viewport: NiriViewportGeometry,
            centerMode: CenterFocusedColumn,
            alwaysCenterSingleColumn: Bool,
            columnCount: Int
        ) {
            let areas = ViewportFittingAreas(geometry: viewport)
            self.areas = areas
            self.viewport = viewport
            gap = viewport.gap
            isCentering = centerMode == .always || (alwaysCenterSingleColumn && columnCount <= 1)
            viewSpan = Double(areas.viewSpan)
            gaps = Double(viewport.gap)
            sizeKeyPath = areas.orientation.renderedSpanKeyPath
            centerOnOverflow = centerMode == .onOverflow
        }

        func centeredViewPosition(containerPosition: Double, column: NiriContainer) -> Double {
            let mode = column.effectiveSizingMode
            guard !mode.isFullscreen else { return containerPosition }

            let containerSpan = Double(column[keyPath: sizeKeyPath])
            let area = areas.area(for: mode)
            let areaSpan = Double(areas.span(of: area))
            let leadingStrut = Double(areas.origin(of: area))
            if areaSpan <= containerSpan {
                return containerPosition - leadingStrut
            }
            return containerPosition - (areaSpan - containerSpan) / 2.0 - leadingStrut
        }

        func snapPair(
            containerPosition: Double,
            column: NiriContainer,
            previousContainerSpan: Double?,
            nextContainerSpan: Double?
        ) -> (leading: Double, trailing: Double) {
            let containerSpan = Double(column[keyPath: sizeKeyPath])
            let mode = column.effectiveSizingMode

            if mode.isFullscreen {
                return (containerPosition, containerPosition + containerSpan)
            }

            let area = areas.area(for: mode)
            let areaSpan = Double(areas.span(of: area))
            let leadingStrut = Double(areas.origin(of: area))
            let trailingStrut = viewSpan - areaSpan - leadingStrut
            let padding = mode.isMaximized ? 0 : ((areaSpan - containerSpan) / 2.0).clamped(to: 0 ... gaps)
            let center = if areaSpan <= containerSpan {
                containerPosition - leadingStrut
            } else {
                containerPosition - (areaSpan - containerSpan) / 2.0 - leadingStrut
            }

            let leading = isOverflowing(nextContainerSpan, containerSpan: containerSpan, areaSpan: areaSpan)
                ? center
                : containerPosition - padding - leadingStrut
            let trailing = isOverflowing(previousContainerSpan, containerSpan: containerSpan, areaSpan: areaSpan)
                ? center + viewSpan
                : containerPosition + containerSpan + padding + trailingStrut
            return (leading, trailing)
        }

        private func isOverflowing(_ adjacentSpan: Double?, containerSpan: Double, areaSpan: Double) -> Bool {
            guard centerOnOverflow, let adjacentSpan else { return false }
            return adjacentSpan + 3.0 * gaps + containerSpan > areaSpan
        }
    }

    let geometry: Geometry
    private var points: [Point] = []

    init(geometry: Geometry) {
        self.geometry = geometry
    }

    mutating func appendCenteredPoints(in columns: [NiriContainer]) {
        var containerPosition = 0.0
        for (index, column) in columns.enumerated() {
            let viewPos = geometry.centeredViewPosition(containerPosition: containerPosition, column: column)
            appendPoint(viewPos, columnIndex: index)
            containerPosition += Double(column[keyPath: geometry.sizeKeyPath]) + geometry.gaps
        }
    }

    mutating func appendBoundedPoints(in columns: [NiriContainer], bounds: (leading: Double, trailing: Double)) {
        var containerPosition = 0.0
        for (idx, col) in columns.enumerated() {
            let pair = geometry.snapPair(
                containerPosition: containerPosition,
                column: col,
                previousContainerSpan: idx > 0
                    ? Double(columns[idx - 1][keyPath: geometry.sizeKeyPath])
                    : nil,
                nextContainerSpan: idx + 1 < columns.count
                    ? Double(columns[idx + 1][keyPath: geometry.sizeKeyPath])
                    : nil
            )
            appendPair(pair, columnIndex: idx, bounds: bounds)

            containerPosition += Double(col[keyPath: geometry.sizeKeyPath]) + geometry.gaps
        }
    }

    private mutating func appendPair(
        _ pair: (leading: Double, trailing: Double),
        columnIndex: Int,
        bounds: (leading: Double, trailing: Double)
    ) {
        if bounds.leading < pair.leading, pair.leading < bounds.trailing {
            appendPoint(pair.leading, columnIndex: columnIndex)
        }

        let trailingViewPos = pair.trailing - geometry.viewSpan
        if bounds.leading < trailingViewPos, trailingViewPos < bounds.trailing {
            appendPoint(trailingViewPos, columnIndex: columnIndex)
        }
    }

    mutating func appendPoint(_ viewPos: Double, columnIndex: Int, isOverscrollBoundary: Bool = false) {
        guard viewPos.isFinite else { return }
        points.append(Point(
            viewPos: viewPos, columnIndex: columnIndex, isOverscrollBoundary: isOverscrollBoundary
        ))
    }

    mutating func closestPoint(to projectedViewPos: Double) -> Point? {
        points.sort { $0.viewPos < $1.viewPos }
        return points.min(by: { abs($0.viewPos - projectedViewPos) < abs($1.viewPos - projectedViewPos) })
    }
}
