// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Foundation
import QuartzCore

enum OverviewHotkeyDisposition: Equatable {
    case inactive
    case handled
    case blocked
}

enum OverviewPhysicalHotkeyAction: Equatable {
    case cancel
    case activateSelection
}

@MainActor
struct OverviewEnvironment {
    var frontmostApplicationPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var currentProcessID: () -> pid_t = { getpid() }
    var activatePomni: () -> Void = { NSApp.activate(ignoringOtherApps: true) }
    var activateApplication: (pid_t) -> Void = { pid in
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }

    var addLocalEventMonitor: (
        NSEvent.EventTypeMask,
        @escaping (NSEvent) -> NSEvent?
    ) -> Any? = { mask, handler in
        NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
    }

    var removeEventMonitor: (Any) -> Void = { monitor in
        NSEvent.removeMonitor(monitor)
    }

    var notificationCenter: NotificationCenter = .default
    var schedulePostCloseHandoff: (@escaping @MainActor () -> Void) -> Void = { handoff in
        Task { @MainActor in
            await Task.yield()
            handoff()
        }
    }

    var windowTitle: (WindowState) -> String? = { entry in
        entry.target.hostedMetadata?.title
            ?? AXWindowService.titlePreferFast(windowId: UInt32(entry.windowId))
    }

    var windowFrame: (WindowState) -> CGRect? = { entry in
        guard let axRef = entry.axRef else { return nil }
        return AXWindowService.framePreferFast(axRef)
    }

    var onThumbnailCaptureStarted: () -> Void = {}
    var onCachedProjectionRefreshed: (Set<WorkspaceDescriptor.ID>) -> Void = { _ in }
}

extension OverviewController {
    enum OverviewDismissReason {
        case cancel
        case selection
        case workspaceActivation
        case externalDeactivation

        var shouldRestorePreviousApplication: Bool {
            switch self {
            case .cancel:
                true
            case .selection,
                 .workspaceActivation,
                 .externalDeactivation:
                false
            }
        }
    }
}

@MainActor
enum OverviewNavigation {
    private static let navigationGeometryEpsilon: CGFloat = 0.5

    private struct HorizontalCandidate {
        let handle: WindowHandle
        let midY: CGFloat
        let horizontalDistance: CGFloat
        let verticalDistance: CGFloat
        let verticalOverlap: CGFloat
    }

    private struct VerticalCandidate {
        let handle: WindowHandle
        let verticalDistance: CGFloat
        let horizontalDistance: CGFloat
        let midY: CGFloat
    }

    static func findNextWindow(
        in layout: OverviewLayout,
        from currentHandle: WindowHandle?,
        direction: Direction
    ) -> WindowHandle? {
        guard let firstMatchingHandle = OverviewSearchFilter.firstMatchingWindow(in: layout)?.handle else {
            return nil
        }
        guard let currentHandle,
              let currentWindow = layout.window(for: currentHandle),
              currentWindow.matchesSearch
        else {
            return firstMatchingHandle
        }

        switch direction {
        case .left:
            return findHorizontalWindow(
                in: layout,
                from: currentWindow,
                movingLeft: true
            )

        case .right:
            return findHorizontalWindow(
                in: layout,
                from: currentWindow,
                movingLeft: false
            )

        case .up:
            return findVerticalWindow(in: layout, from: currentWindow, movingUp: true)

        case .down:
            return findVerticalWindow(in: layout, from: currentWindow, movingUp: false)
        }
    }

    private static func findHorizontalWindow(
        in layout: OverviewLayout,
        from currentWindow: OverviewWindowItem,
        movingLeft: Bool
    ) -> WindowHandle {
        let currentFrame = currentWindow.overviewFrame
        var directCandidate: HorizontalCandidate?

        for section in layout.workspaceSections where section.workspaceId == currentWindow.workspaceId {
            for window in section.windows
                where window.matchesSearch && window.isDisplayed && window.handle != currentWindow.handle
            {
                let frame = window.overviewFrame
                let horizontalDelta = frame.midX - currentFrame.midX
                let verticalOverlap = min(frame.maxY, currentFrame.maxY) - max(frame.minY, currentFrame.minY)
                guard abs(horizontalDelta) > navigationGeometryEpsilon,
                      verticalOverlap > navigationGeometryEpsilon
                else {
                    continue
                }

                let candidate = HorizontalCandidate(
                    handle: window.handle,
                    midY: frame.midY,
                    horizontalDistance: abs(horizontalDelta),
                    verticalDistance: abs(frame.midY - currentFrame.midY),
                    verticalOverlap: verticalOverlap
                )
                let isDirect = movingLeft ? horizontalDelta < 0 : horizontalDelta > 0
                if isDirect,
                   directCandidate.map({ isBetterAligned(candidate, than: $0) }) ?? true
                {
                    directCandidate = candidate
                }
            }
        }

        return directCandidate?.handle ?? currentWindow.handle
    }

    private static func findVerticalWindow(
        in layout: OverviewLayout,
        from currentWindow: OverviewWindowItem,
        movingUp: Bool
    ) -> WindowHandle? {
        let currentFrame = currentWindow.overviewFrame
        var bestCandidate: VerticalCandidate?
        var bestAlignedCandidate: VerticalCandidate?

        for section in layout.workspaceSections {
            for window in section.windows
                where window.matchesSearch && window.isDisplayed && window.handle != currentWindow.handle
            {
                let frame = window.overviewFrame
                let signedDistance = frame.midY - currentFrame.midY
                guard movingUp ? signedDistance > 0 : signedDistance < 0 else { continue }

                let candidate = VerticalCandidate(
                    handle: window.handle,
                    verticalDistance: abs(signedDistance),
                    horizontalDistance: abs(frame.midX - currentFrame.midX),
                    midY: frame.midY
                )
                if bestCandidate.map({ isBetterVerticalDirection(candidate, than: $0, movingUp: movingUp) }) ?? true {
                    bestCandidate = candidate
                }
                if candidate.horizontalDistance < currentFrame.width,
                   bestAlignedCandidate.map({
                       isBetterVerticalDirection(candidate, than: $0, movingUp: movingUp)
                   }) ?? true
                {
                    bestAlignedCandidate = candidate
                }
            }
        }

        return bestAlignedCandidate?.handle ?? bestCandidate?.handle
    }

    private static func isBetterVerticalDirection(
        _ candidate: VerticalCandidate,
        than current: VerticalCandidate,
        movingUp: Bool
    ) -> Bool {
        if candidate.verticalDistance < 100,
           current.verticalDistance < 100,
           candidate.horizontalDistance != current.horizontalDistance
        {
            return candidate.horizontalDistance < current.horizontalDistance
        }
        if candidate.verticalDistance != current.verticalDistance {
            return candidate.verticalDistance < current.verticalDistance
        }
        if candidate.horizontalDistance != current.horizontalDistance {
            return candidate.horizontalDistance < current.horizontalDistance
        }
        if candidate.midY != current.midY {
            return movingUp ? candidate.midY < current.midY : candidate.midY > current.midY
        }
        if candidate.handle.pid != current.handle.pid {
            return candidate.handle.pid < current.handle.pid
        }
        return candidate.handle.windowId < current.handle.windowId
    }

    private static func isBetterAligned(
        _ candidate: HorizontalCandidate,
        than current: HorizontalCandidate
    ) -> Bool {
        if candidate.horizontalDistance != current.horizontalDistance {
            return candidate.horizontalDistance < current.horizontalDistance
        }
        return isBetterVerticalMatch(candidate, than: current)
    }

    private static func isBetterVerticalMatch(
        _ candidate: HorizontalCandidate,
        than current: HorizontalCandidate
    ) -> Bool {
        if candidate.verticalOverlap != current.verticalOverlap {
            return candidate.verticalOverlap > current.verticalOverlap
        }
        if candidate.verticalDistance != current.verticalDistance {
            return candidate.verticalDistance < current.verticalDistance
        }
        if candidate.midY != current.midY {
            return candidate.midY > current.midY
        }
        if candidate.handle.pid != current.handle.pid {
            return candidate.handle.pid < current.handle.pid
        }
        return candidate.handle.windowId < current.handle.windowId
    }
}

extension OverviewNavigation {
    static func selectionAfterRemoving(
        _ removedHandle: WindowHandle,
        from visibleOrder: [WindowHandle],
        availableHandles: Set<WindowHandle>
    ) -> WindowHandle? {
        guard let removedIndex = visibleOrder.firstIndex(of: removedHandle) else {
            return visibleOrder.first { availableHandles.contains($0) }
        }
        if removedIndex + 1 < visibleOrder.count,
           let next = visibleOrder[(removedIndex + 1)...].first(where: { availableHandles.contains($0) })
        {
            return next
        }
        return visibleOrder[..<removedIndex].reversed().first { availableHandles.contains($0) }
    }
}

enum OverviewSelection: Hashable {
    case window(WindowHandle)
    case workspace(WorkspaceDescriptor.ID)
    case newWorkspace(Monitor.ID)

    var windowHandle: WindowHandle? {
        guard case let .window(handle) = self else { return nil }
        return handle
    }

    func frame(in layout: OverviewLayout) -> CGRect? {
        switch self {
        case let .window(handle):
            layout.window(for: handle)?.overviewFrame
        case let .workspace(id):
            layout.workspaceSections.first { $0.workspaceId == id && $0.isEmpty }?.visibleFrame
        case let .newWorkspace(id):
            layout.newWorkspaceTarget.flatMap { $0.monitorId == id ? $0.frame : nil }
        }
    }
}

extension OverviewNavigation {
    static func selections(in layout: borrowing OverviewLayout, searching: Bool) -> [OverviewSelection] {
        var selections: [OverviewSelection] = []
        _ = findSelection(in: layout, searching: searching) { selection in
            selections.append(selection)
            return false
        }
        return selections
    }

    static func firstSelection(in layout: borrowing OverviewLayout, searching: Bool) -> OverviewSelection? {
        findSelection(in: layout, searching: searching) { _ in true }
    }

    private static func findSelection(
        in layout: borrowing OverviewLayout,
        searching: Bool,
        where matches: (OverviewSelection) -> Bool
    ) -> OverviewSelection? {
        for section in layout.workspaceSections {
            if section.isEmpty, !searching {
                let selection = OverviewSelection.workspace(section.workspaceId)
                if matches(selection) { return selection }
            } else {
                for window in section.windows where window.matchesSearch {
                    let selection = OverviewSelection.window(window.handle)
                    if matches(selection) { return selection }
                }
            }
        }
        if !searching, let target = layout.newWorkspaceTarget {
            let selection = OverviewSelection.newWorkspace(target.monitorId)
            if matches(selection) { return selection }
        }
        return nil
    }

    static func cycledSelection(
        in layout: OverviewLayout,
        from current: OverviewSelection?,
        forward: Bool,
        searching: Bool
    ) -> OverviewSelection? {
        let candidates = selections(in: layout, searching: searching)
        guard !candidates.isEmpty else { return nil }
        guard let current, let index = candidates.firstIndex(of: current) else { return candidates.first }
        let nextIndex = index + (forward ? 1 : -1)
        return candidates.indices.contains(nextIndex) ? candidates[nextIndex] : current
    }

    static func nextSelection(
        in layout: OverviewLayout,
        from current: OverviewSelection?,
        direction: Direction,
        searching: Bool
    ) -> OverviewSelection? {
        let candidates = selections(in: layout, searching: searching)
        guard let current, candidates.contains(current), let frame = current.frame(in: layout) else {
            return candidates.first
        }
        if direction == .left || direction == .right {
            guard let handle = current.windowHandle else { return current }
            return findNextWindow(in: layout, from: handle, direction: direction).map(OverviewSelection.window)
        }
        let movingUp = direction == .up
        let windowCandidate = current.windowHandle.flatMap {
            findNextWindow(in: layout, from: $0, direction: direction).map(OverviewSelection.window)
        }
        var best = windowCandidate
        var bestDistance = best?.frame(in: layout).map { abs($0.midY - frame.midY) } ?? .infinity
        var bestHorizontal = best?.frame(in: layout).map { abs($0.midX - frame.midX) } ?? .infinity
        for candidate in candidates where candidate != current {
            if let handle = candidate.windowHandle {
                if current.windowHandle != nil || layout.window(for: handle)?.isDisplayed != true { continue }
            }
            guard let candidateFrame = candidate.frame(in: layout) else { continue }
            let delta = candidateFrame.midY - frame.midY
            guard movingUp ? delta > 0 : delta < 0 else { continue }
            let distance = abs(delta)
            let horizontal = abs(candidateFrame.midX - frame.midX)
            if distance < bestDistance || (distance == bestDistance && horizontal < bestHorizontal) {
                best = candidate
                bestDistance = distance
                bestHorizontal = horizontal
            }
        }
        return best ?? current
    }
}

@MainActor
final class OverviewSnapshot {
    private weak var wmController: WMController?
    private let facts: OverviewWindowFacts
    private(set) var workspaces: [OverviewWorkspaceLayoutItem] = []
    private(set) var windows: [WindowHandle: OverviewWindowLayoutData] = [:]
    private(set) var niriSnapshotsByWorkspace: [WorkspaceDescriptor.ID: NiriOverviewWorkspaceSnapshot] = [:]

    init(wmController: WMController, facts: OverviewWindowFacts) {
        self.wmController = wmController
        self.facts = facts
    }

    var windowIds: [Int] {
        windows.values.map(\.token.windowId).sorted()
    }

    func reset() {
        workspaces = []
        windows = [:]
        niriSnapshotsByWorkspace = [:]
    }

    func remove(_ handle: WindowHandle) -> OverviewWindowLayoutData? {
        windows.removeValue(forKey: handle)
    }

    func refresh(affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>, settledNiriFrames: Bool = false) {
        guard let wmController else { return }
        let workspaceManager = wmController.workspaceManager
        refreshWorkspaces(affectedWorkspaceIds: affectedWorkspaceIds, workspaceManager: workspaceManager)
        let projections = refreshEngineProjections(
            affectedWorkspaceIds: affectedWorkspaceIds,
            wmController: wmController,
            settledNiriFrames: settledNiriFrames
        )
        refreshCachedWindows(engineFrames: projections.frames)
        for workspaceId in projections.niriWorkspaceIds {
            reconcileNiriOverviewProjection(
                workspaceId: workspaceId,
                frames: projections.frames
            )
        }
    }

    private func refreshWorkspaces(
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        workspaceManager: WorkspaceManager
    ) {
        guard let wmController else { return }
        var workspaces: [OverviewWorkspaceLayoutItem] = []
        for monitor in workspaceManager.monitors {
            let activeWorkspaceId = workspaceManager.activeWorkspace(on: monitor.id)?.id
            for workspace in displayedWorkspaces(
                on: monitor,
                activeWorkspaceId: activeWorkspaceId,
                workspaceManager: workspaceManager
            ) {
                workspaces.append(OverviewWorkspaceLayoutItem(
                    id: workspace.id,
                    name: wmController.settings.workspaces.displayName(for: workspace.name),
                    isActive: workspace.id == activeWorkspaceId,
                    displayId: monitor.displayId
                ))
            }
        }
        self.workspaces = workspaces
    }

    private struct EngineProjections {
        var frames: [WindowToken: CGRect]
        var niriWorkspaceIds: Set<WorkspaceDescriptor.ID>
    }

    private func refreshEngineProjections(
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        wmController: WMController,
        settledNiriFrames: Bool
    ) -> EngineProjections {
        var engineFrames: [WindowToken: CGRect] = [:]
        var niriWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        for workspaceId in affectedWorkspaceIds {
            niriWorkspaceIds.insert(workspaceId)
            let frames = (settledNiriFrames ? wmController.niriLayoutHandler.settledFrames(in: workspaceId) : nil)
                ?? wmController.niriEngine?.captureWindowFrames(in: workspaceId)
            if let frames {
                engineFrames.merge(frames) { _, new in new }
            }
            if let snapshot = wmController.niriLayoutHandler.overviewSnapshot(for: workspaceId),
               let filteredSnapshot = facts.cachedNiriSnapshot(snapshot)
            {
                niriSnapshotsByWorkspace[workspaceId] = filteredSnapshot
            } else {
                niriSnapshotsByWorkspace.removeValue(forKey: workspaceId)
            }
        }

        return EngineProjections(
            frames: engineFrames,
            niriWorkspaceIds: niriWorkspaceIds
        )
    }

    private func refreshCachedWindows(engineFrames: [WindowToken: CGRect]) {
        var staleHandles: [WindowHandle] = []
        for (handle, data) in windows {
            guard let entry = facts.visibleManagedEntry(for: handle) else {
                staleHandles.append(handle)
                continue
            }
            let frame = engineFrames[entry.token] ?? data.frame
            let title = facts.presentationTitle(for: entry, fallback: data.title)
            if entry.token != data.token || entry.workspaceId != data.workspaceId || frame != data.frame || data
                .floatingPreviewFrame != facts.floatingPreviewFrame(for: entry)
                || data.title != title
            {
                windows[handle] = OverviewWindowLayoutData(
                    token: entry.token,
                    workspaceId: entry.workspaceId,
                    title: title,
                    appName: data.appName,
                    appIcon: data.appIcon,
                    frame: frame,
                    isNativeFullscreen: data.isNativeFullscreen,
                    floatingPreviewFrame: facts.floatingPreviewFrame(for: entry)
                )
            }
        }
        for handle in staleHandles {
            windows.removeValue(forKey: handle)
        }
    }

    func build() {
        guard let wmController else { return }
        let workspaceManager = wmController.workspaceManager

        var workspaces: [OverviewWorkspaceLayoutItem] = []
        var windowData: [WindowHandle: OverviewWindowLayoutData] = [:]

        for monitor in workspaceManager.monitors {
            let activeWs = workspaceManager.activeWorkspace(on: monitor.id)

            for ws in displayedWorkspaces(
                on: monitor,
                activeWorkspaceId: activeWs?.id,
                workspaceManager: workspaceManager
            ) {
                workspaces.append(OverviewWorkspaceLayoutItem(
                    id: ws.id,
                    name: wmController.settings.workspaces.displayName(for: ws.name),
                    isActive: ws.id == activeWs?.id,
                    displayId: monitor.displayId
                ))

                for entry in workspaceManager.entries(in: ws.id) {
                    guard facts.isOverviewEligible(entry, workspaceManager: workspaceManager),
                          let handle = workspaceManager.handle(for: entry.token)
                    else {
                        continue
                    }

                    windowData[handle] = facts.makeOverviewWindowData(
                        for: entry,
                        preferredFrame: nil,
                        appInfoCache: wmController.appInfoCache
                    )
                }
            }
        }

        self.workspaces = workspaces
        windows = windowData
        niriSnapshotsByWorkspace = buildNiriOverviewSnapshots()
    }

    private func displayedWorkspaces(
        on monitor: Monitor,
        activeWorkspaceId: WorkspaceDescriptor.ID?,
        workspaceManager: WorkspaceManager
    ) -> [WorkspaceDescriptor] {
        let workspaces = workspaceManager.workspaces(on: monitor.id)
        guard wmController?.settings.workspaceBar.resolved(for: monitor).hideEmptyWorkspaces == true else {
            return workspaces
        }
        return workspaces.filter { $0.id == activeWorkspaceId || workspaceManager.isOccupied($0.id) }
    }
}

extension OverviewSnapshot {
    private func reconcileNiriOverviewProjection(
        workspaceId: WorkspaceDescriptor.ID,
        frames: [WindowToken: CGRect]
    ) {
        guard let wmController else { return }
        let workspaceManager = wmController.workspaceManager
        var desiredHandles: Set<WindowHandle> = []

        for entry in workspaceManager.entries(in: workspaceId) {
            guard facts.isOverviewEligible(entry, workspaceManager: workspaceManager),
                  let handle = workspaceManager.handle(for: entry.token)
            else {
                continue
            }

            desiredHandles.insert(handle)
            let frame = frames[entry.token]
                ?? windows[handle]?.frame
                ?? facts.windowFrame(entry)
                ?? .zero
            if let data = windows[handle] {
                if data.token != entry.token || data.workspaceId != workspaceId || data.frame != frame || data
                    .floatingPreviewFrame != facts.floatingPreviewFrame(for: entry)
                {
                    windows[handle] = OverviewWindowLayoutData(
                        token: entry.token,
                        workspaceId: workspaceId,
                        title: data.title,
                        appName: data.appName,
                        appIcon: data.appIcon,
                        frame: frame,
                        isNativeFullscreen: data.isNativeFullscreen,
                        floatingPreviewFrame: facts.floatingPreviewFrame(for: entry)
                    )
                }
            } else {
                windows[handle] = facts.makeOverviewWindowData(
                    for: entry,
                    preferredFrame: frame,
                    appInfoCache: wmController.appInfoCache
                )
            }
        }

        let staleHandles = windows.compactMap { handle, data in
            data.workspaceId == workspaceId && !desiredHandles.contains(handle) ? handle : nil
        }
        for handle in staleHandles {
            windows.removeValue(forKey: handle)
        }
    }

    private func buildNiriOverviewSnapshots() -> [WorkspaceDescriptor.ID: NiriOverviewWorkspaceSnapshot] {
        guard let wmController, wmController.niriEngine != nil else { return [:] }

        var snapshots: [WorkspaceDescriptor.ID: NiriOverviewWorkspaceSnapshot] = [:]
        snapshots.reserveCapacity(workspaces.count)

        for workspace in workspaces {
            guard facts.isNiriLayout(workspaceId: workspace.id),
                  let snapshot = wmController.niriLayoutHandler.overviewSnapshot(for: workspace.id),
                  let filteredSnapshot = facts.cachedNiriSnapshot(snapshot)
            else {
                continue
            }
            snapshots[workspace.id] = filteredSnapshot
        }

        return snapshots
    }
}

enum OverviewState {
    case closed
    case opening
    case open
    case closing(targetWindow: WindowHandle?)

    var isOpen: Bool {
        switch self {
        case .open,
             .opening,
             .closing:
            return true
        case .closed:
            return false
        }
    }

    var isAnimating: Bool {
        switch self {
        case .opening,
             .closing:
            return true
        case .open,
             .closed:
            return false
        }
    }

    var gestureAction: OverviewGestureAction {
        switch self {
        case .closed:
            .open
        case .open:
            .close
        case .opening,
             .closing:
            .resume
        }
    }
}

struct OverviewWorkspaceSection {
    let workspaceId: WorkspaceDescriptor.ID
    let name: String
    var windows: [OverviewWindowItem]
    var sectionFrame: CGRect
    var labelFrame: CGRect
    var gridFrame: CGRect
    var isActive: Bool
    var displayId: CGDirectDisplayID?
    var viewportFrame: CGRect = .zero
    var visibleFrame: CGRect = .zero
    var ribbonFrame: CGRect = .zero
    var orientation: Monitor.Orientation = .horizontal
    var hiddenColumnsBefore = 0
    var hiddenColumnsAfter = 0

    var isEmpty: Bool {
        windows.isEmpty
    }

    var contentScale: CGFloat {
        viewportFrame.width > 0 ? visibleFrame.width / viewportFrame.width : 1
    }

    func clipFrame(for window: OverviewWindowItem) -> CGRect {
        window.isTiled ? ribbonFrame : visibleFrame
    }

    func containsInRibbon(_ frame: CGRect) -> Bool {
        ribbonFrame.isEmpty || frame.intersects(ribbonFrame)
    }
}

struct OverviewOverflowPill: Equatable {
    enum Edge: Equatable {
        case leading
        case trailing
    }

    let workspaceId: WorkspaceDescriptor.ID
    let edge: Edge
    let count: Int
    let frame: CGRect
    var orientation: Monitor.Orientation = .horizontal
}

struct OverviewNewWorkspaceTarget {
    let monitorId: Monitor.ID
    let frame: CGRect
}

struct OverviewWindowItem {
    let handle: WindowHandle
    let windowId: Int
    let workspaceId: WorkspaceDescriptor.ID
    let title: String
    let appName: String
    let appIcon: CGImage?
    let originalFrame: CGRect
    var overviewFrame: CGRect
    let matchesSearch: Bool
    var restFrame: CGRect?
    var isNativeFullscreen = false
    var contentScale: CGFloat = 1
    var isTiled = false
    var isViewportAnchored = false
    var isDisplayed = true

    var closeButtonFrame: CGRect {
        let size: CGFloat = 20
        let padding: CGFloat = 6
        return CGRect(
            x: overviewFrame.maxX - size - padding,
            y: overviewFrame.maxY - size - padding,
            width: size,
            height: size
        )
    }

    func translated(by delta: CGFloat, orientation: Monitor.Orientation) -> OverviewWindowItem {
        var translated = self
        translated.overviewFrame = overviewFrame.offsetBy(
            dx: orientation == .horizontal ? delta : 0,
            dy: orientation == .vertical ? delta : 0
        )
        return translated
    }

    func interpolatedFrame(progress: Double) -> CGRect {
        let fraction = CGFloat(progress)
        let from = restFrame ?? originalFrame
        return CGRect(
            x: from.origin.x + (overviewFrame.origin.x - from.origin.x) * fraction,
            y: from.origin.y + (overviewFrame.origin.y - from.origin.y) * fraction,
            width: from.width + (overviewFrame.width - from.width) * fraction,
            height: from.height + (overviewFrame.height - from.height) * fraction
        )
    }
}

struct OverviewLayout {
    struct WindowHit {
        let window: OverviewWindowItem
        let isCloseButton: Bool
    }

    private struct WindowPosition {
        let sectionIndex: Int
        let windowIndex: Int
    }

    private(set) var workspaceSections: [OverviewWorkspaceSection]
    private(set) var anchorWorkspaceId: WorkspaceDescriptor.ID?

    var searchBarFrame: CGRect
    var viewportFrame: CGRect
    var totalContentHeight: CGFloat
    var scrollOffset: CGFloat
    var scale: CGFloat
    var niriColumnDropZonesByWorkspace: [WorkspaceDescriptor.ID: [OverviewColumnDropZone]]
    var dragTarget: OverviewDragTarget?
    var newWorkspaceTarget: OverviewNewWorkspaceTarget?
    var niriColumnsByWorkspace: [WorkspaceDescriptor.ID: [OverviewNiriColumn]]
    private(set) var stripPanByWorkspace: [WorkspaceDescriptor.ID: CGFloat]
    private var windowPositionByHandle: [WindowHandle: WindowPosition]

    init() {
        workspaceSections = []
        searchBarFrame = .zero
        viewportFrame = .zero
        totalContentHeight = 0
        scrollOffset = 0
        scale = 1.0
        niriColumnDropZonesByWorkspace = [:]
        dragTarget = nil
        newWorkspaceTarget = nil
        niriColumnsByWorkspace = [:]
        stripPanByWorkspace = [:]
        windowPositionByHandle = [:]
    }

    var allWindows: [OverviewWindowItem] {
        workspaceSections.flatMap(\.windows)
    }

    mutating func replaceWorkspaceSections(_ sections: [OverviewWorkspaceSection]) {
        workspaceSections = sections
        rebuildWindowIndex()
    }

    mutating func settleRestFrames(anchorWorkspaceId: WorkspaceDescriptor.ID?) {
        self.anchorWorkspaceId = anchorWorkspaceId
        let anchor = workspaceSections
            .first { $0.workspaceId == anchorWorkspaceId }
            .flatMap { OverviewRenderGeometry.restAnchor(for: $0) }
        for sectionIndex in workspaceSections.indices {
            let isAnchor = workspaceSections[sectionIndex].workspaceId == anchorWorkspaceId
            for windowIndex in workspaceSections[sectionIndex].windows.indices {
                let overviewFrame = workspaceSections[sectionIndex].windows[windowIndex].overviewFrame
                workspaceSections[sectionIndex].windows[windowIndex].restFrame = isAnchor
                    ? nil
                    : anchor.map { OverviewRenderGeometry.restFrame(for: overviewFrame, anchor: $0) }
            }
        }
    }

    private mutating func rebuildWindowIndex() {
        windowPositionByHandle.removeAll(keepingCapacity: true)
        for sectionIndex in workspaceSections.indices {
            for windowIndex in workspaceSections[sectionIndex].windows.indices {
                let handle = workspaceSections[sectionIndex].windows[windowIndex].handle
                windowPositionByHandle[handle] = WindowPosition(sectionIndex: sectionIndex, windowIndex: windowIndex)
            }
        }
    }

    func windowAt(point: CGPoint) -> OverviewWindowItem? {
        let adjustedPoint = CGPoint(x: point.x, y: point.y + scrollOffset)
        for section in workspaceSections {
            for window in section.windows.reversed()
                where window.matchesSearch && window.isDisplayed
            {
                let clip = section.clipFrame(for: window)
                if clip.isEmpty || clip.contains(adjustedPoint), window.overviewFrame.contains(adjustedPoint) {
                    return window
                }
            }
        }
        return nil
    }

    func workspaceSection(at point: CGPoint) -> OverviewWorkspaceSection? {
        let adjustedPoint = CGPoint(x: point.x, y: point.y + scrollOffset)
        for section in workspaceSections where section.sectionFrame.contains(adjustedPoint) {
            return section
        }
        return nil
    }

    func ribbonSection(at point: CGPoint) -> OverviewWorkspaceSection? {
        let adjustedPoint = CGPoint(x: point.x, y: point.y + scrollOffset)
        for section in workspaceSections where section.ribbonFrame.contains(adjustedPoint) {
            return section
        }
        return nil
    }

    func niriColumn(containing handle: WindowHandle, in workspaceId: WorkspaceDescriptor.ID) -> OverviewNiriColumn? {
        niriColumnsByWorkspace[workspaceId]?.first { $0.windowHandles.contains(handle) }
    }

    func stripPanRange(for workspaceId: WorkspaceDescriptor.ID, dragging: Bool = false) -> ClosedRange<CGFloat> {
        guard let section = workspaceSections.first(where: { $0.workspaceId == workspaceId }),
              !section.ribbonFrame.isEmpty
        else { return 0 ... 0 }
        var content = section.windows.lazy.filter { $0.isTiled && !$0.isViewportAnchored }
            .reduce(CGRect.null) { $0.union($1.overviewFrame) }
        guard !content.isNull else { return 0 ... 0 }
        if dragging, let zones = niriColumnDropZonesByWorkspace[workspaceId],
           let first = zones.first, let last = zones.last
        {
            content = content.union(first.frame).union(last.frame)
        }
        let axis = OverviewRibbonAxis(section.orientation)
        let leading = axis.minimum(section.ribbonFrame) - axis.minimum(content)
        let trailing = axis.maximum(section.ribbonFrame) - axis.maximum(content)
        if axis.span(content) <= axis.span(section.ribbonFrame) {
            return min(0, leading) ... max(0, trailing)
        }
        return min(0, trailing) ... max(0, leading)
    }

    @discardableResult
    mutating func panStrip(_ workspaceId: WorkspaceDescriptor.ID, by delta: CGFloat, dragging: Bool = false) -> Bool {
        guard let sectionIndex = workspaceSections.firstIndex(where: { $0.workspaceId == workspaceId }) else {
            return false
        }
        return translateStrip(
            at: sectionIndex,
            by: delta.clamped(to: stripPanRange(for: workspaceId, dragging: dragging))
        )
    }

    mutating func restoreStripPan(_ workspaceId: WorkspaceDescriptor.ID, to desktopPan: CGFloat) {
        guard let sectionIndex = workspaceSections.firstIndex(where: { $0.workspaceId == workspaceId }),
              workspaceSections[sectionIndex].windows.contains(where: { $0.isTiled && !$0.isViewportAnchored })
        else { return }
        let delta = (desktopPan - (stripPanByWorkspace[workspaceId] ?? 0)) * workspaceSections[sectionIndex]
            .contentScale
        _ = translateStrip(at: sectionIndex, by: delta)
    }

    private mutating func translateStrip(at sectionIndex: Int, by delta: CGFloat) -> Bool {
        guard delta.isFinite, abs(delta) > 0.0001 else { return false }
        let workspaceId = workspaceSections[sectionIndex].workspaceId
        let orientation = workspaceSections[sectionIndex].orientation
        let axis = OverviewRibbonAxis(orientation)
        for windowIndex in workspaceSections[sectionIndex].windows.indices {
            let window = workspaceSections[sectionIndex].windows[windowIndex]
            if window.isTiled && !window.isViewportAnchored {
                workspaceSections[sectionIndex].windows[windowIndex] = window.translated(
                    by: delta,
                    orientation: orientation
                )
            }
        }
        niriColumnsByWorkspace[workspaceId] = niriColumnsByWorkspace[workspaceId]?.map {
            var column = $0
            if column.windowHandles.contains(where: { window(for: $0)?.isViewportAnchored == false }) {
                column.frame = axis.offset(column.frame, by: delta)
            }
            return column
        }
        niriColumnDropZonesByWorkspace[workspaceId] = niriColumnDropZonesByWorkspace[workspaceId]?.map {
            OverviewColumnDropZone(
                workspaceId: $0.workspaceId,
                insertIndex: $0.insertIndex,
                frame: axis.offset($0.frame, by: delta)
            )
        }
        stripPanByWorkspace[workspaceId, default: 0] += delta / workspaceSections[sectionIndex].contentScale
        refreshOverflow(sectionIndex: sectionIndex)
        return true
    }

    mutating func clearPendingStripPans() {
        stripPanByWorkspace.removeAll()
    }

    mutating func revealTab(_ handle: WindowHandle) {
        guard let position = windowPositionByHandle[handle],
              let members = tabGroup(containing: handle, in: workspaceSections[position.sectionIndex].workspaceId)
        else { return }
        for index in workspaceSections[position.sectionIndex].windows.indices {
            let member = workspaceSections[position.sectionIndex].windows[index].handle
            if members.contains(member) {
                workspaceSections[position.sectionIndex].windows[index].isDisplayed = member == handle
            }
        }
        refreshOverflow(sectionIndex: position.sectionIndex)
    }

    func tabGroup(containing handle: WindowHandle, in workspaceId: WorkspaceDescriptor.ID) -> [WindowHandle]? {
        if let column = niriColumn(containing: handle, in: workspaceId), column.isTabbed {
            return column.windowHandles
        }
        return nil
    }

    func tabbedWindowGroups(in workspaceId: WorkspaceDescriptor.ID) -> [[WindowHandle]] {
        (niriColumnsByWorkspace[workspaceId] ?? []).filter(\.isTabbed).map(\.windowHandles)
    }

    func stripPanRevealing(_ handle: WindowHandle) -> CGFloat {
        guard let window = window(for: handle), window.isTiled, !window.isViewportAnchored,
              let section = workspaceSections.first(where: { $0.workspaceId == window.workspaceId }),
              !section.ribbonFrame.isEmpty
        else { return 0 }
        let axis = OverviewRibbonAxis(section.orientation)
        if axis.minimum(window.overviewFrame) < axis.minimum(section.ribbonFrame) {
            return axis.minimum(section.ribbonFrame) - axis.minimum(window.overviewFrame)
        }
        if axis.maximum(window.overviewFrame) > axis.maximum(section.ribbonFrame) {
            return axis.maximum(section.ribbonFrame) - axis.maximum(window.overviewFrame)
        }
        return 0
    }

    mutating func refreshOverflow() {
        for sectionIndex in workspaceSections.indices { refreshOverflow(sectionIndex: sectionIndex) }
    }

    private mutating func refreshOverflow(sectionIndex: Int) {
        let section = workspaceSections[sectionIndex]
        let axis = OverviewRibbonAxis(section.orientation)
        workspaceSections[sectionIndex].hiddenColumnsBefore = section.windows.count {
            $0.isTiled && $0.isDisplayed && axis.maximum($0.overviewFrame) <= axis.minimum(section.ribbonFrame)
        }
        workspaceSections[sectionIndex].hiddenColumnsAfter = section.windows.count {
            $0.isTiled && $0.isDisplayed && axis.minimum($0.overviewFrame) >= axis.maximum(section.ribbonFrame)
        }
    }

    func columnDropZone(at point: CGPoint) -> OverviewColumnDropZone? {
        let adjustedPoint = CGPoint(x: point.x, y: point.y + scrollOffset)
        for (_, zones) in niriColumnDropZonesByWorkspace {
            for zone in zones where zone.frame.contains(adjustedPoint) {
                guard workspaceSections.first(where: { $0.workspaceId == zone.workspaceId })?
                    .ribbonFrame.contains(adjustedPoint) == true else { continue }
                return zone
            }
        }
        return nil
    }

    func insertPosition(for window: OverviewWindowItem, at point: CGPoint) -> InsertPosition {
        let adjustedPoint = CGPoint(x: point.x, y: point.y + scrollOffset)
        let orientation = workspaceSections.first { $0.workspaceId == window.workspaceId }?.orientation ?? .horizontal
        return orientation == .horizontal
            ? (adjustedPoint.y > window.overviewFrame.midY ? .before : .after)
            : (adjustedPoint.x > window.overviewFrame.midX ? .before : .after)
    }

    func resolveDragTarget(at point: CGPoint, draggedHandle: WindowHandle?) -> OverviewDragTarget? {
        let adjustedPoint = CGPoint(x: point.x, y: point.y + scrollOffset)
        if let newWorkspaceTarget, newWorkspaceTarget.frame.contains(adjustedPoint) {
            return .newWorkspace(monitorId: newWorkspaceTarget.monitorId)
        }
        if let zone = columnDropZone(at: point) {
            return .niriColumnInsert(
                workspaceId: zone.workspaceId,
                insertIndex: zone.insertIndex
            )
        }

        if let window = windowAt(point: point) {
            guard window.handle != draggedHandle else { return nil }
            if !window.isNativeFullscreen, niriColumn(containing: window.handle, in: window.workspaceId) != nil {
                return .niriWindowInsert(
                    workspaceId: window.workspaceId,
                    targetHandle: window.handle,
                    position: insertPosition(for: window, at: point)
                )
            }
            return .workspaceMove(workspaceId: window.workspaceId)
        }

        if let section = workspaceSection(at: point) {
            return .workspaceMove(workspaceId: section.workspaceId)
        }

        return nil
    }

    func window(for handle: WindowHandle) -> OverviewWindowItem? {
        guard let position = windowPositionByHandle[handle],
              workspaceSections.indices.contains(position.sectionIndex),
              workspaceSections[position.sectionIndex].windows.indices.contains(position.windowIndex)
        else {
            return nil
        }
        return workspaceSections[position.sectionIndex].windows[position.windowIndex]
    }
}

struct OverviewNiriColumn: Equatable {
    let workspaceId: WorkspaceDescriptor.ID
    let columnIndex: Int
    var frame: CGRect
    let windowHandles: [WindowHandle]
    var isTabbed = false
}

enum OverviewDragTarget: Equatable {
    case floatingPlacement(destination: OverviewFloatingDestination, frame: CGRect, previewFrame: CGRect)
    case newWorkspace(monitorId: Monitor.ID)
    case niriWindowInsert(
        workspaceId: WorkspaceDescriptor.ID,
        targetHandle: WindowHandle,
        position: InsertPosition
    )
    case niriColumnInsert(
        workspaceId: WorkspaceDescriptor.ID,
        insertIndex: Int
    )
    case workspaceMove(
        workspaceId: WorkspaceDescriptor.ID
    )
}

struct OverviewColumnDropZone: Equatable {
    let workspaceId: WorkspaceDescriptor.ID
    let insertIndex: Int
    let frame: CGRect
}
