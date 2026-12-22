// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import PomniLayerCorners

enum SurfaceKind: String, CaseIterable, Hashable, Sendable {
    case workspaceBar
    case systemStats
    case overview
    case workspaceSwipe
    case nativeFullscreenPlaceholder
    case tabRail
    case dragGhost
    case utility
    case hiddenBarPanel
    case statusPanel

    static let gestureTransparent: [SurfaceKind] = []
}

enum HitTestPolicy: Equatable {
    case interactive
    case frontmostInteractive
    case passthrough
}

enum CapturePolicy: Equatable {
    case included
    case excluded
}

struct SurfaceFrontmostInteractiveResolver {
    static let appKit = SurfaceFrontmostInteractiveResolver { window in
        guard let app = NSApp else { return false }
        return window.isKeyWindow
            || window.isMainWindow
            || app.keyWindow === window
            || app.mainWindow === window
    }

    let isFrontmost: @MainActor (NSWindow) -> Bool

    init(_ isFrontmost: @escaping @MainActor (NSWindow) -> Bool) {
        self.isFrontmost = isFrontmost
    }
}

struct SurfacePolicy: Equatable {
    let kind: SurfaceKind
    let hitTestPolicy: HitTestPolicy
    let capturePolicy: CapturePolicy
    let suppressesManagedFocusRecovery: Bool
}

struct SurfaceSceneRuntimeSnapshot: Equatable, Sendable {
    var total = 0
    var live = 0
    var dead = 0
    var numberBacked = 0
    var reverseEntries = 0
    var orphanReverseEntries = 0
    var highWater = 0
    var byKind: [SurfaceKind: Int] = [:]
}

@MainActor
final class SurfaceScene {
    struct SurfaceNode {
        let id: String
        var policy: SurfacePolicy
        weak var window: NSWindow?
        var windowObjectIdentifier: ObjectIdentifier?
        var windowNumber: Int?
        var frameProvider: (@MainActor () -> CGRect?)?
        var visibilityProvider: (@MainActor () -> Bool)?
        var regionProvider: (@MainActor () -> [CGRect])?
    }

    private var nodesByID: [String: SurfaceNode] = [:]
    private var windowIDByObject: [ObjectIdentifier: String] = [:]
    private var surfaceIDsByWindowNumber: [Int: Set<String>] = [:]
    private let frontmostInteractiveResolver: SurfaceFrontmostInteractiveResolver
    private var runtimeMetricsActive = false
    private var runtimeHighWater = 0

    init(frontmostInteractiveResolver: SurfaceFrontmostInteractiveResolver = .appKit) {
        self.frontmostInteractiveResolver = frontmostInteractiveResolver
    }

    func register(window: NSWindow, node: SurfaceNode) {
        let objectIdentifier = ObjectIdentifier(window)
        if let existingId = windowIDByObject[objectIdentifier], existingId != node.id {
            unregister(id: existingId)
        }
        unregister(id: node.id)

        var node = node
        node.window = window
        node.windowObjectIdentifier = objectIdentifier
        if window.windowNumber > 0 {
            node.windowNumber = window.windowNumber
        }
        nodesByID[node.id] = node
        windowIDByObject[objectIdentifier] = node.id
        if let windowNumber = node.windowNumber, windowNumber > 0 {
            surfaceIDsByWindowNumber[windowNumber, default: []].insert(node.id)
        }
        recordRuntimeHighWater()
    }

    func registerWindowNumber(node: SurfaceNode) {
        unregister(id: node.id)
        var node = node
        node.windowObjectIdentifier = nil
        nodesByID[node.id] = node
        if let windowNumber = node.windowNumber, windowNumber > 0 {
            surfaceIDsByWindowNumber[windowNumber, default: []].insert(node.id)
        }
        recordRuntimeHighWater()
    }

    @discardableResult
    func setManagedFocusRecoverySuppressed(_ suppressed: Bool, for window: NSWindow) -> Bool? {
        guard let id = windowIDByObject[ObjectIdentifier(window)], var node = nodesByID[id],
              node.window === window else { return nil }
        let previous = node.policy.suppressesManagedFocusRecovery
        guard previous != suppressed else { return previous }
        node.policy = SurfacePolicy(
            kind: node.policy.kind,
            hitTestPolicy: node.policy.hitTestPolicy,
            capturePolicy: node.policy.capturePolicy,
            suppressesManagedFocusRecovery: suppressed
        )
        nodesByID[id] = node
        return previous
    }

    func unregister(window: NSWindow) {
        unregister(id: windowIDByObject[ObjectIdentifier(window)])
    }

    func unregister(id: String?) {
        guard let id, let node = nodesByID.removeValue(forKey: id) else { return }
        if let objectIdentifier = node.windowObjectIdentifier,
           windowIDByObject[objectIdentifier] == id
        {
            windowIDByObject.removeValue(forKey: objectIdentifier)
        }
        if let windowNumber = node.windowNumber, windowNumber > 0 {
            var ids = surfaceIDsByWindowNumber[windowNumber] ?? []
            ids.remove(id)
            if ids.isEmpty {
                surfaceIDsByWindowNumber.removeValue(forKey: windowNumber)
            } else {
                surfaceIDsByWindowNumber[windowNumber] = ids
            }
        }
    }

    func contains(window: NSWindow?) -> Bool {
        guard let window, let id = windowIDByObject[ObjectIdentifier(window)] else { return false }
        return nodesByID[id]?.window === window
    }

    func contains(windowNumber: Int) -> Bool {
        guard windowNumber > 0 else { return false }
        if let ids = surfaceIDsByWindowNumber[windowNumber] {
            var containsLiveNode = false
            for id in ids {
                guard let node = nodesByID[id] else { continue }
                if node.windowObjectIdentifier == nil || node.window != nil {
                    containsLiveNode = true
                } else {
                    unregister(id: id)
                }
            }
            if containsLiveNode {
                return true
            }
        }

        guard let window = NSApplication.shared.window(withWindowNumber: windowNumber),
              let id = windowIDByObject[ObjectIdentifier(window)],
              var node = nodesByID[id], node.window === window
        else { return false }
        node.windowNumber = windowNumber
        nodesByID[id] = node
        surfaceIDsByWindowNumber[windowNumber, default: []].insert(id)
        return true
    }

    func containsInteractive(
        point: CGPoint, excluding kinds: [SurfaceKind] = [], excludingWindow: NSWindow? = nil
    ) -> Bool {
        let excludedWindowID = excludingWindow.map(ObjectIdentifier.init)
        return nodesByID.values.contains { node in
            guard !kinds.contains(node.policy.kind),
                  excludedWindowID == nil || node.windowObjectIdentifier != excludedWindowID,
                  node.policy.hitTestPolicy != .passthrough,
                  isVisible(node)
            else {
                return false
            }
            switch node.policy.hitTestPolicy {
            case .interactive:
                break
            case .frontmostInteractive:
                guard let window = node.window,
                      isFrontmostInteractiveWindow(window)
                else {
                    return false
                }
            case .passthrough:
                break
            }
            return contains(point, in: node)
        }
    }

    var hasFrontmostSuppressingWindow: Bool {
        guard let app = NSApp else { return false }
        let frontmostWindows: InlineArray<2, NSWindow?> = [app.keyWindow, app.mainWindow]
        for index in frontmostWindows.indices {
            guard let window = frontmostWindows[index], let node = node(for: window) else { continue }
            if node.policy.suppressesManagedFocusRecovery && isVisible(node) { return true }
        }
        return false
    }

    var hasVisibleSuppressingWindow: Bool {
        containsVisibleNode { $0.policy.suppressesManagedFocusRecovery }
    }

    func isCaptureEligible(windowNumber: Int) -> Bool {
        guard windowNumber > 0 else { return false }
        guard let ids = surfaceIDsByWindowNumber[windowNumber], !ids.isEmpty else { return true }
        return !ids.compactMap({ nodesByID[$0] }).contains {
            ($0.windowObjectIdentifier == nil || $0.window != nil)
                && $0.policy.capturePolicy == .excluded
        }
    }

    func visibleSurfaceIDs(
        kind: SurfaceKind? = nil,
        capturePolicy: CapturePolicy? = nil,
        suppressesManagedFocusRecovery: Bool? = nil
    ) -> [String] {
        matchingVisibleNodes(
            kind: kind,
            capturePolicy: capturePolicy,
            suppressesManagedFocusRecovery: suppressesManagedFocusRecovery
        )
        .map(\.id)
        .sorted()
    }

    func visibleWindows(
        kind: SurfaceKind? = nil,
        capturePolicy: CapturePolicy? = nil,
        suppressesManagedFocusRecovery: Bool? = nil
    ) -> [NSWindow] {
        matchingVisibleNodes(
            kind: kind,
            capturePolicy: capturePolicy,
            suppressesManagedFocusRecovery: suppressesManagedFocusRecovery
        )
        .compactMap(\.window)
        .sorted { lhs, rhs in
            lhs.windowNumber < rhs.windowNumber
        }
    }

    func reset() {
        nodesByID.removeAll()
        windowIDByObject.removeAll()
        surfaceIDsByWindowNumber.removeAll()
    }

    private func node(for window: NSWindow) -> SurfaceNode? {
        guard let id = windowIDByObject[ObjectIdentifier(window)] else { return nil }
        return nodesByID[id]
    }

    private func isFrontmostInteractiveWindow(_ window: NSWindow) -> Bool {
        frontmostInteractiveResolver.isFrontmost(window)
    }

    private func containsVisibleNode(where predicate: (SurfaceNode) -> Bool) -> Bool {
        nodesByID.values.contains { isVisible($0) && predicate($0) }
    }

    private var visibleNodes: [SurfaceNode] {
        nodesByID.values.filter(isVisible)
    }

    private func matchingVisibleNodes(
        kind: SurfaceKind?,
        capturePolicy: CapturePolicy?,
        suppressesManagedFocusRecovery: Bool?
    ) -> [SurfaceNode] {
        visibleNodes.filter { node in
            guard kind.map({ $0 == node.policy.kind }) ?? true else { return false }
            guard capturePolicy.map({ $0 == node.policy.capturePolicy }) ?? true else { return false }
            guard suppressesManagedFocusRecovery.map({ $0 == node.policy.suppressesManagedFocusRecovery }) ?? true
            else {
                return false
            }
            return true
        }
    }

    private func isVisible(_ node: SurfaceNode) -> Bool {
        if let visibilityProvider = node.visibilityProvider {
            return visibilityProvider()
        }
        if let window = node.window {
            return window.isVisible
        }
        if node.windowObjectIdentifier != nil {
            return false
        }
        return node.windowNumber != nil
    }

    private func resolvedFrame(for node: SurfaceNode) -> CGRect? {
        if let frameProvider = node.frameProvider {
            return frameProvider()
        }
        return node.window?.frame
    }

    private func contains(_ point: CGPoint, in node: SurfaceNode) -> Bool {
        if let regionProvider = node.regionProvider {
            return regionProvider().contains { $0.contains(point) }
        }
        return resolvedFrame(for: node)?.contains(point) == true
    }

    struct VisibleSurfaceInfo {
        let id: String
        let kind: SurfaceKind
        let hitTestPolicy: HitTestPolicy
        let capturePolicy: CapturePolicy
        let suppressesManagedFocusRecovery: Bool
        let frame: CGRect?
        let window: NSWindow?
    }

    func visibleSurfaceInfos() -> [VisibleSurfaceInfo] {
        visibleNodes.map { node in
            VisibleSurfaceInfo(
                id: node.id,
                kind: node.policy.kind,
                hitTestPolicy: node.policy.hitTestPolicy,
                capturePolicy: node.policy.capturePolicy,
                suppressesManagedFocusRecovery: node.policy.suppressesManagedFocusRecovery,
                frame: resolvedFrame(for: node),
                window: node.window
            )
        }
    }

    func containsGeometric(point: CGPoint) -> Bool {
        nodesByID.values.contains { node in
            guard node.policy.hitTestPolicy != .passthrough,
                  isVisible(node)
            else {
                return false
            }
            return contains(point, in: node)
        }
    }
}

extension SurfaceScene {
    func beginRuntimeCapture() {
        runtimeHighWater = nodesByID.count
        runtimeMetricsActive = true
    }

    func endRuntimeCapture() {
        runtimeMetricsActive = false
    }

    func runtimeSnapshot() -> SurfaceSceneRuntimeSnapshot {
        let nodeIds = Set(nodesByID.keys)
        let numberReverseEntries = surfaceIDsByWindowNumber.values.reduce(0) { $0 + $1.count }
        let live = nodesByID.values.count(where: {
            $0.window != nil && $0.windowObjectIdentifier != nil
        })
        let dead = nodesByID.values.count(where: {
            $0.window == nil && $0.windowObjectIdentifier != nil
        })
        let numberBacked = nodesByID.values.count(where: {
            $0.windowObjectIdentifier == nil
        })
        var byKind: [SurfaceKind: Int] = [:]
        for node in nodesByID.values {
            byKind[node.policy.kind, default: 0] += 1
        }
        let orphanObjectEntries = windowIDByObject.values.count(where: { !nodeIds.contains($0) })
        let orphanNumberEntries = surfaceIDsByWindowNumber.values.reduce(0) { count, ids in
            count + ids.count(where: { !nodeIds.contains($0) })
        }
        return SurfaceSceneRuntimeSnapshot(
            total: nodesByID.count,
            live: live,
            dead: dead,
            numberBacked: numberBacked,
            reverseEntries: windowIDByObject.count + numberReverseEntries,
            orphanReverseEntries: orphanObjectEntries + orphanNumberEntries,
            highWater: max(runtimeHighWater, nodesByID.count),
            byKind: byKind
        )
    }

    private func recordRuntimeHighWater() {
        guard runtimeMetricsActive else { return }
        runtimeHighWater = max(runtimeHighWater, nodesByID.count)
    }
}

struct DesiredBarSurface: Equatable {
    var monitor: Monitor
    var visible: Bool
    var snapshot: WorkspaceBarSnapshot
    var retainWhileHidden = false

    var isRetained: Bool {
        visible || retainWhileHidden
    }
}

struct DesiredSurfaceScene: Equatable {
    var tabRails: [TabRailInfo] = []
    var tabRailStyle: TabRailStyle = .compact
    var placeholders: [NativeFullscreenPlaceholderUpdate] = []
    var bars: [DesiredBarSurface] = []
    var niriColumns: [WorkspaceDescriptor.ID: NiriColumnSummary] = [:]

    static let empty = DesiredSurfaceScene()
}

enum SurfaceDerivation {
    @MainActor
    static func derive(world: WorldView) -> DesiredSurfaceScene {
        guard world.hasStartedServices else { return .empty }
        return DesiredSurfaceScene(
            tabRails: world.tabRailInfos(),
            tabRailStyle: world.tabRailStyle,
            placeholders: world.nativeFullscreenPlaceholders(),
            bars: world.barSurfaces(),
            niriColumns: world.publishesNiriColumnsToIPC ? world.niriColumnSummaries() : [:]
        )
    }
}

enum SurfacePanelGeometry {
    static func backingFrame(for frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX.rounded(.down), y: frame.minY.rounded(.down),
            width: frame.width.rounded(.up), height: frame.height.rounded(.up)
        )
    }
}

extension SurfaceReconciler {
    enum ReconcileScope: Int, Comparable {
        case barsOnly = -1
        case fullScene

        func coalesced(with other: Self) -> Self {
            self != other && (self == .barsOnly || other == .barsOnly)
                ? .fullScene
                : max(self, other)
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }
}

extension NSWindow {
    func order(_ place: NSWindow.OrderingMode, directlyRelativeTo otherWindow: UInt32) {
        guard !pomni_window_manager_order(self, place, otherWindow) else { return }
        order(place, relativeTo: Int(otherWindow))
    }

    func staysOnItsDisplay(at target: CGRect) -> Bool {
        WindowServerPlacementPolicy.staysOnDisplay(
            target,
            current: screen?.frame,
            centerIsOnADisplay: NSScreen.screens.contains { $0.frame.contains(target.center) }
        )
    }
}

extension NSEvent {
    var isWindowServerMove: Bool {
        type == .appKitDefined && subtype == .windowMoved
    }
}

enum WindowServerPlacementPolicy {
    static func staysOnDisplay(
        _ target: CGRect,
        current: CGRect?,
        centerIsOnADisplay: @autoclosure () -> Bool
    ) -> Bool {
        guard let current, current.intersects(target) else { return false }
        return current.contains(target.center) || !centerIsOnADisplay()
    }
}

@MainActor
final class WorkspaceSwipeBackdrop {
    private let wallpaperCache: OverviewWallpaperCache

    init(wallpaperCache: OverviewWallpaperCache = OverviewWallpaperCache()) {
        self.wallpaperCache = wallpaperCache
    }

    func image(for monitor: Monitor) -> CGImage? {
        let key = cacheKey(for: monitor)
        return wallpaperCache.image(for: monitor.displayId, maxPixelSize: key.maxPixelSize, frame: key.frame)
    }

    func hasImage(for monitor: Monitor) -> Bool {
        let key = cacheKey(for: monitor)
        return wallpaperCache.hasCapturedImage(for: monitor.displayId, maxPixelSize: key.maxPixelSize, frame: key.frame)
    }

    private func cacheKey(for monitor: Monitor) -> (maxPixelSize: Int, frame: CGRect) {
        (
            OverviewWallpaperCache.bucketedPixelSize(max(monitor.frame.width, monitor.frame.height)),
            ScreenCoordinateSpace.toWindowServer(rect: monitor.frame)
        )
    }

    var onCapture: (() -> Void)? {
        get { wallpaperCache.onCapture }
        set { wallpaperCache.onCapture = newValue }
    }

    func clearUnlessPending(for monitor: Monitor) {
        if !wallpaperCache.isPending(for: monitor.displayId) { clear() }
    }

    func clear() {
        wallpaperCache.clear()
    }
}

@MainActor
struct WorldView {
    private let controller: WMController

    init(controller: WMController) {
        self.controller = controller
    }

    var hasStartedServices: Bool {
        controller.hasStartedServices
    }

    var monitors: [Monitor] {
        controller.workspaceManager.monitors
    }

    var renderableFocusToken: WindowToken? {
        controller.workspaceManager.renderableFocusToken
    }

    var suppressedFocusToken: WindowToken? {
        controller.workspaceManager.suppressedFocusToken
    }

    var systemModalFocusToken: WindowToken? {
        controller.workspaceManager.systemModalFocusToken
    }

    func hasPendingNativeFullscreenTransition(for token: WindowToken) -> Bool {
        controller.workspaceManager.hasPendingNativeFullscreenTransition(for: token)
    }

    func hasPendingNativeFullscreenTransition(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        controller.workspaceManager.hasPendingNativeFullscreenTransition(in: workspaceId)
    }

    var spaceTopology: SpaceTopology {
        _read { yield controller.workspaceManager.spaceTopology }
    }

    func entry(for token: WindowToken) -> WindowState? {
        controller.workspaceManager.entry(for: token)
    }

    func isWindowFullscreenInLayout(_ token: WindowToken) -> Bool {
        entry(for: token).map { isWindowFullscreenInLayout($0) } ?? false
    }

    func isWindowFullscreenInLayout(_ entry: borrowing WindowState) -> Bool {
        controller.niriEngine?.isWindowFullscreen(entry.token, in: entry.workspaceId) == true
    }

    func isManagedWindowDisplayable(_ entry: borrowing WindowState) -> Bool {
        controller.isManagedWindowDisplayable(entry)
    }

    func isWorkspaceVisible(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        controller.workspaceManager.visibleWorkspaceIds().contains(workspaceId)
    }

    func tabRailInfos() -> [TabRailInfo] {
        guard controller.settings.tabRailModeUntracked != .hidden else { return [] }
        return controller.niriLayoutHandler.desiredTabRailInfos()
    }

    var tabRailStyle: TabRailStyle {
        controller.tabRailStyle
    }

    func barSurfaces() -> [DesiredBarSurface] {
        guard controller.hasWorkspaceBarDataConsumers else { return [] }
        let settings = controller.settings
        let layoutWindowTargets = controller.barWindowLayoutDemanded
        var bars: [DesiredBarSurface] = []
        for monitor in controller.workspaceManager.monitors {
            let resolved = settings.workspaceBar.resolved(for: monitor)
            let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)
            let projection = controller.workspaceBarProjection(
                for: monitor,
                projection: resolved.projectionOptions(layoutWindowTargets: layoutWindowTargets)
            )
            bars.append(
                DesiredBarSurface(
                    monitor: monitor,
                    visible: controller.isWorkspaceBarVisible(on: monitor, resolved: resolved),
                    snapshot: WorkspaceBarSnapshot(
                        projection: projection,
                        showLabels: resolved.showLabels,
                        layout: settings.workspaceBar.activeLayout,
                        showSystemStatsButton: resolved.systemStatsButton,
                        backgroundOpacity: resolved.backgroundOpacity,
                        inactiveIconOpacity: resolved.inactiveIconOpacity,
                        transparentBackground: resolved.transparentBackground,
                        solidBlackBackground: resolved.solidBlackBackground,
                        showItemBackgrounds: resolved.showItemBackgrounds,
                        showAccentHighlights: resolved.showAccentHighlights,
                        barHeight: geometry.barHeight,
                        accentColor: resolved.accentColor,
                        textColor: resolved.textColor,
                        orientation: resolved.position.orientation,
                        secureInputActive: controller.isSecureInputIndicated
                    ),
                    retainWhileHidden: controller.canAutoHideWorkspaceBar(on: monitor, resolved: resolved)
                )
            )
        }
        return bars
    }

    var publishesNiriColumnsToIPC: Bool {
        controller.hasWindowOrLayoutEventSubscribers
    }

    func niriColumnSummaries() -> [WorkspaceDescriptor.ID: NiriColumnSummary] {
        var summaries: [WorkspaceDescriptor.ID: NiriColumnSummary] = [:]
        for workspace in controller.workspaceManager.workspaces {
            summaries[workspace.id] = controller.niriLayoutHandler.columnSummary(for: workspace.id)
        }
        return summaries
    }

    func nativeFullscreenPlaceholders() -> [NativeFullscreenPlaceholderUpdate] {
        let workspaceManager = controller.workspaceManager
        var updates: [NativeFullscreenPlaceholderUpdate] = []
        for record in workspaceManager.nativeFullscreenRecordsByOriginalToken.values {
            let entry = workspaceManager.entry(for: record.currentToken)
            updates.append(
                NativeFullscreenPlaceholderUpdate(
                    originalToken: record.originalToken,
                    currentToken: record.currentToken,
                    workspaceId: record.workspaceId,
                    windowTitle: entry?.managedReplacementMetadata?.title ?? "",
                    frame: .zero,
                    displayContext: nil,
                    selected: workspaceManager.selectedManagedToken == record.currentToken
                        || workspaceManager.pendingFocusedToken == record.currentToken,
                    visible: record.transition == .suspended
                        && entry?.layoutReason == .nativeFullscreen
                        && entry.map(isPlaceholderDescriptorVisible(entry:)) == true
                )
            )
        }
        updates.sort {
            ($0.originalToken.pid, $0.originalToken.windowId) < ($1.originalToken.pid, $1.originalToken.windowId)
        }
        return updates
    }

    private func isPlaceholderDescriptorVisible(entry: WindowState) -> Bool {
        let workspaceManager = controller.workspaceManager
        guard isWorkspaceVisible(entry.workspaceId),
              !workspaceManager.isWindowSuppressedByMacOS(entry.token),
              !workspaceManager.isHiddenInCorner(entry.token)
        else { return false }
        guard spaceTopology.isPopulated,
              let monitor = workspaceManager.monitor(for: entry.workspaceId),
              spaceTopology.isDisplayShowingFullscreenSpace(on: monitor) == false
        else { return false }
        return true
    }
}
