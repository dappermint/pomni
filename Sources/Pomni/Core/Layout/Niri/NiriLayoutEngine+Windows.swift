// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

extension NiriLayoutEngine {
    func updateWindowConstraints(
        for token: WindowToken,
        constraints: WindowSizeConstraints,
        packingHints: ObservedPackingHints = .none,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot
    ) {
        assertSanctionedMutation()
        guard let node = states[workspaceId]?.nodesByToken[token] else { return }
        let normalized = constraints.normalized()
        let column = node.parent as? NiriContainer
        if node.packingHints != packingHints {
            node.packingHints = packingHints
            column?.invalidateCachedPrimarySpans()
            requestAutoFit(in: workspaceId)
        }
        guard node.constraints != normalized else { return }
        let loweredWidthMinimum = normalized.minSize.width < node.constraints.minSize.width
        node.constraints = normalized
        requestAutoFit(in: workspaceId)
        guard let column else { return }
        if loweredWidthMinimum, column.presetWidthIdx != nil {
            column.invalidateCachedPrimarySpan(orientation: .horizontal)
        }
        clampColumnHeightToBounds(column, in: workspaceId, motion: motion)
        clampColumnWidthToBounds(column, in: workspaceId, motion: motion)
    }

    func clampColumnHeightToBounds(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot
    ) {
        if let target = column.targetHeight {
            let clampedTarget = column.clampedToHeightBounds(target)
            if clampedTarget != target {
                column.animateHeightTo(
                    newHeight: clampedTarget,
                    clock: animationClock,
                    config: motion.scaled(windowMovementAnimationConfig),
                    displayRefreshRate: displayRefreshRate(in: workspaceId),
                    animated: motion.animationsEnabled
                )
            }
        } else if column.cachedHeight > 0 {
            column.cachedHeight = column.clampedToHeightBounds(column.cachedHeight)
        }
    }

    func clampColumnWidthToBounds(
        _ column: NiriContainer,
        in workspaceId: WorkspaceDescriptor.ID,
        motion: MotionSnapshot
    ) {
        let contentInset = tabContentInset(for: column)
        let current = column.targetWidth ?? column.cachedWidth
        guard column.targetWidth != nil || current > 0 else { return }
        let clamped = column.clampedToWidthBounds(current, contentInset: contentInset)
        let springs = column.targetWidth != nil || clamped > current + 0.5
        guard springs else {
            column.cachedWidth = clamped
            return
        }
        guard clamped != current else { return }
        column.animateWidthTo(
            newWidth: clamped,
            clock: animationClock,
            config: motion.scaled(windowMovementAnimationConfig),
            displayRefreshRate: displayRefreshRate(in: workspaceId),
            animated: motion.animationsEnabled
        )
    }

    func addWindow(
        token: WindowToken,
        to workspaceId: WorkspaceDescriptor.ID,
        afterSelection selectedNodeId: NodeId?,
        focusedToken: WindowToken? = nil,
        containerSizingState: NiriContainerSizingState? = nil,
        placement: NiriColumnPlacement? = nil
    ) -> NiriWindow {
        let state = ensureState(for: workspaceId)
        if let existing = state.nodesByToken[token] {
            return existing
        }
        let root = state.root

        if let existingColumn = claimEmptyColumnIfWorkspaceEmpty(in: root) {
            initializeNewContainerSizing(existingColumn, in: workspaceId, initialState: containerSizingState)
            let windowNode = NiriWindow(token: token)
            existingColumn.appendChild(windowNode)
            state.index(windowNode)
            return windowNode
        }

        let referenceColumn: NiriContainer? = if let focusedToken,
                                                 let focusedNode = state.nodesByToken[focusedToken],
                                                 let col = column(of: focusedNode)
        {
            col
        } else if let selId = selectedNodeId,
                  let selNode = root.findNode(by: selId),
                  let col = column(of: selNode)
        {
            col
        } else {
            root.columns.last
        }

        let newColumn = NiriContainer()
        initializeNewContainerSizing(newColumn, in: workspaceId, initialState: containerSizingState)
        if let placement {
            insertColumn(newColumn, at: placement, in: workspaceId)
        } else if let refCol = referenceColumn {
            root.insertAfter(newColumn, reference: refCol)
        } else {
            root.appendChild(newColumn)
        }

        let windowNode = NiriWindow(token: token)
        newColumn.appendChild(windowNode)

        state.index(windowNode)

        return windowNode
    }

    func workspaceIds(containing token: WindowToken) -> [WorkspaceDescriptor.ID] {
        states.compactMap { $0.value.nodesByToken[token] != nil ? $0.key : nil }
    }

    func workspaceIds() -> [WorkspaceDescriptor.ID] {
        Array(states.keys)
    }

    func findNode(for token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> NiriWindow? {
        states[workspaceId]?.nodesByToken[token]
    }

    func removeWindow(token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) {
        assertSanctionedMutation()
        guard let state = states[workspaceId],
              let node = state.nodesByToken[token],
              let column = node.parent as? NiriContainer else { return }
        let wasSingleWindow = singleWindowLayoutContext(in: workspaceId) != nil

        cancelInteractions(for: Set([node.id]), in: workspaceId)
        column.adjustActiveTileIdxForRemoval(of: node)
        node.remove()
        state.unindex(node)
        if excludedTokensByWorkspace[workspaceId]?.remove(token) != nil,
           excludedTokensByWorkspace[workspaceId]?.isEmpty == true
        {
            excludedTokensByWorkspace.removeValue(forKey: workspaceId)
        }

        if column.displayMode == .tabbed, !column.children.isEmpty {
            column.clampActiveTileIdx()
            updateTabbedColumnVisibility(column: column)
        }

        if column.children.isEmpty {
            let root = column.parent as? NiriRoot
            column.remove()

            if let root {
                for col in root.columns {
                    col.cachedWidth = 0
                }
            }
        }

        clearManualSpanOverridesOnSingleWindowEntry(in: workspaceId, wasSingleWindow: wasSingleWindow)
    }

    func clearManualSpanOverridesOnSingleWindowEntry(
        in workspaceId: WorkspaceDescriptor.ID,
        wasSingleWindow: Bool
    ) {
        guard !wasSingleWindow,
              let survivor = singleWindowLayoutContext(in: workspaceId)?.container else { return }
        survivor.hasManualSingleWindowWidthOverride = false
        survivor.hasManualSingleWindowHeightOverride = false
    }

    @discardableResult
    func rekeyWindow(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        assertSanctionedMutation()
        guard oldToken != newToken else { return false }
        discardInitialPlacement(for: oldToken)
        guard let state = states[workspaceId],
              state.nodesByToken[newToken] == nil,
              let node = state.nodesByToken.removeValue(forKey: oldToken)
        else {
            return false
        }

        node.token = newToken
        state.index(node)

        if var move = interactiveMove,
           move.workspaceId == workspaceId,
           move.windowId == node.id
        {
            move.windowToken = newToken
            interactiveMove = move
        }

        node.invalidateChildrenCache()
        return true
    }

    @discardableResult
    func syncWindows(
        _ tokens: [WindowToken],
        in workspaceId: WorkspaceDescriptor.ID,
        selectedNodeId: NodeId?,
        focusedToken: WindowToken? = nil,
        containerSizingStates: [WindowToken: NiriContainerSizingState]? = nil,
        unpositionedPlacements: [WindowToken: PersistedNiriPlacement]? = nil
    ) -> Set<WindowToken> {
        assertSanctionedMutation()
        let state = ensureState(for: workspaceId)

        let removedHandles = removeAbsentWindows(tokens, from: state, in: workspaceId)
        let target = NiriInsertionTarget(
            workspaceId: workspaceId,
            selectedNodeId: selectedNodeId,
            focusedToken: focusedToken
        )
        for token in tokens where state.nodesByToken[token] == nil {
            _ = addSyncedWindow(
                token, target: target, sizing: containerSizingStates?[token], restore: unpositionedPlacements?[token]
            )
        }
        return removedHandles
    }

    func removeAbsentWindows(
        _ tokens: [WindowToken], from state: NiriWorkspaceState, in workspaceId: WorkspaceDescriptor.ID
    ) -> Set<WindowToken> {
        let currentIdSet = Set(tokens)
        var removedHandles = Set<WindowToken>()
        for window in state.root.allWindows where !currentIdSet.contains(window.token) {
            removedHandles.insert(window.token)
            removeWindow(token: window.token, in: workspaceId)
        }
        return removedHandles
    }

    func addSyncedWindow(
        _ token: WindowToken,
        target: NiriInsertionTarget,
        sizing: NiriContainerSizingState?,
        restore: PersistedNiriPlacement?
    ) -> NiriWindow {
        let window = addWindow(
            token: token,
            to: target.workspaceId,
            afterSelection: target.selectedNodeId,
            focusedToken: target.focusedToken,
            containerSizingState: sizing
        )
        if let restore {
            applyPersistedWindowState(restore.window, to: window)
            if let column = window.parent as? NiriContainer {
                column.displayMode = restore.column.displayMode
                updateTabbedColumnVisibility(column: column)
            }
        }
        return window
    }

    func validateSelection(
        _ selectedNodeId: NodeId?,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NodeId? {
        guard let selectedId = selectedNodeId else {
            return columns(in: workspaceId).first?.firstChild()?.id
        }

        guard let root = root(for: workspaceId),
              let existingNode = root.findNode(by: selectedId)
        else {
            return columns(in: workspaceId).first?.firstChild()?.id
        }

        return existingNode.id
    }

    func fallbackSelectionOnRemoval(
        removing removingNodeId: NodeId,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> NodeId? {
        guard let root = root(for: workspaceId),
              let removingNode = root.findNode(by: removingNodeId)
        else {
            return nil
        }

        if let nextSibling = removingNode.nextSibling() {
            return nextSibling.id
        }

        if let prevSibling = removingNode.prevSibling() {
            return prevSibling.id
        }

        let cols = columns(in: workspaceId)
        if let currentCol = column(of: removingNode),
           let currentIdx = cols.firstIndex(where: { $0 === currentCol })
        {
            if currentIdx > 0, let window = cols[currentIdx - 1].firstChild() {
                return window.id
            }
            if currentIdx < cols.count - 1, let window = cols[currentIdx + 1].firstChild() {
                return window.id
            }
        }

        for col in cols where col.id != column(of: removingNode)?.id {
            if let firstWindow = col.firstChild() {
                return firstWindow.id
            }
        }

        return nil
    }

    func updateFocusTimestamp(for nodeId: NodeId, in workspaceId: WorkspaceDescriptor.ID) {
        assertSanctionedMutation()
        guard let node = findNode(by: nodeId, in: workspaceId) as? NiriWindow else { return }
        node.lastFocusedTime = Date()
    }

    func updateFocusTimestamp(for token: WindowToken, in workspaceId: WorkspaceDescriptor.ID) {
        guard let node = states[workspaceId]?.nodesByToken[token] else { return }
        node.lastFocusedTime = Date()
    }

    func findMostRecentlyFocusedWindow(
        excluding excludingNodeId: NodeId?,
        in workspaceId: WorkspaceDescriptor.ID? = nil
    ) -> NiriWindow? {
        let allWindows: [NiriWindow] = if let wsId = workspaceId, let root = root(for: wsId) {
            root.allWindows
        } else {
            Array(states.values.flatMap(\.root.allWindows))
        }

        let candidates = allWindows.filter { window in
            guard window.id != excludingNodeId, window.lastFocusedTime != nil else { return false }
            if let workspaceId {
                return !isExcludedFromProjection(window.token, in: workspaceId)
            }
            return !excludedTokensByWorkspace.values.contains { $0.contains(window.token) }
        }

        return candidates.max { ($0.lastFocusedTime ?? .distantPast) < ($1.lastFocusedTime ?? .distantPast) }
    }
}

extension NiriLayoutEngine {
    func moveWindow(
        _ node: NiriWindow,
        direction: Direction,
        context: NiriInteractionContext,
        state: inout ViewportState,
        allowEdgeWrap: Bool = true
    ) -> NiriStackResult {
        assertSanctionedMutation()
        resolvePrimaryContainerSpans(
            in: context.workspaceId,
            workingFrame: context.workingFrame,
            gaps: context.gaps,
            orientation: context.orientation
        )

        if let step = direction.primaryStep(for: context.orientation) {
            return consumeOrExpelWindow(
                node,
                direction: step > 0 ? .right : .left,
                context: context,
                state: &state,
                allowEdgeWrap: allowEdgeWrap
            )
        }

        guard let step = direction.secondaryStep(for: context.orientation),
              moveWindowWithinContainer(node, step: step, in: context.workspaceId)
        else { return .unchanged }
        return .changed
    }

    func moveWindowWithinContainer(
        _ node: NiriWindow,
        step: Int,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        assertSanctionedMutation()
        guard let column = node.parent as? NiriContainer else {
            return false
        }
        guard !isExcludedFromProjection(node.token, in: workspaceId) else {
            return false
        }

        let visibleWindows = projectedWindows(in: column, workspaceId: workspaceId)
        guard let visibleIndex = visibleWindows.firstIndex(where: { $0 === node }) else { return false }
        let siblingIndex = visibleIndex + step
        guard visibleWindows.indices.contains(siblingIndex) else {
            return false
        }
        let targetSibling = visibleWindows[siblingIndex]

        let nodeIdx = column.windowNodes.firstIndex { $0 === node }
        let siblingIdx = column.windowNodes.firstIndex { $0 === targetSibling }

        node.swapWith(targetSibling)

        if column.displayMode == .tabbed, let nIdx = nodeIdx, let sIdx = siblingIdx {
            if nIdx == column.activeTileIdx {
                column.setActiveTileIdx(sIdx)
            } else if sIdx == column.activeTileIdx {
                column.setActiveTileIdx(nIdx)
            }
        }

        return true
    }
}

extension NiriLayoutEngine {
    struct NiriRemovalResult {
        let removedTokens: Set<WindowToken>
        let removedNodeIds: Set<NodeId>
        let removedColumnIndicesBefore: [Int]
        let activeIndexBefore: Int?
        let activeIndexAfter: Int?
        let finalSelectionId: NodeId?
        let viewportNeedsRecalc: Bool
        let fromIndexForVisibility: Int?
        let visibilityWasCorrected: Bool
    }

    struct RemovalBatch {
        let root: NiriRoot
        let tokens: Set<WindowToken>
        let nodeIds: Set<NodeId>
    }

    struct TileRemovalStep {
        var removedTokens: Set<WindowToken> = []
        var removedNodeIds: Set<NodeId> = []
        var removedColumnIndexBefore: Int?
        var fallbackSelectionId: NodeId?
        var viewportNeedsRecalc = false
        var fromIndexForVisibility: Int?
        var visibilityWasCorrected = false
    }

    @discardableResult
    func removeWindows(
        _ tokens: Set<WindowToken>,
        context: NiriInteractionContext,
        state: inout ViewportState,
        selectedNodeId: NodeId?,
        removedNodeIds externallyRemovedNodeIds: [NodeId]
    ) -> NiriRemovalResult {
        assertSanctionedMutation()
        guard !tokens.isEmpty,
              let workspaceState = states[context.workspaceId]
        else {
            return emptyRemovalResult(
                activeIndexBefore: columns(in: context.workspaceId).isEmpty ? nil : state.activeColumnIndex,
                activeIndexAfter: columns(in: context.workspaceId).isEmpty ? nil : state.activeColumnIndex
            )
        }

        let root = workspaceState.root
        let activeIndexBefore = root.columns.isEmpty ? nil : state.activeColumnIndex
        let wasSingleWindow = singleWindowLayoutContext(in: context.workspaceId) != nil
        let removalTokens = tokens.intersection(root.windowIdSet)
        guard !removalTokens.isEmpty else {
            return emptyRemovalResult(
                activeIndexBefore: activeIndexBefore,
                activeIndexAfter: root.columns.isEmpty ? nil : state.activeColumnIndex
            )
        }

        let batch = RemovalBatch(
            root: root,
            tokens: removalTokens,
            nodeIds: Set(externallyRemovedNodeIds).union(
                removalTokens.compactMap { workspaceState.nodesByToken[$0]?.id }
            )
        )
        var progress = applyWindowRemovals(batch, context: context, state: &state)

        let finalSelection = selectionAfterRemoval(
            state.selectedNodeId ?? selectedNodeId, batch: batch, fallback: progress.latestFallback,
            context: context, state: state
        )

        state.selectedNodeId = finalSelection

        finishRemovalVisibility(finalSelection, batch: batch, progress: &progress, context: context, state: &state)
        clearManualSpanOverridesOnSingleWindowEntry(in: context.workspaceId, wasSingleWindow: wasSingleWindow)

        return removalResult(
            progress,
            batch: batch,
            activeIndices: (
                activeIndexBefore,
                columns(in: context.workspaceId).isEmpty ? nil : state.activeColumnIndex
            ),
            finalSelectionId: finalSelection
        )
    }

    private struct RemovalProgress {
        var removedTokens: Set<WindowToken> = []
        var removedNodeIds: Set<NodeId> = []
        var removedColumnIndicesBefore: [Int] = []
        var latestFallback: NodeId?
        var viewportNeedsRecalc = false
        var fromIndexForVisibility: Int?
        var visibilityWasCorrected = false
    }

    private func emptyRemovalResult(activeIndexBefore: Int?, activeIndexAfter: Int?) -> NiriRemovalResult {
        NiriRemovalResult(
            removedTokens: [], removedNodeIds: [], removedColumnIndicesBefore: [],
            activeIndexBefore: activeIndexBefore, activeIndexAfter: activeIndexAfter,
            finalSelectionId: nil, viewportNeedsRecalc: false,
            fromIndexForVisibility: nil, visibilityWasCorrected: false
        )
    }

    private func applyWindowRemovals(
        _ batch: RemovalBatch,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) -> RemovalProgress {
        var remainingTokens = batch.tokens
        var progress = RemovalProgress()

        while let window = batch.root.allWindows.first(where: { remainingTokens.contains($0.token) }) {
            guard let column = column(of: window),
                  let columnIndex = columnIndex(of: column, in: context.workspaceId),
                  let tileIndex = column.windowNodes.firstIndex(where: { $0 === window })
            else {
                remainingTokens.remove(window.token)
                continue
            }

            let step = removeTileByIdx(
                columnIndex: columnIndex,
                tileIndex: tileIndex,
                context: context,
                state: &state,
                batch: batch
            )

            progress.removedTokens.formUnion(step.removedTokens)
            progress.removedNodeIds.formUnion(step.removedNodeIds)
            remainingTokens.subtract(step.removedTokens)
            if let removedColumnIndex = step.removedColumnIndexBefore {
                progress.removedColumnIndicesBefore.append(removedColumnIndex)
            }
            if let fallback = step.fallbackSelectionId {
                progress.latestFallback = fallback
            }
            progress.viewportNeedsRecalc = progress.viewportNeedsRecalc || step.viewportNeedsRecalc
            if progress.fromIndexForVisibility == nil {
                progress.fromIndexForVisibility = step.fromIndexForVisibility
            }
            progress.visibilityWasCorrected = progress.visibilityWasCorrected || step.visibilityWasCorrected
        }

        return progress
    }

    private func selectionAfterRemoval(
        _ selectedNodeId: NodeId?, batch: RemovalBatch, fallback: NodeId?,
        context: NiriInteractionContext, state: ViewportState
    ) -> NodeId? {
        let currentSelection = selectedNodeId
        let finalSelection: NodeId?
        if let currentSelection,
           !batch.nodeIds.contains(currentSelection),
           batch.root.findNode(by: currentSelection) != nil
        {
            finalSelection = currentSelection
        } else {
            finalSelection = fallback
                ?? fallbackSelectionFromActiveColumn(
                    in: context.workspaceId,
                    activeIndex: state.activeColumnIndex,
                    excluding: batch.nodeIds
                )
                ?? validateSelection(nil, in: context.workspaceId)
        }

        return finalSelection
    }

    private func finishRemovalVisibility(
        _ finalSelection: NodeId?, batch: RemovalBatch, progress: inout RemovalProgress,
        context: NiriInteractionContext, state: inout ViewportState
    ) {
        if let finalSelection,
           !progress.visibilityWasCorrected,
           let fromIndexForVisibility = progress.fromIndexForVisibility,
           let selectedNode = batch.root.findNode(by: finalSelection),
           progress.viewportNeedsRecalc
        {
            ensureSelectionVisible(
                node: selectedNode,
                context: context,
                state: &state,
                fromContainerIndex: fromIndexForVisibility
            )
            progress.visibilityWasCorrected = true
        }

        if !progress.removedColumnIndicesBefore.isEmpty,
           correctViewportAfterColumnRemoval(
               context: context,
               state: &state
           )
        {
            progress.viewportNeedsRecalc = true
        }
    }

    private func removalResult(
        _ progress: RemovalProgress, batch: RemovalBatch,
        activeIndices: (before: Int?, after: Int?), finalSelectionId: NodeId?
    ) -> NiriRemovalResult {
        return NiriRemovalResult(
            removedTokens: progress.removedTokens,
            removedNodeIds: progress.removedNodeIds.union(batch.nodeIds),
            removedColumnIndicesBefore: progress.removedColumnIndicesBefore,
            activeIndexBefore: activeIndices.before,
            activeIndexAfter: activeIndices.after,
            finalSelectionId: finalSelectionId,
            viewportNeedsRecalc: progress.viewportNeedsRecalc,
            fromIndexForVisibility: progress.visibilityWasCorrected ? nil : progress.fromIndexForVisibility,
            visibilityWasCorrected: progress.visibilityWasCorrected
        )
    }

    private func removeTileByIdx(
        columnIndex: Int,
        tileIndex: Int,
        context: NiriInteractionContext,
        state: inout ViewportState,
        batch: RemovalBatch
    ) -> TileRemovalStep {
        let cols = columns(in: context.workspaceId)
        guard columnIndex >= 0, columnIndex < cols.count else { return TileRemovalStep() }

        let column = cols[columnIndex]
        let windows = column.windowNodes
        guard tileIndex >= 0, tileIndex < windows.count else { return TileRemovalStep() }

        if windows.count == 1 {
            return removeColumnByIdx(
                columnIndex,
                context: context,
                state: &state,
                batch: batch
            )
        }

        let node = windows[tileIndex]
        let removedToken = node.token
        let removedNodeId = node.id

        cancelInteractions(for: Set([removedNodeId]), in: context.workspaceId)

        column.adjustActiveTileIdxForRemoval(of: node)
        states[context.workspaceId]?.unindex(node)
        node.remove()

        if column.displayMode == .tabbed {
            column.clampActiveTileIdx()
            updateTabbedColumnVisibility(column: column)
        }

        if column.windowNodes.count == 1,
           let remaining = column.windowNodes.first,
           remaining.height.isAuto
        {
            remaining.height = .auto(weight: 1.0)
        }

        let fallback = fallbackSelectionInColumn(
            column,
            excluding: batch.nodeIds
        )

        return TileRemovalStep(
            removedTokens: [removedToken],
            removedNodeIds: [removedNodeId],
            fallbackSelectionId: fallback
        )
    }
}

extension NiriLayoutEngine {
    func calculateVerticalPixelsPerWeightUnit(
        column: NiriContainer,
        workspaceId: WorkspaceDescriptor.ID,
        monitorFrame: CGRect,
        gaps: LayoutGaps
    ) -> CGFloat {
        let windows = projectedWindows(in: column, workspaceId: workspaceId)
        guard !windows.isEmpty else { return 0 }

        let totalWeight = windows.reduce(CGFloat(0)) { $0 + $1.size }
        guard totalWeight > 0 else { return 0 }

        let totalGaps = CGFloat(windows.count + 1) * gaps.vertical
        let usableHeight = monitorFrame.height - totalGaps

        return usableHeight / totalWeight
    }

    @discardableResult
    func toggleFullscreen(
        _ window: NiriWindow,
        context: borrowing NiriInteractionContext,
        state: inout ViewportState
    ) -> Bool {
        assertSanctionedMutation()
        if window.sizingMode != .fullscreen {
            if window.sizingMode == .normal {
                window.savedHeight = window.height
                state.fullscreenViewportRestore = NiriFullscreenViewportRestore(
                    token: window.token, offset: state.viewOffset, geometry: context.sizingGeometry
                )
                window.stopMoveAnimations()
            }
            setSizingMode(.fullscreen, for: window)
            return false
        }

        if let savedHeight = window.savedHeight {
            window.height = savedHeight
            window.savedHeight = nil
        }

        let restore = state.fullscreenViewportRestore
        state.fullscreenViewportRestore = nil
        let restoredViewport: Bool
        if let restore, restore.token == window.token, restore.geometry == context.sizingGeometry {
            state.animateViewOffsetRestore(restore.offset, motion: context.motion)
            restoredViewport = true
        } else {
            restoredViewport = false
        }
        setSizingMode(.normal, for: window)
        return restoredViewport
    }

    func setSizingMode(_ mode: SizingMode, for window: NiriWindow) {
        let previous = window.sizingMode
        window.sizingMode = mode
        if let onFullscreenChange, (previous == .fullscreen) != (mode == .fullscreen) {
            onFullscreenChange(window.token, previous == .fullscreen)
        }
    }

    func toggleWindowPrimarySpan(
        _ window: NiriWindow,
        forwards: Bool,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard let column = findColumn(containing: window, in: context.workspaceId) else { return }
        toggleContainerPrimarySpan(
            column,
            forwards: forwards,
            context: context,
            state: &state
        )
    }

    func setWindowPrimarySpan(
        _ window: NiriWindow,
        change: NiriSizeChange,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        assertSanctionedMutation()
        guard let column = findColumn(containing: window, in: context.workspaceId) else { return }
        setContainerPrimarySpan(
            column,
            change: change,
            context: context,
            state: &state
        )
    }

    func availableWindowWidth(
        in column: NiriContainer,
        projectedWindowCount: Int,
        workingFrame: CGRect
    ) -> CGFloat {
        let contentInset = column.isTabbed && projectedWindowCount > 1
            ? tabContentInset(for: column)
            : 0
        return max(1, workingFrame.width - contentInset)
    }

    private func setVerticalWindowWidth(
        _ window: NiriWindow,
        change: NiriSizeChange,
        in column: NiriContainer,
        projectedWindows: [NiriWindow],
        geometry: NiriSizingGeometry
    ) {
        if window.windowWidth.isAuto {
            NiriWindow.normalizeWidthWeights(in: projectedWindows)
        }

        let currentWindowPixels = window.currentWidthForSizing()
        let availableWidth = availableWindowWidth(
            in: column,
            projectedWindowCount: projectedWindows.count,
            workingFrame: geometry.workingFrame
        )
        let windowWidth = change.secondaryPixels(
            currentPixels: currentWindowPixels,
            availableSpan: availableWidth,
            gaps: geometry.gaps
        )

        column.applyWindowWidth(
            window,
            projectedWindows: projectedWindows,
            pixels: windowWidth,
            availableSpan: availableWidth,
            gaps: geometry.gaps
        )
    }

    func setWindowSecondarySpan(
        _ window: NiriWindow,
        change: NiriSizeChange,
        in workspaceId: WorkspaceDescriptor.ID,
        geometry: NiriSizingGeometry
    ) {
        assertSanctionedMutation()
        guard !isExcludedFromProjection(window.token, in: workspaceId),
              let column = findColumn(containing: window, in: workspaceId)
        else {
            return
        }
        let projectedWindows = projectedWindows(in: column, workspaceId: workspaceId)
        cancelInteractiveResize(for: column, in: workspaceId)
        if geometry.orientation == .vertical {
            setVerticalWindowWidth(
                window,
                change: change,
                in: column,
                projectedWindows: projectedWindows,
                geometry: geometry
            )
            return
        }

        if window.height.isAuto {
            NiriWindow.normalizeHeightWeights(in: projectedWindows)
        }

        let currentWindowPixels = window.currentHeightForSizing()
        let windowHeight = change.secondaryPixels(
            currentPixels: currentWindowPixels,
            availableSpan: geometry.workingFrame.height,
            gaps: geometry.gaps
        )

        column.applyWindowHeight(
            window,
            projectedWindows: projectedWindows,
            pixels: windowHeight,
            availableSpan: geometry.workingFrame.height,
            gaps: geometry.gaps
        )
    }

    func resetWindowSecondarySpan(
        _ window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        orientation: Monitor.Orientation
    ) {
        assertSanctionedMutation()
        guard !isExcludedFromProjection(window.token, in: workspaceId),
              let column = findColumn(containing: window, in: workspaceId)
        else {
            return
        }
        let projectedWindows = projectedWindows(in: column, workspaceId: workspaceId)
        cancelInteractiveResize(for: column, in: workspaceId)
        if orientation == .vertical {
            if column.isTabbed {
                for tile in projectedWindows {
                    tile.windowWidth = .auto(weight: 1)
                }
            } else {
                window.windowWidth = .auto(weight: 1)
            }
            return
        }

        if column.isTabbed {
            for tile in projectedWindows {
                tile.height = .auto(weight: 1)
                tile.savedHeight = nil
            }
        } else {
            window.height = .auto(weight: 1)
            window.savedHeight = nil
        }
    }

    func toggleWindowSecondarySpan(
        _ window: NiriWindow,
        forwards: Bool,
        in workspaceId: WorkspaceDescriptor.ID,
        geometry: NiriSizingGeometry
    ) {
        assertSanctionedMutation()
        guard !presetWindowSecondarySpans.isEmpty else { return }
        guard !isExcludedFromProjection(window.token, in: workspaceId),
              let column = findColumn(containing: window, in: workspaceId)
        else {
            return
        }
        let projectedWindows = projectedWindows(in: column, workspaceId: workspaceId)
        cancelInteractiveResize(for: column, in: workspaceId)
        if geometry.orientation == .vertical {
            let availableWidth = availableWindowWidth(
                in: column,
                projectedWindowCount: projectedWindows.count,
                workingFrame: geometry.workingFrame
            )
            if window.windowWidth.isAuto {
                NiriWindow.normalizeWidthWeights(in: projectedWindows)
            }

            let nextIndex = window.nextSecondaryPresetIndex(
                forwards: forwards,
                presets: presetWindowSecondarySpans,
                availableSpan: availableWidth,
                gaps: geometry.gaps,
                orientation: geometry.orientation
            )

            window.windowWidth = .preset(nextIndex)
            if window.sizingMode == .maximized {
                window.sizingMode = .normal
            }
            return
        }

        if window.height.isAuto {
            NiriWindow.normalizeHeightWeights(in: projectedWindows)
        }

        let nextIdx = window.nextSecondaryPresetIndex(
            forwards: forwards,
            presets: presetWindowSecondarySpans,
            availableSpan: geometry.workingFrame.height,
            gaps: geometry.gaps,
            orientation: geometry.orientation
        )

        window.height = .preset(nextIdx)
        window.savedHeight = nil
        if window.sizingMode == .maximized {
            window.sizingMode = .normal
        }
    }
}

struct NiriInitialPlacement {
    let workspaceId: WorkspaceDescriptor.ID
    let action: ConfigPlacementPolicy.NiriPolicy?
    let anchor: WindowToken?
}

struct NiriInsertionTarget {
    let workspaceId: WorkspaceDescriptor.ID
    let selectedNodeId: NodeId?
    let focusedToken: WindowToken?
}

extension NiriLayoutEngine {
    func noteInitialPlacement(_ placement: NiriInitialPlacement, for token: WindowToken) {
        initialPlacements[token] = placement
    }

    func hasInitialPlacement(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard !initialPlacements.isEmpty else { return false }
        for placement in initialPlacements.values where placement.workspaceId == workspaceId { return true }
        return false
    }

    func discardInitialPlacement(for token: WindowToken, keeping workspaceId: WorkspaceDescriptor.ID? = nil) {
        if !initialPlacements.isEmpty, let placement = initialPlacements[token], placement.workspaceId != workspaceId {
            initialPlacements.removeValue(forKey: token)
        }
    }

    func syncWindowsWithInitialPlacement(
        _ tokens: [WindowToken],
        target: NiriInsertionTarget,
        unpositionedPlacements: [WindowToken: PersistedNiriPlacement]?,
        allowsInitialPlacement: Bool,
        sizing: (WindowToken) -> NiriContainerSizingState?
    ) {
        assertSanctionedMutation()
        let workspaceId = target.workspaceId
        let state = ensureState(for: workspaceId)
        _ = removeAbsentWindows(tokens, from: state, in: workspaceId)

        if allowsInitialPlacement, let unpositionedPlacements {
            for token in tokens where state.nodesByToken[token] == nil {
                guard let restore = unpositionedPlacements[token] else { continue }
                _ = addSyncedWindow(
                    token, target: target, sizing: sizing(token), restore: restore
                )
            }
        }

        for token in tokens {
            let placement = initialPlacements.removeValue(forKey: token)
            guard state.nodesByToken[token] == nil else { continue }
            var tabbed = false
            if allowsInitialPlacement, let placement, placement.workspaceId == workspaceId,
               !isExcludedFromProjection(token, in: workspaceId)
            {
                let columnCount = state.nodesByToken.isEmpty ? 0 : state.root.children.count
                switch placement.action?.action(columnCount: columnCount) ?? .default {
                case .default: break
                case let .ownColumn(isTabbed): tabbed = isTabbed
                case .focusedTab:
                    if insertInitialTab(for: token, after: placement.anchor, in: workspaceId, state: state) {
                        _ = takeOpeningWindow(token)
                        continue
                    }
                }
            }

            let window = addSyncedWindow(
                token, target: target, sizing: sizing(token), restore: unpositionedPlacements?[token]
            )
            if tabbed, let column = window.parent as? NiriContainer {
                column.displayMode = .tabbed
                updateTabbedColumnVisibility(column: column)
            }
        }
    }

    private func insertInitialTab(
        for token: WindowToken,
        after anchor: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        state: NiriWorkspaceState
    ) -> Bool {
        guard let anchor, let window = state.nodesByToken[anchor], !window.isFullscreen,
              !isExcludedFromProjection(anchor, in: workspaceId),
              let column = window.parent as? NiriContainer, column.parent === state.root
        else { return false }

        let tab = NiriWindow(token: token)
        column.appendChild(tab)
        state.index(tab)
        column.displayMode = .tabbed
        column.setActiveTileIdx(column.children.count - 1)
        updateTabbedColumnVisibility(column: column)
        return true
    }
}

extension NiriLayoutEngine {
    func noteOpeningWindow(_ token: WindowToken) {
        openingWindows.insert(token)
    }

    func takeOpeningWindow(_ token: WindowToken) -> Bool {
        openingWindows.remove(token) != nil
    }

    func keepsEnteringWindowWidth(
        opening: Bool,
        hasRuleWidth: @autoclosure () -> Bool,
        keepsExistingWidth: Bool,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard opening else { return keepsExistingWidth }
        return effectiveSettings(in: workspaceId).opensNewWindowsAtAppWidth && !hasRuleWidth()
    }

    func keptContainerSizingState(
        primarySpan: CGFloat,
        in workspaceId: WorkspaceDescriptor.ID,
        workingSpan: CGFloat,
        gaps: CGFloat,
        orientation: Monitor.Orientation
    ) -> NiriContainerSizingState? {
        guard primarySpan.isFinite, primarySpan >= 1 else { return nil }
        let kept = ProportionalSize.fixed(min(primarySpan, workingSpan - gaps * 2))
        let fallback = ProportionalSize.proportion(resolvedContainerResetPrimarySpan(in: workspaceId).proportion)
        return NiriContainerSizingState(
            width: orientation == .horizontal ? kept : fallback,
            presetWidthIndex: nil,
            isFullWidth: false,
            savedWidth: nil,
            hasManualSingleWindowWidthOverride: false,
            height: orientation == .vertical ? kept : fallback,
            isFullHeight: false,
            savedHeight: nil,
            hasManualSingleWindowHeightOverride: false
        )
    }
}
