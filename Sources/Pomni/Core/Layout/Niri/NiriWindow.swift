// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
import QuartzCore

final class NiriWindow: NiriNode {
    var token: WindowToken

    var sizingMode: SizingMode = .normal

    var height: WeightedSize = .default {
        didSet {
            if oldValue != height {
                invalidateAxisSolveInputs()
            }
        }
    }

    var savedHeight: WeightedSize?

    var windowWidth: WeightedSize = .default {
        didSet {
            if oldValue != windowWidth {
                invalidateAxisSolveInputs()
            }
        }
    }

    var constraints: WindowSizeConstraints = .unconstrained {
        didSet {
            if oldValue != constraints {
                invalidateAxisSolveInputs()
            }
        }
    }

    var packingHints: ObservedPackingHints = .none {
        didSet {
            if oldValue != packingHints {
                invalidateAxisSolveInputs()
            }
        }
    }

    var liveSpanOverride: LiveSpanOverride? {
        didSet {
            if oldValue != liveSpanOverride {
                invalidateAxisSolveInputs()
            }
        }
    }

    var deferredMinimumOrientation: Monitor.Orientation?

    var resolvedHeight: CGFloat?

    var resolvedWidth: CGFloat?

    var heightFixedByConstraint: Bool = false

    var widthFixedByConstraint: Bool = false

    var lastFocusedTime: Date?

    var isHiddenInTabbedMode: Bool = false

    var moveXAnimation: MoveAnimation?
    var moveYAnimation: MoveAnimation?
    private enum SizeAnimations {
        case height(MoveAnimation)
        case width(MoveAnimation)
        case both(height: MoveAnimation, width: MoveAnimation)

        func offset(at time: TimeInterval, width: Bool) -> CGFloat {
            switch self {
            case let .height(animation): width ? 0 : animation.currentOffset(at: time)
            case let .width(animation): width ? animation.currentOffset(at: time) : 0
            case let .both(height, widthAnimation):
                if width {
                    widthAnimation.currentOffset(at: time)
                } else {
                    height.currentOffset(at: time)
                }
            }
        }

        func velocity(at time: TimeInterval, width: Bool) -> Double {
            switch self {
            case let .height(animation): width ? 0 : animation.currentVelocity(at: time)
            case let .width(animation): width ? animation.currentVelocity(at: time) : 0
            case let .both(height, widthAnimation):
                if width {
                    widthAnimation.currentVelocity(at: time)
                } else {
                    height.currentVelocity(at: time)
                }
            }
        }

        func completion(at time: TimeInterval) -> (height: Bool?, width: Bool?) {
            switch self {
            case let .height(animation): (animation.isComplete(at: time), nil)
            case let .width(animation): (nil, animation.isComplete(at: time))
            case let .both(height, width): (height.isComplete(at: time), width.isComplete(at: time))
            }
        }
    }

    private var sizeAnimations: SizeAnimations?
    private(set) var transferResize: TransferResize?

    func updateCrossingTiming(_ timing: SpringAnimation.UnitDecay) {
        transferResize?.timing = timing
    }

    func beginTransferResize(
        timing: SpringAnimation.UnitDecay,
        curve: CGFloat,
        orientation: Monitor.Orientation,
        crossing: TransferCrossing?
    ) {
        guard let previous = renderedFrame, sizingMode == .normal else { return }
        let horizontal = orientation == .horizontal
        if horizontal {
            moveYAnimation = nil
            moveYContainmentFrame = nil
            if heightAnimation != nil { heightAnimation = nil }
        } else {
            moveXAnimation = nil
            if widthAnimation != nil { widthAnimation = nil }
        }
        let stack = crossing == nil ? CGRect.zero : frame ?? previous
        transferResize = TransferResize(
            timing: timing, curve: curve, orientation: orientation,
            origin: horizontal ? previous.minY : previous.minX,
            span: horizontal ? previous.height : previous.width,
            crossing: crossing,
            stackedOrigin: horizontal ? stack.minY : stack.minX,
            stackedSpan: horizontal ? stack.height : stack.width
        )
    }

    var heightAnimation: MoveAnimation? {
        get {
            switch sizeAnimations {
            case let .height(animation): animation
            case let .both(animation, _): animation
            default: nil
            }
        }
        set { setSizeAnimation(newValue, width: false) }
    }

    var widthAnimation: MoveAnimation? {
        get {
            switch sizeAnimations {
            case let .width(animation): animation
            case let .both(_, animation): animation
            default: nil
            }
        }
        set { setSizeAnimation(newValue, width: true) }
    }

    private(set) var moveYContainmentFrame: CGRect?
    private(set) var columnExitOrientation: Monitor.Orientation?

    init(token: WindowToken) {
        self.token = token
        super.init()
    }

    override var size: CGFloat {
        get {
            switch height {
            case let .auto(weight): weight
            case .fixed,
                 .preset: 1.0
            }
        }
        set {
            height = .auto(weight: newValue)
        }
    }

    var isFullscreen: Bool {
        sizingMode == .fullscreen
    }

    var isMaximized: Bool {
        sizingMode == .maximized
    }

    func renderOffset(at time: TimeInterval = CACurrentMediaTime()) -> CGPoint {
        var offset = CGPoint.zero
        if let moveX = moveXAnimation {
            offset.x = moveX.currentOffset(at: time)
        }
        if let moveY = moveYAnimation {
            offset.y = moveY.currentOffset(at: time)
        }
        return offset
    }

    func animateMoveFrom(
        displacement: CGPoint,
        yContainmentFrame: CGRect? = nil,
        leavingColumnIn orientation: Monitor.Orientation? = nil,
        clock: AnimationClock? = nil,
        startTime: TimeInterval? = nil,
        config: SpringConfig = .default,
        displayRefreshRate: Double = 60.0,
        animated: Bool
    ) {
        guard animated else {
            stopMoveAnimations()
            return
        }

        let now = startTime ?? clock?.now() ?? CACurrentMediaTime()
        let currentOffset = renderOffset(at: now)
        let currentVelX = moveXAnimation?.currentVelocity(at: now) ?? 0
        let currentVelY = moveYAnimation?.currentVelocity(at: now) ?? 0

        if displacement.x != 0 {
            let totalOffsetX = displacement.x + currentOffset.x
            let anim = SpringAnimation(
                from: 1,
                to: 0,
                initialVelocity: currentVelX,
                startTime: now,
                config: config,
                displayRefreshRate: displayRefreshRate
            )
            moveXAnimation = MoveAnimation(animation: consume anim, fromOffset: totalOffsetX)
            if orientation == .vertical || columnExitOrientation == .vertical { columnExitOrientation = orientation }
        }
        if displacement.y != 0 {
            let totalOffsetY = displacement.y + currentOffset.y
            let anim = SpringAnimation(
                from: 1,
                to: 0,
                initialVelocity: currentVelY,
                startTime: now,
                config: config,
                displayRefreshRate: displayRefreshRate
            )
            moveYAnimation = MoveAnimation(animation: consume anim, fromOffset: totalOffsetY)
            moveYContainmentFrame = yContainmentFrame
            if orientation == .horizontal || columnExitOrientation ==
                .horizontal { columnExitOrientation = orientation }
        }
    }

    func renderHeightOffset(at time: TimeInterval = CACurrentMediaTime()) -> CGFloat {
        sizeAnimations?.offset(at: time, width: false) ?? 0
    }

    func animateHeightFrom(
        delta: CGFloat,
        clock: AnimationClock?,
        config: SpringConfig = .default,
        displayRefreshRate: Double = 60.0,
        animated: Bool
    ) {
        guard animated else {
            heightAnimation = nil
            return
        }
        guard delta != 0 else { return }
        let now = clock?.now() ?? CACurrentMediaTime()
        let anim = SpringAnimation(
            from: 1,
            to: 0,
            initialVelocity: sizeAnimations?.velocity(at: now, width: false) ?? 0,
            startTime: now,
            config: config,
            displayRefreshRate: displayRefreshRate
        )
        heightAnimation = MoveAnimation(animation: consume anim, fromOffset: delta + renderHeightOffset(at: now))
    }

    func renderWidthOffset(at time: TimeInterval = CACurrentMediaTime()) -> CGFloat {
        sizeAnimations?.offset(at: time, width: true) ?? 0
    }

    func animateWidthFrom(
        delta: CGFloat,
        clock: AnimationClock?,
        config: SpringConfig = .default,
        displayRefreshRate: Double = 60.0,
        animated: Bool
    ) {
        guard animated else {
            widthAnimation = nil
            return
        }
        guard delta != 0 else { return }
        let now = clock?.now() ?? CACurrentMediaTime()
        let anim = SpringAnimation(
            from: 1,
            to: 0,
            initialVelocity: sizeAnimations?.velocity(at: now, width: true) ?? 0,
            startTime: now,
            config: config,
            displayRefreshRate: displayRefreshRate
        )
        widthAnimation = MoveAnimation(animation: consume anim, fromOffset: delta + renderWidthOffset(at: now))
    }

    func stopMoveAnimations() {
        if moveXAnimation != nil {
            moveXAnimation = nil
        }
        if moveYAnimation != nil {
            moveYAnimation = nil
        }
        sizeAnimations = nil
        transferResize = nil
        moveYContainmentFrame = nil
        columnExitOrientation = nil
    }

    var hasMoveAnimationsRunning: Bool {
        moveXAnimation != nil || moveYAnimation != nil || sizeAnimations != nil || transferResize != nil
    }

    var hasAnyAnimationRunning: Bool {
        hasMoveAnimationsRunning
    }
}

extension NiriWindow {
    struct AnimationAxes: OptionSet {
        let rawValue: UInt8

        static let horizontal = Self(rawValue: 1 << 0)
        static let vertical = Self(rawValue: 1 << 1)

        static func primary(for orientation: Monitor.Orientation) -> Self {
            orientation == .horizontal ? .horizontal : .vertical
        }
    }

    var animationAxes: AnimationAxes {
        var axes = Self.sizeAnimationAxes(sizeAnimations)
        if moveXAnimation != nil { axes.insert(.horizontal) }
        if moveYAnimation != nil { axes.insert(.vertical) }
        if let transferResize { axes.insert(transferResize.axis) }
        return axes
    }

    private static func sizeAnimationAxes(_ animations: borrowing SizeAnimations?) -> AnimationAxes {
        switch animations {
        case .width: .horizontal
        case .height: .vertical
        case .both: [.horizontal, .vertical]
        case nil: []
        }
    }

    func tickMoveAnimations(at time: TimeInterval) -> Bool {
        !advanceMoveAnimations(at: time).isEmpty
    }

    private func advanceTransferResize(at time: TimeInterval) -> AnimationAxes {
        guard let transferResize else { return [] }
        guard time.isFinite, time < transferResize.timing.startTime + transferResize.timing.duration else {
            self.transferResize = nil
            return []
        }
        return transferResize.axis
    }

    func advanceMoveAnimations(at time: TimeInterval) -> AnimationAxes {
        var running = advanceTransferResize(at: time)
        let sizeCompletion = sizeAnimations?.completion(at: time)
        if let widthComplete = sizeCompletion?.width {
            if widthComplete {
                widthAnimation = nil
            } else {
                running.insert(.horizontal)
            }
        }
        if let heightComplete = sizeCompletion?.height {
            if heightComplete {
                heightAnimation = nil
            } else {
                running.insert(.vertical)
            }
        }
        if let moveX = moveXAnimation {
            if moveX.isComplete(at: time) {
                moveXAnimation = nil
                if columnExitOrientation == .vertical { columnExitOrientation = nil }
            } else {
                running.insert(.horizontal)
            }
        }
        if let moveY = moveYAnimation {
            if moveY.isComplete(at: time) {
                moveYAnimation = nil
                moveYContainmentFrame = nil
                if columnExitOrientation == .horizontal { columnExitOrientation = nil }
            } else {
                running.insert(.vertical)
            }
        }
        return running
    }

    private static func sizeAnimations(
        height: consuming MoveAnimation?,
        width: consuming MoveAnimation?
    ) -> SizeAnimations? {
        if let height = consume height {
            if let width = consume width {
                return .both(height: consume height, width: consume width)
            }
            return .height(consume height)
        }
        if let width = consume width {
            return .width(consume width)
        }
        return nil
    }

    private func setSizeAnimation(_ animation: consuming MoveAnimation?, width: Bool) {
        if let transferResize, width == (transferResize.orientation == .vertical) {
            self.transferResize = nil
        }
        var previous: SizeAnimations?
        swap(&sizeAnimations, &previous)
        switch consume previous {
        case let .height(height):
            if width {
                sizeAnimations = Self.sizeAnimations(height: consume height, width: consume animation)
            } else {
                sizeAnimations = Self.sizeAnimations(height: consume animation, width: nil)
            }
        case let .width(previousWidth):
            if width {
                sizeAnimations = Self.sizeAnimations(height: nil, width: consume animation)
            } else {
                sizeAnimations = Self.sizeAnimations(height: consume animation, width: consume previousWidth)
            }
        case let .both(height, previousWidth):
            if width {
                sizeAnimations = Self.sizeAnimations(height: consume height, width: consume animation)
            } else {
                sizeAnimations = Self.sizeAnimations(height: consume animation, width: consume previousWidth)
            }
        case nil:
            if width {
                sizeAnimations = Self.sizeAnimations(height: nil, width: consume animation)
            } else {
                sizeAnimations = Self.sizeAnimations(height: consume animation, width: nil)
            }
        }
    }
}

extension NiriWindow {
    func applyLayout(
        _ layout: NiriWindowLayout,
        sizingMode: SizingMode,
        within geometry: NiriContainerLayoutFrames,
        at time: TimeInterval
    ) -> CGRect {
        switch sizingMode {
        case .fullscreen,
             .maximized:
            applyUnanimatedLayout(layout, within: geometry)
        case .normal:
            applyAnimatedLayout(layout, within: geometry, at: time)
        }
    }

    private func applyUnanimatedLayout(
        _ layout: NiriWindowLayout,
        within geometry: NiriContainerLayoutFrames
    ) -> CGRect {
        applyResolvedLayout(layout, orientation: geometry.orientation)
        return applyRenderedFrame(layout.renderedBaseFrame, within: geometry)
    }

    private func applyAnimatedLayout(
        _ layout: NiriWindowLayout,
        within geometry: NiriContainerLayoutFrames,
        at time: TimeInterval
    ) -> CGRect {
        applyResolvedLayout(layout, orientation: geometry.orientation)
        let frame = animatedFrame(
            from: layout.renderedBaseFrame,
            within: geometry.renderedRect,
            at: time,
            orientation: geometry.orientation
        )
        return applyRenderedFrame(frame, within: geometry)
    }

    private func applyResolvedLayout(_ layout: NiriWindowLayout, orientation: Monitor.Orientation) {
        frame = layout.frame
        switch orientation {
        case .horizontal:
            resolvedHeight = layout.resolvedSpan
        case .vertical:
            resolvedWidth = layout.resolvedSpan
        }
    }

    private func applyRenderedFrame(
        _ frame: CGRect,
        within geometry: NiriContainerLayoutFrames
    ) -> CGRect {
        let clampedFrame = NiriMonitorPlaneGeometry.clampedFrame(
            frame,
            screenClampRect: geometry.viewFrame,
            orientation: geometry.orientation
        )
        let roundedFrame = clampedFrame.roundedToPhysicalPixels(scale: geometry.scale)
        renderedFrame = roundedFrame
        return roundedFrame
    }

    func animatedFrame(
        from renderedBaseFrame: CGRect,
        within containerRect: CGRect,
        at time: TimeInterval,
        orientation: Monitor.Orientation
    ) -> CGRect {
        let windowOffset = renderOffset(at: time)
        var offsetFrame = renderedBaseFrame.offsetBy(dx: windowOffset.x, dy: windowOffset.y)
        if heightAnimation != nil {
            offsetFrame.size.height = max(1, offsetFrame.height + renderHeightOffset(at: time))
        }
        if widthAnimation != nil {
            offsetFrame.size.width = max(1, offsetFrame.width + renderWidthOffset(at: time))
        }
        if let transferResize, transferResize.orientation == orientation {
            transferResize.apply(to: &offsetFrame, at: time)
        }
        switch orientation {
        case .horizontal:
            let minY = containerRect.minY
            let maxY = containerRect.maxY - offsetFrame.height
            if maxY >= minY, columnExitOrientation != .horizontal {
                offsetFrame.origin.y = min(max(offsetFrame.origin.y, minY), maxY)
            }
        case .vertical:
            let minX = containerRect.minX
            let maxX = containerRect.maxX - offsetFrame.width
            if maxX >= minX, columnExitOrientation != .vertical {
                offsetFrame.origin.x = min(max(offsetFrame.origin.x, minX), maxX)
            }
            if let containmentFrame = moveYContainmentFrame,
               renderedBaseFrame.minY >= containmentFrame.minY,
               renderedBaseFrame.maxY <= containmentFrame.maxY
            {
                let minY = containmentFrame.minY
                let maxY = containmentFrame.maxY - offsetFrame.height
                if maxY >= minY {
                    offsetFrame.origin.y = min(max(offsetFrame.origin.y, minY), maxY)
                }
            }
        }
        return offsetFrame
    }
}

extension NiriWindow {
    struct TransferCrossing {
        let leadingIndex: Int
        let trailingIndex: Int
        let distance: CGFloat
        let turn: CGFloat
    }

    struct TransferResize {
        var timing: SpringAnimation.UnitDecay
        let curve: CGFloat
        let orientation: Monitor.Orientation
        let origin: CGFloat
        let span: CGFloat
        let crossing: TransferCrossing?
        let stackedOrigin: CGFloat
        let stackedSpan: CGFloat

        var axis: AnimationAxes {
            orientation == .horizontal ? .vertical : .horizontal
        }

        func apply(to frame: inout CGRect, at time: TimeInterval) {
            let remaining = timing.remaining(at: time)
            let horizontal = orientation == .horizontal
            var position = horizontal ? frame.minY : frame.minX
            var size = horizontal ? frame.height : frame.width
            if let crossing {
                let incoming = remaining > crossing.turn
                let separation = (remaining - crossing.turn) / (incoming ? 1 - crossing.turn : crossing.turn)
                let growth = separation * separation
                position = stackedOrigin + ((incoming ? origin : position) - stackedOrigin) * growth
                size = stackedSpan + ((incoming ? span : size) - stackedSpan) * growth
            } else {
                let fraction = remaining * (1 - curve * (1 - remaining))
                position += (origin - position) * fraction
                size += (span - size) * fraction
            }
            if horizontal {
                frame.origin.y = position
                frame.size.height = size
            } else {
                frame.origin.x = position
                frame.size.width = size
            }
        }
    }
}

extension NiriWindow {
    var heightWeight: CGFloat {
        switch height {
        case let .auto(weight): weight
        case .fixed,
             .preset: 1.0
        }
    }

    var widthWeight: CGFloat {
        switch windowWidth {
        case let .auto(weight): weight
        case .fixed,
             .preset: 1.0
        }
    }

    func secondarySizing(orientation: Monitor.Orientation) -> WeightedSize {
        orientation == .horizontal ? height : windowWidth
    }

    func setSecondarySizing(_ specification: WeightedSize, orientation: Monitor.Orientation) {
        if orientation == .horizontal { height = specification } else { windowWidth = specification }
    }

    func currentWidthForSizing() -> CGFloat {
        switch windowWidth {
        case let .fixed(width):
            width
        case .auto,
             .preset:
            resolvedWidth ?? frame?.width ?? max(1, widthWeight)
        }
    }

    func currentHeightForSizing() -> CGFloat {
        switch height {
        case let .fixed(height):
            height
        case .auto,
             .preset:
            resolvedHeight ?? frame?.height ?? max(1, heightWeight)
        }
    }

    static func normalizeWidthWeights(in windows: [NiriWindow]) {
        guard !windows.isEmpty else { return }

        let widths = windows.map { max(1, $0.resolvedWidth ?? $0.frame?.width ?? $0.widthWeight) }
        let median = max(1, widths.sorted()[widths.count / 2])

        for (window, width) in zip(windows, widths) where window.windowWidth.isAuto {
            window.windowWidth = .auto(weight: width / median)
        }
    }

    static func normalizeHeightWeights(in windows: [NiriWindow]) {
        guard !windows.isEmpty else { return }

        let heights = windows.map { max(1, $0.resolvedHeight ?? $0.frame?.height ?? $0.heightWeight) }
        let median = max(1, heights.sorted()[heights.count / 2])

        for (window, height) in zip(windows, heights) {
            window.height = .auto(weight: height / median)
        }
    }

    func nextSecondaryPresetIndex(
        forwards: Bool,
        presets: [PresetSize],
        availableSpan: CGFloat,
        gaps: CGFloat,
        orientation: Monitor.Orientation
    ) -> Int {
        let presetCount = presets.count
        let nextIndex: Int
        let specification = switch orientation {
        case .horizontal: height
        case .vertical: windowWidth
        }
        switch specification {
        case let .preset(currentIndex) where sizingMode != .maximized:
            if forwards {
                nextIndex = (currentIndex + 1) % presetCount
            } else {
                nextIndex = (currentIndex - 1 + presetCount) % presetCount
            }
        default:
            let current = switch orientation {
            case .horizontal: currentHeightForSizing()
            case .vertical: currentWidthForSizing()
            }
            if forwards {
                nextIndex = presets.firstIndex { preset in
                    current + 1 < preset.secondarySpan(
                        availableSpan: availableSpan,
                        gaps: gaps
                    )
                } ?? 0
            } else {
                nextIndex = presets.lastIndex { preset in
                    preset.secondarySpan(
                        availableSpan: availableSpan,
                        gaps: gaps
                    ) + 1 < current
                } ?? (presetCount - 1)
            }
        }
        return nextIndex
    }

    func axisSolverInput(
        orientation: Monitor.Orientation,
        hasFixedValue: Bool,
        fixedValue: CGFloat?
    ) -> NiriAxisSolver.Input {
        switch orientation {
        case .horizontal:
            NiriAxisSolver.Input(
                weight: max(0.1, heightWeight),
                minConstraint: constraints.minSize.height,
                maxConstraint: constraints.maxSize.height,
                hasMaxConstraint: constraints.hasMaxHeight,
                isConstraintFixed: constraints.isFixed,
                hasFixedValue: hasFixedValue,
                fixedValue: fixedValue
            )
        case .vertical:
            NiriAxisSolver.Input(
                weight: max(0.1, widthWeight),
                minConstraint: constraints.minSize.width,
                maxConstraint: constraints.maxSize.width,
                hasMaxConstraint: constraints.hasMaxWidth,
                isConstraintFixed: constraints.isFixed,
                hasFixedValue: hasFixedValue,
                fixedValue: fixedValue
            )
        }
    }
}
