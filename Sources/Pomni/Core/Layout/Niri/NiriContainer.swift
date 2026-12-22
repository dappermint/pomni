// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

class NiriContainer: NiriNode {
    struct WidthPresetRecheck {
        let workspaceId: WorkspaceDescriptor.ID
        let generation = WidthPresetGeneration.next()
        var plannedWindows: Set<WindowToken> = []
    }

    var displayMode: ColumnDisplay = .normal {
        didSet { if oldValue != displayMode { widthPresetRecheck = nil } }
    }

    private(set) var activeTileIdx: Int = 0 {
        didSet { if isTabbed, oldValue != activeTileIdx { widthPresetRecheck = nil } }
    }

    var width: ProportionalSize = .default {
        didSet { if oldValue != width { widthPresetRecheck = nil } }
    }

    var cachedWidth: CGFloat = 0

    var presetWidthIdx: Int? {
        didSet { if oldValue != presetWidthIdx { widthPresetRecheck = nil } }
    }

    var isFullWidth: Bool = false {
        didSet { if isFullWidth { widthPresetRecheck = nil } }
    }

    final var widthPresetRecheck: WidthPresetRecheck?

    var savedWidth: ProportionalSize?

    var hasManualSingleWindowWidthOverride: Bool = false
    var isLiveDropSpace = false
    struct LiveSlotSpan: Equatable {
        let span: CGFloat
        let orientation: Monitor.Orientation
    }

    var liveSlotSpan: LiveSlotSpan?
    var isLiveHomeSpot = false
    var growsTowardLeadingEdge = false
    var centreCycle: ColumnCentreCycle?
    var spanBeforeFull: ColumnSpanBeforeFull?

    var height: ProportionalSize = .default

    var cachedHeight: CGFloat = 0

    var isFullHeight: Bool = false

    var savedHeight: ProportionalSize?

    var hasManualSingleWindowHeightOverride: Bool = false

    struct ColumnMove {
        let animation: SpringAnimation.UnitDecay
        let fromOffset: CGFloat
        let orientation: Monitor.Orientation

        func speed(at time: TimeInterval) -> CGFloat {
            fromOffset * animation.velocity(at: time)
        }

        func transferTiming(since start: TimeInterval) -> SpringAnimation.UnitDecay? {
            animation.startTime >= start ? animation : nil
        }
    }

    private(set) var moveAnimation: ColumnMove?

    var widthAnimation: SpringAnimation?
    var isParked = false
    var targetWidth: CGFloat?
    var heightAnimation: SpringAnimation?
    var targetHeight: CGFloat?
    var fittedWidth: CGFloat?
    var fittedHeight: CGFloat?
    var edgeHiddenFrame: CGRect?

    var settledWidth: CGFloat {
        targetWidth ?? cachedWidth
    }

    var settledHeight: CGFloat {
        targetHeight ?? cachedHeight
    }

    private var _cachedWindowNodes: [NiriWindow]?

    private(set) var axisSolveRevision: UInt64 = 0
    final var axisSolveMemo: NiriAxisSolveMemo?

    override init() {
        super.init()
    }

    override func invalidateChildrenCache() {
        axisSolveRevision &+= 1
        _cachedWindowNodes = nil
        widthPresetRecheck = nil
        super.invalidateChildrenCache()
    }

    override func invalidateAxisSolveInputs() {
        axisSolveRevision &+= 1
    }

    func resolvedPrimarySpan(
        _ spec: ProportionalSize,
        orientation: Monitor.Orientation,
        availableSpace: CGFloat,
        gaps: CGFloat,
        contentInset: CGFloat = 0,
        applyingPackingHints: Bool = true
    ) -> CGFloat {
        if isLiveHomeSpot, orientation == .horizontal, case let .fixed(size) = spec {
            return size
        }
        let bounds = orientation == .horizontal ? widthBounds(contentInset: contentInset) : heightBounds()
        var result = spec.rawPixels(availableSpan: availableSpace, gaps: gaps)
        let effectiveMaxConstraint = bounds.max.map { max($0, bounds.min) }
        let packedWindows = applyingPackingHints ? windowNodes : []
        func packedWithinMaximum(_ span: CGFloat) -> CGFloat {
            let packed = Self.packedPrimarySpan(
                span,
                windows: packedWindows,
                orientation: orientation,
                limit: availableSpace - gaps * 2,
                contentInset: contentInset
            )
            guard let effectiveMaxConstraint, packed > effectiveMaxConstraint else { return packed }
            return effectiveMaxConstraint
        }
        if result < bounds.min { result = bounds.min }
        result = packedWithinMaximum(result)
        return result
    }

    static func packedPrimarySpan(
        _ span: CGFloat,
        windows: borrowing [NiriWindow],
        orientation: Monitor.Orientation,
        limit: CGFloat,
        contentInset: CGFloat
    ) -> CGFloat {
        packedPrimarySpan(
            span,
            windows: windows.span,
            orientation: orientation,
            limit: limit,
            contentInset: contentInset
        )
    }

    static func packedPrimarySpan(
        _ span: CGFloat,
        windows: borrowing Span<NiriWindow>,
        orientation: Monitor.Orientation,
        limit: CGFloat,
        contentInset: CGFloat
    ) -> CGFloat {
        var packed = span
        for index in windows.indices {
            guard let hint = windows[index].packingHints.primary(for: orientation) else { continue }
            packed = max(packed, hint.packed(span - contentInset, limit: limit - contentInset) + contentInset)
        }
        return packed
    }

    func invalidateCachedPrimarySpans() {
        if targetWidth == nil {
            cachedWidth = 0
        }
        if targetHeight == nil {
            cachedHeight = 0
        }
    }

    func widthBounds(contentInset: CGFloat = 0) -> (min: CGFloat, max: CGFloat?) {
        var minWidth: CGFloat = 1
        var maxWidth: CGFloat?
        guard !isLiveHomeSpot else { return (minWidth + contentInset, nil) }

        for window in windowNodes {
            let constraints = window.constraints.normalized()
            if window.deferredMinimumOrientation != .horizontal {
                minWidth = max(minWidth, constraints.minSize.width)
            }
            if constraints.hasMaxWidth {
                let candidateMax = constraints.maxSize.width
                maxWidth = min(maxWidth ?? candidateMax, candidateMax)
            }
        }

        return (
            minWidth + contentInset,
            maxWidth.map { max($0, minWidth) + contentInset }
        )
    }

    func heightBounds() -> (min: CGFloat, max: CGFloat?) {
        var minHeight: CGFloat = 1
        var maxHeight: CGFloat?
        guard !isLiveHomeSpot else { return (minHeight, nil) }

        for window in windowNodes {
            let constraints = window.constraints.normalized()
            if window.deferredMinimumOrientation != .vertical {
                minHeight = max(minHeight, constraints.minSize.height)
            }
            if constraints.hasMaxHeight {
                let candidateMax = constraints.maxSize.height
                maxHeight = min(maxHeight ?? candidateMax, candidateMax)
            }
        }

        return (minHeight, maxHeight.map { max($0, minHeight) })
    }

    func clampedToWidthBounds(_ width: CGFloat, contentInset: CGFloat = 0) -> CGFloat {
        let bounds = widthBounds(contentInset: contentInset)
        let clamped = max(width, bounds.min)
        guard let maxWidth = bounds.max else { return clamped }
        return min(clamped, maxWidth)
    }

    func clampedToHeightBounds(_ height: CGFloat) -> CGFloat {
        let bounds = heightBounds()
        let clamped = max(height, bounds.min)
        guard let maxHeight = bounds.max else { return clamped }
        return min(clamped, maxHeight)
    }

    func resolveAndCacheWidth(
        workingAreaWidth: CGFloat,
        gaps: CGFloat,
        contentInset: CGFloat = 0
    ) {
        if let liveSlotSpan, liveSlotSpan.orientation == .horizontal {
            cachedWidth = liveSlotSpan.span
            return
        }
        cachedWidth = resolvedWidthPixels(
            isFullWidth ? .proportion(1) : width,
            availableSpan: workingAreaWidth,
            gaps: gaps,
            contentInset: contentInset
        )
    }

    func resolveAndCacheHeight(workingAreaHeight: CGFloat, gaps: CGFloat) {
        if let liveSlotSpan, liveSlotSpan.orientation == .vertical {
            cachedHeight = liveSlotSpan.span
            return
        }
        cachedHeight = resolvedHeightPixels(
            isFullHeight ? .proportion(1) : height,
            availableSpan: workingAreaHeight,
            gaps: gaps
        )
    }

    override var size: CGFloat {
        get { width.value }
        set {
            width = .proportion(newValue)
        }
    }

    var windowNodes: [NiriWindow] {
        if let cached = _cachedWindowNodes { return cached }
        let result = children.compactMap { $0 as? NiriWindow }
        _cachedWindowNodes = result
        return result
    }

    var isTabbed: Bool {
        displayMode == .tabbed
    }

    var activeWindow: NiriWindow? {
        let windows = windowNodes
        guard !windows.isEmpty else { return nil }
        let idx = activeTileIdx.clamped(to: 0 ... (windows.count - 1))
        return windows[idx]
    }

    func clampActiveTileIdx() {
        let count = windowNodes.count
        if count == 0 {
            activeTileIdx = 0
        } else {
            activeTileIdx = activeTileIdx.clamped(to: 0 ... (count - 1))
        }
    }

    func setActiveTileIdx(_ idx: Int) {
        let count = windowNodes.count
        if count == 0 {
            activeTileIdx = 0
        } else {
            activeTileIdx = idx.clamped(to: 0 ... (count - 1))
        }
    }

    func adjustActiveTileIdxForRemoval(of node: NiriNode) {
        let windows = windowNodes
        guard let idx = windows.firstIndex(where: { $0 === node }) else { return }
        if idx == activeTileIdx {
            if windows.count > 1, idx >= windows.count - 1 {
                activeTileIdx = max(0, idx - 1)
            }
        } else if idx < activeTileIdx {
            activeTileIdx = max(0, activeTileIdx - 1)
        }
    }
}

extension NiriContainer {
    func shownWindow(excluding excludedTokens: Set<WindowToken>) -> NiriWindow? {
        if let active = activeWindow, !excludedTokens.contains(active.token) {
            return active
        }
        return windowNodes.first { !excludedTokens.contains($0.token) }
    }

    var traceWindowIds: String {
        windowNodes.map { String($0.token.windowId) }.joined(separator: "+")
    }
}

extension NiriContainer {
    func animateMoveFrom(
        displacement: CGPoint,
        clock: AnimationClock?,
        config: SpringConfig = .default,
        displayRefreshRate: Double = 60.0,
        animated: Bool
    ) {
        guard animated, displacement != .zero, config.isFiniteAndConvergent,
              displayRefreshRate.isFinite, displayRefreshRate > 0
        else {
            moveAnimation = nil
            return
        }

        let horizontal = displacement.x != 0
        let orientation: Monitor.Orientation = horizontal ? .horizontal : .vertical
        let now = clock?.now() ?? CACurrentMediaTime()
        let velocity = moveAnimation?.orientation == orientation
            ? moveAnimation?.animation.velocity(at: now) ?? 0
            : 0
        shift(
            by: horizontal ? displacement.x : displacement.y,
            orientation: orientation,
            timing: .init(startTime: now, config: config, initialVelocity: velocity)
        )
    }

    func shift(by displacement: CGFloat, orientation: Monitor.Orientation, timing: SpringAnimation.UnitDecay) {
        let current = renderOffset(at: timing.startTime)
        let offset = orientation == .horizontal ? current.x : current.y
        moveAnimation = ColumnMove(animation: timing, fromOffset: displacement + offset, orientation: orientation)
    }

    func renderOffset(at time: TimeInterval = CACurrentMediaTime()) -> CGPoint {
        guard let moveAnimation else { return .zero }
        let value = moveAnimation.fromOffset * moveAnimation.animation.value(at: time)
        return switch moveAnimation.orientation {
        case .horizontal: CGPoint(x: value, y: 0)
        case .vertical: CGPoint(x: 0, y: value)
        }
    }

    func tickMoveAnimation(at time: TimeInterval) -> Bool {
        guard let moveAnimation else { return false }
        if moveAnimation.animation.isComplete(at: time) {
            self.moveAnimation = nil
            return false
        }
        return true
    }

    var hasMoveAnimationRunning: Bool {
        moveAnimation != nil
    }

    func stopAnimations() {
        moveAnimation = nil
        if let targetWidth {
            cachedWidth = targetWidth
        }
        widthAnimation = nil
        targetWidth = nil
        if let targetHeight {
            cachedHeight = targetHeight
        }
        heightAnimation = nil
        targetHeight = nil
    }
}

extension NiriContainer {
    struct KeyboardTileSlot {
        let position: CGFloat
        let span: CGFloat
        let nodeId: NodeId
    }

    @inline(__always)
    final func cachedSecondarySlot(
        for token: WindowToken,
        at start: CGFloat,
        configurationRevision: UInt64,
        axis: NiriAxisLayout
    ) -> KeyboardTileSlot? {
        let key = NiriAxisSolveKey(
            containerRevision: axisSolveRevision, configurationRevision: configurationRevision, axis: axis
        )
        func slot(in windows: borrowing [NiriWindow], outputs: borrowing [NiriAxisSolver.Output]) -> KeyboardTileSlot? {
            let windows = windows.span
            let spans = outputs.span
            guard windows.count == spans.count else { return nil }

            var position = start
            for index in windows.indices {
                let span = spans[index].value
                if windows[index].token == token {
                    guard windows[index].sizingMode == .normal, !windows[index].hasAnyAnimationRunning
                    else { return nil }
                    return KeyboardTileSlot(position: position, span: span, nodeId: windows[index].id)
                }
                position += span + key.gap
            }
            return nil
        }
        func project(_ windows: borrowing [NiriWindow]?, memo: borrowing NiriAxisSolveMemo?) -> KeyboardTileSlot? {
            switch windows {
            case let .some(windows):
                switch memo {
                case let .some(memo) where memo.key == key: slot(in: windows, outputs: memo.outputs)
                default: nil
                }
            case .none: nil
            }
        }
        return project(_cachedWindowNodes, memo: axisSolveMemo)
    }
}

extension NiriContainer {
    func cachedPrimarySpan(orientation: Monitor.Orientation) -> CGFloat {
        orientation == .horizontal ? cachedWidth : cachedHeight
    }

    func setCachedPrimarySpan(_ span: CGFloat, orientation: Monitor.Orientation) {
        if orientation == .horizontal { cachedWidth = span } else { cachedHeight = span }
    }

    func invalidateCachedPrimarySpan(orientation: Monitor.Orientation) {
        switch orientation {
        case .horizontal:
            cachedWidth = 0
            widthAnimation = nil
            targetWidth = nil
        case .vertical:
            cachedHeight = 0
            heightAnimation = nil
            targetHeight = nil
        }
    }

    func hasPrimarySpanAnimation(orientation: Monitor.Orientation) -> Bool {
        orientation == .horizontal ? hasWidthAnimationRunning : hasHeightAnimationRunning
    }

    func applyWindowWidth(
        _ window: NiriWindow,
        projectedWindows: [NiriWindow],
        pixels: CGFloat,
        availableSpan: CGFloat,
        gaps: CGFloat
    ) {
        var windowWidth = pixels
        let minWidthTaken: CGFloat
        if isTabbed {
            minWidthTaken = 0
        } else {
            minWidthTaken = projectedWindows
                .filter { $0 !== window }
                .reduce(CGFloat(0)) { partial, otherWindow in
                    partial + max(1, otherWindow.constraints.minSize.width) + gaps
                }
        }

        let widthLeft = max(1, availableSpan - gaps - minWidthTaken - gaps)
        windowWidth = min(widthLeft, windowWidth)
        windowWidth = window.constraints.clampWidth(windowWidth)
        windowWidth = window.packingHints.width?.packed(windowWidth, limit: widthLeft) ?? windowWidth
        window.windowWidth = .fixed(windowWidth.clamped(to: 1 ... NiriSizeChange.maxPixels))
        if window.sizingMode == .maximized {
            window.sizingMode = .normal
        }
    }

    func applyWindowHeight(
        _ window: NiriWindow,
        projectedWindows: [NiriWindow],
        pixels: CGFloat,
        availableSpan: CGFloat,
        gaps: CGFloat
    ) {
        var windowHeight = pixels
        let minHeightTaken: CGFloat
        if isTabbed {
            minHeightTaken = 0
        } else {
            minHeightTaken = projectedWindows
                .filter { $0 !== window }
                .reduce(CGFloat(0)) { partial, otherWindow in
                    partial + max(1, otherWindow.constraints.minSize.height) + gaps
                }
        }

        let heightLeft = max(1, availableSpan - gaps - minHeightTaken - gaps)
        windowHeight = min(heightLeft, windowHeight)
        windowHeight = window.constraints.clampHeight(windowHeight)
        windowHeight = window.packingHints.height?.packed(windowHeight, limit: heightLeft) ?? windowHeight
        window.height = .fixed(windowHeight.clamped(to: 1 ... NiriSizeChange.maxPixels))
        window.savedHeight = nil
        if window.sizingMode == .maximized {
            window.sizingMode = .normal
        }
    }

    func toggleFullHeightSpec() -> ProportionalSize {
        hasManualSingleWindowHeightOverride = true

        if isFullHeight {
            isFullHeight = false
            if let savedHeight = savedHeight {
                height = savedHeight
                self.savedHeight = nil
            }
        } else {
            savedHeight = height
            isFullHeight = true
        }

        return isFullHeight ? ProportionalSize.proportion(1) : height
    }

    func toggleFullWidthSpec() -> ProportionalSize {
        if isFullWidth {
            isFullWidth = false
            if let saved = savedWidth {
                width = saved
                savedWidth = nil
            }
            hasManualSingleWindowWidthOverride = true
            return width
        } else {
            savedWidth = width
            isFullWidth = true
            presetWidthIdx = nil
            hasManualSingleWindowWidthOverride = true
            return .proportion(1)
        }
    }

    func currentHeightForSizing(
        workingAreaHeight: CGFloat,
        gaps: CGFloat
    ) -> CGFloat {
        if let targetHeight {
            return targetHeight
        }
        if cachedHeight <= 0 {
            resolveAndCacheHeight(workingAreaHeight: workingAreaHeight, gaps: gaps)
        }

        return cachedHeight
    }

    func resolvedWidthPixels(
        _ width: ProportionalSize,
        availableSpan: CGFloat,
        gaps: CGFloat,
        contentInset: CGFloat
    ) -> CGFloat {
        resolvedPrimarySpan(
            width,
            orientation: .horizontal,
            availableSpace: availableSpan,
            gaps: gaps,
            contentInset: contentInset
        )
    }

    func resolvedHeightPixels(
        _ height: ProportionalSize,
        availableSpan: CGFloat,
        gaps: CGFloat
    ) -> CGFloat {
        resolvedPrimarySpan(height, orientation: .vertical, availableSpace: availableSpan, gaps: gaps)
    }

    func nextHeightPresetIndex(
        forwards: Bool,
        currentHeight: CGFloat,
        presets: [PresetSize],
        availableSpan: CGFloat,
        gaps: CGFloat
    ) -> Int {
        if forwards {
            return presets.firstIndex { preset in
                currentHeight + 1 < resolvedHeightPixels(
                    preset.asProportionalSize,
                    availableSpan: availableSpan,
                    gaps: gaps
                )
            } ?? 0
        } else {
            return presets.lastIndex { preset in
                resolvedHeightPixels(
                    preset.asProportionalSize,
                    availableSpan: availableSpan,
                    gaps: gaps
                ) + 1 < currentHeight
            } ?? (presets.count - 1)
        }
    }

    func resolvedHorizontalSize(in workingFrame: CGRect, primaryGap: CGFloat) -> CGSize {
        if cachedWidth <= 0 {
            resolveAndCacheWidth(
                workingAreaWidth: workingFrame.width,
                gaps: primaryGap,
                contentInset: 0
            )
        }
        return CGSize(
            width: min(workingFrame.width, max(0, cachedWidth)),
            height: workingFrame.height
        )
    }
}

extension NiriContainer {
    @discardableResult
    func animateWidthTo(
        newWidth: CGFloat,
        clock: AnimationClock?,
        config: SpringConfig,
        displayRefreshRate: Double = 60.0,
        animated: Bool
    ) -> Bool {
        guard animated else {
            cachedWidth = newWidth
            widthAnimation = nil
            targetWidth = nil
            return false
        }

        widthAnimation = Self.spanSpring(
            (from: cachedWidth, to: newWidth),
            continuing: widthAnimation,
            clock: clock,
            config: config,
            displayRefreshRate: displayRefreshRate
        )
        targetWidth = newWidth
        return true
    }

    func tickWidthAnimation(at time: TimeInterval) -> Bool {
        guard let anim = widthAnimation else { return false }

        let sample = Self.spanSample(anim, target: targetWidth, at: time)
        cachedWidth = sample.span
        guard sample.isComplete else { return true }
        widthAnimation = nil
        targetWidth = nil
        return false
    }

    func finishWidthAnimation() {
        guard widthAnimation != nil else { return }
        if let targetWidth { cachedWidth = targetWidth }
        widthAnimation = nil
        targetWidth = nil
    }

    var hasWidthAnimationRunning: Bool {
        widthAnimation != nil
    }

    @discardableResult
    func animateHeightTo(
        newHeight: CGFloat,
        clock: AnimationClock?,
        config: SpringConfig,
        displayRefreshRate: Double = 60.0,
        animated: Bool
    ) -> Bool {
        guard animated else {
            cachedHeight = newHeight
            heightAnimation = nil
            targetHeight = nil
            return false
        }

        heightAnimation = Self.spanSpring(
            (from: cachedHeight, to: newHeight),
            continuing: heightAnimation,
            clock: clock,
            config: config,
            displayRefreshRate: displayRefreshRate
        )
        targetHeight = newHeight
        return true
    }

    func tickHeightAnimation(at time: TimeInterval) -> Bool {
        guard let anim = heightAnimation else { return false }

        let sample = Self.spanSample(anim, target: targetHeight, at: time)
        cachedHeight = sample.span
        guard sample.isComplete else { return true }
        heightAnimation = nil
        targetHeight = nil
        return false
    }

    var hasHeightAnimationRunning: Bool {
        heightAnimation != nil
    }

    private static func spanSpring(
        _ span: (from: CGFloat, to: CGFloat),
        continuing running: SpringAnimation?,
        clock: AnimationClock?,
        config: SpringConfig,
        displayRefreshRate: Double
    ) -> SpringAnimation {
        let now = clock?.now() ?? CACurrentMediaTime()
        return SpringAnimation(
            from: Double(span.from > 0 ? span.from : span.to),
            to: Double(span.to),
            initialVelocity: running?.velocity(at: now) ?? 0,
            startTime: now,
            config: config,
            displayRefreshRate: displayRefreshRate
        )
    }

    private static func spanSample(
        _ animation: SpringAnimation,
        target: CGFloat?,
        at time: TimeInterval
    ) -> (span: CGFloat, isComplete: Bool) {
        let lowerEndpoint = min(CGFloat(animation.from), target ?? CGFloat(animation.from))
        let span = max(CGFloat(animation.value(at: time)), lowerEndpoint)
        guard animation.isComplete(at: time) else { return (span, false) }
        return (target ?? span, true)
    }
}

struct NodeId: Hashable, Equatable {
    let uuid: UUID

    init() {
        uuid = UUID()
    }
}

class NiriNode {
    let id: NodeId
    weak var parent: NiriNode?
    private(set) var children: [NiriNode] = [] {
        didSet { invalidateChildrenCache() }
    }

    var size: CGFloat = 1.0

    var frame: CGRect?
    var renderedFrame: CGRect?

    init() {
        id = NodeId()
    }

    func invalidateChildrenCache() {
        parent?.invalidateChildrenCache()
    }

    func invalidateAxisSolveInputs() {
        parent?.invalidateAxisSolveInputs()
    }

    func findRoot() -> NiriRoot? {
        var current: NiriNode? = self
        while let node = current {
            if let root = node as? NiriRoot {
                return root
            }
            current = node.parent
        }
        return nil
    }

    func firstChild() -> NiriNode? {
        children.first
    }

    func nextSibling() -> NiriNode? {
        guard let parent else { return nil }
        guard let index = parent.children.firstIndex(where: { $0 === self }) else { return nil }
        let nextIndex = index + 1
        guard nextIndex < parent.children.count else { return nil }
        return parent.children[nextIndex]
    }

    func prevSibling() -> NiriNode? {
        guard let parent else { return nil }
        guard let index = parent.children.firstIndex(where: { $0 === self }) else { return nil }
        guard index > 0 else { return nil }
        return parent.children[index - 1]
    }

    func appendChild(_ child: NiriNode) {
        child.detach()
        child.parent = self
        children.append(child)
        findRoot()?.registerNode(child)
    }

    func insertBefore(_ child: NiriNode, reference: NiriNode) {
        guard let index = children.firstIndex(where: { $0 === reference }) else {
            return
        }
        child.detach()
        child.parent = self
        children.insert(child, at: index)
        findRoot()?.registerNode(child)
    }

    func insertAfter(_ child: NiriNode, reference: NiriNode) {
        guard let index = children.firstIndex(where: { $0 === reference }) else {
            return
        }
        child.detach()
        child.parent = self
        children.insert(child, at: index + 1)
        findRoot()?.registerNode(child)
    }

    func detach() {
        guard let parent else { return }
        let root = findRoot()
        parent.children.removeAll { $0 === self }
        self.parent = nil
        root?.unregisterNode(self)
    }

    func remove() {
        detach()
        children.removeAll()
    }

    func swapWith(_ sibling: NiriNode) {
        guard let parent,
              parent === sibling.parent,
              let myIndex = parent.children.firstIndex(where: { $0 === self }),
              let sibIndex = parent.children.firstIndex(where: { $0 === sibling })
        else {
            return
        }
        parent.children.swapAt(myIndex, sibIndex)
    }

    func insertChild(_ child: NiriNode, at index: Int) {
        child.detach()
        child.parent = self
        let clampedIndex = max(0, min(index, children.count))
        children.insert(child, at: clampedIndex)
        findRoot()?.registerNode(child)
    }
}

class NiriRoot: NiriContainer {
    let workspaceId: WorkspaceDescriptor.ID

    private var nodeIndex: [NodeId: NiriNode]?
    private var _cachedColumns: [NiriContainer]?
    private var _cachedAllWindows: [NiriWindow]?
    private var _cachedProjectedColumns: [NiriProjectedColumn]?
    private var _cachedWindowIdSet: Set<WindowToken>?

    init(workspaceId: WorkspaceDescriptor.ID) {
        self.workspaceId = workspaceId
        super.init()
    }

    override func invalidateChildrenCache() {
        _cachedColumns = nil
        _cachedAllWindows = nil
        _cachedProjectedColumns = nil
        _cachedWindowIdSet = nil
        super.invalidateChildrenCache()
    }

    var columns: [NiriContainer] {
        if let cached = _cachedColumns { return cached }
        let result = children.compactMap { $0 as? NiriContainer }
        _cachedColumns = result
        return result
    }

    @inline(__always)
    final func withCachedColumns<Result>(_ read: (borrowing [NiriContainer]) -> Result?) -> Result? {
        func project(_ columns: borrowing [NiriContainer]?) -> Result? {
            switch columns {
            case let .some(columns): read(columns)
            case .none: nil
            }
        }
        return project(_cachedColumns)
    }

    var cachedProjectedColumns: [NiriProjectedColumn]? {
        _cachedProjectedColumns
    }

    var projectedColumns: [NiriProjectedColumn] {
        if let cached = _cachedProjectedColumns { return cached }
        let result = columns.enumerated().map {
            NiriProjectedColumn(column: $0.element, windows: $0.element.windowNodes, durableIndex: $0.offset)
        }
        _cachedProjectedColumns = result
        return result
    }

    var allWindows: [NiriWindow] {
        if let cached = _cachedAllWindows { return cached }
        let result = columns.flatMap(\.windowNodes)
        _cachedAllWindows = result
        return result
    }

    var windowIdSet: Set<WindowToken> {
        if let cached = _cachedWindowIdSet { return cached }
        let result = Set(allWindows.map(\.token))
        _cachedWindowIdSet = result
        return result
    }

    private func buildNodeIndex() -> [NodeId: NiriNode] {
        var index: [NodeId: NiriNode] = [:]
        func addToIndex(_ node: NiriNode) {
            index[node.id] = node
            for child in node.children {
                addToIndex(child)
            }
        }
        addToIndex(self)
        return index
    }

    func findNode(by id: NodeId) -> NiriNode? {
        if nodeIndex == nil {
            nodeIndex = buildNodeIndex()
        }
        return nodeIndex?[id]
    }

    func registerNode(_ node: NiriNode) {
        nodeIndex?[node.id] = node
        for child in node.children {
            registerNode(child)
        }
    }

    func unregisterNode(_ node: NiriNode) {
        nodeIndex?.removeValue(forKey: node.id)
        for child in node.children {
            unregisterNode(child)
        }
    }
}
