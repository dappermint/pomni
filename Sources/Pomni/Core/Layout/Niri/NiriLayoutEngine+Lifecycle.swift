// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

extension NiriLayoutEngine {
    func applyBatch(_ plan: borrowing NiriBatchPlan) {
        assertSanctionedMutation()
        for edit in plan.edits {
            let row = edit.row
            guard let source = states[row.source], let window = source.nodesByToken[row.token],
                  window.id == row.node, let column = window.parent as? NiriContainer, column.id == row.column
            else { preconditionFailure("A checked batch must be committed against its original world state") }
            switch edit.kind {
            case .reorder:
                source.root.insertChild(column, at: edit.insertionIndex)
            case let .insert(activeSourceTile, clearsEmptyColumns):
                applyBatchInsertion(
                    edit,
                    window: window,
                    column: column,
                    source: source,
                    settlement: (activeSourceTile, clearsEmptyColumns)
                )
            }
        }
        for viewport in plan.viewports {
            clearManualSpanOverridesOnSingleWindowEntry(
                in: viewport.workspaceId,
                wasSingleWindow: viewport.wasSingleWindow
            )
        }
    }

    private func applyBatchInsertion(
        _ edit: borrowing NiriBatchPlan.Edit, window: NiriWindow, column: NiriContainer, source: NiriWorkspaceState,
        settlement: (active: Int?, clearsEmptyColumns: Bool)
    ) {
        let row = edit.row
        window.detach()
        if let active = settlement.active {
            column.setActiveTileIdx(active)
            updateTabbedColumnVisibility(column: column)
        } else {
            column.remove()
        }
        let destination = ensureState(for: row.destination)
        if settlement.clearsEmptyColumns {
            for empty in destination.root.children { empty.remove() }
        }
        let inserted = NiriContainer()
        initializeNewContainerSizing(inserted, in: row.destination, initialState: row.sizing)
        destination.root.insertChild(inserted, at: edit.insertionIndex)
        inserted.appendChild(window)
        resetMovedWindowColumnLocalSizing(window)
        window.isHiddenInTabbedMode = false
        if row.assignment != nil {
            source.unindex(window)
            destination.index(window)
        }
    }
}

extension NiriLayoutEngine {
    func ensureMonitor(
        for monitorId: Monitor.ID,
        monitor: Monitor,
        orientation: Monitor.Orientation? = nil
    ) -> NiriMonitor {
        if let existing = monitors[monitorId] {
            if let orientation {
                existing.updateOrientation(orientation)
            }
            return existing
        }
        let niriMonitor = NiriMonitor(monitor: monitor, orientation: orientation)
        monitors[monitorId] = niriMonitor
        return niriMonitor
    }

    func monitor(for monitorId: Monitor.ID) -> NiriMonitor? {
        monitors[monitorId]
    }

    func updateMonitors(_ newMonitors: [Monitor], orientations: [Monitor.ID: Monitor.Orientation] = [:]) {
        assertSanctionedMutation()
        for monitor in newMonitors {
            if let niriMonitor = monitors[monitor.id] {
                let orientation = orientations[monitor.id]
                niriMonitor.updateOutputSize(monitor: monitor, orientation: orientation)
            }
        }

        let newIds = Set(newMonitors.map(\.id))
        monitors = monitors.filter { newIds.contains($0.key) }
    }

    func cleanupRemovedMonitor(_ monitorId: Monitor.ID) {
        assertSanctionedMutation()
        monitors.removeValue(forKey: monitorId)
    }

    func updateMonitorOrientations(_ orientations: [Monitor.ID: Monitor.Orientation]) {
        assertSanctionedMutation()
        for (monitorId, orientation) in orientations {
            monitors[monitorId]?.updateOrientation(orientation)
        }
    }

    func updateMonitorSettings(_ settings: ResolvedNiriSettings, for monitorId: Monitor.ID) {
        assertSanctionedMutation()
        monitors[monitorId]?.resolvedSettings = settings
    }

    func updateMonitorCentering(_ mode: CenterFocusedColumn, for monitorId: Monitor.ID) {
        assertSanctionedMutation()
        monitors[monitorId]?.resolvedSettings?.centerFocusedColumn = mode
    }

    func globalResolvedSettings() -> ResolvedNiriSettings {
        ResolvedNiriSettings(
            visibleContainerCount: visibleContainerCount,
            defaultContainerPrimarySpan: defaultContainerPrimarySpan.map(Double.init),
            centerFocusedColumn: centerFocusedColumn,
            alwaysCenterSingleColumn: alwaysCenterSingleColumn,
            singleWindowFit: singleWindowFit,
            infiniteLoop: infiniteLoop,
            edgeOverscroll: edgeOverscroll,
            fitsVisibleContainerCount: policies.fitsVisibleContainerCount,
            opensNewWindowsAtAppWidth: policies.opensNewWindowsAtAppWidth
        )
    }

    func effectiveSettings(for monitorId: Monitor.ID) -> ResolvedNiriSettings {
        monitors[monitorId]?.resolvedSettings ?? globalResolvedSettings()
    }

    func effectiveSettings(in workspaceId: WorkspaceDescriptor.ID) -> ResolvedNiriSettings {
        guard let monitorId = monitorContaining(workspace: workspaceId) else {
            return globalResolvedSettings()
        }
        return effectiveSettings(for: monitorId)
    }

    func displayScale(in workspaceId: WorkspaceDescriptor.ID) -> CGFloat {
        monitorForWorkspace(workspaceId)?.scale ?? 2.0
    }

    static let fallbackDisplayRefreshRate = 60.0

    func displayRefreshRate(in workspaceId: WorkspaceDescriptor.ID) -> Double {
        monitorForWorkspace(workspaceId)?.refreshRate ?? Self.fallbackDisplayRefreshRate
    }

    func effectiveVisibleContainerCount(in workspaceId: WorkspaceDescriptor.ID) -> Int {
        effectiveSettings(in: workspaceId).visibleContainerCount
    }

    func effectiveSingleWindowFit(in workspaceId: WorkspaceDescriptor.ID) -> SingleWindowFit {
        effectiveSettings(in: workspaceId).singleWindowFit
    }

    func effectiveInfiniteLoop(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        effectiveSettings(in: workspaceId).infiniteLoop
    }

    func moveWorkspace(
        _ workspaceId: WorkspaceDescriptor.ID,
        to monitorId: Monitor.ID,
        monitor: Monitor
    ) {
        assertSanctionedMutation()
        let targetMonitor = ensureMonitor(for: monitorId, monitor: monitor)
        removeWorkspaceRootCopies(workspaceId, keepingMonitorId: targetMonitor.id)
        attachWorkspaceRootIfNeeded(workspaceId, to: targetMonitor)
    }

    func syncWorkspaceAssignments(
        _ assignments: [(workspaceId: WorkspaceDescriptor.ID, monitor: Monitor)],
        orientations: [Monitor.ID: Monitor.Orientation] = [:]
    ) {
        assertSanctionedMutation()
        var desiredOwners: [WorkspaceDescriptor.ID: Monitor.ID] = [:]
        desiredOwners.reserveCapacity(assignments.count)

        for assignment in assignments {
            _ = ensureMonitor(
                for: assignment.monitor.id,
                monitor: assignment.monitor,
                orientation: orientations[assignment.monitor.id]
            )
            desiredOwners[assignment.workspaceId] = assignment.monitor.id
        }

        pruneStaleWorkspaceRootCopies(desiredOwners: desiredOwners)

        for assignment in assignments where desiredOwners[assignment.workspaceId] == assignment.monitor.id {
            let targetMonitor = monitors[assignment.monitor.id] ?? ensureMonitor(
                for: assignment.monitor.id,
                monitor: assignment.monitor,
                orientation: orientations[assignment.monitor.id]
            )
            attachWorkspaceRootIfNeeded(assignment.workspaceId, to: targetMonitor)
        }
    }

    func monitorContaining(workspace workspaceId: WorkspaceDescriptor.ID) -> Monitor.ID? {
        for (monitorId, niriMonitor) in monitors where niriMonitor.containsWorkspace(workspaceId) {
            return monitorId
        }
        return nil
    }

    func invalidateCachedPrimarySpans() {
        assertSanctionedMutation()
        for state in states.values {
            for column in state.root.columns {
                column.invalidateCachedPrimarySpans()
            }
        }
    }

    func monitorForWorkspace(_ workspaceId: WorkspaceDescriptor.ID) -> NiriMonitor? {
        for niriMonitor in monitors.values where niriMonitor.containsWorkspace(workspaceId) {
            return niriMonitor
        }
        return nil
    }

    private func attachWorkspaceRootIfNeeded(
        _ workspaceId: WorkspaceDescriptor.ID,
        to targetMonitor: NiriMonitor
    ) {
        let state = ensureState(for: workspaceId)
        let root = state.root
        if let existing = targetMonitor.workspaceRoots[workspaceId], existing === root {
            return
        }
        if let previousMonitorId = state.attachedMonitorId, previousMonitorId != targetMonitor.id {
            rederiveAutomaticContainerSpans(in: root, for: targetMonitor)
        }
        state.attachedMonitorId = targetMonitor.id
        for column in root.columns {
            column.invalidateCachedPrimarySpan(orientation: .horizontal)
            column.invalidateCachedPrimarySpan(orientation: .vertical)
        }
        targetMonitor.workspaceRoots[workspaceId] = root
    }

    private func rederiveAutomaticContainerSpans(in root: NiriRoot, for monitor: NiriMonitor) {
        guard !policies.keepsSizesOnDisplayMove,
              effectiveSettings(for: monitor.id).defaultContainerPrimarySpan == nil
        else { return }
        let reset = resolvedContainerResetPrimarySpan(for: monitor.id)
        switch monitor.orientation {
        case .horizontal:
            for column in root.columns
                where !column.isFullWidth && !column.hasManualSingleWindowWidthOverride
            {
                column.width = .proportion(reset.proportion)
                column.presetWidthIdx = reset.presetWidthIdx
                column.savedWidth = nil
                column.widthAnimation = nil
                column.targetWidth = nil
            }
        case .vertical:
            for column in root.columns
                where !column.isFullHeight && !column.hasManualSingleWindowHeightOverride
            {
                column.height = .proportion(reset.proportion)
                column.savedHeight = nil
                column.heightAnimation = nil
                column.targetHeight = nil
            }
        }
    }

    private func pruneStaleWorkspaceRootCopies(
        desiredOwners: [WorkspaceDescriptor.ID: Monitor.ID]
    ) {
        for niriMonitor in monitors.values {
            let staleWorkspaceIds = Array(
                niriMonitor.workspaceRoots.keys.filter { workspaceId in
                    desiredOwners[workspaceId] != niriMonitor.id
                }
            )
            for workspaceId in staleWorkspaceIds {
                niriMonitor.workspaceRoots.removeValue(forKey: workspaceId)
            }
        }
    }

    private func removeWorkspaceRootCopies(
        _ workspaceId: WorkspaceDescriptor.ID,
        keepingMonitorId: Monitor.ID? = nil
    ) {
        for niriMonitor in monitors.values where niriMonitor.id != keepingMonitorId {
            niriMonitor.workspaceRoots.removeValue(forKey: workspaceId)
        }
    }
}

enum NiriColumnPlacement: Equatable, Sendable {
    case append
    case position(Int)
}

extension NiriLayoutEngine {
    func insertColumn(
        _ column: NiriContainer,
        at placement: NiriColumnPlacement,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let root = root(for: workspaceId) else { return }
        if case let .position(position) = placement {
            let projected = projectedColumns(in: workspaceId)
            if projected.indices.contains(position) {
                root.insertChild(column, at: projected[position].durableIndex)
                return
            }
        }
        root.appendChild(column)
    }

    struct WorkspaceMoveResult {
        let newFocusNodeId: NodeId?

        let movedToken: WindowToken?

        let targetWorkspaceId: WorkspaceDescriptor.ID
    }

    func moveWindowToWorkspace(
        _ window: NiriWindow,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to targetWorkspaceId: WorkspaceDescriptor.ID,
        placement: NiriColumnPlacement? = nil,
        sourceState: inout ViewportState,
        targetState: inout ViewportState
    ) -> WorkspaceMoveResult? {
        assertSanctionedMutation()
        guard sourceWorkspaceId != targetWorkspaceId,
              states[sourceWorkspaceId] != nil,
              findColumn(containing: window, in: sourceWorkspaceId) != nil
        else {
            return nil
        }

        let targetWorkspaceState = ensureState(for: targetWorkspaceId)
        if targetWorkspaceState.nodesByToken[window.token] != nil {
            removeWindow(token: window.token, in: targetWorkspaceId)
        }
        precondition(targetWorkspaceState.nodesByToken[window.token] == nil)

        guard let sizing = detachWindowForTransfer(window, from: sourceWorkspaceId, sourceState: &sourceState) else {
            return nil
        }

        let targetColumn: NiriContainer
        if let existingColumn = claimEmptyColumnIfWorkspaceEmpty(in: targetWorkspaceState.root) {
            targetColumn = existingColumn
        } else {
            let newColumn = NiriContainer()
            insertColumn(newColumn, at: placement ?? .append, in: targetWorkspaceId)
            targetColumn = newColumn
        }
        initializeNewContainerSizing(targetColumn, in: targetWorkspaceId, initialState: sizing)
        targetColumn.appendChild(window)
        targetWorkspaceState.index(window)

        targetState.selectedNodeId = window.id

        return WorkspaceMoveResult(
            newFocusNodeId: sourceState.selectedNodeId,
            movedToken: window.token,
            targetWorkspaceId: targetWorkspaceId
        )
    }

    func moveColumnToWorkspace(
        _ column: NiriContainer,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to destination: NiriWorkspaceDestination,
        sourceState: inout ViewportState,
        targetState: inout ViewportState
    ) -> WorkspaceMoveResult? {
        let targetWorkspaceId = destination.workspaceId
        assertSanctionedMutation()
        guard sourceWorkspaceId != targetWorkspaceId else { return nil }

        guard let sourceWorkspaceState = states[sourceWorkspaceId],
              columnIndex(of: column, in: sourceWorkspaceId) != nil
        else {
            return nil
        }

        let wasSingleWindow = singleWindowLayoutContext(in: sourceWorkspaceId) != nil
        let targetWorkspaceState = ensureState(for: targetWorkspaceId)
        let targetRoot = targetWorkspaceState.root
        let movedWindows = column.windowNodes

        for window in movedWindows where targetWorkspaceState.nodesByToken[window.token] != nil {
            removeWindow(token: window.token, in: targetWorkspaceId)
        }
        precondition(movedWindows.allSatisfy { targetWorkspaceState.nodesByToken[$0.token] == nil })

        removeEmptyColumnsIfWorkspaceEmpty(in: targetRoot)

        let allCols = columns(in: sourceWorkspaceId)
        let sourceColumnIndex = columnIndex(of: column, in: sourceWorkspaceId)
        var fallbackSelection: NodeId?
        if let colIdx = sourceColumnIndex {
            if colIdx > 0 {
                fallbackSelection = allCols[colIdx - 1].firstChild()?.id
            } else if allCols.count > 1 {
                fallbackSelection = allCols[1].firstChild()?.id
            }
        }

        cancelInteractions(for: Set(movedWindows.map(\.id)), in: sourceWorkspaceId)

        column.detach()
        if let sourceColumnIndex, sourceColumnIndex < sourceState.activeColumnIndex {
            sourceState.activeColumnIndex -= 1
        }
        targetRoot.appendChild(column)
        column.invalidateCachedPrimarySpan(orientation: destination.orientation)

        for window in movedWindows {
            sourceWorkspaceState.unindex(window)
            targetWorkspaceState.index(window)
        }
        clearManualSpanOverridesOnSingleWindowEntry(in: sourceWorkspaceId, wasSingleWindow: wasSingleWindow)

        sourceState.selectedNodeId = fallbackSelection

        targetState.selectedNodeId = column.firstChild()?.id

        let firstWindowToken = movedWindows.first?.token

        return WorkspaceMoveResult(
            newFocusNodeId: fallbackSelection,
            movedToken: firstWindowToken,
            targetWorkspaceId: targetWorkspaceId
        )
    }

    func removeWorkspaceState(_ workspaceId: WorkspaceDescriptor.ID) {
        assertSanctionedMutation()
        cancelInteractions(in: workspaceId)
        for niriMonitor in monitors.values {
            niriMonitor.workspaceRoots.removeValue(forKey: workspaceId)
        }
        if states.removeValue(forKey: workspaceId)?.fullSpanViewportRestore != nil {
            fullSpanViewportRestoreCount -= 1
        }
        excludedTokensByWorkspace.removeValue(forKey: workspaceId)
        widthPresetRecheckWorkspaces.remove(workspaceId)
        if !initialPlacements.isEmpty {
            initialPlacements = initialPlacements.filter { $0.value.workspaceId != workspaceId }
        }
    }
}

extension NiriLayoutEngine {
    func persistedPlacementsInColumn(
        containing token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> [WindowToken: PersistedNiriPlacement] {
        guard let window = findNode(for: token, in: workspaceId),
              let column = window.parent as? NiriContainer,
              let root = column.parent as? NiriRoot,
              let columnIndex = root.children.firstIndex(where: { $0 === column })
        else {
            return [:]
        }

        let columnState = persistedColumnState(for: column)
        var placements: [WindowToken: PersistedNiriPlacement] = [:]
        placements.reserveCapacity(column.windowNodes.count)
        for (tileIndex, sibling) in column.windowNodes.enumerated() {
            placements[sibling.token] = PersistedNiriPlacement(
                columnIndex: columnIndex,
                tileIndex: tileIndex,
                column: columnState,
                window: persistedWindowState(for: sibling)
            )
        }
        return placements
    }

    func persistedPlacement(
        for token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> PersistedNiriPlacement? {
        guard let window = findNode(for: token, in: workspaceId),
              let column = window.parent as? NiriContainer,
              let root = column.parent as? NiriRoot,
              let columnIndex = root.children.firstIndex(where: { $0 === column }),
              let tileIndex = column.children.firstIndex(where: { $0 === window })
        else {
            return nil
        }

        return PersistedNiriPlacement(
            columnIndex: columnIndex,
            tileIndex: tileIndex,
            column: persistedColumnState(for: column),
            window: persistedWindowState(for: window)
        )
    }

    func persistedPlacements(in workspaceId: WorkspaceDescriptor.ID) -> [WindowToken: PersistedNiriPlacement] {
        let columns = columns(in: workspaceId)
        guard !columns.isEmpty else { return [:] }

        var placements: [WindowToken: PersistedNiriPlacement] = [:]
        placements.reserveCapacity(columns.reduce(0) { $0 + $1.windowNodes.count })

        for (columnIndex, column) in columns.enumerated() {
            let columnState = persistedColumnState(for: column)

            for (tileIndex, window) in column.windowNodes.enumerated() {
                placements[window.token] = PersistedNiriPlacement(
                    columnIndex: columnIndex,
                    tileIndex: tileIndex,
                    column: columnState,
                    window: persistedWindowState(for: window)
                )
            }
        }

        return placements
    }

    private func persistedColumnState(for column: NiriContainer) -> PersistedNiriColumnState {
        PersistedNiriColumnState(
            displayMode: column.displayMode,
            activeTileIndex: column.activeTileIdx,
            width: column.width,
            presetWidthIndex: column.presetWidthIdx,
            isFullWidth: column.isFullWidth,
            savedWidth: column.savedWidth,
            hasManualSingleWindowWidthOverride: column.hasManualSingleWindowWidthOverride,
            height: column.height,
            isFullHeight: column.isFullHeight,
            savedHeight: column.savedHeight,
            hasManualSingleWindowHeightOverride: column.hasManualSingleWindowHeightOverride
        )
    }

    private func persistedWindowState(for window: NiriWindow) -> PersistedNiriWindowState {
        PersistedNiriWindowState(
            sizingMode: window.sizingMode,
            height: window.height,
            savedHeight: window.savedHeight,
            windowWidth: window.windowWidth
        )
    }

    @discardableResult
    func restoreInitialPlacements(
        _ placements: [WindowToken: PersistedNiriPlacement],
        matching tokens: [WindowToken],
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        assertSanctionedMutation()
        guard !placements.isEmpty, !tokens.isEmpty else { return false }

        let state = ensureState(for: workspaceId)
        let root = state.root
        let currentTokens = root.windowIdSet
        var seenTokens = Set<WindowToken>()
        let orderedTokens = tokens.filter { seenTokens.insert($0).inserted }
        let placedTokens = Set(orderedTokens.compactMap { token -> WindowToken? in
            guard let placement = placements[token],
                  placement.hasColumnPosition
            else {
                return nil
            }
            return token
        })
        let missingPlacedTokens = placedTokens.subtracting(currentTokens)
        guard !placedTokens.isEmpty, !missingPlacedTokens.isEmpty else { return false }
        guard currentTokens.isEmpty || currentTokens.isSubset(of: placedTokens) else { return false }

        removeEmptyColumnsIfWorkspaceEmpty(in: root)

        var tokenOrder: [WindowToken: Int] = [:]
        tokenOrder.reserveCapacity(orderedTokens.count)
        for (index, token) in orderedTokens.enumerated() {
            tokenOrder[token] = index
        }

        var placementsByColumn: [Int: [(token: WindowToken, placement: PersistedNiriPlacement)]] = [:]
        placementsByColumn.reserveCapacity(placedTokens.count)

        for token in orderedTokens {
            guard placedTokens.contains(token), let placement = placements[token] else { continue }

            placementsByColumn[placement.columnIndex, default: []].append((token, placement))
        }

        guard !placementsByColumn.isEmpty else { return false }
        cancelInteractions(in: workspaceId)

        var reusableNodes: [WindowToken: NiriWindow] = [:]
        reusableNodes.reserveCapacity(currentTokens.count)
        for window in root.allWindows {
            reusableNodes[window.token] = window
        }

        for window in reusableNodes.values {
            window.detach()
        }
        removeEmptyColumnsIfWorkspaceEmpty(in: root)

        restoreColumns(placementsByColumn, tokenOrder: tokenOrder, reusableNodes: reusableNodes, state: state)

        return true
    }

    private func restoreColumns(
        _ placementsByColumn: [Int: [(token: WindowToken, placement: PersistedNiriPlacement)]],
        tokenOrder: [WindowToken: Int],
        reusableNodes: [WindowToken: NiriWindow],
        state: NiriWorkspaceState
    ) {
        let root = state.root
        for columnIndex in placementsByColumn.keys.sorted() {
            let groupedPlacements = placementsByColumn[columnIndex, default: []].sorted { lhs, rhs in
                if lhs.placement.tileIndex != rhs.placement.tileIndex {
                    return lhs.placement.tileIndex < rhs.placement.tileIndex
                }
                return (tokenOrder[lhs.token] ?? Int.max) < (tokenOrder[rhs.token] ?? Int.max)
            }
            guard let seed = groupedPlacements.first else { continue }

            let column = NiriContainer()
            applyPersistedColumnState(seed.placement.column, to: column)
            root.appendChild(column)

            for groupedPlacement in groupedPlacements {
                let window = reusableNodes[groupedPlacement.token] ?? NiriWindow(token: groupedPlacement.token)
                applyPersistedWindowState(groupedPlacement.placement.window, to: window)
                column.appendChild(window)
                state.index(window)
            }

            column.setActiveTileIdx(seed.placement.column.activeTileIndex)
            updateTabbedColumnVisibility(column: column)
        }
    }

    private func applyPersistedColumnState(_ state: PersistedNiriColumnState, to column: NiriContainer) {
        column.displayMode = state.displayMode
        column.width = state.width
        column.presetWidthIdx = state.presetWidthIndex
        column.isFullWidth = state.isFullWidth
        column.savedWidth = state.savedWidth
        column.hasManualSingleWindowWidthOverride = state.hasManualSingleWindowWidthOverride
        column.height = state.height
        column.isFullHeight = state.isFullHeight
        column.savedHeight = state.savedHeight
        column.hasManualSingleWindowHeightOverride = state.hasManualSingleWindowHeightOverride
        column.cachedWidth = 0
        column.cachedHeight = 0
        column.widthAnimation = nil
        column.targetWidth = nil
        column.heightAnimation = nil
        column.targetHeight = nil
    }

    func applyPersistedWindowState(_ state: PersistedNiriWindowState, to window: NiriWindow) {
        setSizingMode(state.sizingMode, for: window)
        window.height = state.height
        window.savedHeight = state.savedHeight
        window.windowWidth = state.windowWidth
        window.resolvedHeight = nil
        window.resolvedWidth = nil
        window.heightFixedByConstraint = false
        window.widthFixedByConstraint = false
        window.isHiddenInTabbedMode = false
    }
}

struct NiriTransferredColumn {
    let windows: [NiriWindow]
    let activeIndex: Int
    let sizing: NiriContainerSizingState?

    var activeWindow: NiriWindow {
        windows[activeIndex]
    }
}

extension NiriLayoutEngine {
    func detachColumnForTransfer(
        _ column: NiriContainer,
        from workspaceId: WorkspaceDescriptor.ID,
        sourceState: inout ViewportState
    ) -> NiriTransferredColumn? {
        assertSanctionedMutation()
        guard let workspace = states[workspaceId] else { return nil }
        let allColumns = columns(in: workspaceId)
        guard let index = allColumns.firstIndex(where: { $0 === column }) else { return nil }
        let windows = column.windowNodes
        guard !windows.isEmpty else { return nil }
        let sizing = containerSizingState(for: column)
        let activeIndex = min(column.activeTileIdx, windows.count - 1)
        let wasSingleWindow = singleWindowLayoutContext(in: workspaceId) != nil
        let fallback = index > 0 ? allColumns[index - 1].firstChild()?.id
            : (allColumns.count > 1 ? allColumns[1].firstChild()?.id : nil)
        var ids: Set<NodeId> = []
        for window in windows { ids.insert(window.id) }
        let retained = sourceState.selectedNodeId.flatMap { ids.contains($0) ? nil : $0 }
        cancelInteractions(for: ids, in: workspaceId)
        column.detach()
        for window in windows { workspace.unindex(window) }
        if index < sourceState.activeColumnIndex { sourceState.activeColumnIndex -= 1 }
        clearManualSpanOverridesOnSingleWindowEntry(in: workspaceId, wasSingleWindow: wasSingleWindow)
        sourceState.selectedNodeId = retained ?? fallback
        return NiriTransferredColumn(windows: windows, activeIndex: activeIndex, sizing: sizing)
    }

    func detachWindowForTransfer(
        _ window: NiriWindow,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        sourceState: inout ViewportState
    ) -> NiriContainerSizingState? {
        assertSanctionedMutation()
        guard let sourceWorkspaceState = states[sourceWorkspaceId],
              let sourceColumn = findColumn(containing: window, in: sourceWorkspaceId)
        else {
            return nil
        }

        let wasSingleWindow = singleWindowLayoutContext(in: sourceWorkspaceId) != nil
        let retainedSelection = sourceState.selectedNodeId.flatMap { selectedId in
            selectedId != window.id && findNode(by: selectedId, in: sourceWorkspaceId) != nil ? selectedId : nil
        }
        let fallbackSelection = retainedSelection
            ?? fallbackSelectionOnRemoval(removing: window.id, in: sourceWorkspaceId)

        cancelInteractions(for: Set([window.id]), in: sourceWorkspaceId)
        let sizing = containerSizingState(for: sourceColumn)

        window.detach()
        sourceWorkspaceState.unindex(window)

        let sourceColumnIndex = columnIndex(of: sourceColumn, in: sourceWorkspaceId)
        cleanupEmptyColumn(sourceColumn, in: sourceWorkspaceId, state: &sourceState)
        if let sourceColumnIndex,
           sourceColumn.parent == nil,
           sourceColumnIndex < sourceState.activeColumnIndex
        {
            sourceState.activeColumnIndex -= 1
        }
        clearManualSpanOverridesOnSingleWindowEntry(in: sourceWorkspaceId, wasSingleWindow: wasSingleWindow)

        sourceState.selectedNodeId = fallbackSelection
        return sizing
    }

    func attachTransferredColumn(
        _ transferred: NiriTransferredColumn,
        atDurableColumnIndex durableIndex: Int?,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        let workspaceState = ensureState(for: workspaceId)
        removeStaleNodes(for: transferred.windows, in: workspaceId)
        let root = workspaceState.root
        let column: NiriContainer
        if let claimed = claimEmptyColumnIfWorkspaceEmpty(in: root) {
            column = claimed
        } else {
            column = NiriContainer()
            let columns = root.columns
            if let durableIndex, columns.indices.contains(durableIndex) {
                root.insertBefore(column, reference: columns[durableIndex])
            } else {
                root.appendChild(column)
            }
        }
        initializeNewContainerSizing(column, in: workspaceId, initialState: transferred.sizing)
        for window in transferred.windows {
            column.appendChild(window)
            workspaceState.index(window)
        }
        if transferred.windows.count > 1 {
            column.displayMode = .tabbed
        }
        column.setActiveTileIdx(transferred.activeIndex)
        updateTabbedColumnVisibility(column: column)
        state.selectedNodeId = transferred.activeWindow.id
    }

    func attachTransferredWindow(
        _ window: NiriWindow,
        stackedWith target: NiriWindow,
        after: Bool,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        removeStaleNodes(for: [window], in: workspaceId)
        guard let column = findColumn(containing: target, in: workspaceId),
              let targetIndex = column.children.firstIndex(where: { $0 === target })
        else {
            attachTransferredColumn(
                NiriTransferredColumn(windows: [window], activeIndex: 0, sizing: nil),
                atDurableColumnIndex: nil,
                in: workspaceId,
                state: &state
            )
            return
        }
        column.insertChild(window, at: after ? targetIndex + 1 : targetIndex)
        window.size = 1.0
        window.height = .default
        ensureState(for: workspaceId).index(window)
        activateWindow(window.id, in: workspaceId)
        state.selectedNodeId = window.id
    }

    func swapWindowsAcrossWorkspaces(
        _ first: (window: NiriWindow, workspaceId: WorkspaceDescriptor.ID),
        _ second: (window: NiriWindow, workspaceId: WorkspaceDescriptor.ID),
        firstState: inout ViewportState,
        secondState: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard let firstWorkspaceState = states[first.workspaceId],
              let secondWorkspaceState = states[second.workspaceId],
              let firstColumn = findColumn(containing: first.window, in: first.workspaceId),
              let secondColumn = findColumn(containing: second.window, in: second.workspaceId),
              let firstIndex = firstColumn.children.firstIndex(where: { $0 === first.window }),
              let secondIndex = secondColumn.children.firstIndex(where: { $0 === second.window })
        else {
            return
        }
        cancelInteractions(for: Set([first.window.id]), in: first.workspaceId)
        cancelInteractions(for: Set([second.window.id]), in: second.workspaceId)
        let firstSlot = (size: first.window.size, height: first.window.height)
        let secondSlot = (size: second.window.size, height: second.window.height)

        first.window.detach()
        firstWorkspaceState.unindex(first.window)
        second.window.detach()
        secondWorkspaceState.unindex(second.window)

        firstColumn.insertChild(second.window, at: firstIndex)
        secondColumn.insertChild(first.window, at: secondIndex)
        second.window.size = firstSlot.size
        second.window.height = firstSlot.height
        first.window.size = secondSlot.size
        first.window.height = secondSlot.height
        firstWorkspaceState.index(second.window)
        secondWorkspaceState.index(first.window)

        for column in [firstColumn, secondColumn] {
            updateTabbedColumnVisibility(column: column)
        }
        firstState.selectedNodeId = second.window.id
        secondState.selectedNodeId = first.window.id
    }

    func replaceWindowInSlot(
        _ partner: NiriWindow,
        with incoming: [NiriWindow],
        activeIndex: Int,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard let workspaceState = states[workspaceId],
              let column = findColumn(containing: partner, in: workspaceId),
              let slotIndex = column.children.firstIndex(where: { $0 === partner }),
              incoming.indices.contains(activeIndex)
        else {
            return
        }
        cancelInteractions(for: Set([partner.id]), in: workspaceId)
        let slot = (size: partner.size, height: partner.height)
        partner.detach()
        workspaceState.unindex(partner)
        removeStaleNodes(for: incoming, in: workspaceId)

        for (offset, window) in incoming.enumerated() {
            column.insertChild(window, at: slotIndex + offset)
            workspaceState.index(window)
        }
        if incoming.count == 1 {
            incoming[0].size = slot.size
            incoming[0].height = slot.height
        } else {
            column.displayMode = .tabbed
            column.setActiveTileIdx(activeIndex)
        }
        updateTabbedColumnVisibility(column: column)
        state.selectedNodeId = incoming[activeIndex].id
    }

    private func removeStaleNodes(for windows: [NiriWindow], in workspaceId: WorkspaceDescriptor.ID) {
        guard let workspaceState = states[workspaceId] else { return }
        for window in windows {
            if let stale = workspaceState.nodesByToken[window.token], stale !== window {
                removeWindow(token: window.token, in: workspaceId)
            }
        }
    }
}

extension NiriLayoutEngine {
    func hasForeignLayoutHistory(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        states[workspaceId]?.layoutHistory.hasForeignEntry(direction) == true
    }

    func withForeignLayoutHistory<Result>(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID,
        _ body: (borrowing NiriLayoutSnapshot) -> Result
    ) -> Result? {
        guard let workspace = states[workspaceId] else { return nil }
        return workspace.layoutHistory.withForeignEntry(direction, body)
    }

    func takeForeignLayoutHistory(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriLayoutSnapshot? {
        assertSanctionedMutation()
        guard interactiveResize == nil, liveColumnMove == nil, !isLiveStackDropPending(in: workspaceId),
              let workspace = states[workspaceId], workspace.layoutHistory.hasForeignEntry(direction)
        else { return nil }
        return workspace.layoutHistory.pop(direction)
    }

    func recordForeignLayoutHistory(entry: consuming NiriLayoutSnapshot, in workspaceId: WorkspaceDescriptor.ID) {
        assertSanctionedMutation()
        ensureState(for: workspaceId).layoutHistory.recordForeign(entry)
    }

    func commitForeignLayoutHistoryStep(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID,
        entry: consuming NiriLayoutSnapshot,
        inverse: consuming NiriLayoutSnapshot,
        arrivals: borrowing [NiriWindow] = []
    ) -> NiriLayoutHistoryStep? {
        assertSanctionedMutation()
        let workspace = ensureState(for: workspaceId)
        let transferred = hasForeignHistoryTransfers(inverse)
        restoreLayoutSnapshot(entry, in: workspaceId, arrivals: arrivals)
        if !transferred {
            guard let restored = layoutSnapshot(in: workspaceId, focused: nil),
                  !restored.hasSameLayout(as: inverse)
            else { return nil }
        }
        workspace.layoutHistory.pushForeign(inverse, onto: direction == .undo ? .redo : .undo)
        let focused = entry.focused.flatMap { workspace.nodesByToken[$0] == nil ? nil : $0 }
        return NiriLayoutHistoryStep(focused: focused)
    }

    private func hasForeignHistoryTransfers(_ snapshot: borrowing NiriLayoutSnapshot) -> Bool {
        !snapshot.away.isEmpty
    }
}

extension NiriLayoutEngine {
    func recordLayoutChanges(
        in mainWorkspaceId: WorkspaceDescriptor.ID,
        since before: [WorkspaceDescriptor.ID: NiriLayoutSnapshot],
        coveringEveryWorkspace: Bool,
        timing: NiriLayoutStepTiming? = nil
    ) {
        if !coveringEveryWorkspace, before.count == 1, let previous = before[mainWorkspaceId] {
            recordLayoutChange(in: mainWorkspaceId, since: previous, timing: timing)
            return
        }
        let origins = workspaceByToken(in: before)
        var afters: [WorkspaceDescriptor.ID: NiriLayoutSnapshot] = [:]
        for workspaceId in before.keys {
            afters[workspaceId] = layoutSnapshot(in: workspaceId, focused: nil)
        }
        if coveringEveryWorkspace {
            for workspaceId in states.keys where before[workspaceId] == nil {
                afters[workspaceId] = layoutSnapshot(in: workspaceId, focused: nil)
            }
        }
        let locations = workspaceByToken(in: afters)
        for (workspaceId, after) in afters {
            let previous = before[workspaceId] ?? .empty
            var arrived: [WindowToken] = []
            after.columns.forEach { column in
                for token in column.windows where origins[token].map({ $0 != workspaceId }) ?? false {
                    arrived.append(token)
                }
            }
            let departed = previous.columns.contains { column in
                column.windows.contains { locations[$0].map { $0 != workspaceId } ?? false }
            }
            guard !arrived.isEmpty || departed else {
                if workspaceId == mainWorkspaceId, !after.hasSameLayout(as: previous) {
                    ensureState(for: workspaceId).layoutHistory.record(previous, after: after, timing: timing)
                }
                continue
            }
            var entry = previous
            entry.away = Dictionary(grouping: arrived) { origins[$0]! }.compactMap { origin, tokens in
                before[origin].map { NiriLayoutAway(workspaceId: origin, tokens: tokens, snapshot: $0) }
            }
            ensureState(for: workspaceId).layoutHistory.record(entry, after: after, timing: timing)
        }
    }

    private func workspaceByToken(
        in snapshots: [WorkspaceDescriptor.ID: NiriLayoutSnapshot]
    ) -> [WindowToken: WorkspaceDescriptor.ID] {
        snapshots.reduce(into: [:]) { workspaces, item in
            item.value.columns.forEach { column in
                for token in column.windows {
                    workspaces[token] = item.key
                }
            }
        }
    }

    func workspaceHolding(_ token: WindowToken) -> WorkspaceDescriptor.ID? {
        states.first { $0.value.nodesByToken[token] != nil }?.key
    }

    func peekLayoutHistory(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriLayoutSnapshot? {
        states[workspaceId]?.layoutHistory.last(direction)
    }

    func layoutHistoryTransfers(
        _ entry: NiriLayoutSnapshot,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NiriLayoutTransfers {
        let here = Set(root(for: workspaceId)?.allWindows.map(\.token) ?? [])
        return NiriLayoutTransfers(
            bringIn: entry.columns.flatMap(\.windows).compactMap { token in
                guard !here.contains(token), let from = workspaceHolding(token), from != workspaceId else { return nil }
                return (token, from)
            },
            sendAway: entry.away.compactMap { away in
                let tokens = away.tokens.filter(here.contains)
                return tokens.isEmpty
                    ? nil
                    : NiriLayoutAway(workspaceId: away.workspaceId, tokens: tokens, snapshot: away.snapshot)
            }
        )
    }

    func awayParts(for bringIn: [(token: WindowToken, from: WorkspaceDescriptor.ID)]) -> [NiriLayoutAway] {
        Dictionary(grouping: bringIn, by: \.from).compactMap { from, items in
            layoutSnapshot(in: from, focused: nil).map {
                NiriLayoutAway(workspaceId: from, tokens: items.map(\.token), snapshot: $0)
            }
        }
    }

    func restoreAwayColumns(_ away: NiriLayoutAway, in workspaceId: WorkspaceDescriptor.ID) {
        guard let root = root(for: workspaceId) else { return }
        let windows = Dictionary(root.allWindows.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        restoreAwayColumns(away, in: root, windows: windows)
    }

    func restoreAwayColumns(
        _ away: NiriLayoutAway,
        in workspaceId: WorkspaceDescriptor.ID,
        arrivals: borrowing [NiriWindow]
    ) {
        let workspace = ensureState(for: workspaceId)
        guard !arrivals.isEmpty else { return restoreAwayColumns(away, in: workspaceId) }
        let root = workspace.root
        var windows = Dictionary(root.allWindows.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        for index in arrivals.indices { windows[arrivals[index].token] = arrivals[index] }
        restoreAwayColumns(away, in: root, windows: consume windows)
        for index in arrivals.indices where arrivals[index].parent?.parent === root {
            workspace.index(arrivals[index])
        }
    }

    private func restoreAwayColumns(
        _ away: NiriLayoutAway,
        in root: NiriRoot,
        windows: consuming [WindowToken: NiriWindow]
    ) {
        let availableWindows = consume windows
        let moved = Set(away.tokens)
        let saved = away.snapshot.columns
        var returningFits: [NiriContainer] = []
        for (index, column) in saved.enumerated() {
            let returning = column.windows.filter(moved.contains).compactMap { availableWindows[$0] }
            guard !returning.isEmpty else { continue }
            let stayed = column.windows.lazy.filter { !moved.contains($0) }.compactMap { availableWindows[$0] }
            let container: NiriContainer
            let comesBackWhole: Bool
            if let host = stayed.first?.parent as? NiriContainer {
                container = host
                comesBackWhole = false
            } else {
                container = NiriContainer()
                comesBackWhole = true
            }
            let wanted = column.windows.compactMap { availableWindows[$0] }
                .filter { moved.contains($0.token) || $0.parent === container }
            for (position, window) in wanted.enumerated()
                where window.parent !== container || container.children.firstIndex(where: { $0 === window }) != position
            {
                container.insertChild(window, at: position)
            }
            if comesBackWhole {
                for emptied in root.columns where emptied.windowNodes.isEmpty {
                    emptied.remove()
                }
                root.insertChild(
                    container,
                    at: awayColumnIndex(index, in: root, saved: saved, moved: moved, windows: availableWindows)
                )
                column.sizing.restore(to: container, engine: self)
                container.displayMode = column.displayMode
                container.setActiveTileIdx(column.activeTile)
                if away.snapshot.shrinkToFitColumnIds.contains(column.id) {
                    returningFits.append(container)
                }
            } else {
                for window in returning {
                    column.sizing.windows[window.token]?.restore(window, engine: self)
                }
            }
            updateTabbedColumnVisibility(column: container)
        }
        for emptied in root.columns where emptied.windowNodes.isEmpty {
            emptied.remove()
        }
        restoreAwayFittedSpans(returningFits, from: away, in: root.workspaceId)
    }

    private func restoreAwayFittedSpans(
        _ columns: [NiriContainer],
        from away: NiriLayoutAway,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        let snapshot = away.snapshot
        guard !columns.isEmpty, let geometry = snapshot.shrinkToFitGeometry else { return }
        let workspace = ensureState(for: workspaceId)
        let horizontal = geometry.orientation == .horizontal
        let countKey: ReferenceWritableKeyPath<NiriWorkspaceState, Int?> = horizontal
            ? \.manualWidthColumnCount : \.manualHeightColumnCount
        let fitKey: ReferenceWritableKeyPath<NiriContainer, CGFloat?> = horizontal ? \.fittedWidth : \.fittedHeight
        let savedCount = horizontal ? snapshot.manualWidthColumnCount : snapshot.manualHeightColumnCount
        let projected = projectedColumns(in: workspaceId).filter { !$0.windows.isEmpty }
        let currentCount = workspace[keyPath: countKey]
        var fitIds = workspace.shrinkToFitColumnIds
        for column in columns { fitIds.insert(column.id) }
        guard savedCount == projected.count,
              currentCount == nil || currentCount == savedCount,
              workspace.shrinkToFitColumnIds.isEmpty || workspace.shrinkToFitGeometry == geometry,
              projected.allSatisfy({ $0.column[keyPath: fitKey] == nil || fitIds.contains($0.column.id) })
        else {
            for column in columns { column[keyPath: fitKey] = nil }
            return
        }
        workspace[keyPath: countKey] = savedCount
        workspace.shrinkToFitColumnIds = fitIds
        workspace.shrinkToFitGeometry = geometry

        let excluded = projectionExclusions(in: workspaceId).union(away.tokens)
        guard let single = singleWindowLayoutContext(in: workspaceId, excluding: excluded),
              let saved = snapshot.columns.first(where: {
                  $0.id == single.container.id && $0.windows == [single.window.token]
              })?.sizing.sizing
        else { return }
        if saved.hasManualSingleWindowWidthOverride, single.container.width == saved.width {
            single.container.hasManualSingleWindowWidthOverride = true
        }
        if saved.hasManualSingleWindowHeightOverride, single.container.height == saved.height {
            single.container.hasManualSingleWindowHeightOverride = true
        }
    }

    private func awayColumnIndex(
        _ index: Int,
        in root: NiriRoot,
        saved: [NiriLayoutSnapshot.Column],
        moved: Set<WindowToken>,
        windows: [WindowToken: NiriWindow]
    ) -> Int {
        let current = root.columns
        func position(of column: NiriLayoutSnapshot.Column, placed: Bool) -> Int? {
            column.windows.lazy
                .filter { placed || !moved.contains($0) }
                .compactMap { windows[$0]?.parent as? NiriContainer }
                .compactMap { host in current.firstIndex { $0 === host } }
                .first
        }
        if let previous = saved[..<index].reversed().lazy.compactMap({ position(of: $0, placed: true) }).first {
            return previous + 1
        }
        if let next = saved[(index + 1)...].lazy.compactMap({ position(of: $0, placed: false) }).first {
            return next
        }
        return min(index, current.count)
    }

    func commitTransferredLayoutHistoryStep(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID,
        inverse: NiriLayoutSnapshot
    ) -> NiriLayoutHistoryStep? {
        let workspace = ensureState(for: workspaceId)
        guard let entry = workspace.layoutHistory.pop(direction) else { return nil }
        for away in entry.away {
            restoreAwayColumns(away, in: away.workspaceId)
        }
        if !entry.columns.isEmpty {
            restoreLayoutSnapshot(entry, in: workspaceId)
        }
        workspace.layoutHistory.pushOpposite(of: direction, inverse)
        let present = Set(root(for: workspaceId)?.allWindows.map(\.token) ?? [])
        return NiriLayoutHistoryStep(focused: entry.focused.flatMap { present.contains($0) ? $0 : nil })
    }
}
