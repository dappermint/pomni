// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

struct MouseContainment {
    let layout: [MonitorRoutingSettings]
    let monitors: [Monitor]

    enum Verdict: Equatable {
        case allow
        case wall(clamped: CGPoint)
    }

    func evaluate(
        location: CGPoint,
        source: Monitor,
        destination: Monitor,
        margin: CGFloat
    ) -> Verdict {
        guard source.id != destination.id else { return .allow }
        guard MonitorRouting.completeLayout(layout, for: monitors) != nil else { return .allow }
        guard let direction = Self.physicalDirection(from: source, to: destination) else { return .allow }

        switch MonitorRouting.gridAdjacent(
            from: source,
            direction: direction,
            layout: layout,
            monitors: monitors,
            wrapAround: false
        ) {
        case let .monitor(routed) where routed.id == destination.id:
            return .allow
        case .fallBackToMacOS:
            return .allow
        case .monitor,
             .edge:
            break
        }

        guard isReachable(from: source, to: destination) else {
            return .allow
        }

        return .wall(clamped: Self.clamped(location, inside: source.frame, margin: margin))
    }

    private static func physicalDirection(from source: Monitor, to destination: Monitor) -> Direction? {
        let dx = destination.frame.center.x - source.frame.center.x
        let dy = destination.frame.center.y - source.frame.center.y
        let absX = abs(dx)
        let absY = abs(dy)

        guard absX != absY else { return nil }
        if absX > absY {
            return dx > 0 ? .right : .left
        }
        return dy > 0 ? .up : .down
    }

    private func isReachable(
        from source: Monitor,
        to destination: Monitor
    ) -> Bool {
        let directions: [Direction] = [.left, .right, .up, .down]
        var visited = Set<Monitor.ID>()
        var pending = [source]
        visited.insert(source.id)

        while let current = pending.first {
            pending.removeFirst()
            if current.id == destination.id {
                return true
            }
            for direction in directions {
                switch MonitorRouting.gridAdjacent(
                    from: current,
                    direction: direction,
                    layout: layout,
                    monitors: monitors,
                    wrapAround: false
                ) {
                case let .monitor(next) where visited.insert(next.id).inserted:
                    pending.append(next)
                case .monitor,
                     .edge,
                     .fallBackToMacOS:
                    break
                }
            }
        }

        return false
    }

    private static func clamped(_ point: CGPoint, inside frame: CGRect, margin: CGFloat) -> CGPoint {
        let inset = margin + 1
        return CGPoint(
            x: MouseWarpGeometry.clampedCoordinate(
                point.x,
                min: frame.minX,
                max: frame.maxX,
                inset: inset
            ),
            y: MouseWarpGeometry.clampedCoordinate(
                point.y,
                min: frame.minY,
                max: frame.maxY,
                inset: inset
            )
        )
    }
}

let niriWheelScrollTickAmount: CGFloat = 120.0

struct MouseInputState {
    enum InteractionSource: Hashable {
        case mouse(MouseEventHandler.MouseButton)
        case trackpadGesture

        var mouseButton: MouseEventHandler.MouseButton? {
            if case let .mouse(button) = self { button } else { nil }
        }
    }

    struct ModifierMouseResize {
        let token: WindowToken
        let workspaceId: WorkspaceDescriptor.ID
        let monitorId: Monitor.ID
        let monitorRevision: UInt64
        var appliedLocation: CGPoint
        var pendingLocation: CGPoint?
        var hasDisplayLink = false
        var didChange = false
    }

    struct LockedGestureContext {
        let workspaceId: WorkspaceDescriptor.ID
        let monitorId: Monitor.ID
        let fingerCount: Int
        let columnScrollCandidate: Bool
        let columnScrollAxis: WorkspaceSwipeAxis
        let workspaceAxis: WorkspaceSwipeAxis?
        let overviewAction: OverviewGestureAction?
        let windowGestureTarget: WindowToken?
        var waitsForFourthContact = false
        let startLocation: CGPoint
        var contactSession: MultitouchContactSession?
    }

    enum GesturePhase {
        case idle
        case armed
        case committed
    }

    enum NativeTitleBarDragPhase: Equatable {
        case armed
        case dragging
        case awaitingFrameChange
        case awaitingFrameWrite
        case awaitingCorrection
    }

    struct NativeTitleBarDrag: Equatable {
        let token: WindowToken
        var phase: NativeTitleBarDragPhase = .armed
        var targetWasRejected = false
        var receivedFrameChange = false
        var pendingExcludedCorrection = false
        var issuedUnreadableCorrection = false
        var terminalFailureRetryRequestId: AXFrameRequestId?
        var adoptionStartFrame: CGRect?
        var pendingWriteStartFrame: CGRect?
        var lateResize = false
        var pressFrame: CGRect?
        var liveStartFrame: CGRect?
        var liveDrag = false
        var liveDragDeclined = false
        var liveDragHandedOver = false
        var canStartLiveNiriDrag = false
        var pointerWasDragged = false
        var pressLocation: CGPoint?
        var releaseLocation: CGPoint?
    }

    enum LiveEdge: Equatable {
        case leading
        case trailing
    }

    struct LiveEdgeScroll {
        let edge: LiveEdge
        let workspaceId: WorkspaceDescriptor.ID
        let enteredAt: TimeInterval
        var delayTimer: Timer?
        var isScrolling = false
        var hopping = false
        var hopsDone = false
        var strip: (columns: [LiveColumnMove.StripColumn], viewOffset: CGFloat)?
        var stripContext: NiriInteractionContext?
    }

    struct LiveEdgeZoneHold {
        let edge: LiveEdge
        let primaryPosition: CGFloat

        func isPassed(by primaryPosition: CGFloat) -> Bool {
            edge == .leading ? primaryPosition < self.primaryPosition : primaryPosition > self.primaryPosition
        }
    }

    struct LivePointerSample {
        let location: CGPoint
        let time: TimeInterval
    }

    struct CarriedWindow {
        let token: WindowToken
        let anchorLocation: CGPoint
        let startFrame: CGRect
    }

    struct LiveDropScroll {
        let token: WindowToken
        let workspaceId: WorkspaceDescriptor.ID
    }

    struct NativeResizeStart {
        let token: WindowToken
        let frame: CGRect
        let location: CGPoint
        var wasDragged = false
        var hasDeferredFrameChange = false
    }

    enum NativeResizeStartRejection {
        case sizeWrite
        case frameMismatch
    }

    struct NativeResizeCorrection {
        let token: WindowToken
        var issuedUnreadableCorrection = false
        var needsFrameWriteRecheck = false
        var issuedTerminalFailureCorrection = false
    }

    struct NativeCrossDisplayMove {
        let token: WindowToken
        let workspaceId: WorkspaceDescriptor.ID
        let startFrame: CGRect
        var wasDragged = false
        var releaseLocation: CGPoint?
    }

    var eventTap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var eventTapRunLoop: CFRunLoop?
    var moveTap: CFMachPort?
    var moveTapRunLoopSource: CFRunLoopSource?
    var moveTapDeliversMouseMoved = false
    var currentHoveredEdges: ResizeEdge = []
    var isResizing: Bool = false
    var isMoving: Bool = false
    var liveDragTracedDecline: String?
    var liveDropScroll: LiveDropScroll?
    var deferredClickScroll: WindowToken?
    var fusionDoubleClickSpans: [NodeId: FusionDoubleClickSpan] = [:]
    var liveDragLayoutStart: NiriLayoutChangeStart?
    var activeInteractionSource: InteractionSource?
    var activeInteractionButton: MouseEventHandler.MouseButton? {
        get { activeInteractionSource?.mouseButton }
        set { activeInteractionSource = newValue.map { .mouse($0) } }
    }

    var gestureOwnsWindowInteraction: Bool {
        activeInteractionSource == .trackpadGesture
    }

    var resizeLayout: LayoutType?
    var modifierMouseResize: ModifierMouseResize?
    var moveLayout: LayoutType?
    var modifierDropFrame: CGRect?
    var awaitsNativeTitleBarDragTarget = false
    var nativeTitleBarDragPressTimestamp: CGEventTimestamp?
    var nativeTitleBarDragFallbackToken: WindowToken?
    var nativeTitleBarDragFallbackReleased = false
    var nativeTitleBarDrag: NativeTitleBarDrag?
    var leftPressLocation: CGPoint?
    var leftPressModifiers: CGEventFlags = []
    var leftPressWasDragged = false
    var leftReleaseLocation: CGPoint?
    var nativeResizeStart: NativeResizeStart?
    var nativeResizeStartRejections: [WindowToken: NativeResizeStartRejection] = [:]
    var nativeResizeCorrectionsByWindowId: [Int: NativeResizeCorrection] = [:]
    var nativeCrossDisplayMove: NativeCrossDisplayMove?

    var gestureSurfaceAspectRatio: CGFloat = 1
    var gestureStartX: CGFloat = 0.0
    var gestureStartY: CGFloat = 0.0
    var gestureLastAverageX: CGFloat = 0.0
    var gestureLastAverageY: CGFloat = 0.0
    var gestureLastTimestamp: TimeInterval = 0
    var lockedGestureContext: LockedGestureContext?
    var activeGestureMode: TrackpadGestureMode?
    var gestureFingerCountMismatchSince: TimeInterval?
    var viewportGestureSessionID: AnimationDriver.GestureSessionID?
    var workspaceSwipeFired = false
    var workspaceSwipeSensitivity: CGFloat = 1
    let workspaceSwipeTracker = SwipeTracker()
    var suppressGestureStartUntilAllTouchesLift = false {
        didSet { droppedGestureContext = nil }
    }

    var droppedGestureContext: LockedGestureContext?
    var contactSessions = MultitouchContactSessions()
    var consumedTrackpadSessions: [UInt64: MultitouchContactSession] = [:]
    var horizontalWheelTracker = NiriScrollTracker(tick: niriWheelScrollTickAmount)
    var verticalWheelTracker = NiriScrollTracker(tick: niriWheelScrollTickAmount)
}

struct TapFilterInputs: Equatable {
    var capturedInteractionButton: MouseEventHandler.MouseButton?
    var capturedOtherMouseButton: Int64?
    var gesturePhase = MouseInputState.GesturePhase.idle
    var consumeTrackpadScrollUntilAllTouchesLift = false
    var suppressTrackpadMomentumScroll = false
}

struct LiveDragPointer {
    var location: CGPoint?
    var samples: [MouseInputState.LivePointerSample] = []
}

struct LiveDragSession {
    var carriedWindow: MouseInputState.CarriedWindow?
    var referenceOffset: CGFloat?
    var edgeScroll: MouseInputState.LiveEdgeScroll?
    var edgeZoneHold: MouseInputState.LiveEdgeZoneHold?
    var hoverTimer: Timer?
    var followUp: Timer?
    var tracedView: LiveStripTrace?
}

struct LiveStripTrace: Equatable {
    struct Lock: Equatable {
        let windowIds: [Int]?
        let side: LiveColumnMove.Side
    }

    struct Column: Equatable {
        let windowIds: [Int]
        let isHomeSpot: Bool
        let isDropSpace: Bool
        let minX: Int
        let maxX: Int
    }

    let label: String
    let workspaceId: WorkspaceDescriptor.ID
    let activeColumnIndex: Int
    let viewOffset: String
    let liveOffset: String?
    let lock: Lock?
    let columns: [Column]
    let phase: LiveColumnMove.Phase?

    var view: String {
        let lockText = lock.map { lock in
            "\(lock.windowIds.map(Self.ids) ?? "?")/\(lock.side)"
        } ?? "none"
        let columnsText = columns.map { column in
            let ids = Self.ids(column.windowIds)
            let name = column.isHomeSpot ? "*\(ids)" : column.isDropSpace ? "_" : ids
            return "\(name)@\(column.minX)-\(column.maxX)"
        }
        return "ws=\(workspaceId) active=\(activeColumnIndex) "
            + "off=\(viewOffset) live=\(liveOffset ?? "-") "
            + "lock=\(lockText) cols=[\(columnsText.joined(separator: ","))] phase=\(phase.map { "\($0)" } ?? "-")"
    }

    private static func ids(_ windowIds: [Int]) -> String {
        windowIds.map(String.init).joined(separator: "+")
    }
}

enum MouseWarpGeometry {
    static let cornerSafetyInset: CGFloat = 16

    enum Edge: Equatable {
        case left
        case right
        case top
        case bottom
    }

    struct Crossing: Equatable {
        let direction: Direction
        let entryEdge: Edge
        let ratio: CGFloat
    }

    struct Mapping: Equatable {
        let alignment: MouseWarpAlignment
        let sourceLength: CGFloat
        let scale: CGFloat

        init(alignment: MouseWarpAlignment, sourceLength: CGFloat, scale: CGFloat) {
            self.alignment = alignment
            self.sourceLength = sourceLength
            self.scale = scale
        }

        init(
            alignment: MouseWarpAlignment,
            sourceFrame: CGRect,
            sourceSize: CGSize?,
            targetFrame: CGRect,
            targetSize: CGSize?,
            direction: Direction
        ) {
            let horizontal = direction == .left || direction == .right
            let sourceLength = horizontal ? sourceFrame.height : sourceFrame.width
            let targetLength = horizontal ? targetFrame.height : targetFrame.width
            var scale: CGFloat = 1
            if alignment != .proportional, let sourceSize, let targetSize {
                let sourceMillimeters = horizontal ? sourceSize.height : sourceSize.width
                let targetMillimeters = horizontal ? targetSize.height : targetSize.width
                if sourceLength > 0, targetLength > 0, targetMillimeters > 0 {
                    scale = (sourceMillimeters / sourceLength) / (targetMillimeters / targetLength)
                }
            }
            self.init(alignment: alignment, sourceLength: sourceLength, scale: scale)
        }

        func targetRatio(_ ratio: CGFloat, targetLength: CGFloat) -> CGFloat {
            guard targetLength > 0 else { return ratio }
            let fromStart = ratio * sourceLength
            switch alignment {
            case .proportional: return ratio
            case .start: return fromStart * scale / targetLength
            case .center: return (targetLength / 2 + (fromStart - sourceLength / 2) * scale) / targetLength
            case .end: return (targetLength - (sourceLength - fromStart) * scale) / targetLength
            }
        }
    }

    static func crossing(location: CGPoint, frame: CGRect, margin: CGFloat) -> Crossing? {
        if location.x <= frame.minX + margin {
            return crossing(toward: .left, location: location, frame: frame)
        }
        if location.x >= frame.maxX - margin {
            return crossing(toward: .right, location: location, frame: frame)
        }
        if location.y >= frame.maxY - margin {
            return crossing(toward: .up, location: location, frame: frame)
        }
        if location.y <= frame.minY + margin {
            return crossing(toward: .down, location: location, frame: frame)
        }
        return nil
    }

    static func crossing(toward direction: Direction, location: CGPoint, frame: CGRect) -> Crossing {
        switch direction {
        case .left: Crossing(direction: .left, entryEdge: .right, ratio: yRatio(location, frame))
        case .right: Crossing(direction: .right, entryEdge: .left, ratio: yRatio(location, frame))
        case .up: Crossing(direction: .up, entryEdge: .bottom, ratio: xRatio(location, frame))
        case .down: Crossing(direction: .down, entryEdge: .top, ratio: xRatio(location, frame))
        }
    }

    static func destinationPoint(
        from source: Monitor,
        to target: Monitor,
        crossing: Crossing,
        alignment: MouseWarpAlignment,
        margin: CGFloat
    ) -> CGPoint {
        destinationPoint(
            on: target.frame,
            entryEdge: crossing.entryEdge,
            ratio: crossing.ratio,
            mapping: Mapping(
                alignment: alignment,
                sourceFrame: source.frame,
                sourceSize: source.physicalSize,
                targetFrame: target.frame,
                targetSize: target.physicalSize,
                direction: crossing.direction
            ),
            margin: margin
        )
    }

    static func destinationPoint(
        on frame: CGRect,
        entryEdge: Edge,
        ratio: CGFloat,
        mapping: Mapping,
        margin: CGFloat
    ) -> CGPoint {
        let targetLength = entryEdge == .left || entryEdge == .right ? frame.height : frame.width
        return destinationPoint(
            on: frame,
            entryEdge: entryEdge,
            ratio: mapping.targetRatio(ratio, targetLength: targetLength),
            margin: margin
        )
    }

    static func destinationPoint(on frame: CGRect, entryEdge: Edge, ratio: CGFloat, margin: CGFloat) -> CGPoint {
        let clampedRatio = min(max(ratio, 0), 1)
        let edgeInset = max(1, margin + 1)
        let tangentInset = max(edgeInset, cornerSafetyInset)

        switch entryEdge {
        case .left,
             .right:
            let x = clampedCoordinate(
                entryEdge == .left ? frame.minX + edgeInset : frame.maxX - edgeInset,
                min: frame.minX,
                max: frame.maxX,
                inset: edgeInset
            )
            let y = clampedCoordinate(
                frame.maxY - (clampedRatio * frame.height),
                min: frame.minY,
                max: frame.maxY,
                inset: tangentInset
            )
            return CGPoint(x: x, y: y)
        case .top,
             .bottom:
            let x = clampedCoordinate(
                frame.minX + (clampedRatio * frame.width),
                min: frame.minX,
                max: frame.maxX,
                inset: tangentInset
            )
            let y = clampedCoordinate(
                entryEdge == .top ? frame.maxY - edgeInset : frame.minY + edgeInset,
                min: frame.minY,
                max: frame.maxY,
                inset: edgeInset
            )
            return CGPoint(x: x, y: y)
        }
    }

    static func clampedCoordinate(
        _ value: CGFloat,
        min minValue: CGFloat,
        max maxValue: CGFloat,
        inset: CGFloat
    ) -> CGFloat {
        let lower = minValue + inset
        let upper = maxValue - inset
        guard minValue < maxValue, lower <= upper else {
            return (minValue + maxValue) / 2
        }
        return min(max(value, lower), upper)
    }

    private static func yRatio(_ point: CGPoint, _ frame: CGRect) -> CGFloat {
        guard frame.height > 0 else { return 0.5 }
        return (frame.maxY - point.y) / frame.height
    }

    private static func xRatio(_ point: CGPoint, _ frame: CGRect) -> CGFloat {
        guard frame.width > 0 else { return 0.5 }
        return (point.x - frame.minX) / frame.width
    }
}

@MainActor
final class MouseWarpHandler: NSObject {
    struct State {
        var cooldownTimer: Timer?
        var isWarping = false
        var lastMonitorId: Monitor.ID?
        var lastSampleAt: Date?
    }

    static let cooldownSeconds: TimeInterval = 0.05

    weak var controller: WMController?
    var state = State()
    var activeDisplayBounds: (CGDirectDisplayID) -> CGRect? = { displayId in
        guard CGDisplayIsActive(displayId) == 1 else { return nil }
        let bounds = CGDisplayBounds(displayId)
        guard !bounds.isNull,
              !bounds.isEmpty,
              bounds.origin.x.isFinite,
              bounds.origin.y.isFinite,
              bounds.width.isFinite,
              bounds.height.isFinite
        else { return nil }
        return bounds
    }

    var warpCursor: (CGPoint) -> CGError = { CGWarpMouseCursorPosition($0) }
    var postMouseMovedEvent: (CGPoint) -> Void = { point in
        if let moveEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) {
            moveEvent.post(tap: .cghidEventTap)
        }
    }

    init(controller: WMController) {
        self.controller = controller
        super.init()
    }

    func setup() {
        if let source = CGEventSource(stateID: .combinedSessionState) {
            source.localEventsSuppressionInterval = 0.0
        }
    }

    func cleanup() {
        state.cooldownTimer?.invalidate()
        state.cooldownTimer = nil
        state.isWarping = false
        state.lastMonitorId = nil
        state.lastSampleAt = nil
    }

    func resetTransientState() {
        state.cooldownTimer?.invalidate()
        state.cooldownTimer = nil
        state.isWarping = false
        state.lastMonitorId = nil
        state.lastSampleAt = nil
    }

    func handleMouseWarpMoved(at location: CGPoint) {
        guard let controller else { return }
        guard !state.isWarping else { return }
        guard controller.isEnabled else { return }
        guard controller.settings.pointer.enabled else { return }

        let monitors = controller.workspaceManager.monitors
        guard monitors.count > 1 else { return }

        let margin = CGFloat(controller.settings.pointer.margin)

        if attemptContainment(location: location, monitors: monitors, margin: margin, aligningCrossings: true) { return
        }

        if let currentMonitor = monitors.first(where: { $0.frame.contains(location) }) {
            let previousMonitorId = state.lastMonitorId
            state.lastMonitorId = currentMonitor.id
            state.lastSampleAt = Date()
            if previousMonitorId != currentMonitor.id,
               let previousMonitor = previousMonitorId.flatMap(controller.workspaceManager.monitor(byId:)),
               alignNativeCrossing(from: previousMonitor, to: currentMonitor, location: location, margin: margin)
            {
                return
            }
            _ = attemptWarp(from: currentMonitor, location: location, margin: margin)
            return
        }

        guard let lastMonitorId = state.lastMonitorId,
              let lastMonitor = controller.workspaceManager.monitor(byId: lastMonitorId)
        else { return }
        _ = attemptWarp(from: lastMonitor, location: location, margin: margin)
    }

    func notePointerEdgeCrossing(to target: Monitor.ID) {
        guard let controller else { return }
        state.lastMonitorId = target
        state.lastSampleAt = Date()
        _ = controller.workspaceManager.setInteractionMonitor(target)
    }

    private func attemptWarp(from sourceMonitor: Monitor, location: CGPoint, margin: CGFloat) -> Bool {
        guard let controller else { return false }
        guard let crossing = MouseWarpGeometry.crossing(
            location: location,
            frame: sourceMonitor.frame,
            margin: margin
        ) else {
            return false
        }
        guard let target = controller.workspaceManager.adjacentMonitor(
            from: sourceMonitor.id,
            direction: crossing.direction
        ) else {
            return false
        }
        return warp(from: sourceMonitor, to: target, crossing: crossing, margin: margin)
    }

    private func alignNativeCrossing(
        from source: Monitor,
        to current: Monitor,
        location: CGPoint,
        margin: CGFloat
    ) -> Bool {
        guard let controller, controller.settings.pointer.crossingAlignmentUntracked != .proportional else {
            return false
        }
        let manager = controller.workspaceManager
        let grid = manager.monitorRoutingGrid()
        guard let direction = Self.routedDirection(
            into: current.id,
            from: source.id,
            preferring: Self.exitDirection(of: location, from: source.frame),
            via: { manager.adjacentMonitor(from: source.id, direction: $0, grid: grid)?.id }
        ) else { return false }
        let crossing = MouseWarpGeometry.crossing(toward: direction, location: location, frame: source.frame)
        return warp(from: source, to: current, crossing: crossing, margin: margin)
    }

    private static func exitDirection(of point: CGPoint, from frame: CGRect) -> Direction {
        let distances: [(Direction, CGFloat)] = [
            (.left, max(0, frame.minX - point.x)),
            (.right, max(0, point.x - frame.maxX)),
            (.down, max(0, frame.minY - point.y)),
            (.up, max(0, point.y - frame.maxY))
        ]
        return distances.max { $0.1 < $1.1 }?.0 ?? .right
    }

    private static func routedDirection(
        into target: Monitor.ID,
        from _: Monitor.ID,
        preferring preferred: Direction,
        via adjacent: (Direction) -> Monitor.ID?
    ) -> Direction? {
        if adjacent(preferred) == target { return preferred }
        for direction in [Direction.left, .right, .up, .down] where direction != preferred {
            if adjacent(direction) == target { return direction }
        }
        return nil
    }

    private func warp(
        from sourceMonitor: Monitor,
        to target: Monitor,
        crossing: MouseWarpGeometry.Crossing,
        margin: CGFloat
    ) -> Bool {
        guard let controller else { return false }
        let destination = MouseWarpGeometry.destinationPoint(
            from: sourceMonitor, to: target, crossing: crossing,
            alignment: controller.settings.pointer.crossingAlignmentUntracked, margin: margin
        )
        let warpPoint = ScreenCoordinateSpace.toWindowServer(point: destination)

        guard let targetBounds = activeDisplayBounds(target.displayId),
              targetBounds.contains(warpPoint)
        else {
            return false
        }

        let error = warpCursor(warpPoint)
        guard error == .success else {
            return false
        }

        state.isWarping = true
        state.lastMonitorId = target.id
        _ = controller.workspaceManager.setInteractionMonitor(target.id)
        postMouseMovedEvent(warpPoint)
        scheduleWarpCooldownReset()
        return true
    }

    private func attemptContainment(
        location: CGPoint,
        monitors: [Monitor],
        margin: CGFloat,
        aligningCrossings: Bool = false
    ) -> Bool {
        guard let controller else { return false }
        guard controller.settings.pointer.constrainToArrangement else { return false }
        guard controller.settings.monitors.routingMode == .custom else { return false }
        guard let sourceMonitorId = state.lastMonitorId,
              let source = controller.workspaceManager.monitor(byId: sourceMonitorId)
        else { return false }
        guard !source.frame.contains(location) else { return false }
        guard let destination = monitors.first(where: { $0.id != source.id && $0.frame.contains(location) }) else {
            return false
        }

        let now = Date()
        guard let lastSampleAt = state.lastSampleAt,
              now.timeIntervalSince(lastSampleAt) <= 1
        else {
            adoptContainmentDestination(destination, sampledAt: now)
            return true
        }

        switch MouseContainment(
            layout: MonitorRouting.layout(for: monitors, in: controller.settings.monitors.arrangements),
            monitors: monitors
        ).evaluate(
            location: location,
            source: source,
            destination: destination,
            margin: margin
        ) {
        case .allow:
            adoptContainmentDestination(destination, sampledAt: now)
            if aligningCrossings {
                _ = alignNativeCrossing(from: source, to: destination, location: location, margin: margin)
            }
        case let .wall(clamped):
            applyContainmentWall(clamped, source: source, destination: destination, sampledAt: now)
        }
        return true
    }

    private func applyContainmentWall(
        _ clamped: CGPoint,
        source: Monitor,
        destination: Monitor,
        sampledAt: Date
    ) {
        state.lastSampleAt = sampledAt
        let warpPoint = ScreenCoordinateSpace.toWindowServer(point: clamped)

        guard let sourceBounds = activeDisplayBounds(source.displayId),
              sourceBounds.contains(warpPoint)
        else {
            return
        }

        let error = warpCursor(warpPoint)
        guard error == .success else {
            return
        }

        state.isWarping = true
        postMouseMovedEvent(warpPoint)
        scheduleWarpCooldownReset()
    }

    private func adoptContainmentDestination(_ destination: Monitor, sampledAt: Date) {
        state.lastMonitorId = destination.id
        state.lastSampleAt = sampledAt
    }

    func noteProgrammaticCursorMove(to location: CGPoint) {
        guard let controller else { return }
        guard let monitor = controller.workspaceManager.monitors.first(where: { $0.frame.contains(location) }) else {
            return
        }
        state.lastMonitorId = monitor.id
        state.lastSampleAt = Date()
        state.isWarping = true
        scheduleWarpCooldownReset()
    }

    private func scheduleWarpCooldownReset() {
        state.cooldownTimer?.invalidate()
        state.cooldownTimer = Timer(
            fireAt: Date(timeIntervalSinceNow: MouseWarpHandler.cooldownSeconds),
            interval: 0,
            target: self,
            selector: #selector(handleWarpCooldownTimer(_:)),
            userInfo: nil,
            repeats: false
        )

        if let cooldownTimer = state.cooldownTimer {
            RunLoop.main.add(cooldownTimer, forMode: .common)
        }
    }

    @objc private func handleWarpCooldownTimer(_ timer: Timer) {
        timer.invalidate()
        guard state.cooldownTimer === timer else { return }
        handleCooldownExpiry()
    }

    func handleCooldownExpiry() {
        state.cooldownTimer?.invalidate()
        state.cooldownTimer = nil
        state.isWarping = false
        guard let controller else { return }
        guard controller.isEnabled else { return }
        guard controller.settings.pointer.enabled else { return }
        let monitors = controller.workspaceManager.monitors
        guard monitors.count > 1 else { return }
        let margin = CGFloat(controller.settings.pointer.margin)
        _ = attemptContainment(
            location: controller.currentMouseLocation(),
            monitors: monitors,
            margin: margin
        )
    }
}
