// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

enum TabRailOwner: Hashable {
    case niriColumn(NodeId)

    var surfaceIdentifier: String {
        switch self {
        case let .niriColumn(id):
            "niri-column-\(id.uuid.uuidString)"
        }
    }
}

struct TabRailTabInfo: Equatable {
    let visualIndex: Int
    let token: WindowToken?
    let windowId: Int?
    let appName: String?
    let title: String?
    let isActive: Bool
    var icon: NSImage?

    var accessibilityLabel: String {
        let ordinal = "Tab \(visualIndex + 1)"
        switch (title?.nilIfEmpty, appName?.nilIfEmpty) {
        case let (title?, appName?):
            return "\(ordinal), \(title), \(appName)"
        case let (title?, nil):
            return "\(ordinal), \(title)"
        case let (nil, appName?):
            return "\(ordinal), \(appName)"
        case (nil, nil):
            return ordinal
        }
    }
}

struct TabRailInfo: Equatable {
    let workspaceId: WorkspaceDescriptor.ID
    let owner: TabRailOwner
    let plannedSeq: UInt64
    let tileFrame: CGRect
    let visibleTileFrame: CGRect
    let tabCount: Int
    let activeVisualIndex: Int
    let activeWindowId: Int?
    let orderingWindowId: Int?
    let displayFrame: CGRect?
    let tabs: [TabRailTabInfo]

    var key: TabRailKey {
        TabRailKey(workspaceId: workspaceId, owner: owner)
    }

    init(
        workspaceId: WorkspaceDescriptor.ID,
        owner: TabRailOwner,
        plannedSeq: UInt64,
        tileFrame: CGRect,
        visibleTileFrame: CGRect? = nil,
        tabCount: Int,
        activeVisualIndex: Int,
        activeWindowId: Int?,
        tabs: [TabRailTabInfo]? = nil,
        orderingWindowId: Int? = nil,
        displayFrame: CGRect? = nil
    ) {
        self.workspaceId = workspaceId
        self.owner = owner
        self.plannedSeq = plannedSeq
        self.tileFrame = tileFrame
        self.visibleTileFrame = visibleTileFrame ?? tileFrame
        self.tabCount = max(0, tabCount)
        self.activeVisualIndex = activeVisualIndex
        self.activeWindowId = activeWindowId
        self.orderingWindowId = orderingWindowId
        self.displayFrame = displayFrame
        self.tabs = tabs ?? Self.defaultTabs(tabCount: tabCount, activeVisualIndex: activeVisualIndex)
    }

    var normalizedTabs: [TabRailTabInfo] {
        let metadataByIndex = Dictionary(
            tabs.map { ($0.visualIndex, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return Self.defaultTabs(
            tabCount: tabCount,
            activeVisualIndex: activeVisualIndex
        ).map { fallback in
            metadataByIndex[fallback.visualIndex] ?? fallback
        }
    }

    private static func defaultTabs(tabCount: Int, activeVisualIndex: Int) -> [TabRailTabInfo] {
        guard tabCount > 0 else { return [] }
        let clampedActiveVisualIndex = min(max(0, activeVisualIndex), tabCount - 1)
        return (0 ..< tabCount).map { visualIndex in
            TabRailTabInfo(
                visualIndex: visualIndex,
                token: nil,
                windowId: nil,
                appName: nil,
                title: nil,
                isActive: visualIndex == clampedActiveVisualIndex
            )
        }
    }
}

struct TabRailKey: Hashable {
    let workspaceId: WorkspaceDescriptor.ID
    let owner: TabRailOwner
}

extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

@MainActor
final class TabRailManager {
    typealias SelectionHandler = (TabRailInfo, Int, WindowToken?) -> Void

    var onSelect: SelectionHandler?
    var onDrag: ((TabRailDrag) -> Void)?
    var acceptsDrags: (TabRailInfo) -> Bool = { _ in false }

    private var railWindows: [TabRailKey: TabRailWindow] = [:]
    private var railInfos: [TabRailKey: TabRailInfo] = [:]
    private let motionPolicy: MotionPolicy
    private let appInfoCache: AppInfoCache
    private var style: TabRailStyle = .compact

    init(motionPolicy: MotionPolicy = MotionPolicy(), appInfoCache: AppInfoCache = AppInfoCache()) {
        self.motionPolicy = motionPolicy
        self.appInfoCache = appInfoCache
    }

    func updateRails(_ infos: [TabRailInfo], forceOrdering: Bool = false, style: TabRailStyle = .compact) {
        self.style = style
        var desiredKeys = Set<TabRailKey>()
        desiredKeys.reserveCapacity(infos.count)
        for info in infos where info.tabCount > 0 {
            desiredKeys.insert(info.key)
            railInfos[info.key] = info
            if railWindows[info.key] != nil || Self.isRenderable(visibleTileFrame: info.visibleTileFrame) {
                updateRail(info, forceOrdering: forceOrdering)
            }
        }

        let staleWindowKeys = railWindows.keys.filter { !desiredKeys.contains($0) }
        for key in staleWindowKeys {
            railWindows.removeValue(forKey: key)?.close()
        }
        let staleInfoKeys = railInfos.keys.filter { !desiredKeys.contains($0) }
        for key in staleInfoKeys {
            railInfos.removeValue(forKey: key)
        }
    }

    func applyAnimationGeometry(
        _ commands: [TabRailGeometryCommand],
        in workspaceId: WorkspaceDescriptor.ID? = nil
    ) {
        for command in commands {
            if let workspaceId, command.key.workspaceId != workspaceId {
                continue
            }
            if let window = railWindows[command.key] {
                window.updateAnimationGeometry(command)
                continue
            }
            guard Self.isRenderable(visibleTileFrame: command.visibleTileFrame),
                  let info = railInfos[command.key]
            else {
                continue
            }
            let presentedInfo = TabRailInfo(
                workspaceId: info.workspaceId,
                owner: info.owner,
                plannedSeq: info.plannedSeq,
                tileFrame: command.tileFrame,
                visibleTileFrame: command.visibleTileFrame,
                tabCount: info.tabCount,
                activeVisualIndex: info.activeVisualIndex,
                activeWindowId: info.activeWindowId,
                tabs: info.tabs,
                orderingWindowId: command.orderingWindowId,
                displayFrame: command.displayFrame
            )
            railInfos[command.key] = presentedInfo
            updateRail(presentedInfo, forceOrdering: false)
        }
    }

    func existingWindow(for key: TabRailKey) -> NSWindow? {
        railWindows[key]
    }

    func rail(orderedAbove target: Int, at location: CGPoint?) -> TabRailWindow? {
        railWindows.values.first { $0.isOrderedAbove(target, at: location) }
    }

    func dragTarget(at point: CGPoint) -> TabRailDropTarget? {
        for index in railWindows.indices {
            guard let hit = railWindows[index].value.dragTarget(at: point) else { continue }
            let key = railWindows[index].key
            return TabRailDropTarget(
                workspaceId: key.workspaceId, owner: key.owner, token: hit.token, visualIndex: hit.visualIndex
            )
        }
        return nil
    }

    private func updateRail(_ info: TabRailInfo, forceOrdering: Bool) {
        let key = info.key
        let window = railWindows[key] ?? {
            let window = TabRailWindow(
                owner: info.owner, workspaceId: info.workspaceId, motionPolicy: motionPolicy, appInfoCache: appInfoCache
            )
            window.onSelect = { [weak self] info, visualIndex, token in
                self?.onSelect?(info, visualIndex, token)
            }
            window.onDrag = { [weak self] drag in
                self?.onDrag?(drag)
            }
            window.acceptsDrags = { [weak self] in self?.acceptsDrags($0) ?? false }
            railWindows[key] = window
            return window
        }()
        window.update(info: info, forceOrdering: forceOrdering, style: style)
    }

    func removeAll() {
        for (_, window) in railWindows {
            window.close()
        }
        railWindows.removeAll()
        railInfos.removeAll()
    }

    static func isRenderable(visibleTileFrame: CGRect) -> Bool {
        !visibleTileFrame.isNull
            && visibleTileFrame.width >= TabRailMetrics.minVisibleIntersection
            && visibleTileFrame.height >= TabRailMetrics.minVisibleIntersection
    }
}

enum TabRailStyle: Equatable {
    case compact
    case appIcons

    static let iconSize: CGFloat = 20
    static let iconRowHeight: CGFloat = 28

    init(appIcons: Bool) {
        self = appIcons ? .appIcons : .compact
    }

    var reservedWidth: CGFloat {
        switch self {
        case .compact: TabRailMetrics.totalWidth
        case .appIcons: 28
        }
    }

    var hitWidth: CGFloat {
        max(reservedWidth, TabRailMetrics.hitWidth)
    }

    func fittedHeight(tabCount: Int, availableHeight: CGFloat) -> CGFloat {
        switch self {
        case .compact:
            TabRailLayout.fittedHeight(tabCount: tabCount, availableHeight: availableHeight)
        case .appIcons:
            min(max(0, availableHeight), CGFloat(max(0, tabCount)) * Self.iconRowHeight)
        }
    }
}

enum TabRailMetrics {
    static let trackWidth: CGFloat = 10
    static let totalWidth: CGFloat = trackWidth
    static let hitWidth: CGFloat = 22
    static let trackCornerRadius: CGFloat = 5
    static let segmentCornerRadius: CGFloat = 2.5
    static let preferredSegmentHeight: CGFloat = 28
    static let preferredSegmentGap: CGFloat = 4
    static let minVisibleIntersection: CGFloat = 10
    static let minimumHitHeight: CGFloat = 20
    static let segmentWidth: CGFloat = 3
    static let segmentVerticalInset: CGFloat = 2
    static let trackEndInset: CGFloat = 6
    static let trackBorderWidth: CGFloat = 0.5
    static let hoverCardSize = CGSize(width: 260, height: 52)
    static let hoverCardGap: CGFloat = 8

    static func selectedColor(hovered: Bool) -> NSColor {
        let baseAlpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.86
        return NSColor.controlAccentColor.withAlphaComponent(min(1, baseAlpha + (hovered ? 0.1 : 0)))
    }

    static func unselectedColor(hovered: Bool, railHovered: Bool) -> NSColor {
        let baseAlpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.82 : 0.58
        let hoverAlpha: CGFloat = hovered ? 0.24 : (railHovered ? 0.08 : 0)
        return NSColor.labelColor.withAlphaComponent(min(0.92, baseAlpha + hoverAlpha))
    }

    static var hoverColor: NSColor {
        let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.2 : 0.1
        return NSColor.controlAccentColor.withAlphaComponent(alpha)
    }

    static var trackBorderColor: NSColor {
        let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.72 : 0.28
        return NSColor.separatorColor.withAlphaComponent(alpha)
    }
}

@MainActor
enum TabRailPlacement {
    static func frame(
        for visibleTileFrame: CGRect, tabCount: Int, style: TabRailStyle, displayFrame: CGRect? = nil
    ) -> CGRect {
        guard tabCount > 0,
              TabRailManager.isRenderable(visibleTileFrame: visibleTileFrame)
        else { return .zero }
        let width = style.hitWidth
        let height = style.fittedHeight(tabCount: tabCount, availableHeight: visibleTileFrame.height)
        guard height > 1 else { return .zero }
        let x = visibleTileFrame.minX - (width - style.reservedWidth)
        let y = visibleTileFrame.minY + (visibleTileFrame.height - height) / 2
        let frame = CGRect(x: x, y: y, width: width, height: height)
        return displayFrame.map { frame.intersection($0) } ?? frame
    }
}

enum TabRailOrderingPolicy {
    static func shouldReorder(
        forceOrdering: Bool,
        wasOrderedIn: Bool,
        lastActiveWindowId: Int?,
        activeWindowId: Int?
    ) -> Bool {
        forceOrdering || !wasOrderedIn || lastActiveWindowId != activeWindowId
    }
}

struct TabRailLayout: Equatable {
    struct Item: Equatable {
        let visualIndex: Int
        let hitRect: CGRect
        let pillRect: CGRect
    }

    static let empty = TabRailLayout(railRect: .zero, barRect: .zero, items: [])

    let railRect: CGRect
    let barRect: CGRect
    let items: [Item]

    init(railRect: CGRect, barRect: CGRect, items: [Item]) {
        self.railRect = railRect
        self.barRect = barRect
        self.items = items
    }

    init(tabCount: Int, bounds: CGRect, activeVisualIndex: Int = 0, scale: CGFloat = 2, firstVisibleIndex: Int? = nil) {
        guard tabCount > 0,
              bounds.width > 0,
              bounds.height >= TabRailMetrics.minimumHitHeight
        else {
            self = .empty
            return
        }

        let totalHeight = Self.preferredHeight(tabCount: tabCount)
        let active = min(max(0, activeVisualIndex), tabCount - 1)
        if bounds.height < totalHeight {
            self = Self.scrollableLayout(
                tabCount: tabCount, bounds: bounds, active: active, firstVisibleIndex: firstVisibleIndex
            )
            return
        }

        let segmentGap = TabRailMetrics.preferredSegmentGap
        let segmentHeight = TabRailMetrics.preferredSegmentHeight
        let railY = bounds.minY + max(0, (bounds.height - totalHeight) / 2)
        let railRect = CGRect(x: bounds.minX, y: railY, width: bounds.width, height: min(bounds.height, totalHeight))
        let sourceBarRect = Self.visualRailRect(in: railRect)

        var items: [Item] = []
        items.reserveCapacity(tabCount)

        for visualIndex in 0 ..< tabCount {
            let y = railRect.maxY
                - CGFloat(visualIndex + 1) * segmentHeight
                - CGFloat(visualIndex) * segmentGap
            let hitRect = CGRect(
                x: railRect.minX,
                y: y,
                width: railRect.width,
                height: segmentHeight
            ).intersection(railRect)
            let pillRect = CGRect(
                x: sourceBarRect.minX,
                y: hitRect.minY + TabRailMetrics.segmentVerticalInset,
                width: sourceBarRect.width,
                height: max(0, hitRect.height - TabRailMetrics.segmentVerticalInset * 2)
            )
            guard !hitRect.isNull, hitRect.width > 0, hitRect.height > 0 else { continue }
            items.append(Item(visualIndex: visualIndex, hitRect: hitRect, pillRect: pillRect))
        }

        self = Self.packedLayout(
            items: items,
            railRect: railRect,
            sourceBarRect: sourceBarRect,
            activeVisualIndex: active,
            scale: scale
        )
    }

    private static func scrollableLayout(
        tabCount: Int, bounds: CGRect, active: Int, firstVisibleIndex: Int?
    ) -> Self {
        // Keep the targets fixed as selection moves through a short rail.
        let count = min(tabCount, Int(bounds.height / TabRailMetrics.minimumHitHeight))
        let first = min(max(0, firstVisibleIndex ?? (active - count / 2)), tabCount - count)
        let height = bounds.height / CGFloat(count)
        let bar = Self.visualRailRect(in: bounds)
        let items = (0 ..< count).map { offset in
            let index = first + offset
            let hit = CGRect(
                x: bounds.minX,
                y: bounds.maxY - CGFloat(offset + 1) * height,
                width: bounds.width,
                height: height
            )
            let markerHeight = (height - 8) * (index == active ? 1 : TabRailSegmentGeometry.inactiveHeightRatio)
            let marker = CGRect(
                x: bar.midX - TabRailMetrics.segmentWidth / 2,
                y: hit.midY - markerHeight / 2,
                width: TabRailMetrics.segmentWidth,
                height: markerHeight
            )
            return Item(visualIndex: index, hitRect: hit, pillRect: marker)
        }
        return Self(railRect: bounds, barRect: bar, items: items)
    }

    private static func packedLayout(
        items: [Item],
        railRect: CGRect,
        sourceBarRect: CGRect,
        activeVisualIndex: Int,
        scale: CGFloat
    ) -> Self {
        let sourceRects = Dictionary(uniqueKeysWithValues: items.map { ($0.visualIndex, $0.pillRect) })
        let packedHeight = TabRailSegmentGeometry.packedHeight(
            sourceRects: sourceRects,
            selectedVisualIndex: activeVisualIndex,
            verticalMargin: TabRailMetrics.segmentVerticalInset,
            endInset: TabRailMetrics.trackEndInset,
            scale: scale
        )
        let trackHeight = min(sourceBarRect.height, packedHeight)
        let barRect = CGRect(
            x: sourceBarRect.minX,
            y: sourceBarRect.midY - trackHeight / 2,
            width: sourceBarRect.width,
            height: trackHeight
        )
        let markerRects = TabRailSegmentGeometry.equallyPaddedRects(
            sourceRects: sourceRects,
            trackBounds: barRect,
            selectedVisualIndex: activeVisualIndex,
            verticalMargin: TabRailMetrics.segmentVerticalInset,
            scale: scale
        )
        let hitRects = TabRailSegmentGeometry.hitRects(markerRects: markerRects, railRect: railRect)
        let packedItems = items.compactMap { item -> Item? in
            guard let markerRect = markerRects[item.visualIndex],
                  let hitRect = hitRects[item.visualIndex] else { return nil }
            return Item(visualIndex: item.visualIndex, hitRect: hitRect, pillRect: markerRect)
        }
        return Self(railRect: railRect, barRect: barRect, items: packedItems)
    }

    static func fittedHeight(tabCount: Int, availableHeight: CGFloat) -> CGFloat {
        guard tabCount > 0, availableHeight >= TabRailMetrics.minimumHitHeight else { return 0 }
        return min(availableHeight, preferredHeight(tabCount: tabCount))
    }

    static func visualRailRect(in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.maxX - TabRailMetrics.totalWidth,
            y: bounds.minY,
            width: TabRailMetrics.totalWidth,
            height: bounds.height
        )
    }

    private static func preferredHeight(tabCount: Int) -> CGFloat {
        CGFloat(tabCount) * TabRailMetrics.preferredSegmentHeight
            + CGFloat(max(0, tabCount - 1)) * TabRailMetrics.preferredSegmentGap
    }
}

enum TabRailSegmentGeometry {
    static let inactiveHeightRatio: CGFloat = 0.67

    static func hitRects(markerRects: [Int: CGRect], railRect: CGRect) -> [Int: CGRect] {
        let ordered = markerRects.sorted { $0.value.midY < $1.value.midY }
        var result: [Int: CGRect] = [:]
        result.reserveCapacity(ordered.count)
        for index in ordered.indices {
            let marker = ordered[index]
            let minY = index == ordered.startIndex
                ? railRect.minY
                : (ordered[index - 1].value.midY + marker.value.midY) / 2
            let maxY = index == ordered.index(before: ordered.endIndex)
                ? railRect.maxY
                : (marker.value.midY + ordered[index + 1].value.midY) / 2
            result[marker.key] = CGRect(
                x: railRect.minX,
                y: minY,
                width: railRect.width,
                height: max(0, maxY - minY)
            ).intersection(railRect)
        }
        return result
    }

    static func rect(
        sourceRect: CGRect,
        trackBounds: CGRect,
        width: CGFloat,
        selected: Bool,
        scale: CGFloat
    ) -> CGRect {
        let height = aligned(
            sourceRect.height * (selected ? 1 : inactiveHeightRatio),
            scale: scale
        )
        let horizontalGeometry = pixelAlignedHorizontalGeometry(
            trackBounds: trackBounds,
            width: width,
            scale: scale
        )
        return CGRect(
            x: horizontalGeometry.x,
            y: aligned(sourceRect.midY - height / 2, scale: scale),
            width: horizontalGeometry.width,
            height: height
        )
    }

    static func packedHeight(
        sourceRects: [Int: CGRect],
        selectedVisualIndex: Int,
        verticalMargin: CGFloat,
        endInset: CGFloat,
        scale: CGFloat
    ) -> CGFloat {
        let orderedRects = sourceRects.sorted { $0.value.midY < $1.value.midY }
        guard !orderedRects.isEmpty else { return 0 }

        let sourceGaps = zip(orderedRects, orderedRects.dropFirst()).map { lower, upper in
            max(0, upper.value.minY - lower.value.maxY - verticalMargin * 2)
        }
        let slotGap = sourceGaps.min() ?? 0
        let markerHeight = orderedRects.reduce(CGFloat.zero) { result, item in
            result + aligned(
                item.value.height * (item.key == selectedVisualIndex ? 1 : inactiveHeightRatio),
                scale: scale
            )
        }
        return markerHeight
            + CGFloat(max(0, orderedRects.count - 1)) * (verticalMargin * 2 + slotGap)
            + endInset * 2
    }

    static func equallyPaddedRects(
        sourceRects: [Int: CGRect],
        trackBounds: CGRect,
        selectedVisualIndex: Int,
        verticalMargin: CGFloat,
        scale: CGFloat
    ) -> [Int: CGRect] {
        let orderedRects = sourceRects.sorted { $0.value.midY < $1.value.midY }
        guard !orderedRects.isEmpty else { return [:] }

        let sourceGaps = zip(orderedRects, orderedRects.dropFirst()).map { lower, upper in
            max(0, upper.value.minY - lower.value.maxY - verticalMargin * 2)
        }
        let slotGap = sourceGaps.min() ?? 0
        let markerHeights = orderedRects.map { visualIndex, sourceRect in
            aligned(
                sourceRect.height * (visualIndex == selectedVisualIndex ? 1 : inactiveHeightRatio),
                scale: scale
            )
        }
        let totalHeight = markerHeights.reduce(0, +)
            + CGFloat(orderedRects.count) * verticalMargin * 2
            + CGFloat(max(0, orderedRects.count - 1)) * slotGap
        var cursorY = trackBounds.midY - totalHeight / 2
        let horizontalGeometry = pixelAlignedHorizontalGeometry(
            trackBounds: trackBounds,
            width: TabRailMetrics.segmentWidth,
            scale: scale
        )
        var result: [Int: CGRect] = [:]
        result.reserveCapacity(orderedRects.count)

        for ((visualIndex, _), markerHeight) in zip(orderedRects, markerHeights) {
            result[visualIndex] = CGRect(
                x: horizontalGeometry.x,
                y: aligned(cursorY + verticalMargin, scale: scale),
                width: horizontalGeometry.width,
                height: markerHeight
            )
            cursorY += markerHeight + verticalMargin * 2 + slotGap
        }
        return result
    }

    private static func pixelAlignedHorizontalGeometry(
        trackBounds: CGRect,
        width: CGFloat,
        scale: CGFloat
    ) -> (x: CGFloat, width: CGFloat) {
        guard scale > 0 else {
            return (trackBounds.midX - width / 2, width)
        }

        let trackPixelWidth = Int((trackBounds.width * scale).rounded())
        var segmentPixelWidth = max(1, Int((width * scale).rounded()))
        if trackPixelWidth.isMultiple(of: 2) != segmentPixelWidth.isMultiple(of: 2) {
            if segmentPixelWidth < trackPixelWidth {
                segmentPixelWidth += 1
            } else if segmentPixelWidth > 1 {
                segmentPixelWidth -= 1
            }
        }

        let alignedWidth = CGFloat(segmentPixelWidth) / scale
        let alignedX = (trackBounds.midX * scale - CGFloat(segmentPixelWidth) / 2).rounded() / scale
        return (alignedX, alignedWidth)
    }

    private static func aligned(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return value }
        return (value * scale).rounded() / scale
    }
}

struct TabRailDropTarget {
    let workspaceId: WorkspaceDescriptor.ID
    let owner: TabRailOwner
    let token: WindowToken
    let visualIndex: Int
}

struct TabRailDrag {
    let info: TabRailInfo
    let visualIndex: Int
    let token: WindowToken?
    let location: CGPoint
    let pressLocation: CGPoint
}

struct TabRailDragGesture {
    struct Event: Equatable {
        let visualIndex: Int
        let token: WindowToken?
        let pressPoint: CGPoint

        func pressedTab(in tabs: [TabRailTabInfo]) -> TabRailTabInfo? {
            guard let token else { return tabs.first { $0.visualIndex == visualIndex } }
            return tabs.first { $0.token == token }
        }
    }

    private var pressedIndex: Int?
    private var pressedToken: WindowToken?
    private var pressPoint = CGPoint.zero
    let threshold: CGFloat

    init(threshold: CGFloat = MoveConfiguration.default.dragThreshold) {
        self.threshold = threshold
    }

    mutating func press(visualIndex: Int, token: WindowToken?, at point: CGPoint) {
        pressedIndex = visualIndex
        pressedToken = token
        pressPoint = point
    }

    mutating func drag(to point: CGPoint) -> Event? {
        guard let pressedIndex,
              hypot(point.x - pressPoint.x, point.y - pressPoint.y) >= threshold
        else { return nil }
        self.pressedIndex = nil
        return Event(visualIndex: pressedIndex, token: pressedToken, pressPoint: pressPoint)
    }

    mutating func release() {
        pressedIndex = nil
    }
}

enum TabRailHoverCardPlacement {
    static func frame(
        railFrame: CGRect,
        itemRect: CGRect,
        cardSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat
    ) -> CGRect {
        let itemCenterY = railFrame.minY + itemRect.midY
        let leftX = railFrame.minX - gap - cardSize.width
        let rightX = railFrame.maxX + gap
        let x = leftX >= visibleFrame.minX ? leftX : min(rightX, visibleFrame.maxX - cardSize.width)
        let unclampedY = itemCenterY - cardSize.height / 2
        let y = min(
            max(unclampedY, visibleFrame.minY),
            max(visibleFrame.minY, visibleFrame.maxY - cardSize.height)
        )
        return CGRect(
            origin: CGPoint(x: max(visibleFrame.minX, x), y: y),
            size: cardSize
        )
    }
}

@MainActor
final class TabRailHoverCardWindow: NSPanel {
    private let effectView = NSVisualEffectView(frame: .zero)
    private let iconView = NSImageView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    init() {
        super.init(
            contentRect: CGRect(origin: .zero, size: TabRailMetrics.hoverCardSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        level = .floating
        ignoresMouseEvents = true
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false

        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 10
        effectView.layer?.masksToBounds = true
        contentView = effectView

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(iconView)
        effectView.addSubview(titleLabel)
        effectView.addSubview(detailLabel)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: effectView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 9),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2)
        ])
        refreshAppearance()
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    func show(tab: TabRailTabInfo, tabCount: Int, frame: CGRect) {
        let app = tab.token.flatMap { NSRunningApplication(processIdentifier: $0.pid) }
        iconView.image = app?.icon ?? NSImage(named: NSImage.applicationIconName)
        titleLabel.stringValue = tab.title?.nilIfEmpty
            ?? tab.appName?.nilIfEmpty
            ?? "Untitled window"
        let appName = tab.appName?.nilIfEmpty ?? app?.localizedName?.nilIfEmpty ?? "Window"
        detailLabel.stringValue = "\(appName) · Tab \(tab.visualIndex + 1) of \(tabCount)"
        setFrame(frame, display: false)
        orderFront(nil)
    }

    func hide() {
        if isVisible {
            orderOut(nil)
        }
    }

    func refreshAppearance() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        effectView.material = reduceTransparency ? .windowBackground : .hudWindow
        effectView.blendingMode = reduceTransparency ? .withinWindow : .behindWindow
        effectView.layer?.backgroundColor = reduceTransparency
            ? NSColor.windowBackgroundColor.cgColor
            : NSColor.clear.cgColor
        effectView.layer?.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0.5
        effectView.layer?.borderColor = TabRailMetrics.trackBorderColor.cgColor
        titleLabel.textColor = .labelColor
        detailLabel.textColor = .secondaryLabelColor
    }
}

final class TabRailAccessibilityElement: NSAccessibilityElement {
    private weak var parentElement: AnyObject?
    private var tab: TabRailTabInfo
    private var screenFrame: CGRect
    private let pressAction: (Int) -> Void
    private let revealAction: (Int) -> Void
    private(set) var isSelected: Bool

    var visualIndex: Int {
        tab.visualIndex
    }

    init(
        parent: AnyObject,
        tab: TabRailTabInfo,
        screenFrame: CGRect,
        pressAction: @escaping (Int) -> Void,
        revealAction: @escaping (Int) -> Void = { _ in }
    ) {
        parentElement = parent
        self.tab = tab
        self.screenFrame = screenFrame
        self.pressAction = pressAction
        self.revealAction = revealAction
        isSelected = tab.isActive
        super.init()
    }

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .radioButton
    }

    override func accessibilityLabel() -> String? {
        tab.accessibilityLabel
    }

    override func accessibilityValue() -> Any? {
        NSNumber(value: isSelected)
    }

    override func accessibilityParent() -> Any? {
        parentElement
    }

    override func accessibilityFrame() -> NSRect {
        screenFrame
    }

    override func isAccessibilityEnabled() -> Bool {
        true
    }

    override func accessibilityPerformPress() -> Bool {
        pressAction(tab.visualIndex)
        return true
    }

    override func setAccessibilityFocused(_ focused: Bool) {
        if focused { revealAction(tab.visualIndex) }
        super.setAccessibilityFocused(focused)
    }

    func update(tab: TabRailTabInfo, screenFrame: CGRect) {
        self.tab = tab
        self.screenFrame = screenFrame
    }

    func updateScreenFrame(_ screenFrame: CGRect) {
        self.screenFrame = screenFrame
    }

    func updateSelected(_ selected: Bool, postNotification: Bool) {
        guard isSelected != selected else { return }
        isSelected = selected
        if postNotification {
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }
}

final class TabRailIconRowView: NSView {
    let imageView = NSImageView()
    let selectionLayer = CAShapeLayer()
    private let motionPolicy: MotionPolicy
    private var selected = false
    private var hovered = false

    init(image: NSImage?, motionPolicy: MotionPolicy) {
        self.motionPolicy = motionPolicy
        super.init(frame: .zero)
        wantsLayer = true
        selectionLayer.fillColor = NSColor.clear.cgColor
        selectionLayer.actions = [
            "path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(),
            "bounds": NSNull(), "position": NSNull()
        ]
        layer?.addSublayer(selectionLayer)
        imageView.image = image ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setAccessibilityElement(false)
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let size = TabRailStyle.iconSize
        imageView.frame = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
        selectionLayer.frame = bounds
        selectionLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 5, cornerHeight: 5, transform: nil
        )
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        selectionLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    func update(selected: Bool, hovered: Bool, animate: Bool) {
        let changed = self.selected != selected
        guard changed || self.hovered != hovered else { return }
        self.selected = selected
        self.hovered = hovered
        updateAppearance(animate: animate && changed && motionPolicy.animationsEnabled)
    }

    func refreshAppearance() {
        updateAppearance(animate: false)
    }

    private func updateAppearance(animate: Bool) {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let fill = selected
            ? NSColor.controlAccentColor.withAlphaComponent(highContrast ? 0.45 : 0.25)
            : (hovered ? TabRailMetrics.hoverColor : NSColor.clear)
        let fromColor = selectionLayer.presentation()?.fillColor ?? selectionLayer.fillColor
        selectionLayer.removeAnimation(forKey: "selection.color")
        selectionLayer.fillColor = fill.cgColor
        selectionLayer.strokeColor = selected ? NSColor.labelColor.withAlphaComponent(highContrast ? 1 : 0.65)
            .cgColor : nil
        selectionLayer.lineWidth = highContrast ? 2 : 1
        guard animate, let fromColor else { return }
        let animation = CABasicAnimation(keyPath: "fillColor")
        animation.fromValue = fromColor
        animation.toValue = fill.cgColor
        animation.duration = 0.25
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        selectionLayer.add(animation, forKey: "selection.color")
    }
}
