// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

enum ColumnDisplay: Codable, Equatable, Sendable {
    case normal

    case tabbed
}

enum SizingMode: Codable, Equatable, Sendable {
    case normal

    case maximized

    case fullscreen
}

enum ProportionalSize: Codable, Equatable, Sendable {
    case proportion(CGFloat)

    case fixed(CGFloat)

    var value: CGFloat {
        switch self {
        case let .proportion(proportion): proportion
        case let .fixed(size): size
        }
    }

    var isProportion: Bool {
        if case .proportion = self { return true }
        return false
    }

    var isFixed: Bool {
        if case .fixed = self { return true }
        return false
    }

    func rawPixels(availableSpan: CGFloat, gaps: CGFloat) -> CGFloat {
        switch self {
        case let .proportion(proportion): (availableSpan - gaps) * proportion - gaps
        case let .fixed(pixels): pixels
        }
    }

    static let `default` = ProportionalSize.proportion(1.0)
}

enum WeightedSize: Codable, Equatable, Sendable {
    case auto(weight: CGFloat)

    case fixed(CGFloat)

    case preset(Int)

    var weight: CGFloat {
        switch self {
        case let .auto(weight): weight
        case .fixed,
             .preset: 0
        }
    }

    var isAuto: Bool {
        if case .auto = self { return true }
        return false
    }

    var isFixed: Bool {
        if case .fixed = self { return true }
        return false
    }

    var presetIndex: Int? {
        if case let .preset(index) = self { return index }
        return nil
    }

    static let `default` = WeightedSize.auto(weight: 1.0)
}

struct WindowSizeConstraints: Equatable, Sendable {
    var minSize: CGSize

    var maxSize: CGSize

    var isFixed: Bool

    init(minSize: CGSize, maxSize: CGSize, isFixed: Bool) {
        let normalizedMinWidth = Self.normalizedMinDimension(minSize.width)
        let normalizedMinHeight = Self.normalizedMinDimension(minSize.height)
        let normalizedMaxWidth = Self.normalizedMaxDimension(
            maxSize.width,
            minimum: normalizedMinWidth
        )
        let normalizedMaxHeight = Self.normalizedMaxDimension(
            maxSize.height,
            minimum: normalizedMinHeight
        )

        if isFixed {
            let fixedWidth = normalizedMaxWidth > 0 ? normalizedMaxWidth : normalizedMinWidth
            let fixedHeight = normalizedMaxHeight > 0 ? normalizedMaxHeight : normalizedMinHeight
            self.minSize = CGSize(width: fixedWidth, height: fixedHeight)
            self.maxSize = CGSize(width: fixedWidth, height: fixedHeight)
        } else {
            self.minSize = CGSize(width: normalizedMinWidth, height: normalizedMinHeight)
            self.maxSize = CGSize(width: normalizedMaxWidth, height: normalizedMaxHeight)
        }

        self.isFixed = isFixed
    }

    static let unconstrained = WindowSizeConstraints(
        minSize: CGSize(width: 1, height: 1),
        maxSize: .zero,
        isFixed: false
    )

    static func fixed(size: CGSize) -> WindowSizeConstraints {
        WindowSizeConstraints(
            minSize: size,
            maxSize: size,
            isFixed: true
        )
    }

    func normalized() -> WindowSizeConstraints {
        WindowSizeConstraints(minSize: minSize, maxSize: maxSize, isFixed: isFixed)
    }

    var hasMinWidth: Bool {
        minSize.width > 1
    }

    var hasMinHeight: Bool {
        minSize.height > 1
    }

    var hasMaxWidth: Bool {
        maxSize.width > 0
    }

    var hasMaxHeight: Bool {
        maxSize.height > 0
    }

    func clampHeight(_ height: CGFloat) -> CGFloat {
        var result = height
        if hasMinHeight {
            result = max(result, minSize.height)
        }
        if hasMaxHeight {
            result = min(result, maxSize.height)
        }
        return result
    }

    func clampWidth(_ width: CGFloat) -> CGFloat {
        var result = width
        if hasMinWidth {
            result = max(result, minSize.width)
        }
        if hasMaxWidth {
            result = min(result, maxSize.width)
        }
        return result
    }

    private static func normalizedMinDimension(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return max(1, value)
    }

    private static func normalizedMaxDimension(_ value: CGFloat, minimum: CGFloat) -> CGFloat {
        guard value.isFinite, value > 0 else { return 0 }
        return max(value, minimum)
    }
}

struct PresetSize: Equatable {
    enum Kind: Equatable {
        case proportion(CGFloat)
        case fixed(CGFloat)

        var value: CGFloat {
            switch self {
            case let .proportion(proportion): proportion
            case let .fixed(size): size
            }
        }
    }

    let kind: Kind

    static func proportion(_ value: CGFloat) -> PresetSize {
        PresetSize(kind: .proportion(value))
    }

    static func fixed(_ value: CGFloat) -> PresetSize {
        PresetSize(kind: .fixed(value))
    }

    var asProportionalSize: ProportionalSize {
        switch kind {
        case let .proportion(proportion): .proportion(proportion)
        case let .fixed(size): .fixed(size)
        }
    }
}

struct NiriSizingGeometry: Equatable {
    let workingFrame: CGRect
    let gaps: CGFloat
    let orientation: Monitor.Orientation
}

enum NiriSizeChange: Codable, Equatable, Hashable {
    case setFixed(CGFloat)
    case setProportion(CGFloat)
    case adjustFixed(CGFloat)
    case adjustProportion(CGFloat)

    static let maxPixels: CGFloat = 100_000
    static let maxProportion: CGFloat = 10_000

    init(_ preset: PresetSize) {
        switch preset.kind {
        case let .proportion(proportion):
            self = .setProportion(proportion * 100)
        case let .fixed(fixed):
            self = .setFixed(fixed)
        }
    }

    func primarySpanSpec(
        currentPixels: CGFloat,
        axisSpan: CGFloat,
        gaps: CGFloat
    ) -> ProportionalSize {
        switch self {
        case let .setFixed(fixed):
            return .fixed(fixed.clamped(to: 1 ... NiriSizeChange.maxPixels))
        case let .setProportion(proportion):
            return .proportion((proportion / 100).clamped(to: 0 ... NiriSizeChange.maxProportion))
        case let .adjustFixed(delta):
            return .fixed((currentPixels + delta).clamped(to: 1 ... NiriSizeChange.maxPixels))
        case let .adjustProportion(delta):
            let proportionalSpan = axisSpan - gaps
            let currentProportion = proportionalSpan == 0 ? 1 : (currentPixels + gaps) / proportionalSpan
            return .proportion((currentProportion + delta / 100).clamped(to: 0 ... NiriSizeChange.maxProportion))
        }
    }

    func secondaryPixels(
        currentPixels: CGFloat,
        availableSpan: CGFloat,
        gaps: CGFloat
    ) -> CGFloat {
        let proportionalSpan = availableSpan - gaps
        let currentProportion = proportionalSpan == 0 ? 1 : (currentPixels + gaps) / proportionalSpan
        switch self {
        case let .setFixed(fixed):
            return fixed
        case let .setProportion(proportion):
            return proportionalSpan * (proportion / 100) - gaps
        case let .adjustFixed(delta):
            return currentPixels + delta
        case let .adjustProportion(delta):
            return proportionalSpan * (currentProportion + delta / 100) - gaps
        }
    }
}

extension PresetSize {
    func secondarySpan(
        availableSpan: CGFloat,
        gaps: CGFloat
    ) -> CGFloat {
        switch kind {
        case let .proportion(proportion):
            (availableSpan - gaps) * proportion - gaps
        case let .fixed(fixed):
            fixed
        }
    }
}

enum NiriAxisSolver {
    @usableFromInline
    static let minimumRenderableSpan: CGFloat = 1

    struct Input: Hashable {
        let weight: CGFloat
        let minConstraint: CGFloat
        let maxConstraint: CGFloat
        let hasMaxConstraint: Bool
        let isConstraintFixed: Bool
        let hasFixedValue: Bool
        let fixedValue: CGFloat?
    }

    struct Output {
        let value: CGFloat
        let wasConstrained: Bool
    }
}

typealias NiriAxisSolveMemo = (key: NiriAxisSolveKey, outputs: [NiriAxisSolver.Output])

struct NiriAxisSolveKey: Equatable {
    let containerRevision: UInt64
    let configurationRevision: UInt64
    let availableSpace: CGFloat
    let gap: CGFloat
    let isTabbed: Bool
    let isVertical: Bool

    init(containerRevision: UInt64, configurationRevision: UInt64, axis: NiriAxisLayout) {
        self.containerRevision = containerRevision
        self.configurationRevision = configurationRevision
        availableSpace = axis.availableSpace
        gap = axis.gap
        isTabbed = axis.isTabbed
        isVertical = axis.orientation == .vertical
    }
}

extension NiriAxisSolver {
    @inlinable
    static func solve(
        windows: [Input],
        availableSpace: CGFloat,
        gapSize: CGFloat,
        isTabbed: Bool = false
    ) -> [Output] {
        guard !windows.isEmpty else { return [] }

        if isTabbed {
            let usableSpace = max(0, availableSpace - gapSize * 2)
            return solveTabbed(windows: windows, availableSpace: usableSpace)
        }

        let totalGaps = gapSize * CGFloat(windows.count + 1)
        let usableSpace = max(0, availableSpace - totalGaps)
        let epsilon: CGFloat = 0.001
        let minConstraints = windows.map { sanitizedMinimum($0.minConstraint) }

        let floors = minConstraints.map { max(Self.minimumRenderableSpan, $0) }
        let floorSum = floors.reduce(0, +)
        if floorSum > usableSpace + epsilon {
            let scale = usableSpace / floorSum
            return floors.map { floor in
                Output(value: max(Self.minimumRenderableSpan, floor * scale), wasConstrained: true)
            }
        }

        let maxConstraints = windows.map { window in
            sanitizedMaximum(window.hasMaxConstraint ? window.maxConstraint : nil)
        }
        let weights = windows.map { sanitizedNonNegative($0.weight) }

        var fixedAllocation = FixedAllocation(
            windows: windows,
            minimums: minConstraints,
            maximums: maxConstraints
        )
        let remainingSpace = fixedAllocation.fit(availableSpace: usableSpace, floors: floors)
        var values = fixedAllocation.values.map { $0 ?? 0 }
        var weightedAllocation = WeightedAllocation(
            indices: fixedAllocation.nonFixedIndices,
            weights: weights,
            minimums: minConstraints
        )
        if maxConstraints.contains(where: { $0 != nil }) {
            weightedAllocation.distributeCapped(
                remainingSpace: remainingSpace, maximums: maxConstraints, values: &values
            )
        } else {
            weightedAllocation.distribute(remainingSpace: remainingSpace, values: &values)
        }

        return windows.enumerated().map { index, window in
            let isAtMinimum = minConstraints[index] > epsilon &&
                abs(values[index] - minConstraints[index]) <= epsilon
            let isAtMaximum = maxConstraints[index].map { abs(values[index] - $0) <= epsilon } ?? false
            return Output(
                value: max(Self.minimumRenderableSpan, values[index]),
                wasConstrained: window.isConstraintFixed || fixedAllocation
                    .wasScaled[index] || isAtMinimum || isAtMaximum
            )
        }
    }

    @inlinable
    static func solveTabbed(
        windows: [Input],
        availableSpace: CGFloat
    ) -> [Output] {
        let maxMinConstraint = windows.map(\.minConstraint).max() ?? 1
        let fixedValue = windows.first(where: { $0.hasFixedValue && $0.fixedValue != nil })?.fixedValue

        var sharedValue: CGFloat = if let fixed = fixedValue {
            max(fixed, maxMinConstraint)
        } else {
            max(availableSpace, maxMinConstraint)
        }

        let maxMaxConstraint = windows.compactMap {
            sanitizedMaximum($0.hasMaxConstraint ? $0.maxConstraint : nil)
        }
        .min()
        if let maxC = maxMaxConstraint {
            sharedValue = min(sharedValue, max(maxC, maxMinConstraint))
        }

        sharedValue = max(Self.minimumRenderableSpan, sharedValue)

        return windows.map { window in
            let wasConstrained = sharedValue == window.minConstraint ||
                (window.hasMaxConstraint && sharedValue == window.maxConstraint)
            return Output(value: sharedValue, wasConstrained: wasConstrained)
        }
    }

    @inlinable
    static func sanitizedNonNegative(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 0 }
        return max(0, value)
    }

    @inlinable
    static func sanitizedMinimum(_ value: CGFloat) -> CGFloat {
        sanitizedNonNegative(value)
    }

    @inlinable
    static func sanitizedMaximum(_ value: CGFloat?) -> CGFloat? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return max(0, value)
    }

    @inlinable
    static func clampedFixedValue(
        _ value: CGFloat,
        minimum: CGFloat,
        maximum: CGFloat?
    ) -> CGFloat {
        var clamped = sanitizedNonNegative(value)
        clamped = max(clamped, minimum)
        if let maximum {
            clamped = min(clamped, maximum)
        }
        return clamped
    }
}

extension NiriAxisSolver {
    struct FixedAllocation {
        private(set) var values: [CGFloat?]
        private(set) var wasScaled: [Bool]
        let nonFixedIndices: [Int]

        init(windows: [Input], minimums: [CGFloat], maximums: [CGFloat?]) {
            let values: [CGFloat?] = windows.enumerated().map { index, window in
                if window.hasFixedValue, let fixedValue = window.fixedValue {
                    return clampedFixedValue(fixedValue, minimum: minimums[index], maximum: maximums[index])
                }
                if window.isConstraintFixed {
                    return clampedFixedValue(minimums[index], minimum: minimums[index], maximum: maximums[index])
                }
                return nil
            }
            self.values = values
            wasScaled = [Bool](repeating: false, count: windows.count)
            nonFixedIndices = windows.indices.filter { values[$0] == nil }
        }

        mutating func fit(availableSpace: CGFloat, floors: [CGFloat]) -> CGFloat {
            let epsilon: CGFloat = 0.001
            var fixedSum = values.compactMap(\.self).reduce(0, +)
            let fixedBudget = max(
                0,
                availableSpace - nonFixedIndices.reduce(CGFloat.zero) { $0 + floors[$1] }
            )
            if fixedSum > fixedBudget, fixedSum > epsilon {
                let fixedFloorSum = values.indices.reduce(CGFloat.zero) { partialResult, index in
                    values[index] == nil ? partialResult : partialResult + floors[index]
                }
                let allowedSurplus = max(0, fixedBudget - fixedFloorSum)
                let surplus = fixedSum - fixedFloorSum
                let surplusScale = surplus > epsilon ? allowedSurplus / surplus : 0
                for index in values.indices {
                    guard let fixedValue = values[index] else { continue }
                    let scaledValue = floors[index] + max(0, fixedValue - floors[index]) * surplusScale
                    wasScaled[index] = abs(scaledValue - fixedValue) > epsilon
                    values[index] = scaledValue
                }
                fixedSum = values.compactMap(\.self).reduce(0, +)
            }
            return max(0, availableSpace - fixedSum)
        }
    }

    struct WeightedCandidate {
        let index: Int
        let weight: CGFloat
        let minimum: CGFloat
    }

    struct WeightedAllocation {
        private var candidates: [WeightedCandidate]
        private var pendingWeight: CGFloat = 0

        init(indices: [Int], weights: [CGFloat], minimums: [CGFloat]) {
            let epsilon: CGFloat = 0.001
            var candidates: [WeightedCandidate] = []
            candidates.reserveCapacity(indices.count)
            for index in indices {
                let weight = max(weights[index], epsilon)
                candidates.append(WeightedCandidate(index: index, weight: weight, minimum: minimums[index]))
                pendingWeight += weight
            }
            candidates.sort { lhs, rhs in
                let lhsThreshold = lhs.minimum / lhs.weight
                let rhsThreshold = rhs.minimum / rhs.weight
                if abs(lhsThreshold - rhsThreshold) > epsilon {
                    return lhsThreshold > rhsThreshold
                }
                return lhs.index < rhs.index
            }
            self.candidates = candidates
        }

        mutating func distributeCapped(
            remainingSpace: CGFloat,
            maximums: borrowing [CGFloat?],
            values: inout [CGFloat]
        ) {
            var remaining = remainingSpace
            while !candidates.isEmpty {
                distribute(remainingSpace: remaining, values: &values)
                var capped = false
                for index in candidates.indices.reversed() {
                    let candidate = candidates[index]
                    guard let maximum = maximums[candidate.index], values[candidate.index] > maximum else { continue }
                    values[candidate.index] = maximum
                    remaining -= maximum
                    candidates.remove(at: index)
                    capped = true
                }
                guard capped else { return }
                pendingWeight = candidates.reduce(0) { $0 + $1.weight }
            }
        }

        mutating func distribute(remainingSpace: CGFloat, values: inout [CGFloat]) {
            let epsilon: CGFloat = 0.001
            var pinnedMinimumSum: CGFloat = 0
            var firstUnpinnedIndex = 0
            while firstUnpinnedIndex < candidates.count, pendingWeight > epsilon {
                let distributableSpace = max(0, remainingSpace - pinnedMinimumSum)
                let candidate = candidates[firstUnpinnedIndex]
                let share = distributableSpace * (candidate.weight / pendingWeight)
                guard share + epsilon < candidate.minimum else {
                    break
                }

                values[candidate.index] = candidate.minimum
                pinnedMinimumSum += candidate.minimum
                pendingWeight -= candidate.weight
                firstUnpinnedIndex += 1
            }

            if firstUnpinnedIndex < candidates.count, pendingWeight > epsilon {
                let distributableSpace = max(0, remainingSpace - pinnedMinimumSum)
                for candidate in candidates[firstUnpinnedIndex...] {
                    values[candidate.index] = distributableSpace * (candidate.weight / pendingWeight)
                }
            }
        }
    }
}

struct NiriColumnExpansionPlan {
    let availableWidth: CGFloat
    let leftmostColumnX: CGFloat?
    let activeColumnX: CGFloat?
    let countedNonActiveColumn: Bool

    init?(
        column: NiriContainer,
        columns: [NiriContainer],
        state: ViewportState,
        context: NiriInteractionContext,
        scale: CGFloat
    ) {
        guard let activeColumnIndex = columns.firstIndex(where: { $0 === column }) else { return nil }
        let gaps = context.gaps
        let viewX = state.columnX(
            at: state.activeColumnIndex.clamped(to: 0 ... max(0, columns.count - 1)),
            columns: columns,
            gap: gaps
        ) + state.viewOffset
        let viewportStart = (viewX + gaps).roundedToPhysicalPixel(scale: scale)
        let viewportEnd = (viewX + context.workingFrame.width).roundedToPhysicalPixel(scale: scale)

        var widthTaken: CGFloat = 0
        var leftmostColX: CGFloat?
        var activeColX: CGFloat?
        var activeColumnWasFullyVisible = false
        var countedNonActiveColumn = false

        for idx in columns.indices {
            let colX = state.columnX(at: idx, columns: columns, gap: gaps)
            if colX.roundedToPhysicalPixel(scale: scale) < viewportStart {
                continue
            }

            if leftmostColX == nil {
                leftmostColX = colX
            }

            let width = columns[idx].cachedWidth
            if (colX + width + gaps).roundedToPhysicalPixel(scale: scale) > viewportEnd {
                break
            }

            if idx == activeColumnIndex {
                activeColumnWasFullyVisible = true
                activeColX = colX
            } else {
                countedNonActiveColumn = true
            }

            widthTaken += width + gaps
        }

        guard activeColumnWasFullyVisible else { return nil }
        let availableWidth = context.workingFrame.width - gaps - widthTaken
        guard availableWidth.roundedToPhysicalPixel(scale: scale) > 0 else { return nil }

        self.availableWidth = availableWidth
        leftmostColumnX = leftmostColX
        activeColumnX = activeColX
        self.countedNonActiveColumn = countedNonActiveColumn
    }
}

struct NiriCalculationContext {
    let geometry: NiriLayoutGeometry
    let area: WorkingAreaContext
    let primaryGap: CGFloat
    let secondaryGap: CGFloat
    let time: TimeInterval
    let recordsPresentationGeometry: Bool
    let frames: NiriLayoutFrames
    let hiddenPlacementMonitor: HiddenPlacementMonitorContext?
    let hiddenPlacementMonitors: [HiddenPlacementMonitorContext]

    var orientation: Monitor.Orientation {
        geometry.orientation
    }

    init(
        geometry: NiriLayoutGeometry,
        time: TimeInterval,
        hiddenPlacementMonitor: HiddenPlacementMonitorContext?,
        hiddenPlacementMonitors: [HiddenPlacementMonitorContext],
        recordsPresentationGeometry: Bool = false
    ) {
        self.recordsPresentationGeometry = recordsPresentationGeometry
        self.geometry = geometry
        area = geometry.resolveWorkingArea()
        (primaryGap, secondaryGap) = geometry.axisGaps()
        self.time = time
        frames = NiriLayoutFrames(area: area, workspaceOffset: 0, orientation: geometry.orientation)
        self.hiddenPlacementMonitor = hiddenPlacementMonitor
        self.hiddenPlacementMonitors = hiddenPlacementMonitors
    }
}

enum NiriEdgeTuck {
    case settledOnly
    case parkFullWidthNeighbors
    case windowAnimations(NiriWindow.AnimationAxes)

    func permitsTuck(orientation: Monitor.Orientation) -> Bool {
        switch self {
        case .settledOnly,
             .parkFullWidthNeighbors: false
        case let .windowAnimations(windowAxes): !windowAxes.contains(.primary(for: orientation))
        }
    }
}

struct NiriViewportSampling {
    let viewOffset: CGFloat
    let settledVisibilityOffset: CGFloat?
    let isSettled: Bool
    let edgeTuck: NiriEdgeTuck
}

struct NiriViewportSelection {
    let state: ViewportState
    let workspaceId: WorkspaceDescriptor.ID
}

struct NiriContainerLayoutContext {
    let frames: NiriLayoutFrames
    let secondaryGap: CGFloat
    let time: TimeInterval
}

struct NiriColumnLayoutPass {
    let context: NiriCalculationContext
    let viewport: NiriLayoutViewport
    let activeIndex: Int
    let viewPosition: CGFloat
    let selectedNodeId: NodeId?
    let isSettled: Bool
    let tuckContentFrame: CGRect?
}
