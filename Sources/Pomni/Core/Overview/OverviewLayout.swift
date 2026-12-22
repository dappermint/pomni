// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import Foundation
import QuartzCore

struct OverviewWorkspaceLayoutItem {
    let id: WorkspaceDescriptor.ID
    let name: String
    let isActive: Bool
    var displayId: CGDirectDisplayID?
}

struct OverviewWindowLayoutData {
    let token: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
    let title: String
    let appName: String
    let appIcon: NSImage?
    let frame: CGRect
    var isNativeFullscreen = false
    var floatingPreviewFrame: CGRect?
}

enum OverviewLayoutMetrics {
    static let searchBarWidth: CGFloat = 520
    static let searchBarMinimumWidth: CGFloat = 360
    static let searchBarHeight: CGFloat = 44
    static let searchMinimumFontSize: CGFloat = 13
    static let searchFontSize: CGFloat = 15
    static let searchMaximumFontSize: CGFloat = 18
    static let searchBarPadding: CGFloat = 20
    static let workspaceLabelHeight: CGFloat = 32
    static let workspaceSectionPadding: CGFloat = 16
    static let windowSpacing: CGFloat = 16
    static let windowPadding: CGFloat = 24
    static let minThumbnailWidth: CGFloat = 200
    static let maxThumbnailWidth: CGFloat = 400
    static let thumbnailAspectRatio: CGFloat = 16.0 / 10.0
    static let closeButtonSize: CGFloat = 20
    static let closeButtonPadding: CGFloat = 6
    static let contentTopPadding: CGFloat = 20
    static let contentBottomPadding: CGFloat = 40
    static let overflowPillHeight: CGFloat = 26
    static let overflowPillWidth: CGFloat = 52
    static let dragAutoScrollBand: CGFloat = 56
}

@MainActor
struct OverviewLayoutCalculator {
    private let geometry: OverviewLayoutGeometry
    private let scale: CGFloat

    init(screenFrame: CGRect, scale: CGFloat, topSafeAreaInset: CGFloat = 0) {
        geometry = OverviewLayoutGeometry(screenFrame: screenFrame, scale: scale, topSafeAreaInset: topSafeAreaInset)
        self.scale = scale
    }

    nonisolated static func clampedScale(_ scale: CGFloat) -> CGFloat {
        max(0.5, min(1.5, scale))
    }

    static func viewportFrame(for monitorFrame: CGRect) -> CGRect {
        CGRect(origin: .zero, size: monitorFrame.size)
    }

    static func localizedFrame(_ frame: CGRect, to monitorFrame: CGRect) -> CGRect {
        frame.offsetBy(dx: -monitorFrame.minX, dy: -monitorFrame.minY)
    }

    func calculateLayout(
        workspaces: [OverviewWorkspaceLayoutItem],
        windows: [WindowHandle: OverviewWindowLayoutData],
        niriSnapshotsByWorkspace: [WorkspaceDescriptor.ID: NiriOverviewWorkspaceSnapshot] = [:],
        searchQuery: String,
        stripPans: [WorkspaceDescriptor.ID: CGFloat] = [:],
        monitorId: Monitor.ID? = nil
    ) -> OverviewLayout {
        let context = geometry
        var layout = OverviewLayout()
        layout.scale = scale
        layout.searchBarFrame = context.searchBarFrame
        layout.viewportFrame = context.screenFrame

        let windowsByWorkspace = Self.indexWindows(windows, workspaceCount: workspaces.count)

        var sections: [OverviewWorkspaceSection] = []
        sections.reserveCapacity(workspaces.count)
        var currentY = context.initialContentY

        for workspace in workspaces {
            guard let workspaceWindows = windowsByWorkspace[workspace.id], !workspaceWindows.isEmpty else {
                sections.append(context.buildEmptyWorkspaceSection(workspace: workspace, currentY: &currentY))
                continue
            }
            if let snapshot = niriSnapshotsByWorkspace[workspace.id],
               let projection = context.buildNiriWorkspaceProjection(
                   workspace: workspace,
                   snapshot: snapshot,
                   windows: workspaceWindows,
                   searchQuery: searchQuery,
                   currentY: &currentY
               )
            {
                sections.append(projection.section)
                layout.niriColumnsByWorkspace[workspace.id] = projection.columns
                layout.niriColumnDropZonesByWorkspace[workspace.id] = projection.columnDropZones
            } else {
                sections.append(context.buildFloatingWorkspaceSection(
                    workspace: workspace,
                    windows: workspaceWindows,
                    searchQuery: searchQuery,
                    currentY: &currentY
                ))
            }
        }

        if let monitorId {
            let frame = context.ribbonFrame(for: context.visibleFrame(top: currentY, scale: context.stripScale))
            layout.newWorkspaceTarget = OverviewNewWorkspaceTarget(monitorId: monitorId, frame: frame)
            currentY = frame.minY - context.scaledWorkspaceSectionPadding
        }
        layout.replaceWorkspaceSections(sections)
        layout.totalContentHeight = context.totalContentHeight(currentY: currentY)
        for (workspaceId, pan) in stripPans {
            layout.restoreStripPan(workspaceId, to: pan)
        }
        layout.refreshOverflow()
        return layout
    }

    static func dragAutoScrollVelocity(
        pointerY: CGFloat,
        viewportFrame: CGRect,
        scale _: CGFloat
    ) -> CGFloat {
        edgeAutoScrollVelocity(pointer: pointerY, lower: viewportFrame.minY, upper: viewportFrame.maxY)
    }

    static func dragStripAutoScrollVelocity(
        pointer: CGPoint,
        stripFrame: CGRect,
        orientation: Monitor.Orientation
    ) -> CGFloat {
        let axis = OverviewRibbonAxis(orientation)
        return edgeAutoScrollVelocity(
            pointer: orientation == .horizontal ? pointer.x : pointer.y,
            lower: axis.minimum(stripFrame),
            upper: axis.maximum(stripFrame)
        )
    }

    private static func edgeAutoScrollVelocity(pointer: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        let band = OverviewLayoutMetrics.dragAutoScrollBand
        guard band > 0, upper - lower > band * 2 else { return 0 }
        let maximumSpeed: CGFloat = 1_400
        if pointer > upper - band {
            return min(1, (pointer - (upper - band)) / band) * maximumSpeed
        }
        if pointer < lower + band {
            return -min(1, ((lower + band) - pointer) / band) * maximumSpeed
        }
        return 0
    }

    private static func indexWindows(
        _ windows: [WindowHandle: OverviewWindowLayoutData],
        workspaceCount: Int
    ) -> [WorkspaceDescriptor.ID: [(WindowHandle, OverviewWindowLayoutData)]] {
        var windowsByWorkspace: [WorkspaceDescriptor.ID: [(WindowHandle, OverviewWindowLayoutData)]] = [:]
        windowsByWorkspace.reserveCapacity(workspaceCount)
        for (handle, windowData) in windows {
            windowsByWorkspace[windowData.workspaceId, default: []].append((handle, windowData))
        }
        return windowsByWorkspace
    }

    static func scrollOffsetBounds(layout: OverviewLayout, screenFrame: CGRect) -> ClosedRange<CGFloat> {
        let metricsScale = clampedScale(layout.scale)
        let contentTop = layout.searchBarFrame.minY - OverviewLayoutMetrics.contentTopPadding * metricsScale
        let contentBottom = contentTop - layout.totalContentHeight
        let minOffset = min(0, contentBottom - screenFrame.minY)
        return minOffset ... 0
    }

    static func clampedScrollOffset(
        _ scrollOffset: CGFloat,
        layout: OverviewLayout,
        screenFrame: CGRect
    ) -> CGFloat {
        scrollOffset.clamped(to: scrollOffsetBounds(layout: layout, screenFrame: screenFrame))
    }

    static func visibleContentFrame(
        layout: OverviewLayout,
        screenFrame: CGRect,
        scrollOffset: CGFloat? = nil
    ) -> CGRect {
        let metricsScale = clampedScale(layout.scale)
        let contentTop = layout.searchBarFrame.minY - OverviewLayoutMetrics.contentTopPadding * metricsScale
        let offset = scrollOffset ?? layout.scrollOffset
        return CGRect(
            x: screenFrame.minX,
            y: screenFrame.minY + offset,
            width: screenFrame.width,
            height: max(0, contentTop - screenFrame.minY)
        )
    }

    static func scrollOffsetRevealing(
        targetFrame: CGRect,
        currentOffset: CGFloat,
        layout: OverviewLayout,
        screenFrame: CGRect
    ) -> CGFloat {
        let currentOffset = clampedScrollOffset(
            currentOffset,
            layout: layout,
            screenFrame: screenFrame
        )
        let viewport = visibleContentFrame(
            layout: layout,
            screenFrame: screenFrame,
            scrollOffset: currentOffset
        )
        guard viewport.height > 0 else { return currentOffset }

        let targetFrame = targetFrame.standardized
        let padding = min(
            OverviewLayoutMetrics.windowSpacing * clampedScale(layout.scale),
            max(0, (viewport.height - targetFrame.height) / 2)
        )
        let paddedViewport = viewport.insetBy(dx: 0, dy: padding)

        if targetFrame.minY >= paddedViewport.minY,
           targetFrame.maxY <= paddedViewport.maxY
        {
            return currentOffset
        }

        let nextOffset: CGFloat
        if targetFrame.height >= viewport.height {
            nextOffset = targetFrame.maxY - viewport.maxY + currentOffset
        } else {
            let alignTop = targetFrame.maxY - paddedViewport.maxY + currentOffset
            let alignBottom = targetFrame.minY - paddedViewport.minY + currentOffset
            nextOffset = abs(alignTop - currentOffset) <= abs(alignBottom - currentOffset)
                ? alignTop
                : alignBottom
        }

        return clampedScrollOffset(
            nextOffset,
            layout: layout,
            screenFrame: screenFrame
        )
    }
}

@MainActor
struct OverviewLayoutGeometry {
    let screenFrame: CGRect
    let metricsScale: CGFloat
    let availableWidth: CGFloat
    let searchBarFrame: CGRect
    let scaledWindowPadding: CGFloat
    let scaledWorkspaceLabelHeight: CGFloat
    let scaledWorkspaceSectionPadding: CGFloat
    let scaledWindowSpacing: CGFloat
    let stripScale: CGFloat
    let initialContentY: CGFloat
    let contentTopPadding: CGFloat
    let contentBottomPadding: CGFloat

    init(screenFrame: CGRect, scale: CGFloat, topSafeAreaInset: CGFloat = 0) {
        let metricsScale = OverviewLayoutCalculator.clampedScale(scale)
        let scaledSearchBarHeight = max(36, OverviewLayoutMetrics.searchBarHeight * metricsScale)
        let scaledSearchBarPadding = OverviewLayoutMetrics.searchBarPadding * metricsScale
        let searchBarWidth = min(
            max(OverviewLayoutMetrics.searchBarMinimumWidth, OverviewLayoutMetrics.searchBarWidth * metricsScale),
            max(0, screenFrame.width - 32)
        )
        let searchBarY = screenFrame.maxY - max(0, topSafeAreaInset) - scaledSearchBarHeight - scaledSearchBarPadding
        let searchBarFrame = CGRect(
            x: screenFrame.midX - searchBarWidth / 2,
            y: searchBarY,
            width: searchBarWidth,
            height: scaledSearchBarHeight
        )

        let scaledWindowPadding = OverviewLayoutMetrics.windowPadding * metricsScale
        let availableWidth = max(1, screenFrame.width - (scaledWindowPadding * 2))

        self.screenFrame = screenFrame
        self.metricsScale = metricsScale
        self.availableWidth = availableWidth
        self.searchBarFrame = searchBarFrame
        self.scaledWindowPadding = scaledWindowPadding
        self.scaledWorkspaceLabelHeight = OverviewLayoutMetrics.workspaceLabelHeight * metricsScale
        self.scaledWorkspaceSectionPadding = OverviewLayoutMetrics.workspaceSectionPadding * metricsScale
        self.scaledWindowSpacing = OverviewLayoutMetrics.windowSpacing * metricsScale
        stripScale = max(1, (searchBarY - screenFrame.minY - 56) * 0.5 * metricsScale) / max(screenFrame.height, 1)
        self.initialContentY = searchBarY - OverviewLayoutMetrics.contentTopPadding * metricsScale
        self.contentTopPadding = OverviewLayoutMetrics.contentTopPadding * metricsScale
        self.contentBottomPadding = OverviewLayoutMetrics.contentBottomPadding * metricsScale
    }

    var monitorLocalFrame: CGRect {
        CGRect(origin: .zero, size: screenFrame.size)
    }

    func makeWorkspaceLabelFrame(currentY: inout CGFloat) -> CGRect {
        currentY -= scaledWorkspaceLabelHeight
        let frame = CGRect(
            x: screenFrame.minX + scaledWindowPadding,
            y: currentY,
            width: availableWidth,
            height: scaledWorkspaceLabelHeight
        )
        currentY -= scaledWorkspaceSectionPadding
        return frame
    }

    func visibleFrame(top: CGFloat, scale: CGFloat) -> CGRect {
        let size = CGSize(width: screenFrame.width * scale, height: screenFrame.height * scale)
        return CGRect(
            x: screenFrame.midX - size.width / 2,
            y: top - size.height,
            width: size.width,
            height: size.height
        )
    }

    func ribbonFrame(for visibleFrame: CGRect) -> CGRect {
        CGRect(
            x: screenFrame.minX + scaledWindowPadding,
            y: visibleFrame.minY,
            width: availableWidth,
            height: visibleFrame.height
        )
    }

    func project(_ monitorLocalFrame: CGRect, into visibleFrame: CGRect, scale: CGFloat) -> CGRect {
        CGRect(
            x: visibleFrame.minX + monitorLocalFrame.minX * scale,
            y: visibleFrame.minY + monitorLocalFrame.minY * scale,
            width: max(monitorLocalFrame.width * scale, 1),
            height: max(monitorLocalFrame.height * scale, 1)
        )
    }

    func makeWorkspaceSection(
        workspace: OverviewWorkspaceLayoutItem,
        windows: [OverviewWindowItem],
        labelFrame: CGRect,
        visibleFrame: CGRect,
        currentY: inout CGFloat
    ) -> OverviewWorkspaceSection {
        let ribbonFrame = ribbonFrame(for: visibleFrame)
        let sectionBottom = ribbonFrame.minY
        let sectionFrame = CGRect(
            x: screenFrame.minX,
            y: sectionBottom,
            width: screenFrame.width,
            height: currentY + scaledWorkspaceLabelHeight - sectionBottom
        )

        let section = OverviewWorkspaceSection(
            workspaceId: workspace.id,
            name: workspace.name,
            windows: windows,
            sectionFrame: sectionFrame,
            labelFrame: labelFrame,
            gridFrame: ribbonFrame,
            isActive: workspace.isActive,
            displayId: workspace.displayId,
            viewportFrame: monitorLocalFrame,
            visibleFrame: visibleFrame,
            ribbonFrame: ribbonFrame
        )
        currentY = section.sectionFrame.minY - scaledWorkspaceSectionPadding
        return section
    }

    func buildEmptyWorkspaceSection(
        workspace: OverviewWorkspaceLayoutItem,
        currentY: inout CGFloat
    ) -> OverviewWorkspaceSection {
        let labelFrame = makeWorkspaceLabelFrame(currentY: &currentY)
        let visibleFrame = visibleFrame(
            top: currentY,
            scale: stripScale
        )
        return makeWorkspaceSection(
            workspace: workspace,
            windows: [],
            labelFrame: labelFrame,
            visibleFrame: visibleFrame,
            currentY: &currentY
        )
    }

    func makeWindowItem(
        handle: WindowHandle,
        workspaceId: WorkspaceDescriptor.ID,
        windowData: OverviewWindowLayoutData,
        overviewFrame: CGRect,
        searchQuery: String
    ) -> OverviewWindowItem {
        let matchesSearch = searchQuery.isEmpty ||
            windowData.title.localizedCaseInsensitiveContains(searchQuery) ||
            windowData.appName.localizedCaseInsensitiveContains(searchQuery)

        var item = OverviewWindowItem(
            handle: handle,
            windowId: windowData.token.windowId,
            workspaceId: workspaceId,
            title: windowData.title,
            appName: windowData.appName,
            appIcon: windowData.appIcon?.cgImage(forProposedRect: nil, context: nil, hints: nil),
            originalFrame: windowData.frame,
            overviewFrame: overviewFrame,
            matchesSearch: matchesSearch
        )
        item.isNativeFullscreen = windowData.isNativeFullscreen
        item.contentScale = stripScale
        return item
    }

    func totalContentHeight(currentY: CGFloat) -> CGFloat {
        let contentTop = searchBarFrame.minY - contentTopPadding
        let contentBottom = currentY + scaledWorkspaceSectionPadding - contentBottomPadding
        return contentTop - contentBottom
    }
}

extension OverviewLayoutGeometry {
    struct NiriWorkspaceProjection {
        let section: OverviewWorkspaceSection
        let columns: [OverviewNiriColumn]
        let columnDropZones: [OverviewColumnDropZone]
    }

    func buildNiriWorkspaceProjection(
        workspace: OverviewWorkspaceLayoutItem,
        snapshot: NiriOverviewWorkspaceSnapshot,
        windows: [(WindowHandle, OverviewWindowLayoutData)],
        searchQuery: String,
        currentY: inout CGFloat
    ) -> NiriWorkspaceProjection? {
        guard !snapshot.columns.isEmpty else { return nil }
        let labelFrame = makeWorkspaceLabelFrame(currentY: &currentY)
        let visibleFrame = visibleFrame(top: currentY, scale: stripScale)
        let windowsByToken = Dictionary(windows.map { ($0.1.token, $0) }, uniquingKeysWith: { first, _ in first })
        var items: [OverviewWindowItem] = []
        var columns: [OverviewNiriColumn] = []
        var tiledTokens: Set<WindowToken> = []
        for column in snapshot.columns {
            let members = makeNiriColumnItems(
                column,
                windowsByToken: windowsByToken,
                visibleFrame: visibleFrame,
                searchQuery: searchQuery
            )
            items.append(contentsOf: members)
            tiledTokens.formUnion(column.tiles.map(\.token))
            let frame = column.stripFrame.map { project($0, into: visibleFrame, scale: stripScale) }
                ?? members.reduce(CGRect.null) { $0.union($1.overviewFrame) }
            if !members.isEmpty {
                columns.append(OverviewNiriColumn(
                    workspaceId: workspace.id,
                    columnIndex: column.index,
                    frame: frame,
                    windowHandles: members.map(\.handle),
                    isTabbed: column.isTabbed
                ))
            }
        }
        items.append(contentsOf: makeFloatingItems(
            windows.filter { !tiledTokens.contains($0.1.token) },
            visibleFrame: visibleFrame,
            searchQuery: searchQuery
        ))
        var section = makeWorkspaceSection(
            workspace: workspace,
            windows: items,
            labelFrame: labelFrame,
            visibleFrame: visibleFrame,
            currentY: &currentY
        )
        section.orientation = snapshot.strip?.orientation ?? .horizontal
        return NiriWorkspaceProjection(
            section: section,
            columns: columns,
            columnDropZones: buildNiriColumnDropZones(section: section, columns: columns)
        )
    }

    func buildFloatingWorkspaceSection(
        workspace: OverviewWorkspaceLayoutItem,
        windows: [(WindowHandle, OverviewWindowLayoutData)],
        searchQuery: String,
        currentY: inout CGFloat
    ) -> OverviewWorkspaceSection {
        let labelFrame = makeWorkspaceLabelFrame(currentY: &currentY)
        let visibleFrame = visibleFrame(top: currentY, scale: stripScale)
        let ordered = windows.sorted { lhs, rhs in
            let lf = (lhs.1.floatingPreviewFrame ?? lhs.1.frame).standardized
            let rf = (rhs.1.floatingPreviewFrame ?? rhs.1.frame).standardized
            if abs(lf.maxY - rf.maxY) > 1 { return lf.maxY > rf.maxY }
            if abs(lf.minX - rf.minX) > 1 { return lf.minX < rf.minX }
            return lhs.1.title < rhs.1.title
        }
        return makeWorkspaceSection(
            workspace: workspace,
            windows: makeFloatingItems(ordered, visibleFrame: visibleFrame, searchQuery: searchQuery),
            labelFrame: labelFrame,
            visibleFrame: visibleFrame,
            currentY: &currentY
        )
    }

    private func makeFloatingItems(
        _ windows: [(WindowHandle, OverviewWindowLayoutData)],
        visibleFrame: CGRect,
        searchQuery: String
    ) -> [OverviewWindowItem] {
        windows.map { handle, data in
            let standardized = (data.floatingPreviewFrame ?? data.frame).standardized
            let sourceFrame = CGRect(
                x: standardized.minX,
                y: standardized.minY,
                width: max(standardized.width, 1),
                height: max(standardized.height, 1)
            )
            return makeWindowItem(
                handle: handle,
                workspaceId: data.workspaceId,
                windowData: data,
                overviewFrame: project(
                    sourceFrame,
                    into: visibleFrame,
                    scale: stripScale
                ),
                searchQuery: searchQuery
            )
        }
    }

    private func makeNiriColumnItems(
        _ column: NiriOverviewColumnSnapshot,
        windowsByToken: [WindowToken: (WindowHandle, OverviewWindowLayoutData)],
        visibleFrame: CGRect,
        searchQuery: String
    ) -> [OverviewWindowItem] {
        let members = column.tiles.compactMap { tile -> OverviewWindowItem? in
            guard let (handle, data) = windowsByToken[tile.token] else { return nil }
            var item = makeWindowItem(
                handle: handle, workspaceId: data.workspaceId, windowData: data,
                overviewFrame: project(tile.stripFrame ?? data.frame, into: visibleFrame, scale: stripScale),
                searchQuery: searchQuery
            )
            item.isTiled = true
            item.isViewportAnchored = tile.isViewportAnchored
            return item
        }
        let displayed = members.first { !searchQuery.isEmpty && $0.matchesSearch }?.handle
            ?? column.activeToken.flatMap { windowsByToken[$0]?.0 } ?? members.first?.handle
        return members.map {
            var item = $0
            item.isDisplayed = !column.isTabbed || item.handle == displayed
            return item
        }
    }

    private func buildNiriColumnDropZones(
        section: OverviewWorkspaceSection,
        columns: [OverviewNiriColumn]
    ) -> [OverviewColumnDropZone] {
        guard let first = columns.first, let last = columns.last else { return [] }
        let axis = OverviewRibbonAxis(section.orientation)
        let edgeWidth = max(12 * metricsScale, min(30 * metricsScale, scaledWindowSpacing))
        var positions = [(first.columnIndex, axis.minimum(first.frame) - edgeWidth, edgeWidth)]
        for (left, right) in zip(columns, columns.dropFirst()) {
            positions.append((
                right.columnIndex,
                axis.maximum(left.frame),
                max(0, axis.minimum(right.frame) - axis.maximum(left.frame))
            ))
        }
        positions.append((last.columnIndex + 1, axis.maximum(last.frame), edgeWidth))
        return positions.map { index, start, span in
            OverviewColumnDropZone(
                workspaceId: section.workspaceId,
                insertIndex: index,
                frame: axis.frame(start: start, span: span, across: section.ribbonFrame)
            )
        }
    }
}

@MainActor
final class OverviewViewportProjection {
    private weak var wmController: WMController?
    private let overviewSnapshot: OverviewSnapshot
    private(set) var layoutsByMonitor: [Monitor.ID: OverviewLayout] = [:]
    var searchQuery = ""
    var scale: CGFloat = 1.0
    var selection: OverviewSelection?
    var selectedWindowHandle: WindowHandle? {
        get { selection?.windowHandle }
        set { selection = newValue.map(OverviewSelection.window) }
    }

    var activeInteractionMonitorId: Monitor.ID?
    static let zoomEpsilon: CGFloat = 0.0001

    init(wmController: WMController, snapshot: OverviewSnapshot, scale: CGFloat) {
        self.wmController = wmController
        overviewSnapshot = snapshot
        self.scale = scale
    }

    func resetLayouts() {
        layoutsByMonitor = [:]
    }

    private enum ScrollTuning {
        static let preciseScrollMultiplier: CGFloat = 3.5
        static let nonPreciseScrollMultiplier: CGFloat = 40.0
        static let zoomStep: CGFloat = 0.05
    }

    struct SelectedViewportAnchor {
        let handle: WindowHandle
        let midpointY: CGFloat
    }

    func rebuildProjectedLayouts(
        preservingSelectedAnchors anchors: [Monitor.ID: SelectedViewportAnchor] = [:],
        preservingStripViewportOrigins stripViewportOrigins: [WorkspaceDescriptor.ID: CGFloat] = [:],
        revealingSelection: Bool = true
    ) {
        guard let wmController else { return }

        let previousLayouts = layoutsByMonitor
        let monitors = wmController.workspaceManager.monitors

        if let selectedWindowHandle,
           overviewSnapshot.windows[selectedWindowHandle] == nil
        {
            self.selectedWindowHandle = nil
        }

        layoutsByMonitor = [:]
        for monitor in monitors {
            var stripPans = previousLayouts[monitor.id]?.stripPanByWorkspace ?? [:]
            for (workspaceId, origin) in stripViewportOrigins {
                if let strip = overviewSnapshot.niriSnapshotsByWorkspace[workspaceId]?.strip {
                    stripPans[workspaceId] = strip.viewportPosition - origin
                }
            }
            var layout = projectedLayout(
                for: monitor,
                niriSnapshotsByWorkspace: overviewSnapshot.niriSnapshotsByWorkspace,
                stripPans: stripPans
            )
            let viewportFrame = OverviewLayoutCalculator.viewportFrame(for: monitor.frame)
            let previousOffset = previousLayouts[monitor.id]?.scrollOffset ?? 0
            layout.scrollOffset = OverviewLayoutCalculator.clampedScrollOffset(
                previousOffset,
                layout: layout,
                screenFrame: viewportFrame
            )
            restoreTabPreviews(from: previousLayouts[monitor.id], in: &layout)
            layout.dragTarget = previousLayouts[monitor.id]?.dragTarget
            layoutsByMonitor[monitor.id] = layout
        }

        reconcileSelectedWindowHandle()

        if let activeInteractionMonitorId,
           layoutsByMonitor[activeInteractionMonitorId] == nil
        {
            self.activeInteractionMonitorId = nil
        }

        if activeInteractionMonitorId == nil {
            activeInteractionMonitorId = monitors.first?.id
        }

        restoreSelectedViewportAnchors(anchors)
        if revealingSelection {
            revealSelectedWindow(on: activeInteractionMonitorId)
        } else if !stripViewportOrigins.isEmpty, let selectedWindowHandle, let activeInteractionMonitorId {
            mutateLayout(for: activeInteractionMonitorId) { $0.revealTab(selectedWindowHandle) }
        }
        settleRestFrames(targetWindow: nil)
    }

    func settleRestFrames(targetWindow: WindowHandle?) {
        guard let wmController else { return }
        let workspaceManager = wmController.workspaceManager
        let targetWorkspaceId = targetWindow.flatMap { workspaceManager.workspace(for: $0.id) }
        let targetMonitorId = targetWorkspaceId.flatMap { workspaceManager.monitorForWorkspace($0)?.id }
        for monitorId in layoutsByMonitor.keys {
            let anchorWorkspaceId = monitorId == targetMonitorId
                ? targetWorkspaceId
                : workspaceManager.activeWorkspace(on: monitorId)?.id
            mutateLayout(for: monitorId) { $0.settleRestFrames(anchorWorkspaceId: anchorWorkspaceId) }
        }
    }

    private func projectedLayout(
        for monitor: Monitor,
        niriSnapshotsByWorkspace: [WorkspaceDescriptor.ID: NiriOverviewWorkspaceSnapshot],
        stripPans: [WorkspaceDescriptor.ID: CGFloat]
    ) -> OverviewLayout {
        let workspaces = overviewSnapshot.workspaces.filter { $0.displayId == monitor.displayId }
        let workspaceIds = Set(workspaces.map(\.id))
        let localizedWindowData = overviewSnapshot.windows
            .filter { workspaceIds.contains($0.value.workspaceId) }
            .mapValues { windowData in
                OverviewWindowLayoutData(
                    token: windowData.token,
                    workspaceId: windowData.workspaceId,
                    title: windowData.title,
                    appName: windowData.appName,
                    appIcon: windowData.appIcon,
                    frame: OverviewLayoutCalculator.localizedFrame(windowData.frame, to: monitor.frame),
                    isNativeFullscreen: windowData.isNativeFullscreen,
                    floatingPreviewFrame: windowData.floatingPreviewFrame.map { OverviewLayoutCalculator.localizedFrame(
                        $0,
                        to: monitor.frame
                    ) }
                )
            }

        let viewportFrame = OverviewLayoutCalculator.viewportFrame(for: monitor.frame)
        let layout = OverviewLayoutCalculator(
            screenFrame: viewportFrame,
            scale: scale,
            topSafeAreaInset: monitor.notchHeight
        ).calculateLayout(
            workspaces: workspaces,
            windows: localizedWindowData,
            niriSnapshotsByWorkspace: niriSnapshotsByWorkspace,
            searchQuery: searchQuery,
            stripPans: stripPans,
            monitorId: monitor.id
        )
        return layout
    }

    func canonicalLayout(preferredMonitorId: Monitor.ID? = nil) -> OverviewLayout? {
        let monitorId = preferredMonitorId
            ?? activeInteractionMonitorId
            ?? wmController?.workspaceManager.monitors.first?.id
        if let monitorId,
           let layout = layoutsByMonitor[monitorId]
        {
            return layout
        }
        return layoutsByMonitor.values.first
    }

    func captureStripViewportOrigins(
        in workspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> [WorkspaceDescriptor.ID: CGFloat] {
        var origins: [WorkspaceDescriptor.ID: CGFloat] = [:]
        for layout in layoutsByMonitor.values {
            for section in layout.workspaceSections where workspaceIds.contains(section.workspaceId) {
                guard let strip = overviewSnapshot.niriSnapshotsByWorkspace[section.workspaceId]?.strip
                else { continue }
                origins[section.workspaceId] = strip.viewportPosition
                    - (layout.stripPanByWorkspace[section.workspaceId] ?? 0)
            }
        }
        return origins
    }

    func captureSelectedViewportAnchors() -> [Monitor.ID: SelectedViewportAnchor] {
        guard let selectedWindowHandle else { return [:] }

        var anchors: [Monitor.ID: SelectedViewportAnchor] = [:]
        anchors.reserveCapacity(layoutsByMonitor.count)
        for (monitorId, layout) in layoutsByMonitor {
            guard let window = layout.window(for: selectedWindowHandle), window.matchesSearch else { continue }
            anchors[monitorId] = SelectedViewportAnchor(
                handle: selectedWindowHandle,
                midpointY: window.overviewFrame.midY - layout.scrollOffset
            )
        }
        return anchors
    }

    private func restoreSelectedViewportAnchors(_ anchors: [Monitor.ID: SelectedViewportAnchor]) {
        guard let selectedWindowHandle else { return }

        for (monitorId, anchor) in anchors where anchor.handle == selectedWindowHandle {
            mutateLayout(for: monitorId) { layout in
                guard let window = layout.window(for: selectedWindowHandle), window.matchesSearch else { return }
                let screenFrame = viewportFrame(for: monitorId)
                layout.scrollOffset = OverviewLayoutCalculator.clampedScrollOffset(
                    window.overviewFrame.midY - anchor.midpointY,
                    layout: layout,
                    screenFrame: screenFrame
                )
            }
        }
    }

    @discardableResult
    func revealSelectedWindow(on monitorId: Monitor.ID?) -> Bool {
        if let selection, selection.windowHandle == nil,
           let monitorId, var layout = layoutsByMonitor[monitorId],
           let frame = selection.frame(in: layout)
        {
            let offset = OverviewLayoutCalculator.scrollOffsetRevealing(
                targetFrame: frame,
                currentOffset: layout.scrollOffset,
                layout: layout,
                screenFrame: viewportFrame(for: monitorId)
            )
            guard offset != layout.scrollOffset else { return false }
            layout.scrollOffset = offset
            layoutsByMonitor[monitorId] = layout
            return true
        }
        guard let monitorId,
              let selectedWindowHandle,
              var layout = layoutsByMonitor[monitorId],
              let window = layout.window(for: selectedWindowHandle),
              window.matchesSearch
        else {
            return false
        }
        let revealedTab = !window.isDisplayed
        layout.revealTab(selectedWindowHandle)
        let panned = layout.panStrip(window.workspaceId, by: layout.stripPanRevealing(selectedWindowHandle))
        let revealedFrame = layout.window(for: selectedWindowHandle)?.overviewFrame ?? window.overviewFrame
        let scrollOffset = OverviewLayoutCalculator.scrollOffsetRevealing(
            targetFrame: revealedFrame,
            currentOffset: layout.scrollOffset,
            layout: layout,
            screenFrame: viewportFrame(for: monitorId)
        )
        guard revealedTab || panned || scrollOffset != layout.scrollOffset else { return false }
        layout.scrollOffset = scrollOffset
        layoutsByMonitor[monitorId] = layout
        return true
    }

    func setSelectedWindowHandle(_ handle: WindowHandle?) {
        selectedWindowHandle = handle
    }

    private func reconcileSelectedWindowHandle() {
        guard let layout = canonicalLayout(preferredMonitorId: activeInteractionMonitorId) else {
            selectedWindowHandle = nil
            return
        }

        if searchQuery.isEmpty, let selection, selection.windowHandle == nil,
           selection.frame(in: layout) != nil { return }

        if let selectedWindowHandle,
           let selectedWindow = layout.window(for: selectedWindowHandle),
           selectedWindow.matchesSearch
        {
            return
        }

        selection = OverviewSearchFilter.firstMatchingWindow(in: layout).map { .window($0.handle) }
            ?? OverviewNavigation.selections(in: layout, searching: !searchQuery.isEmpty).first
    }

    private func mutateLayout(
        for monitorId: Monitor.ID,
        _ mutate: (inout OverviewLayout) -> Void
    ) {
        guard var layout = layoutsByMonitor[monitorId] else { return }
        mutate(&layout)
        layoutsByMonitor[monitorId] = layout
    }

    func setDragTarget(_ target: OverviewDragTarget?, for monitorId: Monitor.ID) {
        for id in layoutsByMonitor.keys {
            mutateLayout(for: id) { layout in
                layout.dragTarget = id == monitorId ? target : nil
            }
        }
    }

    func clearDragTargets() {
        for monitorId in layoutsByMonitor.keys {
            mutateLayout(for: monitorId) { layout in
                layout.dragTarget = nil
            }
        }
    }

    func viewportFrame(for monitorId: Monitor.ID) -> CGRect {
        guard let wmController,
              let monitor = wmController.workspaceManager.monitor(byId: monitorId)
        else {
            return .zero
        }
        return OverviewLayoutCalculator.viewportFrame(for: monitor.frame)
    }

    func pointerLocation(
        from localPoint: CGPoint,
        on monitorId: Monitor.ID
    ) -> (monitorId: Monitor.ID, point: CGPoint) {
        guard let wmController else { return (monitorId, localPoint) }
        let global = globalPoint(from: localPoint, on: monitorId)
        guard let monitor = wmController.workspaceManager.monitors.first(where: { $0.frame.contains(global) }),
              monitor.id != monitorId,
              layoutsByMonitor[monitor.id] != nil
        else { return (monitorId, localPoint) }
        return (monitor.id, CGPoint(x: global.x - monitor.frame.minX, y: global.y - monitor.frame.minY))
    }

    func globalPoint(from localPoint: CGPoint, on monitorId: Monitor.ID) -> CGPoint {
        guard let wmController,
              let monitor = wmController.workspaceManager.monitor(byId: monitorId)
        else {
            return localPoint
        }
        return CGPoint(
            x: monitor.frame.minX + localPoint.x,
            y: monitor.frame.minY + localPoint.y
        )
    }
}

extension OverviewViewportProjection {
    private func restoreTabPreviews(from previous: OverviewLayout?, in layout: inout OverviewLayout) {
        guard let previous else { return }
        for section in previous.workspaceSections {
            for members in previous.tabbedWindowGroups(in: section.workspaceId) {
                if let handle = members.first(where: { previous.window(for: $0)?.isDisplayed == true }),
                   layout.window(for: handle)?.matchesSearch == true
                {
                    layout.revealTab(handle)
                }
            }
        }
    }

    @discardableResult
    func panStrip(
        _ workspaceId: WorkspaceDescriptor.ID, by delta: CGFloat, on monitorId: Monitor.ID,
        dragging: Bool = false
    ) -> Bool {
        activeInteractionMonitorId = monitorId
        var panned = false
        mutateLayout(for: monitorId) { layout in
            panned = layout.panStrip(workspaceId, by: delta, dragging: dragging)
        }
        return panned
    }

    func pageStrip(_ pill: OverviewOverflowPill, on monitorId: Monitor.ID) -> Bool {
        guard let layout = layoutsByMonitor[monitorId],
              let section = layout.workspaceSections.first(where: { $0.workspaceId == pill.workspaceId })
        else { return false }
        let axis = OverviewRibbonAxis(section.orientation)
        let delta: CGFloat
        switch pill.edge {
        case .leading:
            guard let column = section.windows
                .filter({
                    $0.isTiled && $0.isDisplayed && axis.maximum($0.overviewFrame) <= axis.minimum(section.ribbonFrame)
                })
                .max(by: { axis.maximum($0.overviewFrame) < axis.maximum($1.overviewFrame) }) else { return false }
            delta = axis.minimum(section.ribbonFrame) - axis.minimum(column.overviewFrame)
        case .trailing:
            guard let column = section.windows
                .filter({
                    $0.isTiled && $0.isDisplayed && axis.minimum($0.overviewFrame) >= axis.maximum(section.ribbonFrame)
                })
                .min(by: { axis.minimum($0.overviewFrame) < axis.minimum($1.overviewFrame) }) else { return false }
            delta = axis.maximum(section.ribbonFrame) - axis.maximum(column.overviewFrame)
        }
        return panStrip(pill.workspaceId, by: delta, on: monitorId)
    }

    func drainStripPans() -> [WorkspaceDescriptor.ID: CGFloat] {
        var pans: [WorkspaceDescriptor.ID: CGFloat] = [:]
        for monitorId in layoutsByMonitor.keys {
            pans.merge(layoutsByMonitor[monitorId]?.stripPanByWorkspace ?? [:]) { _, new in new }
            layoutsByMonitor[monitorId]?.clearPendingStripPans()
        }
        return pans
    }

    func performSelectionNavigation(
        on monitorId: Monitor.ID?,
        resolveNextSelection: (OverviewLayout, OverviewSelection?) -> OverviewSelection?
    ) -> (changed: Bool, revealed: Bool) {
        let targetMonitorId = monitorId ?? activeInteractionMonitorId
        if let targetMonitorId {
            activeInteractionMonitorId = targetMonitorId
        }

        guard let layout = canonicalLayout(preferredMonitorId: targetMonitorId),
              let nextSelection = resolveNextSelection(layout, selection)
        else { return (false, false) }

        guard nextSelection != selection else { return (false, false) }
        selection = nextSelection
        return (true, revealSelectedWindow(on: targetMonitorId))
    }

    @discardableResult
    func adjustScrollOffset(by delta: CGFloat, on monitorId: Monitor.ID) -> Bool {
        activeInteractionMonitorId = monitorId
        var changed = false
        mutateLayout(for: monitorId) { layout in
            let screenFrame = viewportFrame(for: monitorId)
            let nextOffset = layout.scrollOffset + delta
            let offset = OverviewLayoutCalculator.clampedScrollOffset(
                nextOffset,
                layout: layout,
                screenFrame: screenFrame
            )
            changed = offset != layout.scrollOffset
            layout.scrollOffset = offset
        }
        return changed
    }

    func handleScroll(_ event: OverviewScrollInput.Event, on monitorId: Monitor.ID) -> Bool {
        activeInteractionMonitorId = monitorId
        let delta = event.dominantDelta

        if event.modifiers.contains([.option, .shift]) {
            guard abs(delta) > Self.zoomEpsilon else { return false }
            let step: CGFloat = delta > 0 ? ScrollTuning.zoomStep : -ScrollTuning.zoomStep
            let nextScale = (scale + step).clamped(to: 0.5 ... 1.5)
            guard abs(nextScale - scale) > Self.zoomEpsilon else { return false }
            let anchors = captureSelectedViewportAnchors()
            scale = nextScale
            rebuildProjectedLayouts(preservingSelectedAnchors: anchors)
            return true
        }

        let settings = wmController?.settings.overview
        let multiplier = event.isPrecise
            ? ScrollTuning.preciseScrollMultiplier
            : ScrollTuning.nonPreciseScrollMultiplier
            * CGFloat(OverviewSettings.validatedMouseScrollSpeed(settings?.mouseScrollSpeed ?? 1))
        let scrollDelta = delta * multiplier * (settings?.invertScrollDirection == true ? -1 : 1)
        if event.dominantAxis == .horizontal {
            guard let section = layoutsByMonitor[monitorId]?.ribbonSection(at: event.location) else { return false }
            return panStrip(section.workspaceId, by: scrollDelta, on: monitorId)
        }
        return adjustScrollOffset(by: scrollDelta, on: monitorId)
    }
}

enum OverviewPinch: Equatable {
    case began(CGPoint, magnification: CGFloat)
    case changed(magnification: CGFloat)
    case ended(CGPoint, magnification: CGFloat)
    case cancelled

    init?(_ event: NSEvent, pointer: () -> CGPoint?) {
        switch event.phase {
        case .began:
            guard let point = pointer() else { return nil }
            self = .began(point, magnification: event.magnification)
        case .changed:
            self = .changed(magnification: event.magnification)
        case .ended:
            guard let point = pointer() else { return nil }
            self = .ended(point, magnification: event.magnification)
        case .cancelled:
            self = .cancelled
        default:
            return nil
        }
    }

    func mapPoint(_ transform: (CGPoint) -> CGPoint) -> OverviewPinch {
        switch self {
        case let .began(point, magnification): .began(transform(point), magnification: magnification)
        case let .ended(point, magnification): .ended(transform(point), magnification: magnification)
        case .changed,
             .cancelled: self
        }
    }
}

@MainActor
final class OverviewPinchCamera {
    let layer = CALayer()
    private static let config = SpatialCameraConfig(
        minScale: 1, maxScale: 2, overviewScale: 1, rubberBandResistance: 0, snapToFocusThreshold: 1.5
    )
    private static let returnKey = "overview.cameraReturn"
    private var viewport = SpatialCameraViewport(config: config)
    private var target: WindowHandle?
    private var returnStart: SpatialCameraTransform?
    private var overviewIsSettledOpen = false
    private var animationsEnabled = true

    var isTracking: Bool {
        target != nil
    }

    init() {
        layer.anchorPoint = .zero
    }

    func updateLayout(_ layout: OverviewLayout, state: OverviewState, animationsEnabled: Bool) {
        overviewIsSettledOpen = state.isOpen && !state.isAnimating
        self.animationsEnabled = animationsEnabled
        guard let target else { return }
        let window = layout.window(for: target)
        if !overviewIsSettledOpen || window?.isDisplayed != true || window?.matchesSearch != true { reset() }
    }

    func begin(at point: CGPoint, magnification: CGFloat, in bounds: CGRect, hitTest: (CGPoint) -> WindowHandle?) {
        guard overviewIsSettledOpen else { return }
        guard let target = hitTest(point) else {
            reset()
            return
        }
        let transform = displayedTransform()
        viewport = SpatialCameraViewport(config: Self.config, initial: transform)
        viewport.beginGesture(anchor: transform.unproject(point: point))
        self.target = target
        returnStart = nil
        layer.removeAnimation(forKey: Self.returnKey)
        update(magnification: magnification, in: bounds)
    }

    func update(magnification: CGFloat, in bounds: CGRect) {
        guard isTracking else { return }
        viewport.updateMagnify(delta: magnification)
        keepGridInView(bounds)
        let transform = viewport.current.caTransform3D
        OverviewRenderer.withoutAnimation { layer.transform = transform }
    }

    func end(
        at point: CGPoint,
        magnification: CGFloat,
        in bounds: CGRect,
        hitTest: (CGPoint) -> WindowHandle?
    ) -> WindowHandle? {
        guard let target else { return nil }
        update(magnification: magnification, in: bounds)
        let focus = viewport.endGesture() == .focusedWindow && hitTest(point) === target
        reset(animated: animationsEnabled)
        return focus ? target : nil
    }

    func cancel() {
        if isTracking { reset(animated: animationsEnabled) }
    }

    func scenePoint(at point: CGPoint) -> CGPoint {
        guard isTracking || returnStart != nil else { return point }
        return displayedTransform().unproject(point: point)
    }

    func reset(animated: Bool = false) {
        guard isTracking || returnStart != nil else { return }
        let from = isTracking ? viewport.current : .identity
        target = nil
        returnStart = nil
        OverviewRenderer.withoutAnimation {
            layer.removeAnimation(forKey: Self.returnKey)
            layer.transform = CATransform3DIdentity
        }
        guard animated, !from.affineTransform.isIdentity else { return }
        let now = CACurrentMediaTime()
        let transition = OverviewNativeTransition(generation: 0, startTime: now, from: 0, to: 1)
        let spring = transition.makeAnimation(keyPath: "transform")
        spring.beginTime = layer.convertTime(now, from: nil)
        spring.fromValue = NSValue(caTransform3D: from.caTransform3D)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        layer.add(spring, forKey: Self.returnKey)
        returnStart = from
    }

    private func keepGridInView(_ bounds: CGRect) {
        guard viewport.current.translation != .zero else { return }
        let grid = viewport.current.project(rect: bounds)
        viewport.updatePan(delta: CGPoint(
            x: min(0, bounds.minX - grid.minX) + max(0, bounds.maxX - grid.maxX),
            y: min(0, bounds.minY - grid.minY) + max(0, bounds.maxY - grid.maxY)
        ))
    }

    private func displayedTransform() -> SpatialCameraTransform {
        if isTracking { return viewport.current }
        guard let returnStart else { return .identity }
        guard layer.animation(forKey: Self.returnKey) != nil else {
            self.returnStart = nil
            return .identity
        }
        guard let transform = layer.presentation()?.affineTransform() else { return returnStart }
        return SpatialCameraTransform(scale: transform.a, translation: CGPoint(x: transform.tx, y: transform.ty))
    }
}

struct SpatialCameraTransform: Equatable, Sendable {
    var scale: CGFloat = 1.0
    var translation: CGPoint = .zero
    var anchor: CGPoint = .zero

    static let identity = SpatialCameraTransform()

    var affineTransform: CGAffineTransform {
        CGAffineTransform(translationX: anchor.x + translation.x, y: anchor.y + translation.y)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -anchor.x, y: -anchor.y)
    }

    var caTransform3D: CATransform3D {
        CATransform3DMakeAffineTransform(affineTransform)
    }

    func project(point: CGPoint) -> CGPoint {
        point.applying(affineTransform)
    }

    func project(rect: CGRect) -> CGRect {
        rect.applying(affineTransform)
    }

    func unproject(point: CGPoint) -> CGPoint {
        point.applying(affineTransform.inverted())
    }
}

enum SpatialCameraSettlement: Equatable, Sendable {
    case focusedWindow
    case overviewGrid
}

struct SpatialCameraConfig: Equatable, Sendable {
    var minScale: CGFloat = 0.20
    var maxScale: CGFloat = 1.0
    var overviewScale: CGFloat = 0.35
    var rubberBandResistance: CGFloat = 0.35
    var snapToFocusThreshold: CGFloat = 0.75
    var velocityThreshold: CGFloat = 0.50
}

struct SpatialCameraViewport: Sendable {
    let config: SpatialCameraConfig
    private(set) var current: SpatialCameraTransform
    private(set) var isTracking = false
    private var initialTouchSpan: CGFloat?
    private var initialScale: CGFloat = 1.0
    private static let minimumGestureScale: CGFloat = 0.01
    private static let maximumGestureScale: CGFloat = 100
    private var gestureScale: CGFloat = 1.0

    init(config: SpatialCameraConfig = .init(), initial: SpatialCameraTransform = .identity) {
        self.config = config
        current = initial
    }

    mutating func beginGesture(anchor: CGPoint) {
        isTracking = true
        rebaseAnchor(to: anchor)
        gestureScale = current.scale
        initialTouchSpan = nil
    }

    mutating func updateMagnify(delta: CGFloat, anchor: CGPoint? = nil) {
        guard isTracking else { return }
        if let anchor { rebaseAnchor(to: anchor) }
        guard delta.isFinite else { return }
        setGestureScale(gestureScale * (1.0 + delta))
    }

    mutating func updatePan(delta: CGPoint) {
        guard isTracking else { return }
        current.translation.x += delta.x
        current.translation.y += delta.y
    }

    mutating func updateTouchSpan(distance: CGFloat, center: CGPoint) {
        guard isTracking else { return }
        rebaseAnchor(to: center)
        guard let baseline = initialTouchSpan, baseline > 0 else {
            initialTouchSpan = distance
            initialScale = gestureScale
            return
        }
        guard distance.isFinite else { return }
        setGestureScale(initialScale * distance / baseline)
    }

    mutating func endGesture(velocity: CGFloat = 0) -> SpatialCameraSettlement {
        isTracking = false
        initialTouchSpan = nil
        let target: SpatialCameraSettlement
        if velocity > config.velocityThreshold {
            target = .focusedWindow
        } else if velocity < -config.velocityThreshold {
            target = .overviewGrid
        } else if current.scale >= config.snapToFocusThreshold {
            target = .focusedWindow
        } else {
            target = .overviewGrid
        }
        return target
    }

    mutating func settle(at settlement: SpatialCameraSettlement) {
        isTracking = false
        initialTouchSpan = nil
        switch settlement {
        case .focusedWindow:
            current.scale = config.maxScale
            current.translation = .zero
        case .overviewGrid:
            current.scale = config.overviewScale
            current.translation = .zero
        }
    }

    private mutating func setGestureScale(_ raw: CGFloat) {
        gestureScale = min(max(raw, Self.minimumGestureScale), Self.maximumGestureScale)
        current.scale = applyRubberBanding(gestureScale)
    }

    private mutating func rebaseAnchor(to anchor: CGPoint) {
        let pull = 1.0 - current.scale
        current.translation.x += (current.anchor.x - anchor.x) * pull
        current.translation.y += (current.anchor.y - anchor.y) * pull
        current.anchor = anchor
    }

    private func applyRubberBanding(_ raw: CGFloat) -> CGFloat {
        if raw > config.maxScale {
            let overflow = raw - config.maxScale
            return config.maxScale + (overflow * config.rubberBandResistance) / (1.0 + overflow)
        } else if raw < config.minScale {
            let underflow = config.minScale - raw
            return config.minScale - (underflow * config.rubberBandResistance) / (1.0 + underflow)
        }
        return raw
    }
}
