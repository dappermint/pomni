// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

final class NiriMonitor {
    let id: Monitor.ID

    let displayId: CGDirectDisplayID

    let outputName: String

    private(set) var frame: CGRect

    private(set) var visibleFrame: CGRect

    private(set) var scale: CGFloat

    private(set) var refreshRate: Double

    private(set) var orientation: Monitor.Orientation = .horizontal

    var workspaceRoots: [WorkspaceDescriptor.ID: NiriRoot] = [:]

    var resolvedSettings: ResolvedNiriSettings?

    var workspaceCount: Int {
        workspaceRoots.count
    }

    var hasWorkspaces: Bool {
        !workspaceRoots.isEmpty
    }

    init(monitor: Monitor, orientation: Monitor.Orientation? = nil) {
        id = monitor.id
        displayId = monitor.displayId
        outputName = monitor.name
        frame = monitor.frame
        visibleFrame = monitor.visibleFrame
        self.orientation = orientation ?? monitor.autoOrientation

        if let screen = NSScreen.screens.first(where: { $0.displayId == monitor.displayId }) {
            scale = screen.backingScaleFactor
        } else {
            scale = 2.0
        }
        refreshRate = Monitor.refreshRate(for: monitor.displayId)
    }

    func updateOutputSize(monitor: Monitor, orientation: Monitor.Orientation? = nil) {
        frame = monitor.frame
        visibleFrame = monitor.visibleFrame
        if let orientation {
            self.orientation = orientation
        }

        if let screen = NSScreen.screens.first(where: { $0.displayId == monitor.displayId }) {
            scale = screen.backingScaleFactor
        }
        refreshRate = Monitor.refreshRate(for: monitor.displayId)
    }

    func updateOrientation(_ orientation: Monitor.Orientation) {
        self.orientation = orientation
    }
}

extension NiriMonitor {
    func root(for workspaceId: WorkspaceDescriptor.ID) -> NiriRoot? {
        workspaceRoots[workspaceId]
    }

    func containsWorkspace(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        workspaceRoots[workspaceId] != nil
    }
}

enum CenterFocusedColumn: String, CaseIterable, Codable, Identifiable {
    case never
    case always
    case onOverflow

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .never: "Never"
        case .always: "Always"
        case .onOverflow: "On Overflow"
        }
    }
}

enum ColumnAlignment: String, CaseIterable {
    case left
    case center
    case right
}

struct WorkingAreaContext {
    var workingFrame: CGRect
    var singleWindowFrame: CGRect
    var fullscreenLayoutFrame: CGRect
    var viewFrame: CGRect
    var scale: CGFloat

    init(
        workingFrame: CGRect,
        singleWindowFrame: CGRect? = nil,
        fullscreenLayoutFrame: CGRect? = nil,
        viewFrame: CGRect,
        scale: CGFloat
    ) {
        self.workingFrame = workingFrame
        self.singleWindowFrame = singleWindowFrame ?? workingFrame
        self.fullscreenLayoutFrame = fullscreenLayoutFrame ?? workingFrame
        self.viewFrame = viewFrame
        self.scale = scale
    }
}

struct Struts: Equatable {
    var left: CGFloat = 0
    var right: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    static let zero = Struts()
}

func computeWorkingArea(
    parentArea: CGRect,
    scale: CGFloat,
    struts: Struts
) -> CGRect {
    var workingArea = parentArea

    workingArea.size.width = max(0, workingArea.size.width - struts.left - struts.right)
    workingArea.origin.x += struts.left

    workingArea.size.height = max(0, workingArea.size.height - struts.top - struts.bottom)
    workingArea.origin.y += struts.bottom

    let physicalX = ceil(workingArea.origin.x * scale) / scale
    let physicalY = ceil(workingArea.origin.y * scale) / scale

    let xDiff = min(workingArea.size.width, physicalX - workingArea.origin.x)
    let yDiff = min(workingArea.size.height, physicalY - workingArea.origin.y)

    workingArea.size.width -= xDiff
    workingArea.size.height -= yDiff
    workingArea.origin.x = physicalX
    workingArea.origin.y = physicalY

    return workingArea
}

func normalizedTopStrut(top: CGFloat, menuBarInset: CGFloat, reservedTopInset: CGFloat) -> CGFloat {
    max(0, top - menuBarInset) + reservedTopInset
}

struct NiriRenderStyle {
    var tabIndicatorWidth: CGFloat

    static let `default` = NiriRenderStyle(
        tabIndicatorWidth: 0
    )
}

struct NiriShrinkToFitGeometry: Equatable {
    let span: CGFloat
    let gaps: CGFloat
    let orientation: Monitor.Orientation

    init(_ workingFrame: CGRect, gaps: CGFloat, orientation: Monitor.Orientation) {
        span = orientation == .horizontal ? workingFrame.width : workingFrame.height
        self.gaps = gaps
        self.orientation = orientation
    }
}

final class NiriWorkspaceState {
    let root: NiriRoot
    var nodesByToken: [WindowToken: NiriWindow] = [:]
    var onFullscreenChange: ((WindowToken, Bool) -> Void)?
    var attachedMonitorId: Monitor.ID?
    var manualWidthColumnCount: Int?
    var manualHeightColumnCount: Int?
    var shrinkToFitColumnIds: Set<NodeId> = []
    var shrinkToFitGeometry: NiriShrinkToFitGeometry?
    var autoFitRequested = false
    var autoFitBasis: NiriAutoFitBasis?
    var fullSpanViewportRestore: NiriFullSpanViewportRestore?
    var layoutHistory = NiriLayoutHistory()

    init(workspaceId: WorkspaceDescriptor.ID) {
        root = NiriRoot(workspaceId: workspaceId)
    }

    func index(_ window: NiriWindow) {
        if let existing = nodesByToken[window.token] {
            precondition(existing === window)
            return
        }
        nodesByToken[window.token] = window
        if let onFullscreenChange, window.isFullscreen { onFullscreenChange(window.token, false) }
    }

    func unindex(_ window: NiriWindow) {
        if nodesByToken[window.token] === window {
            nodesByToken.removeValue(forKey: window.token)
            if let onFullscreenChange, window.isFullscreen { onFullscreenChange(window.token, true) }
        }
    }
}

struct NiriBatchRow {
    struct Assignment {
        let observed: ObservedWindowState
        let desired: DesiredWindowState
    }

    let number: Int
    let token: WindowToken
    let node: NodeId
    let column: NodeId
    let source: WorkspaceDescriptor.ID
    let destination: WorkspaceDescriptor.ID
    let slot: Int?
    let sizing: NiriContainerSizingState?
    let assignment: Assignment?
}

struct NiriBatchPlan {
    enum EditKind {
        case reorder
        case insert(activeSourceTile: Int?, clearsEmptyColumns: Bool)
    }

    struct Edit {
        let row: NiriBatchRow
        let kind: EditKind
        let insertionIndex: Int
    }

    struct Viewport {
        let workspaceId: WorkspaceDescriptor.ID
        let selected: NodeId?
        let active: Int
        let wasSingleWindow: Bool
    }

    let seq: UInt64
    let edits: [Edit]
    let viewports: [Viewport]
    let workspaceIds: Set<WorkspaceDescriptor.ID>
    let focus: FocusSessionSnapshot?
}

struct NiriBatchRefusal: Error {
    let row: Int
    let reason: String
}

@MainActor
extension NiriLayoutEngine {
    func planBatch(
        _ rows: borrowing [NiriBatchRow], seq: UInt64, manager: WorkspaceManager
    ) throws(NiriBatchRefusal) -> NiriBatchPlan {
        var projections: [WorkspaceDescriptor.ID: NiriBatchProjection] = [:]
        var dirty: Set<WorkspaceDescriptor.ID> = []
        var edits: [NiriBatchPlan.Edit] = []
        edits.reserveCapacity(rows.count)
        var focus: FocusSessionSnapshot?
        for index in rows.indices {
            let row = rows[index]
            if projections[row.source] == nil {
                projections[row.source] = try projectBatchWorkspace(row.source, manager: manager, row: row.number)
            }
            if row.source == row.destination {
                if let edit = try projections[row.source]!.place(row) {
                    edits.append(edit)
                    dirty.insert(row.source)
                }
                continue
            }
            if projections[row.destination] == nil {
                projections[row.destination] = try projectBatchWorkspace(
                    row.destination,
                    manager: manager,
                    row: row.number
                )
            }
            let tile = try projections[row.source]!.detach(row)
            edits.append(projections[row.destination]!.insert(row, activeSourceTile: tile))
            dirty.insert(row.source)
            dirty.insert(row.destination)
            if let reassigned = StateReducer.reassigningFocusState(
                from: focus ?? manager.focusSession, token: row.token,
                sourceWorkspaceId: row.source, workspaceId: row.destination
            ) {
                focus = reassigned
            }
        }
        for workspace in dirty where projections[workspace]!.hasOriginalStructure(root: root(for: workspace)) {
            dirty.remove(workspace)
        }
        edits.removeAll { !dirty.contains($0.row.source) }
        let viewports = dirty.map { projections[$0]!.viewport }
        return NiriBatchPlan(
            seq: seq, edits: edits, viewports: viewports, workspaceIds: dirty,
            focus: focus
        )
    }

    func hasBatchNodeOutside(_ token: WindowToken, workspace: WorkspaceDescriptor.ID) -> Bool {
        for (id, state) in states where id != workspace && state.nodesByToken[token] != nil {
            return true
        }
        return false
    }

    private func projectBatchWorkspace(
        _ workspaceId: WorkspaceDescriptor.ID, manager: WorkspaceManager, row: Int
    ) throws(NiriBatchRefusal) -> NiriBatchProjection {
        let state = manager.recordedViewportStates[workspaceId]
        let excluded = projectionExclusions(in: workspaceId)
        var columns: [NiriBatchProjection.Column] = []
        var memberCount = 0
        var visibleCount = 0
        var hasSingleWindowFitCandidate = false
        if let root = root(for: workspaceId) {
            columns.reserveCapacity(root.children.count)
            for child in root.children {
                guard let column = child as? NiriContainer else {
                    throw .init(row: row, reason: "the Niri column topology is unavailable")
                }
                var nodeIds: [NodeId] = []
                nodeIds.reserveCapacity(column.children.count)
                var visible = 0
                for child in column.children {
                    guard let window = child as? NiriWindow else {
                        throw .init(row: row, reason: "the Niri column topology is unavailable")
                    }
                    guard !window.isFullscreen else { throw .init(
                        row: row,
                        reason: "the workspace has a fullscreen layout"
                    ) }
                    nodeIds.append(window.id)
                    if !excluded.contains(window.token) {
                        visible += 1
                        hasSingleWindowFitCandidate = window.sizingMode == .normal && !column.isTabbed
                    }
                }
                columns.append(.init(id: column.id, members: nodeIds, visible: visible, active: column.activeTileIdx))
                visibleCount += visible
                memberCount += nodeIds.count
            }
        }
        let wasSingleWindow = visibleCount == 1 && hasSingleWindowFitCandidate
            && effectiveSingleWindowFit(in: workspaceId).mode != .containerPrimarySpan
        return NiriBatchProjection(
            workspaceId: workspaceId, columns: columns, selection: state?.selectedNodeId,
            active: state?.activeColumnIndex ?? 0, wasSingleWindow: wasSingleWindow
        )
    }
}

private struct NiriBatchProjection {
    struct Column {
        let id: NodeId?
        var members: [NodeId]
        var visible: Int
        var active: Int
    }

    let workspaceId: WorkspaceDescriptor.ID
    var columns: [Column]
    var selection: NodeId?
    let active: Int
    let activeColumn: NodeId?
    let wasSingleWindow: Bool

    init(
        workspaceId: WorkspaceDescriptor.ID,
        columns: [Column],
        selection: NodeId?,
        active: Int,
        wasSingleWindow: Bool
    ) {
        self.workspaceId = workspaceId
        self.columns = columns
        self.selection = selection
        self.active = active
        activeColumn = columns.indices.contains(active) ? columns[active].id : nil
        self.wasSingleWindow = wasSingleWindow
    }

    var viewport: NiriBatchPlan.Viewport {
        let selectedIndex = selection.flatMap { node in columns.firstIndex { $0.members.contains(node) } }
        let previousIndex = activeColumn.flatMap { id in columns.firstIndex { $0.id == id } }
        return .init(
            workspaceId: workspaceId, selected: selection,
            active: selectedIndex ?? previousIndex ?? max(0, min(active, columns.count - 1)),
            wasSingleWindow: wasSingleWindow
        )
    }

    func hasOriginalStructure(root: NiriRoot?) -> Bool {
        guard let root, columns.count == root.children.count else { return false }
        for index in columns.indices {
            let original = root.children[index]
            guard columns[index].id == original.id,
                  columns[index].members.count == original.children.count else { return false }
        }
        return true
    }

    mutating func place(_ row: NiriBatchRow) throws(NiriBatchRefusal) -> NiriBatchPlan.Edit? {
        guard let slot = row.slot else { return nil }
        let source = try index(of: row)
        if columns[source].members.count == 1 {
            let target = columnIndex(at: slot, clampingToLast: true)
            guard source != target else { return nil }
            let column = columns.remove(at: source)
            columns.insert(column, at: target)
            return .init(row: row, kind: .reorder, insertionIndex: target)
        }
        let tile = try detach(row, at: source)
        return insert(row, activeSourceTile: tile)
    }

    mutating func detach(_ row: NiriBatchRow) throws(NiriBatchRefusal) -> Int? {
        let source = try index(of: row)
        if selection == row.node {
            selection = Self.survivorSelection(replacing: row.node, in: columns.lazy.map(\.members)) {
                $0 == row.node
            }
        }
        return try detach(row, at: source)
    }

    mutating func insert(_ row: NiriBatchRow, activeSourceTile: Int?) -> NiriBatchPlan.Edit {
        let clearsEmptyColumns = !columns.isEmpty && columns.allSatisfy(\.members.isEmpty)
        if clearsEmptyColumns { columns.removeAll(keepingCapacity: true) }
        let target = row.slot.map { columnIndex(at: $0, clampingToLast: false) } ?? columns.count
        columns.insert(Column(id: nil, members: [row.node], visible: 1, active: 0), at: target)
        return .init(
            row: row,
            kind: .insert(activeSourceTile: activeSourceTile, clearsEmptyColumns: clearsEmptyColumns),
            insertionIndex: target
        )
    }

    private func index(of row: NiriBatchRow) throws(NiriBatchRefusal) -> Int {
        guard let source = columns.firstIndex(where: { $0.id == row.column }) else {
            throw .init(row: row.number, reason: "the window's Niri column changed")
        }
        return source
    }

    private mutating func detach(_ row: NiriBatchRow, at source: Int) throws(NiriBatchRefusal) -> Int? {
        guard columns[source].visible > 0, let tile = columns[source].members.firstIndex(of: row.node) else {
            throw .init(row: row.number, reason: "the window's Niri column changed")
        }
        if columns[source].members.count == 1 {
            columns.remove(at: source)
            return nil
        }
        columns[source].members.remove(at: tile)
        columns[source].visible -= 1
        let active = columns[source].active
        let next = min(tile < active ? active - 1 : active, columns[source].members.count - 1)
        columns[source].active = next
        return next
    }

    private func columnIndex(at slot: Int, clampingToLast: Bool) -> Int {
        var projected = 0
        var last = columns.endIndex
        for index in columns.indices where columns[index].visible > 0 {
            projected += 1
            if projected == slot { return index }
            last = index
        }
        return clampingToLast ? last : columns.endIndex
    }

    private static func survivorSelection(
        replacing selected: NodeId,
        in columns: some RandomAccessCollection<[NodeId]>,
        removing isRemoved: (NodeId) -> Bool
    ) -> NodeId? {
        guard let columnIndex = columns.firstIndex(where: { $0.contains(selected) }),
              let tileIndex = columns[columnIndex].firstIndex(of: selected)
        else { return nil }
        let column = columns[columnIndex]
        if let next = column[(tileIndex + 1)...].first(where: { !isRemoved($0) }) { return next }
        if let previous = column[..<tileIndex].last(where: { !isRemoved($0) }) { return previous }
        for neighbor in columns[..<columnIndex].reversed() {
            if let survivor = neighbor.first(where: { !isRemoved($0) }) { return survivor }
        }
        for neighbor in columns[columns.index(after: columnIndex)...] {
            if let survivor = neighbor.first(where: { !isRemoved($0) }) { return survivor }
        }
        return nil
    }
}

enum NiriColumnViewportRelation: Equatable {
    case before
    case intersecting
    case after
}

struct NiriProjectionMembership {
    let excludedTokens: Set<WindowToken>
    let heldTabs: [NiriWindow]

    var admitsEveryWindow: Bool {
        excludedTokens.isEmpty && heldTabs.isEmpty
    }

    func admits(_ token: WindowToken) -> Bool {
        guard !excludedTokens.contains(token) else { return false }
        return heldTabs.withUnsafeBufferPointer { tabs in
            for index in tabs.indices where tabs[index].token == token {
                return false
            }
            return true
        }
    }
}

struct NiriViewportScratch {
    fileprivate(set) var relations: [NiriColumnViewportRelation] = []
    fileprivate var spans: [CGFloat] = []
    fileprivate var positions: [CGFloat] = []
    fileprivate var placementMonitors: [HiddenPlacementMonitorContext] = []
    fileprivate var placementMonitorsCollected = false

    mutating func recollectPlacementMonitors() {
        placementMonitorsCollected = false
    }
}

private struct NiriViewportWindow {
    let frame: CGRect
    let orientation: Monitor.Orientation
    let viewStart: CGFloat
    let contentInset: CGFloat
    let tolerance: CGFloat
    let placementMonitor: HiddenPlacementMonitorContext?

    func relation(
        start position: CGFloat, span: CGFloat, parks: Bool, monitors: [HiddenPlacementMonitorContext]
    ) -> NiriColumnViewportRelation {
        let isHorizontal = orientation == .horizontal
        let start = position - viewStart
        let inset = (parks ? contentInset : 0) + tolerance
        if start + span <= inset { return .before }
        if start >= (isHorizontal ? frame.width : frame.height) - inset { return .after }
        let rect = isHorizontal
            ? CGRect(x: frame.minX + start, y: frame.minY, width: span, height: frame.height)
            : CGRect(x: frame.minX, y: frame.minY + start, width: frame.width, height: span)
        switch NiriMonitorPlaneGeometry.overflowEdgeIntersectingNeighboringMonitor(
            rect,
            viewportFrame: frame,
            orientation: orientation,
            hiddenPlacementMonitor: placementMonitor,
            hiddenPlacementMonitors: monitors
        ) {
        case .minimum: return .before
        case .maximum: return .after
        case nil: return .intersecting
        }
    }
}

struct NiriColumnSummary: Equatable {
    let columnIndexByToken: [WindowToken: Int]
    let viewport: [NiriColumnViewportRelation]?
    let displayModes: [ColumnDisplay]?

    init(
        columnIndexByToken: [WindowToken: Int],
        viewport: [NiriColumnViewportRelation]?,
        displayModes: [ColumnDisplay]? = nil
    ) {
        self.columnIndexByToken = columnIndexByToken
        self.viewport = viewport
        self.displayModes = displayModes
    }

    static func columnIndices(in columns: [NiriProjectedColumn]) -> [WindowToken: Int] {
        var columnIndexByToken: [WindowToken: Int] = [:]
        for (offset, column) in columns.enumerated() {
            for window in column.windows {
                columnIndexByToken[window.token] = offset + 1
            }
        }
        return columnIndexByToken
    }
}

extension NiriLayoutEngine {
    func columnSummary(
        in workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        geometry: NiriSizingGeometry?
    ) -> NiriColumnSummary {
        let columns = projectedColumns(in: workspaceId)
        return NiriColumnSummary(
            columnIndexByToken: NiriColumnSummary.columnIndices(in: columns),
            viewport: geometry.map { viewportRelations(of: columns, in: workspaceId, state: state, geometry: $0) },
            displayModes: columns.map { $0.column.displayMode }
        )
    }

    func projectionMembership(in workspaceId: WorkspaceDescriptor.ID) -> NiriProjectionMembership {
        NiriProjectionMembership(
            excludedTokens: projectionExclusions(in: workspaceId),
            heldTabs: liveColumnMove?.workspaceId == workspaceId ? liveColumnMove?.heldTabs ?? [] : []
        )
    }

    func projectedSlot(
        of column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        membership: NiriProjectionMembership
    ) -> (index: Int, count: Int)? {
        guard let root = root(for: workspaceId) else { return nil }
        let liveHomeColumnId = liveHomeColumnId
        var index: Int?
        var count = 0
        for case let candidate as NiriContainer in root.children where membership.admitsEveryWindow
            || holdsLiveSpace(candidate, home: liveHomeColumnId)
            || candidate.children.contains(where: { ($0 as? NiriWindow).map { membership.admits($0.token) } == true })
        {
            if candidate === column { index = count }
            count += 1
        }
        return index.map { (index: $0, count: count) }
    }

    func viewportRelations(
        of columns: [NiriProjectedColumn],
        in workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        geometry: NiriSizingGeometry
    ) -> [NiriColumnViewportRelation] {
        var scratch = NiriViewportScratch()
        viewportRelations(of: columns, in: workspaceId, state: state, geometry: geometry, into: &scratch)
        return scratch.relations
    }

    func viewportRelations(
        of columns: [NiriProjectedColumn],
        in workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        geometry: NiriSizingGeometry,
        into scratch: inout NiriViewportScratch
    ) {
        scratch.relations.removeAll(keepingCapacity: true)
        guard !columns.isEmpty else { return }
        let projected = columns.span
        measure(projected, geometry: geometry, into: &scratch)
        if !scratch.placementMonitorsCollected {
            scratch.placementMonitors.removeAll(keepingCapacity: true)
            scratch.placementMonitors.reserveCapacity(monitors.count)
            for monitor in monitors.values {
                scratch.placementMonitors.append(HiddenPlacementMonitorContext(monitor))
            }
            scratch.placementMonitorsCollected = true
        }
        let activeIndex = projectedActiveColumnIndex(state: state, columns: columns, in: workspaceId)
        let frame = geometry.workingFrame
        let viewport = NiriViewportWindow(
            frame: frame,
            orientation: geometry.orientation,
            viewStart: scratch.positions[activeIndex] + state.viewOffset,
            contentInset: settledContentInset(
                viewportSpan: geometry.orientation == .horizontal ? frame.width : frame.height,
                activeSpan: scratch.spans[activeIndex],
                gap: geometry.gaps
            ),
            tolerance: 0.5 / max(displayScale(in: workspaceId), 1),
            placementMonitor: monitorForWorkspace(workspaceId).map(HiddenPlacementMonitorContext.init)
        )
        scratch.relations.reserveCapacity(projected.count)
        for index in projected.indices {
            let relation = index == activeIndex ? .intersecting : viewport.relation(
                start: scratch.positions[index], span: scratch.spans[index],
                parks: Self.parksOutsideContent(projected[index].windows.span, selected: state.selectedNodeId),
                monitors: scratch.placementMonitors
            )
            scratch.relations.append(relation)
        }
    }

    private func measure(
        _ projected: Span<NiriProjectedColumn>, geometry: NiriSizingGeometry, into scratch: inout NiriViewportScratch
    ) {
        scratch.spans.removeAll(keepingCapacity: true)
        scratch.positions.removeAll(keepingCapacity: true)
        scratch.spans.reserveCapacity(projected.count)
        scratch.positions.reserveCapacity(projected.count)
        var position: CGFloat = 0
        for index in projected.indices {
            let span = settledPrimarySpan(of: projected[index], geometry: geometry)
            scratch.spans.append(span)
            scratch.positions.append(position)
            position += span + geometry.gaps
        }
    }

    static func parksOutsideContent(_ windows: Span<NiriWindow>, selected: NodeId?) -> Bool {
        for offset in windows.indices {
            if windows[offset].sizingMode != .normal { return false }
            if windows[offset].id == selected { return false }
        }
        return true
    }

    private func settledPrimarySpan(of column: borrowing NiriProjectedColumn, geometry: NiriSizingGeometry) -> CGFloat {
        settledPrimarySpan(of: column.column, windows: column.windows.span, geometry: geometry)
    }

    func settledPrimarySpan(
        of column: borrowing NiriContainer, windows: borrowing Span<NiriWindow>, geometry: NiriSizingGeometry,
        fullMembership: Bool? = nil
    ) -> CGFloat {
        let cachedSpan = projectedPrimarySpan(
            of: column, windows: windows, geometry: geometry, fullMembership: fullMembership
        )
        let span = cachedSpan > 0 ? cachedSpan : rawProjectedPrimarySpan(
            of: column,
            windows: windows,
            geometry: geometry
        )
        return switch geometry.orientation {
        case .horizontal: column.targetWidth ?? span
        case .vertical: column.targetHeight ?? span
        }
    }
}

struct NiriResolvedScrollStrip {
    struct Column {
        let position: CGFloat
        let span: CGFloat
    }

    let columns: [Column]
    let activeIndex: Int
    let activeMode: SizingMode
}

extension NiriLayoutEngine {
    func resolvedScrollStrip(
        context: NiriInteractionContext,
        state: ViewportState,
        projection: borrowing [NiriProjectedColumn],
        exclusions: borrowing Set<WindowToken>
    ) -> NiriResolvedScrollStrip? {
        let geometry = context.sizingGeometry
        var columns: [NiriResolvedScrollStrip.Column] = []
        columns.reserveCapacity(projection.count)
        var active: (index: Int, mode: SizingMode)?
        var position: CGFloat = 0
        var admittedColumns = 0
        for index in projection.indices {
            let projected = projection[index]
            let column = projected.column
            guard !column.hasMoveAnimationRunning, !column.hasWidthAnimationRunning,
                  !column.hasHeightAnimationRunning,
                  !projected.windows.contains(where: \.hasMoveAnimationsRunning)
            else { return nil }

            let windows = exclusions.isEmpty ? projected.windows
                : projected.windows.filter { !exclusions.contains($0.token) }
            if windows.isEmpty, !exclusions.isEmpty { continue }
            if !windows.isEmpty { admittedColumns += 1 }
            let resolvedSpan = column.cachedPrimarySpan(orientation: geometry.orientation)
            guard resolvedSpan > 0 else { return nil }
            let span = settledPrimarySpan(
                of: column, windows: windows.span, geometry: geometry,
                fullMembership: windows.count == projected.windows.count
            )
            guard span.isFinite, span > 0, !exclusions.isEmpty || span == resolvedSpan else { return nil }

            if projected.durableIndex == state.activeColumnIndex,
               windows.contains(where: { $0.id == state.selectedNodeId })
            {
                active = (columns.count, NiriContainer.effectiveSizingMode(of: projected.windows))
            }
            columns.append(.init(position: position, span: span))
            position += span + geometry.gaps
        }
        guard let active, hasSettledAutoFit(context: context, admittedColumns: admittedColumns) else { return nil }
        return NiriResolvedScrollStrip(columns: columns, activeIndex: active.index, activeMode: active.mode)
    }
}

struct NiriOverviewTileSnapshot: Equatable {
    let token: WindowToken
    let preferredHeight: CGFloat
    var stripFrame: CGRect?
    var isViewportAnchored = false
}

struct NiriOverviewColumnSnapshot: Equatable {
    let index: Int
    let widthWeight: CGFloat
    let preferredWidth: CGFloat?
    let tiles: [NiriOverviewTileSnapshot]
    var stripFrame: CGRect?
    var isTabbed = false
    var activeToken: WindowToken?
}

struct NiriOverviewStripGeometry: Equatable {
    let workingFrame: CGRect
    let secondaryGap: CGFloat
    var orientation: Monitor.Orientation = .horizontal
    var viewportPosition: CGFloat = 0
}

struct NiriOverviewWorkspaceSnapshot: Equatable {
    let workspaceId: WorkspaceDescriptor.ID
    let columns: [NiriOverviewColumnSnapshot]
    var strip: NiriOverviewStripGeometry?
}

extension NiriLayoutEngine {
    func overviewSnapshot(
        for workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        geometry: NiriLayoutGeometry
    ) -> NiriOverviewWorkspaceSnapshot? {
        assertSanctionedMutation()
        let columns = projectedColumns(in: workspaceId)
        guard !columns.isEmpty else { return nil }
        let context = NiriCalculationContext(
            geometry: geometry, time: 0,
            hiddenPlacementMonitor: nil, hiddenPlacementMonitors: []
        )
        reconcilePrimarySpanFit(
            in: workspaceId, workingFrame: context.area.workingFrame,
            gaps: context.primaryGap, orientation: context.orientation, motion: nil
        )
        let snapshots: [NiriOverviewColumnSnapshot]
        let viewportPosition: CGFloat
        if let single = singleWindowLayoutContext(in: workspaceId), let column = columns.first {
            snapshots = [overviewSingleColumn(column, single: single, context: context)]
            viewportPosition = 0
        } else {
            let prepared = prepareLayoutColumns(
                columns, area: context.area, primaryGap: context.primaryGap,
                time: context.time, orientation: context.orientation
            )
            let activeIndex = projectedActiveColumnIndex(state: state, columns: columns, in: workspaceId)
            viewportPosition = prepared[activeIndex].position + state.viewOffset
            snapshots = columns.enumerated().map { index, column in
                let preparedColumn = prepared[index]
                let rect = context.area.canonicalContainerRect(
                    position: preparedColumn.position, span: preparedColumn.span, orientation: context.orientation
                )
                return overviewColumn(
                    column,
                    placement: NiriContainerPlacement(
                        canonicalRect: rect,
                        renderedRect: rect,
                        secondarySpanOverride: nil
                    ),
                    context: context, viewPosition: viewportPosition
                )
            }
        }
        return NiriOverviewWorkspaceSnapshot(
            workspaceId: workspaceId, columns: snapshots,
            strip: NiriOverviewStripGeometry(
                workingFrame: context.area.workingFrame.offsetBy(
                    dx: -context.area.viewFrame.minX, dy: -context.area.viewFrame.minY
                ),
                secondaryGap: context.secondaryGap, orientation: context.orientation,
                viewportPosition: viewportPosition
            )
        )
    }

    private func overviewSingleColumn(
        _ column: NiriProjectedColumn,
        single: SingleWindowLayoutContext,
        context: NiriCalculationContext
    ) -> NiriOverviewColumnSnapshot {
        let rect = resolvedSingleWindowRect(
            for: single, in: context.area.singleWindowFrame,
            fullscreenLayoutFrame: context.area.fullscreenLayoutFrame,
            scale: context.area.scale, gaps: context.geometry.gaps, orientation: context.orientation
        )
        return overviewColumn(
            column,
            placement: single.layoutPlacement(
                for: rect, workspaceOffset: 0, scale: context.area.scale,
                time: context.time, orientation: context.orientation
            ),
            context: context, viewPosition: 0, isSingleWindowFit: true
        )
    }

    private func overviewColumn(
        _ column: NiriProjectedColumn,
        placement: NiriContainerPlacement,
        context: NiriCalculationContext,
        viewPosition: CGFloat,
        isSingleWindowFit: Bool = false
    ) -> NiriOverviewColumnSnapshot {
        let isTabbed = column.column.isTabbed && column.windows.count > 1
        let frames = NiriContainerLayoutFrames(
            canonicalRect: placement.canonicalRect, renderedRect: placement.canonicalRect,
            tabOffset: isTabbed ? renderStyle.tabIndicatorWidth : 0, layoutFrames: context.frames
        )
        let secondaryGap = isSingleWindowFit ? 0 : context.secondaryGap
        let spans = resolveWindowSpans(
            container: column.column, windows: column.windows,
            axis: NiriAxisLayout(
                availableSpace: frames.secondarySpan(), gap: secondaryGap,
                isTabbed: isTabbed, orientation: context.orientation
            ),
            secondarySpanOverride: placement.secondarySpanOverride
        )
        var position = frames.secondaryStart(gap: secondaryGap)
        let tiles = column.windows.enumerated().map { index, window in
            let layout = frames.windowLayout(
                for: window.sizingMode, position: position, span: spans[index].value, layoutFrames: context.frames
            )
            if !isTabbed { position += spans[index].value + secondaryGap }
            let isViewportAnchored = isSingleWindowFit || window.sizingMode != .normal
            return NiriOverviewTileSnapshot(
                token: window.token, preferredHeight: layout.frame.height,
                stripFrame: overviewLocalFrame(
                    layout.frame, context: context, viewPosition: isViewportAnchored ? 0 : viewPosition
                ),
                isViewportAnchored: isViewportAnchored
            )
        }
        return NiriOverviewColumnSnapshot(
            index: column.durableIndex, widthWeight: 1, preferredWidth: placement.canonicalRect.width,
            tiles: tiles.reversed(),
            stripFrame: overviewLocalFrame(placement.canonicalRect, context: context, viewPosition: viewPosition),
            isTabbed: isTabbed, activeToken: projectedActiveWindow(in: column)?.token
        )
    }

    private func overviewLocalFrame(
        _ frame: CGRect,
        context: NiriCalculationContext,
        viewPosition: CGFloat
    ) -> CGRect {
        context.area.visibleRenderedContainerRect(
            canonicalRect: frame, viewPosition: viewPosition,
            workspaceOffset: 0, renderOffset: .zero, orientation: context.orientation
        ).offsetBy(dx: -context.area.viewFrame.minX, dy: -context.area.viewFrame.minY)
    }
}

extension NiriLayoutEngine {
    func updateActiveTileIdx(for nodeId: NodeId, in col: NiriContainer) {
        let windowNodes = col.windowNodes
        let idx = windowNodes.firstIndex(where: { $0.id == nodeId }) ?? 0
        col.setActiveTileIdx(idx)
    }

    func moveSelectionByColumns(
        steps: Int,
        currentSelection: NiriNode,
        in workspaceId: WorkspaceDescriptor.ID,
        targetRowIndex: Int? = nil
    ) -> NiriNode? {
        guard steps != 0 else { return currentSelection }

        let projectedColumns = projectedColumns(in: workspaceId)
        guard !projectedColumns.isEmpty else { return nil }

        guard let currentColumn = column(of: currentSelection),
              let durableCurrentIndex = columnIndex(of: currentColumn, in: workspaceId)
        else {
            return nil
        }

        if let currentWindow = currentSelection as? NiriWindow,
           !isExcludedFromProjection(currentWindow.token, in: workspaceId)
        {
            updateActiveTileIdx(for: currentSelection.id, in: currentColumn)
        }

        let projectedCurrentIndex = projectedColumns.firstIndex { $0.column === currentColumn }
        let targetIndex: Int
        if let projectedCurrentIndex {
            guard let wrappedIndex = wrapIndex(
                projectedCurrentIndex + steps,
                total: projectedColumns.count,
                in: workspaceId
            ) else {
                return nil
            }
            targetIndex = wrappedIndex
        } else {
            let candidates = projectedColumns.indices.filter {
                steps > 0
                    ? projectedColumns[$0].durableIndex > durableCurrentIndex
                    : projectedColumns[$0].durableIndex < durableCurrentIndex
            }
            guard let firstIndex = steps > 0 ? candidates.first : candidates.last else { return nil }
            let remainingSteps = steps > 0 ? steps - 1 : steps + 1
            guard let wrappedIndex = wrapIndex(
                firstIndex + remainingSteps,
                total: projectedColumns.count,
                in: workspaceId
            ) else {
                return nil
            }
            targetIndex = wrappedIndex
        }

        let targetColumn = projectedColumns[targetIndex]
        return projectedRow(in: targetColumn, targetRowIndex: targetRowIndex)
    }

    func moveSelectionHorizontal(
        direction: Direction,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState,
        targetRowIndex: Int? = nil
    ) -> NiriNode? {
        moveSelectionCrossContainer(
            direction: direction,
            currentSelection: currentSelection,
            context: context,
            state: &state,
            orientation: .horizontal,
            targetSiblingIndex: targetRowIndex
        )
    }

    func moveSelectionCrossContainer(
        direction: Direction,
        currentSelection: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState,
        orientation: Monitor.Orientation,
        targetSiblingIndex: Int? = nil
    ) -> NiriNode? {
        guard let step = direction.primaryStep(for: orientation) else { return nil }

        guard let newSelection = moveSelectionByColumns(
            steps: step,
            currentSelection: currentSelection,
            in: context.workspaceId,
            targetRowIndex: targetSiblingIndex
        ) else {
            return nil
        }

        state.activatePrevColumnOnRemoval = nil

        ensureSelectionVisible(
            node: newSelection,
            context: context,
            state: &state
        )

        return newSelection
    }

    func moveSelectionVertical(
        direction: Direction,
        currentSelection: NiriNode,
        in workspaceId: WorkspaceDescriptor.ID? = nil
    ) -> NiriNode? {
        moveSelectionWithinContainer(
            direction: direction,
            currentSelection: currentSelection,
            orientation: .horizontal,
            workspaceId: workspaceId
        )
    }

    func moveSelectionWithinContainer(
        direction: Direction,
        currentSelection: NiriNode,
        orientation: Monitor.Orientation,
        workspaceId: WorkspaceDescriptor.ID? = nil
    ) -> NiriNode? {
        guard let step = direction.secondaryStep(for: orientation) else { return nil }

        guard let container = column(of: currentSelection) else {
            return step > 0 ? currentSelection.nextSibling() : currentSelection.prevSibling()
        }

        if container.isTabbed {
            return moveSelectionWithinContainerTabbed(
                direction: direction,
                in: container,
                orientation: orientation,
                workspaceId: workspaceId
            )
        }

        let windows = workspaceId.map { projectedWindows(in: container, workspaceId: $0) }
            ?? container.windowNodes
        guard let currentWindow = currentSelection as? NiriWindow,
              let currentIndex = windows.firstIndex(where: { $0 === currentWindow })
        else {
            return step > 0 ? windows.first : windows.last
        }
        let targetIndex = currentIndex + step
        guard windows.indices.contains(targetIndex) else { return nil }
        let target = windows[targetIndex]

        if let idx = container.windowNodes.firstIndex(where: { $0 === target }) {
            container.setActiveTileIdx(idx)
        }

        return target
    }

    private func moveSelectionWithinContainerTabbed(
        direction: Direction,
        in container: NiriContainer,
        orientation: Monitor.Orientation,
        workspaceId: WorkspaceDescriptor.ID?
    ) -> NiriNode? {
        guard let step = direction.secondaryStep(for: orientation) else { return nil }

        let windows = workspaceId.map { projectedWindows(in: container, workspaceId: $0) }
            ?? container.windowNodes
        guard !windows.isEmpty else { return nil }

        let activeWindow = workspaceId.flatMap {
            projectedActiveWindow(in: container, workspaceId: $0)
        }
        let currentIdx = activeWindow.flatMap { activeWindow in
            windows.firstIndex(where: { $0 === activeWindow })
        } ?? 0
        let newIdx = currentIdx + step
        guard newIdx >= 0, newIdx < windows.count else { return nil }

        guard let durableIndex = container.windowNodes.firstIndex(where: { $0 === windows[newIdx] }) else {
            return nil
        }
        container.setActiveTileIdx(durableIndex)
        updateTabbedColumnVisibility(column: container)

        return windows[newIdx]
    }

    func ensureSelectionVisible(
        node: NiriNode,
        context: NiriInteractionContext,
        state: inout ViewportState,
        animationConfig: SpringConfig? = nil,
        fromContainerIndex: Int? = nil,
        previousActiveContainerPosition: CGFloat? = nil,
        previousProjectedAnchor: NiriProjectedViewportAnchor? = nil
    ) {
        assertSanctionedMutation()
        guard !isLiveColumnMoveActive(in: context.workspaceId) else { return }
        if !projectionExclusions(in: context.workspaceId).isEmpty {
            ensureProjectedSelectionVisible(
                node: node,
                context: context,
                state: &state,
                animationConfig: animationConfig,
                fromContainerIndex: fromContainerIndex,
                previousProjectedAnchor: previousProjectedAnchor
            )
            return
        }
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation,
            motion: context.motion
        )
        let containers = columns(in: context.workspaceId)
        guard !containers.isEmpty else { return }

        guard let container = column(of: node),
              let targetIdx = columnIndex(of: container, in: context.workspaceId)
        else {
            return
        }

        let prevIdx = fromContainerIndex ?? state.activeColumnIndex

        let scale = displayScale(in: context.workspaceId)
        let viewFrame = monitorForWorkspace(context.workspaceId)?.frame
        state.retargetColumn(
            to: targetIdx,
            columns: containers,
            gap: context.gaps,
            orientation: context.orientation,
            previousPosition: previousActiveContainerPosition
        )

        let settings = effectiveSettings(in: context.workspaceId)
        state.ensureContainerVisible(
            containerIndex: targetIdx,
            containers: containers,
            context: context,
            centerMode: settings.centerFocusedColumn,
            alwaysCenterSingleColumn: settings.alwaysCenterSingleColumn,
            animationConfig: animationConfig,
            fromContainerIndex: prevIdx,
            edges: viewportEdgeRules(in: context.workspaceId),
            scale: scale,
            viewFrame: viewFrame
        )
    }

    func resolvePrimaryContainerSpans(
        in workspaceId: WorkspaceDescriptor.ID,
        workingFrame: CGRect,
        gaps: CGFloat,
        orientation: Monitor.Orientation,
        motion: MotionSnapshot? = nil
    ) {
        reconcilePrimarySpanFit(
            in: workspaceId,
            workingFrame: workingFrame,
            gaps: gaps,
            orientation: orientation,
            motion: motion
        )
        for container in columns(in: workspaceId) {
            switch orientation {
            case .horizontal where container.cachedWidth <= 0:
                container.resolveAndCacheWidth(
                    workingAreaWidth: workingFrame.width,
                    gaps: gaps,
                    contentInset: tabContentInset(for: container)
                )
            case .vertical where container.cachedHeight <= 0:
                container.resolveAndCacheHeight(workingAreaHeight: workingFrame.height, gaps: gaps)
            case .horizontal,
                 .vertical:
                break
            }
        }
    }

    private func projectedRow(in targetColumn: NiriProjectedColumn, targetRowIndex: Int?) -> NiriWindow? {
        let targetRows = targetColumn.windows
        guard !targetRows.isEmpty else {
            return nil
        }

        let activeWindow = projectedActiveWindow(in: targetColumn)
        let activeRowIndex = activeWindow.flatMap { activeWindow in
            targetRows.firstIndex(where: { $0 === activeWindow })
        } ?? 0
        let clampedRowIndex = min(targetRowIndex ?? activeRowIndex, targetRows.count - 1)
        return targetRows[clampedRowIndex]
    }
}
