// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension NiriLayoutHandler {
    struct SnapshotOptions {
        let viewportState: ViewportState?
        let useScrollAnimationPath: Bool
        let removalSeed: NiriWindowRemovalSeed?
        let isActiveWorkspace: Bool
    }

    func layoutWithNiriEngine(
        activeWorkspaces: Set<WorkspaceDescriptor.ID>,
        useScrollAnimationPath: Bool = false,
        removalSeeds: [WorkspaceDescriptor.ID: NiriWindowRemovalSeed] = [:]
    ) -> [WorkspaceLayoutPlan] {
        guard let controller, let engine = controller.niriEngine else { return [] }
        var plans: [WorkspaceLayoutPlan] = []
        let workspaceIds = activeWorkspaces.sorted(by: { $0.uuidString < $1.uuidString })
        for wsId in workspaceIds {
            guard controller.workspaceManager.descriptor(for: wsId) != nil,
                  let monitor = controller.workspaceManager.monitor(for: wsId)
            else { continue }

            let isActiveWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == wsId

            guard let snapshot = makeWorkspaceSnapshot(
                workspaceId: wsId,
                monitor: monitor,
                options: SnapshotOptions(
                    viewportState: nil,
                    useScrollAnimationPath: useScrollAnimationPath,
                    removalSeed: removalSeeds[wsId],
                    isActiveWorkspace: isActiveWorkspace
                )
            ) else { continue }

            plans.append(
                buildRelayoutPlan(
                    snapshot: snapshot,
                    engine: engine,
                    monitor: monitor
                )
            )
        }

        return plans
    }

    func makeWorkspaceSnapshot(
        workspaceId wsId: WorkspaceDescriptor.ID,
        monitor: Monitor,
        options: SnapshotOptions
    ) -> NiriWorkspaceSnapshot? {
        guard let controller else { return nil }
        let viewportState = options.viewportState
        let useScrollAnimationPath = options.useScrollAnimationPath
        let removalSeed = options.removalSeed
        let isActiveWorkspace = options.isActiveWorkspace

        let isRelayoutSnapshot = viewportState == nil
        let orientation = controller.settings.monitors.effectiveOrientation(for: monitor)
        guard let refreshInput = controller.layoutRefreshController.buildRefreshInput(
            workspaceId: wsId,
            monitor: monitor,
            resolveConstraints: isRelayoutSnapshot,
            orientation: orientation,
            isActiveWorkspace: isActiveWorkspace
        ) else {
            return nil
        }

        let effectiveViewportState = viewportState ?? controller.workspaceManager.niriViewportState(for: wsId)
        let gap = controller.innerGap(for: monitor, scale: refreshInput.monitor.scale)

        return NiriWorkspaceSnapshot(
            workspaceId: wsId, monitor: refreshInput.monitor,
            windows: refreshInput.windows,
            excludedTokens: refreshInput.excludedTokens,
            plannedSeq: refreshInput.plannedSeq,
            viewportState: effectiveViewportState,
            preferredFocusToken: isRelayoutSnapshot
                ? controller.workspaceManager.preferredFocusToken(in: wsId) : nil,
            hasCompletedInitialRefresh: controller.layoutRefreshController.layoutState.hasCompletedInitialRefresh,
            useScrollAnimationPath: useScrollAnimationPath,
            removalSeed: removalSeed,
            gap: gap,
            niriWorkingFrame: controller.niriWorkingFrame(
                refreshInput.monitor.workingFrame, gap: gap
            ),
            fullscreenLayoutFrame: controller.niriFullscreenLayoutFrame(
                refreshInput.monitor.fullscreenLayoutFrame,
                workingFrame: refreshInput.monitor.workingFrame,
                monitor: monitor,
                gap: gap
            ),
            displayRefreshRate: controller.layoutRefreshController.layoutState
                .refreshRateByDisplay[monitor.displayId] ?? 60.0,
            isActiveWorkspace: refreshInput.isActiveWorkspace,
            quietArrivalTokens: isRelayoutSnapshot
                ? controller.workspaceManager.quietArrivalTokens.intersection(refreshInput.windows.map(\.token))
                : []
        )
    }

    func buildOnDemandLayoutPlan(
        snapshot: NiriWorkspaceSnapshot,
        engine: NiriLayoutEngine,
        monitor: Monitor,
        animationTime: TimeInterval?,
        settlesAnimation: Bool,
        edgeTuck: NiriEdgeTuck? = nil,
        isInteractiveMove: Bool = false
    ) -> WorkspaceLayoutPlan {
        let sampledAnimationTime = settlesAnimation ? nil : animationTime
        let isSettled = settlesAnimation || (animationTime == nil && onDemandIsIdle(snapshot, engine: engine))
        let (frames, hiddenHandles) = calculateOnDemandFrames(
            snapshot: snapshot, engine: engine, monitor: monitor,
            sampledAnimationTime: sampledAnimationTime, isSettled: isSettled,
            edgeTuck: edgeTuck ?? onDemandTuck(snapshot: snapshot, engine: engine, time: sampledAnimationTime),
            recordsPresentationGeometry: true
        )

        let controller = controller
        var diff = layoutDiff(
            windows: snapshot.windows, frames: frames, hiddenHandles: hiddenHandles,
            context: NiriLayoutDiffContext(
                engine: engine,
                workspaceId: snapshot.workspaceId,
                canRestoreHiddenWorkspaceWindows: snapshot.isActiveWorkspace,
                reassertHidden: (animationTime == nil || settlesAnimation) && !isInteractiveMove,
                excludedTokens: snapshot.excludedTokens,
                pendingParkWindowIds: controller?.axManager.pendingParks(includingMoved: animationTime == nil) ?? [],
                settledContext: isSettled ? (snapshot.monitor, snapshot.viewportState) : nil
            )
        )
        diff.edgeHiddenFrames = edgeHiddenFrames(engine: engine, snapshot: snapshot)
        let isInteractiveResize = animationTime == nil && engine.interactiveResize?.workspaceId == snapshot.workspaceId
        enforceOnDemandFrameSizes(&diff, animated: sampledAnimationTime != nil || isInteractiveResize)
        if animationTime != nil {
            diff.tabRailGeometryCommands = niriTabRailGeometryCommands(
                engine: engine, workspaceId: snapshot.workspaceId, monitor: snapshot.monitor,
                mode: controller?.settings.tabRailModeUntracked ?? .reserved
            )
        }

        return WorkspaceLayoutPlan(
            workspaceId: snapshot.workspaceId,
            monitor: snapshot.monitor,
            sessionPatch: WorkspaceSessionPatch(
                workspaceId: snapshot.workspaceId, viewportState: nil, plannedSeq: snapshot.plannedSeq
            ),
            diff: diff,
            isAnimationTick: sampledAnimationTime != nil,
            isInteractiveResize: isInteractiveResize,
            isInteractiveMove: isInteractiveMove,
            isActiveWorkspace: snapshot.isActiveWorkspace
        )
    }

    private func buildRelayoutPlan(
        snapshot: NiriWorkspaceSnapshot,
        engine: NiriLayoutEngine,
        monitor: Monitor
    ) -> WorkspaceLayoutPlan {
        let motion = controller?.motionPolicy.snapshot() ?? .enabled
        var state = snapshot.viewportState
        let pass = makeLayoutPass(snapshot: snapshot, engine: engine, monitor: monitor, motion: motion)
        let currentSelection = state.selectedNodeId
        pass.engine.setProjectionExclusions(snapshot.excludedTokens, in: pass.wsId)
        let previousExclusions = laidOutExclusions.updateValue(snapshot.excludedTokens, forKey: pass.wsId)
        slideAroundExclusionChanges(from: previousExclusions, pass: pass, state: &state, snapshot: snapshot)

        let removal = processWindowRemovals(
            pass: pass,
            state: &state,
            currentSelection: currentSelection,
            removalSeed: snapshot.removalSeed
        )

        let viewOriginBeforeInsertion = currentViewOrigin(pass: pass, state: state)
        let centredRecheckColumnId = pass.engine.hasWidthPresetRechecks && pass.engine.widthPresetRecheckWorkspaces
            .contains(pass.wsId)
            ? pass.engine.selectedColumnAwaitingCentredWidthRecheck(context: pass.interactionContext, state: state)
            : nil

        restoreInitialNiriPlacementsIfNeeded(pass: pass, ignoring: snapshot.quietArrivalTokens)

        let insertion = syncAndInsert(
            pass: pass,
            state: &state,
            removal: removal,
            snapshot: snapshot,
            viewOriginBeforeInsertion: viewOriginBeforeInsertion
        )

        let selection = resolveSelection(pass: pass, state: &state, removal: removal, snapshot: snapshot)

        let arrival = handleNewWindowArrival(
            pass: pass,
            state: &state,
            insertion: insertion,
            existingHandleIds: removal.existingHandleIds,
            snapshot: snapshot
        )

        let projection = prepareRelayoutProjection(pass: pass, state: &state)
        if let centredRecheckColumnId {
            pass.engine.centreColumnAfterWidthRecheck(
                centredRecheckColumnId,
                context: pass.interactionContext,
                state: &state
            )
        }

        var plan = computeLayoutPlan(
            pass: pass, state: state, selection: selection, arrival: arrival, snapshot: snapshot,
            firstProjection: consume projection
        )
        plan.niriRestorePlacements = pass.engine.persistedPlacements(in: pass.wsId)
        plan.quietArrivalTokens = snapshot.quietArrivalTokens

        return plan
    }

    private func prepareRelayoutProjection(
        pass: borrowing NiriLayoutPass, state: inout ViewportState
    ) -> [NiriProjectedColumn]? {
        guard pass.engine.shrinkToFit else { return nil }
        let columns = pass.engine.projectedColumns(in: pass.wsId)
        pass.engine.autoFitIfRequested(context: pass.interactionContext, projection: columns.span, state: &state)
        return columns
    }

    private func restoreInitialNiriPlacementsIfNeeded(
        pass: NiriLayoutPass,
        ignoring quietArrivalTokens: Set<WindowToken>
    ) {
        guard let controller else { return }

        var placements: [WindowToken: PersistedNiriPlacement] = [:]
        placements.reserveCapacity(pass.windowTokens.count)

        for token in pass.windowTokens where !quietArrivalTokens.contains(token) {
            if let placement = controller.workspaceManager.restoreIntent(for: token)?.niriPlacement {
                placements[token] = placement
            }
        }

        pass.engine.restoreInitialPlacements(placements, matching: pass.windowTokens, in: pass.wsId)
    }

    private func processWindowRemovals(
        pass: NiriLayoutPass,
        state: inout ViewportState,
        currentSelection: NodeId?,
        removalSeed: NiriWindowRemovalSeed?
    ) -> RemovalContext {
        let removedNodeIds = removalSeed?.removedNodeIds ?? []
        let externallyRemovedColumn = removalSeed?.removedColumn == true
        let existingHandleIds = pass.engine.root(for: pass.wsId)?.windowIdSet ?? []
        let removedHandleIds = existingHandleIds.subtracting(Set(pass.windowTokens))
        let wasEmptyBeforeSync = pass.engine.columns(in: pass.wsId).isEmpty

        let removalResult = pass.engine.removeWindows(
            removedHandleIds,
            context: pass.interactionContext,
            state: &state,
            selectedNodeId: currentSelection,
            removedNodeIds: removedNodeIds
        )

        return RemovalContext(
            existingHandleIds: existingHandleIds,
            wasEmptyBeforeSync: wasEmptyBeforeSync,
            removalResult: removalResult,
            externallyRemovedColumn: externallyRemovedColumn
        )
    }

    private func syncAndInsert(
        pass: NiriLayoutPass,
        state: inout ViewportState,
        removal: RemovalContext,
        snapshot: NiriWorkspaceSnapshot,
        viewOriginBeforeInsertion: CGFloat?
    ) -> InsertionContext {
        syncWindowsAndInstallConstraints(
            pass: pass,
            selectedNodeId: state.selectedNodeId,
            preferredFocusToken: snapshot.preferredFocusToken
        )
        let newTokens = pass.windowTokens.filter { !removal.existingHandleIds.contains($0) }
        let visibleNewTokens = newTokens.filter {
            !pass.engine.isExcludedFromProjection($0, in: pass.wsId)
        }
        var tabLocalTokens = Set<WindowToken>()

        let columns = pass.engine.columns(in: pass.wsId)
        resolvePrimaryContainerSpansIfNeeded(pass: pass)

        if !removal.wasEmptyBeforeSync, !visibleNewTokens.isEmpty {
            let preexistingSurvivingTokens = Set(pass.windowTokens).intersection(removal.existingHandleIds)
            let newColumnData = insertedColumns(
                in: columns, newTokens: Set(visibleNewTokens), survivingTokens: preexistingSurvivingTokens,
                tabLocalTokens: &tabLocalTokens
            )

            let originalActiveIdx = state.activeColumnIndex
            let insertedBeforeActive = newColumnData.filter { $0.colIdx <= originalActiveIdx }
            if !insertedBeforeActive.isEmpty, !removal.removedColumn {
                let totalInsertedSpan = insertedBeforeActive.reduce(CGFloat(0)) { total, data in
                    let isQuiet = data.col.windowNodes.allSatisfy { snapshot.quietArrivalTokens.contains($0.token) }
                    return isQuiet ? total : total + data.col[keyPath: pass.primarySpanKeyPath] + pass.gap
                }
                state.rebaseOffset(by: -totalInsertedSpan)
                state.activeColumnIndex = originalActiveIdx + insertedBeforeActive.count
            }

            let sortedNewColumns = newColumnData.sorted { $0.colIdx < $1.colIdx }
            for addedData in sortedNewColumns {
                pass.engine.animateColumnsForAddition(
                    columnIndex: addedData.colIdx,
                    context: pass.interactionContext,
                    state: state
                )
            }
        }
        pass.engine.glideIntoStrip(visibleNewTokens, context: pass.interactionContext, state: state)

        return InsertionContext(
            newTokens: visibleNewTokens,
            tabLocalTokens: tabLocalTokens,
            viewOriginBeforeInsertion: viewOriginBeforeInsertion
        )
    }

    private func makeLayoutPass(
        snapshot: NiriWorkspaceSnapshot,
        engine: NiriLayoutEngine,
        monitor: Monitor,
        motion: MotionSnapshot
    ) -> NiriLayoutPass {
        return NiriLayoutPass(
            motion: motion,
            wsId: snapshot.workspaceId,
            engine: engine,
            monitor: monitor,
            orientation: snapshot.monitor.orientation,
            insetFrame: snapshot.niriWorkingFrame,
            gap: snapshot.gap,
            windows: snapshot.windows,
            windowTokens: snapshot.windows.map(\.token)
        )
    }

    func settledFrames(in workspaceId: WorkspaceDescriptor.ID, visibleOnly: Bool = false) -> [WindowToken: CGRect]? {
        guard let controller,
              let engine = controller.niriEngine,
              let monitor = controller.workspaceManager.monitor(for: workspaceId),
              let snapshot = makeWorkspaceSnapshot(
                  workspaceId: workspaceId,
                  monitor: monitor,
                  options: SnapshotOptions(
                      viewportState: controller.workspaceManager.niriViewportState(for: workspaceId),
                      useScrollAnimationPath: false,
                      removalSeed: nil,
                      isActiveWorkspace: controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id
                          == workspaceId
                  )
              )
        else {
            return nil
        }
        let result = calculateOnDemandFrames(
            snapshot: snapshot,
            engine: engine,
            monitor: monitor,
            sampledAnimationTime: nil,
            isSettled: true
        )
        return visibleOnly ? result.frames.filter { result.hiddenHandles[$0.key] == nil } : result.frames
    }

    private func calculateOnDemandFrames(
        snapshot: NiriWorkspaceSnapshot,
        engine: NiriLayoutEngine,
        monitor: Monitor,
        sampledAnimationTime: TimeInterval?,
        isSettled: Bool,
        edgeTuck: NiriEdgeTuck = .settledOnly,
        recordsPresentationGeometry: Bool = false
    ) -> (frames: [WindowToken: CGRect], hiddenHandles: [WindowToken: HideSide]) {
        let gaps = LayoutGaps(
            horizontal: snapshot.gap,
            vertical: snapshot.gap
        )

        let area = WorkingAreaContext(
            workingFrame: snapshot.niriWorkingFrame,
            singleWindowFrame: snapshot.monitor.workingFrame,
            fullscreenLayoutFrame: snapshot.fullscreenLayoutFrame,
            viewFrame: snapshot.monitor.frame,
            scale: snapshot.monitor.scale
        )

        let offsets = controller?.workspaceManager.animationDriver.renderOffsets(
            in: snapshot.workspaceId,
            semanticOffset: snapshot.viewportState.viewOffset,
            at: sampledAnimationTime ?? CACurrentMediaTime()
        )

        return engine.calculateCombinedLayoutUsingPools(
            in: snapshot.workspaceId,
            monitor: monitor,
            gaps: gaps,
            state: snapshot.viewportState,
            workingArea: area,
            animationTime: sampledAnimationTime,
            viewOffsetOverride: offsets?.liveOffset,
            settledVisibilityOffset: offsets?.settledVisibilityOffset,
            isSettled: isSettled, edgeTuck: edgeTuck,
            excludedTokens: snapshot.excludedTokens,
            recordsPresentationGeometry: recordsPresentationGeometry
        )
    }

    private func enforceOnDemandFrameSizes(_ diff: inout WorkspaceLayoutDiff, animated: Bool) {
        if let axManager = controller?.axManager {
            for index in diff.frameChanges.indices {
                diff.frameChanges[index] = !animated
                    ? axManager.enforcedSizeFrameChange(diff.frameChanges[index])
                    : axManager.animationFrameChange(diff.frameChanges[index])
            }
        }
    }

    private func insertedColumns(
        in columns: [NiriContainer],
        newTokens: Set<WindowToken>,
        survivingTokens: Set<WindowToken>,
        tabLocalTokens: inout Set<WindowToken>
    ) -> [(col: NiriContainer, colIdx: Int)] {
        var newColumnData: [(col: NiriContainer, colIdx: Int)] = []

        for (colIdx, col) in columns.enumerated() {
            var columnNewTokens: [WindowToken] = []
            var hasPreexistingToken = false
            for window in col.windowNodes {
                if newTokens.contains(window.token) {
                    columnNewTokens.append(window.token)
                }
                if survivingTokens.contains(window.token) {
                    hasPreexistingToken = true
                }
            }
            guard !columnNewTokens.isEmpty else { continue }

            if hasPreexistingToken {
                if col.displayMode == .tabbed {
                    tabLocalTokens.formUnion(columnNewTokens)
                }
            } else {
                newColumnData.append((col, colIdx))
            }
        }

        return newColumnData
    }
}

extension NiriLayoutHandler {
    func focusNeighbor(direction: Direction) -> Bool {
        guard let controller else { return false }
        guard let engine = controller.niriEngine else { return false }
        guard let wsId = controller.activeWorkspace()?.id else { return false }

        var state = controller.workspaceManager.niriViewportState(for: wsId)
        guard let currentId = state.selectedNodeId,
              let currentNode = engine.findNode(by: currentId, in: wsId)
        else {
            return recoverNeighborSelection(in: wsId, engine: engine, controller: controller, state: &state)
        }

        guard let monitor = controller.workspaceManager.monitor(for: wsId) else { return false }
        let geometry = controller.niriInteractionGeometry(for: monitor)
        let orientation = resolvedOrientation(
            for: wsId,
            monitor: monitor,
            engine: engine
        )
        let options = NodeActivationOptions(
            activateWindow: false,
            ensureVisible: false,
            layoutRefresh: false,
            axFocus: false
        )

        let target = controller.workspaceManager.withEngineMutationScope { () -> (node: NiriNode, suppressed: Bool)? in
            let context = NiriInteractionContext(
                workspaceId: wsId,
                motion: controller.motionPolicy.snapshot(),
                workingFrame: geometry.workingFrame,
                gaps: geometry.innerGap,
                orientation: orientation
            )
            return prepareNeighborSelection(
                currentNode, direction: direction, context: context, state: &state, options: options
            )
        }
        guard let target else { return false }
        if target.suppressed {
            requestLayoutCommandRelayout(in: wsId)
            return false
        }
        completeNeighborFocus(
            target.node,
            workspaceId: wsId,
            state: &state,
            options: options,
            isPrimaryNavigation: direction.primaryStep(for: orientation) != nil
        )
        return true
    }

    private func recoverNeighborSelection(
        in wsId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController,
        state: inout ViewportState
    ) -> Bool {
        var recovered = false
        if let lastFocused = controller.workspaceManager.lastFocusedToken(in: wsId),
           !controller.isManagedWindowSuppressedByMacOS(lastFocused),
           let lastNode = engine.findNode(for: lastFocused, in: wsId)
        {
            activateNode(
                lastNode, in: wsId, state: &state,
                options: .init(
                    activateWindow: false,
                    ensureVisible: false,
                    layoutRefresh: false,
                    startAnimation: false
                )
            )
            recovered = true
        } else if let firstEntry = controller.workspaceManager.tiledEntries(in: wsId).first(where: {
                      !controller.isManagedWindowSuppressedByMacOS($0.token)
                  }),
                  let firstNode = engine.findNode(for: firstEntry.token, in: wsId)
        {
            activateNode(
                firstNode, in: wsId, state: &state,
                options: .init(
                    activateWindow: false,
                    ensureVisible: false,
                    layoutRefresh: false,
                    startAnimation: false
                )
            )
            recovered = true
        }
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: wsId,
                viewportState: state,
                rememberedFocusToken: nil,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
        return recovered
    }

    private func completeNeighborFocus(
        _ newNode: NiriNode,
        workspaceId wsId: WorkspaceDescriptor.ID,
        state: inout ViewportState,
        options: NodeActivationOptions,
        isPrimaryNavigation: Bool
    ) {
        guard let controller else { return }
        if isPrimaryNavigation, case let .spring(config) = state.offsetTransition.kind {
            state.offsetTransition.kind = .navigationSpring(config)
        }
        completeNodeActivation(newNode, in: wsId, state: state, options: options)
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: wsId,
                viewportState: state,
                rememberedFocusToken: nil,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
        focusSelectedWindowAndRequestRelayout(
            in: wsId,
            raisesWindow: !isPrimaryNavigation,
            defersRetryRaise: isPrimaryNavigation,
            queuesCoveredFocus: isPrimaryNavigation
        )
    }

    private func prepareNeighborSelection(
        _ currentNode: NiriNode,
        direction: Direction,
        context: NiriInteractionContext,
        state: inout ViewportState,
        options: NodeActivationOptions
    ) -> (node: NiriNode, suppressed: Bool)? {
        guard let controller, let engine = controller.niriEngine else { return nil }
        let wsId = context.workspaceId
        guard let node = engine.focusTarget(
            direction: direction,
            currentSelection: currentNode,
            context: context,
            state: &state
        ) else { return nil }
        let targetIsSuppressed = (node as? NiriWindow).map {
            controller.isManagedWindowSuppressedByMacOS($0.token)
        } ?? false
        if !targetIsSuppressed {
            prepareNodeActivation(node, in: wsId, state: &state, options: options)
        }
        return (node, targetIsSuppressed)
    }
}

extension NiriLayoutHandler {
    func activateNode(
        _ node: NiriNode,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState,
        options: NodeActivationOptions = NodeActivationOptions()
    ) {
        guard let controller, controller.niriEngine != nil else { return }
        controller.workspaceManager.withEngineMutationScope {
            prepareNodeActivation(node, in: workspaceId, state: &state, options: options)
        }
        completeNodeActivation(node, in: workspaceId, state: state, options: options)
    }

    func prepareNodeActivation(
        _ node: NiriNode,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState,
        options: NodeActivationOptions
    ) {
        guard let controller, let engine = controller.niriEngine else { return }

        state.selectedNodeId = node.id
        state.clickFocusedNodeId = options.clickFocusWithoutScrolling ? node.id : nil
        let usesSingleWindowFit = engine.singleWindowLayoutContext(in: workspaceId) != nil
        if usesSingleWindowFit,
           engine.effectiveSettings(in: workspaceId).edgeOverscroll == .disabled
           || (options.ensureVisible && !options.preserveViewportAnchor)
        {
            if state.activeColumnIndex != 0 || state.viewOffset != 0
                || state.activatePrevColumnOnRemoval != nil || state.fullscreenViewportRestore != nil
            {
                resetViewportForSingleWindowFit(state: &state)
            }
        } else if !options.ensureVisible, !options.preserveViewportAnchor {
            rebaseViewportAnchor(to: node, in: workspaceId, state: &state)
        }

        if options.activateWindow {
            engine.activateWindow(node.id, in: workspaceId)
        }

        if !usesSingleWindowFit,
           options.ensureVisible,
           let monitor = controller.workspaceManager.monitor(for: workspaceId)
        {
            let geometry = controller.niriInteractionGeometry(for: monitor)
            engine.ensureSelectionVisible(
                node: node,
                context: .init(
                    workspaceId: workspaceId,
                    motion: controller.motionPolicy.snapshot(),
                    workingFrame: geometry.workingFrame,
                    gaps: geometry.innerGap,
                    orientation: resolvedOrientation(
                        for: workspaceId,
                        monitor: monitor,
                        engine: engine
                    )
                ),
                state: &state
            )
        }

        if options.updateTimestamp, let windowNode = node as? NiriWindow {
            engine.updateFocusTimestamp(for: windowNode.id, in: workspaceId)
        }
    }

    func completeNodeActivation(
        _ node: NiriNode,
        in workspaceId: WorkspaceDescriptor.ID,
        state: ViewportState,
        options: NodeActivationOptions
    ) {
        guard let controller else { return }

        let focusedToken = (node as? NiriWindow)?.token
        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: node.id,
            focusedToken: focusedToken,
            in: workspaceId,
            onMonitor: controller.workspaceManager.monitorId(for: workspaceId)
        )

        if options.layoutRefresh {
            let focusToken = options.axFocus ? (node as? NiriWindow)?.token : nil
            requestLayoutCommandRelayout(
                in: workspaceId
            ) { [weak controller] in
                if let focusToken {
                    controller?.focusWindow(focusToken, origin: options.focusOrigin)
                }
            }
            if options.startAnimation, state.hasPendingOffsetAnimation {
                controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
            }
        } else {
            if options.axFocus, let windowNode = node as? NiriWindow {
                controller.focusWindow(windowNode.token, origin: options.focusOrigin)
            }
            if options.startAnimation, state.hasPendingOffsetAnimation {
                controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
            }
        }
    }

    private func rebaseViewportAnchor(
        to node: NiriNode,
        in workspaceId: WorkspaceDescriptor.ID,
        state: inout ViewportState
    ) {
        guard let controller, let engine = controller.niriEngine else { return }
        guard let column = engine.column(of: node) else { return }
        let columns = engine.columns(in: workspaceId)
        guard let targetIndex = columns.firstIndex(where: { $0 === column }) else { return }
        let currentIndex = min(max(state.activeColumnIndex, 0), columns.count - 1)
        guard currentIndex != targetIndex else { return }

        guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else {
            state.activeColumnIndex = targetIndex
            return
        }

        let gap = controller.innerGap(for: monitor)
        let workingFrame = controller.niriWorkingFrame(for: monitor)
        let orientation = controller.settings.monitors.effectiveOrientation(for: monitor)

        switch orientation {
        case .horizontal:
            for column in columns where column.cachedWidth <= 0 {
                column.resolveAndCacheWidth(
                    workingAreaWidth: workingFrame.width,
                    gaps: gap,
                    contentInset: engine.tabContentInset(for: column)
                )
            }
            rebaseViewportAnchor(
                indices: (from: currentIndex, to: targetIndex),
                columns: columns,
                gap: gap,
                state: &state,
                sizeKeyPath: \.cachedWidth
            )
        case .vertical:
            for column in columns where column.cachedHeight <= 0 {
                column.resolveAndCacheHeight(workingAreaHeight: workingFrame.height, gaps: gap)
            }
            rebaseViewportAnchor(
                indices: (from: currentIndex, to: targetIndex),
                columns: columns,
                gap: gap,
                state: &state,
                sizeKeyPath: \.cachedHeight
            )
        }
    }

    private func rebaseViewportAnchor(
        indices: (from: Int, to: Int),
        columns: [NiriContainer],
        gap: CGFloat,
        state: inout ViewportState,
        sizeKeyPath: KeyPath<NiriContainer, CGFloat>
    ) {
        let previousPosition = state.containerPosition(
            at: indices.from,
            containers: columns,
            gap: gap,
            sizeKeyPath: sizeKeyPath
        )
        let targetPosition = state.containerPosition(
            at: indices.to,
            containers: columns,
            gap: gap,
            sizeKeyPath: sizeKeyPath
        )
        state.rebaseOffset(by: previousPosition - targetPosition)
        state.activeColumnIndex = indices.to
    }
}

extension NiriLayoutHandler {
    private enum OverflowVerdict {
        case undo(columnId: NodeId, joined: WindowToken?, asked: CGFloat, shown: CGFloat, age: TimeInterval)
        case keep(String)
    }

    func reportSizeTaken(
        pid: pid_t,
        windowId: Int,
        asked: CGRect,
        taken: CGRect,
        expectedWindow: AXWindowRef? = nil
    ) {
        guard let controller,
              let entry = controller.workspaceManager.entry(forPid: pid, windowId: windowId),
              controller.isNiriStrip(entry.workspaceId),
              let axRef = entry.axRef,
              expectedWindow.map({ sameAXWindowIdentity(axRef, $0) }) ?? true,
              entry.mode == .tiling,
              entry.layoutReason == .standard,
              entry.hiddenState == nil,
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              !controller.isSizeAnimating(entry.token, in: entry.workspaceId),
              let column = controller.niriEngine?.findNode(for: entry.token, in: entry.workspaceId)?
                  .parent as? NiriContainer,
              !column.isTabbed,
              column.windowNodes.count > 1,
              let stacking = stackingExtent(in: entry.workspaceId),
              stacking(taken) > stacking(asked) + AXRecentFrameWriteFailure.maxAcceptedSizeSnap
        else { return }
        overflowReports[entry.token] = layoutStepClock()
        scheduleOverflowCheck()
    }

    func scheduleOverflowCheck() {
        guard !overflowReports.isEmpty, !isOverflowCheckScheduled else { return }
        isOverflowCheckScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.isOverflowCheckScheduled = false
                self?.checkOverflowReports()
            }
        }
    }

    func checkOverflowReports() {
        guard let controller, let engine = controller.niriEngine, !isLayoutStepUnderway(engine: engine) else { return }
        let reports = overflowReports.sorted { $0.value < $1.value }
        overflowReports.removeAll()
        var undone: Set<WorkspaceDescriptor.ID> = []
        for (token, reportedAt) in reports {
            guard let workspaceId = controller.workspaceManager.entry(for: token)?.workspaceId,
                  !undone.contains(workspaceId)
            else { continue }
            switch overflowVerdict(for: token, reportedAt: reportedAt, in: workspaceId, engine: engine) {
            case .keep:
                break
            case .undo:
                guard stepLayoutHistory(.undo, in: workspaceId, keepingFocus: true) else {
                    continue
                }
                engine.forgetLastRedo(in: workspaceId)
                undone.insert(workspaceId)
            }
        }
    }

    private func isLayoutStepUnderway(engine: NiriLayoutEngine) -> Bool {
        guard let controller else { return false }
        return engine.liveColumnMove != nil
            || engine.liveStackDrop != nil
            || isMouseResizeUnderway(engine: engine)
            || controller.layoutRefreshController.isRefreshQueued
    }

    func isMouseResizeUnderway(engine: NiriLayoutEngine) -> Bool {
        guard let controller else { return false }
        let mouse = controller.mouseEventHandler.state
        return engine.interactiveResize != nil
            || mouse.isResizing
            || mouse.nativeResizeStart?.wasDragged == true
    }

    private func overflowVerdict(
        for token: WindowToken,
        reportedAt: TimeInterval,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine
    ) -> OverflowVerdict {
        guard isShownOnADisplay(workspaceId) else { return .keep("rule=not-shown") }
        guard let step = engine.newestLayoutStep(in: workspaceId) else { return .keep("rule=no-newest-step") }
        let age = layoutStepClock() - step.timing.recordedAt
        guard controller?.userActionCount == step.timing.userActionCountAtStart,
              reportedAt >= step.timing.startedAt
        else {
            return .keep("rule=user-acted-since")
        }
        guard let window = engine.findNode(for: token, in: workspaceId),
              let column = window.parent as? NiriContainer,
              let after = step.after.columns.first(where: { $0.id == column.id })
        else { return .keep("rule=column-changed") }
        let now = engine.layoutSnapshotColumn(column)
        guard now.windows == after.windows, now.displayMode == after.displayMode, now.hasSameHeights(as: after) else {
            return .keep("rule=column-changed")
        }
        guard let before = step.before.columns.first(where: { $0.id == column.id }) else {
            return .keep("rule=column-new")
        }
        let joined = after.windows.filter { !before.windows.contains($0) }
        let stacked = before.displayMode == .tabbed && after.displayMode == .normal
        let resized = before.windows == after.windows && !before.hasSameHeights(as: after)
        guard !joined.isEmpty || stacked || resized else { return .keep("rule=not-put-together") }
        guard let stacking = stackingExtent(in: workspaceId),
              let askedFrame = window.frame,
              let startSize = step.timing.sizesAtStart[token]
        else { return .keep("rule=not-squeezed") }
        let asked = stacking(askedFrame)
        guard asked < stacking(CGRect(origin: .zero, size: startSize)) - 1 else {
            return .keep("rule=not-squeezed")
        }
        guard let controller,
              let axRef = controller.workspaceManager.entry(for: token)?.axRef,
              let shownFrame = controller.mouseEventHandler.nativeWindowFrameProvider(axRef),
              stacking(shownFrame) > asked + AXRecentFrameWriteFailure.maxAcceptedSizeSnap
        else { return .keep("rule=fits-now") }
        return .undo(columnId: column.id, joined: joined.first, asked: asked, shown: stacking(shownFrame), age: age)
    }

    private func stackingExtent(in workspaceId: WorkspaceDescriptor.ID) -> ((CGRect) -> CGFloat)? {
        guard let controller, let monitor = controller.workspaceManager.monitor(for: workspaceId) else { return nil }
        return controller.settings.monitors.effectiveOrientation(for: monitor) == .horizontal ? \.height : \.width
    }
}

extension WMController {
    func noteUserAction() {
        userActionCount &+= 1
    }
}

extension NiriLayoutHandler {
    func overviewSnapshot(for workspaceId: WorkspaceDescriptor.ID) -> NiriOverviewWorkspaceSnapshot? {
        guard let controller,
              let engine = controller.niriEngine,
              !engine.columns(in: workspaceId).isEmpty,
              let monitor = controller.workspaceManager.monitor(for: workspaceId),
              let snapshot = makeWorkspaceSnapshot(
                  workspaceId: workspaceId,
                  monitor: monitor,
                  options: SnapshotOptions(
                      viewportState: controller.workspaceManager.niriViewportState(for: workspaceId),
                      useScrollAnimationPath: false,
                      removalSeed: nil,
                      isActiveWorkspace: controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id
                          == workspaceId
                  )
              )
        else { return nil }
        let area = WorkingAreaContext(
            workingFrame: snapshot.niriWorkingFrame,
            singleWindowFrame: snapshot.monitor.workingFrame,
            fullscreenLayoutFrame: snapshot.fullscreenLayoutFrame,
            viewFrame: snapshot.monitor.frame,
            scale: snapshot.monitor.scale
        )
        return controller.workspaceManager.withEngineMutationScope(in: workspaceId, label: "overview_geometry") {
            engine.overviewSnapshot(
                for: workspaceId,
                state: snapshot.viewportState,
                geometry: NiriLayoutGeometry(
                    workingArea: area,
                    gaps: LayoutGaps(horizontal: snapshot.gap, vertical: snapshot.gap),
                    orientation: snapshot.monitor.orientation
                )
            )
        }
    }
}

extension NiriLayoutHandler {
    @discardableResult
    func commitOverviewPans(_ pans: [WorkspaceDescriptor.ID: CGFloat]) -> Set<WorkspaceDescriptor.ID> {
        guard let controller, let engine = controller.niriEngine else { return [] }
        let manager = controller.workspaceManager
        var committed: Set<WorkspaceDescriptor.ID> = []
        for (workspaceId, pan) in pans {
            guard pan.isFinite, pan != 0,
                  manager.descriptor(for: workspaceId) != nil,
                  let monitor = manager.monitor(for: workspaceId)
            else { continue }
            let applied = manager.withEngineMutationScope(in: workspaceId, label: "overview_pan") {
                cancelAnimationMotion(for: workspaceId)
                for (displayId, animatedWorkspaceId) in scrollAnimationByDisplay
                    where animatedWorkspaceId == workspaceId
                {
                    controller.layoutRefreshController.stopScrollAnimation(for: displayId)
                }
                var state = manager.niriViewportState(for: workspaceId)
                state.jumpOffset(to: state.viewOffset - pan)
                guard manager.applySessionPatch(WorkspaceSessionPatch(
                    workspaceId: workspaceId, viewportState: state, plannedSeq: manager.worldSeq
                )) else { return false }
                if manager.activeWorkspaceOrFirst(on: monitor.id)?.id == workspaceId {
                    applyFramesOnDemand(
                        wsId: workspaceId, state: manager.niriViewportState(for: workspaceId), engine: engine,
                        monitor: monitor, settlesAnimation: true
                    )
                }
                return true
            }
            if applied { committed.insert(workspaceId) }
        }
        return committed
    }
}
