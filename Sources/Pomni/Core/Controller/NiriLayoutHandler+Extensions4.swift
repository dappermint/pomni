// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

extension NiriLayoutHandler {
    func toggleFullscreen() {
        let toggled = performWindowSizing(
            on: .focused,
            focusesWindowAfterLayout: true
        ) { engine, windowNode, context, state in
            let restoredViewport = engine.toggleFullscreen(windowNode, context: context, state: &state)
            if windowNode.sizingMode == .normal, !restoredViewport {
                engine.recoverSettledCoverage(
                    context: context, state: &state
                )
            }
            return .fullscreenToggled(token: windowNode.token)
        }
        if toggled {
            controller?.publishManagedFullscreenChange()
        }
    }

    func cycleSize(forward: Bool) {
        performWindowSizing(on: .focused) { engine, windowNode, context, state in
            guard let column = engine.findColumn(containing: windowNode, in: context.workspaceId) else { return nil }
            fittingVisibleColumns(around: column, engine: engine, context: context, state: &state) { state in
                engine.cycleColumnSpanAroundCentre(
                    column, forwards: forward, context: context, state: &state
                )
            }
            return .containerPrimarySpanChanged
        }
    }

    @discardableResult
    func cycleContainerPrimarySpan(forward: Bool, target: WindowTarget = .focused) -> Bool {
        performWindowSizing(on: target) { engine, windowNode, context, state in
            guard let column = engine.findColumn(containing: windowNode, in: context.workspaceId) else { return nil }
            fittingVisibleColumns(around: column, engine: engine, context: context, state: &state) { state in
                engine.toggleContainerPrimarySpan(
                    column, forwards: forward, context: context, state: &state
                )
            }
            return .containerPrimarySpanChanged
        }
    }

    @discardableResult
    func cycleWindowPrimarySpan(forward: Bool, target: WindowTarget = .focused) -> Bool {
        performWindowSizing(on: target) { engine, windowNode, context, state in
            fittingVisibleColumns(
                around: engine.findColumn(containing: windowNode, in: context.workspaceId),
                engine: engine,
                context: context,
                state: &state
            ) { state in
                engine.toggleWindowPrimarySpan(
                    windowNode, forwards: forward, context: context, state: &state
                )
            }
            return .windowSizeChanged(token: windowNode.token)
        }
    }

    private enum WidthPresetFrameUpdate {
        case attempt(width: CGFloat, column: NiriContainer, generation: WidthPresetGeneration)
        case awaitingWrite
    }

    private struct WidthPresetProjection {
        let windows: [NiriWindow]
        let contentInset: CGFloat
        let monitor: Monitor
        let snapshot: LayoutMonitorSnapshot
    }

    func applyWidthPresetRechecks(
        to changes: inout [LayoutFrameChange],
        context: NiriLayoutDiffContext
    ) {
        guard context.engine.widthPresetRecheckWorkspaces.contains(context.workspaceId) else { return }
        let rechecks = widthPresetFrameUpdates(context: context)
        guard !rechecks.isEmpty else { return }
        changes.removeAll { change in
            if case .awaitingWrite = rechecks[change.token] { return true }
            return false
        }
        for index in changes.indices {
            let change = changes[index]
            guard change.components == .all,
                  case let .attempt(width, column, generation) = rechecks[change.token],
                  width + FrameTolerance.frameWrite < change.frame.width
            else { continue }
            var frame = change.frame
            if column.centreCycle != nil {
                column.centreCycle?.widthRecheckMidpoint = frame.midX - context.engine.tabContentInset(for: column) / 2
                frame.origin.x += (frame.width - width) / 2
            }
            frame.size.width = width
            column.widthPresetRecheck?.plannedWindows.insert(change.token)
            changes[index] = LayoutFrameChange(
                token: change.token, frame: frame, forceApply: true, widthPresetGeneration: generation
            )
        }
    }

    private func widthPresetFrameUpdates(
        context: NiriLayoutDiffContext
    ) -> [WindowToken: WidthPresetFrameUpdate] {
        guard let controller, let monitor = controller.workspaceManager.monitor(for: context.workspaceId),
              context.engine.interactiveMove?.workspaceId != context.workspaceId,
              context.engine.interactiveResize?.workspaceId != context.workspaceId
        else { return [:] }

        var updates: [WindowToken: WidthPresetFrameUpdate] = [:]
        var hasRecheck = false
        for column in context.engine.columns(in: context.workspaceId) {
            guard let recheck = column.widthPresetRecheck else { continue }
            guard recheck.workspaceId == context.workspaceId, column.liveSlotSpan == nil,
                  context.canRestoreHiddenWorkspaceWindows
            else {
                column.widthPresetRecheck = nil
                continue
            }
            let windows = context.engine.projectedWindows(in: column, workspaceId: context.workspaceId)
            var hasPendingWrite = false
            for window in windows where recheck.plannedWindows.contains(window.token)
                && window.sizingMode == .normal && !window.isHiddenInTabbedMode
                && controller.axManager.isAwaitingWidthRecheck(window.token.windowId, generation: recheck.generation)
            {
                updates[window.token] = .awaitingWrite
                hasPendingWrite = true
            }
            if let settled = context.settledContext {
                let hasAttempt = settled.monitor.orientation == .horizontal && planWidthPresetRecheck(
                    column, recheck: recheck,
                    projection: WidthPresetProjection(
                        windows: windows, contentInset: context.engine.tabContentInset(for: column),
                        monitor: monitor, snapshot: settled.monitor
                    ),
                    controller: controller, updates: &updates
                )
                if !hasPendingWrite, !hasAttempt {
                    column.widthPresetRecheck = nil
                    column.centreCycle?.widthRecheckMidpoint = nil
                    continue
                }
            }
            hasRecheck = true
        }
        if !hasRecheck {
            context.engine.widthPresetRecheckWorkspaces.remove(context.workspaceId)
        }
        return updates
    }

    private func planWidthPresetRecheck(
        _ column: NiriContainer,
        recheck: borrowing NiriContainer.WidthPresetRecheck,
        projection: borrowing WidthPresetProjection,
        controller: WMController,
        updates: inout [WindowToken: WidthPresetFrameUpdate]
    ) -> Bool {
        let snapshot = projection.snapshot
        let gap = controller.innerGap(for: projection.monitor, scale: snapshot.scale)
        let working = controller.niriWorkingFrame(
            snapshot.workingFrame, gap: gap
        )
        let proposed = column.width.rawPixels(availableSpan: working.width, gaps: gap) - projection.contentInset
        let bounds = (
            workArea: snapshot.workingFrame.size,
            cappedAxes: projection.monitor.neighborAxes(among: controller.workspaceManager.monitors)
        )
        var minimumWidth: CGFloat = 1
        var maximumWidth: CGFloat = .infinity
        var learnedWidths: [WindowToken: CGFloat] = [:]
        for window in projection.windows where window.deferredMinimumOrientation != .horizontal {
            let recheckConstraints = widthPresetRecheckConstraints(
                for: window, proposedWidth: proposed, bounds: bounds, controller: controller
            )
            let constraints = recheckConstraints ?? window.constraints
            minimumWidth = max(minimumWidth, constraints.minSize.width)
            if constraints.hasMaxWidth {
                maximumWidth = min(maximumWidth, constraints.maxSize.width)
            }
            if recheckConstraints != nil { learnedWidths[window.token] = window.constraints.minSize.width }
        }
        let width = max(minimumWidth, min(proposed, maximumWidth))
        var hasAttempt = false
        for (token, minimum) in learnedWidths where !recheck.plannedWindows.contains(token)
            && width + FrameTolerance.frameWrite < minimum
        {
            updates[token] = .attempt(width: width, column: column, generation: recheck.generation)
            hasAttempt = true
        }
        return hasAttempt
    }

    private func widthPresetRecheckConstraints(
        for window: NiriWindow,
        proposedWidth: CGFloat,
        bounds: (workArea: CGSize, cappedAxes: MonitorNeighborAxes),
        controller: WMController
    ) -> WindowSizeConstraints? {
        let manager = controller.workspaceManager
        let token = window.token
        guard window.sizingMode == .normal, !window.isHiddenInTabbedMode,
              window.deferredMinimumOrientation == nil,
              let entry = manager.entry(for: token), entry.axRef != nil,
              entry.layoutReason == .standard, entry.hiddenState == nil,
              !manager.isWindowSuppressedByMacOS(entry),
              let learned = manager.observedSizeEvidence(for: token)?.minSize.width,
              proposedWidth + FrameTolerance.frameWrite < min(learned, window.constraints.minSize.width)
        else { return nil }
        let constraints = controller.layoutRefreshController.cachedLayoutConstraints(
            for: token, bounds: bounds, includesObservedMinimumWidth: false
        )
        return constraints.isFixed ? nil : constraints
    }

    private func fittingVisibleColumns(
        around column: @autoclosure () -> NiriContainer?,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState,
        _ resize: (inout ViewportState) -> Void
    ) {
        guard engine.shrinkToFit, let column = column() else { return resize(&state) }
        let onScreen = engine.visibleColumnsForShrinkToFit(around: column, context: context, state: state)
        resize(&state)
        engine.shrinkVisibleColumnsToFit(around: column, onScreen: onScreen, context: context, state: &state)
    }

    @discardableResult
    func cycleWindowSecondarySpan(forward: Bool, target: WindowTarget = .focused) -> Bool {
        performWindowSizing(on: target) { engine, windowNode, context, _ in
            engine.toggleWindowSecondarySpan(
                windowNode,
                forwards: forward,
                in: context.workspaceId,
                geometry: NiriSizingGeometry(
                    workingFrame: context.workingFrame,
                    gaps: context.gaps,
                    orientation: context.orientation
                )
            )
            return .windowSizeChanged(token: windowNode.token)
        }
    }

    @discardableResult
    func toggleContainerFullPrimarySpan(target: WindowTarget = .focused) -> Bool {
        performWindowSizing(on: target) { engine, windowNode, context, state in
            guard let column = engine.findColumn(containing: windowNode, in: context.workspaceId) else { return nil }
            let scrolling = controller?.workspaceManager.animationDriver.hasGesture(in: context.workspaceId) == true
            engine.toggleContainerFullPrimarySpan(
                column, context: context, state: &state, restoresViewport: !scrolling
            )
            return .containerPrimarySpanChanged
        }
    }

    func expandContainerToAvailablePrimarySpan() {
        performWindowSizing(on: .focused) { engine, windowNode, context, state in
            guard let column = engine.findColumn(containing: windowNode, in: context.workspaceId) else { return nil }
            engine.expandContainerToAvailablePrimarySpan(
                column, context: context, state: &state
            )
            return .containerPrimarySpanChanged
        }
    }

    @discardableResult
    func resetWindowSecondarySpan(target: WindowTarget = .focused) -> Bool {
        performWindowSizing(on: target) { engine, windowNode, context, _ in
            engine.resetWindowSecondarySpan(windowNode, in: context.workspaceId, orientation: context.orientation)
            return .windowSizeChanged(token: windowNode.token)
        }
    }

    @discardableResult
    func alignColumn(_ alignment: ColumnAlignment) -> Bool {
        guard let controller, let engine = controller.niriEngine, let workspaceId = controller.activeWorkspace()?.id,
              let monitor = controller.workspaceManager.monitor(for: workspaceId)
        else { return false }
        let geometry = controller.niriInteractionGeometry(for: monitor)
        let context = NiriInteractionContext(
            workspaceId: workspaceId, motion: controller.motionPolicy.snapshot(),
            workingFrame: geometry.workingFrame, gaps: geometry.innerGap,
            orientation: resolvedOrientation(for: workspaceId, monitor: monitor, engine: engine)
        )
        return controller.workspaceManager.withNiriViewportState(
            for: workspaceId, committingIf: { $0 },
            { state in
                _ = engine.reconcileProjectedSelection(state: &state, in: workspaceId)
                guard engine.alignColumn(alignment, context: context, state: &state) else { return false }

                requestLayoutCommandRelayout(in: workspaceId)
                startScrollAnimationIfNeeded(for: workspaceId, state: state, engine: engine)
                return true
            }
        )
    }

    func centerVisibleColumns() {
        withNiriWorkspaceContext { engine, wsId, motion, state, _, workingFrame, gaps, orientation in
            guard engine.centerVisibleColumns(
                context: .init(
                    workspaceId: wsId,
                    motion: motion,
                    workingFrame: workingFrame,
                    gaps: gaps,
                    orientation: orientation
                ),
                state: &state
            ) else { return }

            requestLayoutCommandRelayout(in: wsId)
            startScrollAnimationIfNeeded(for: wsId, state: state, engine: engine)
        }
    }

    @discardableResult
    func setContainerPrimarySpan(_ change: NiriSizeChange, target: WindowTarget = .focused) -> Bool {
        performWindowSizing(on: target) { engine, windowNode, context, state in
            guard let column = engine.findColumn(containing: windowNode, in: context.workspaceId) else { return nil }
            fittingVisibleColumns(around: column, engine: engine, context: context, state: &state) { state in
                engine.setContainerPrimarySpan(
                    column, change: change, context: context, state: &state
                )
            }
            return .containerPrimarySpanChanged
        }
    }

    @discardableResult
    func setWindowPrimarySpan(_ change: NiriSizeChange, target: WindowTarget = .focused) -> Bool {
        performWindowSizing(on: target) { engine, windowNode, context, state in
            fittingVisibleColumns(
                around: engine.findColumn(containing: windowNode, in: context.workspaceId),
                engine: engine,
                context: context,
                state: &state
            ) { state in
                engine.setWindowPrimarySpan(
                    windowNode, change: change, context: context, state: &state
                )
            }
            return .windowSizeChanged(token: windowNode.token)
        }
    }

    @discardableResult
    func setWindowSecondarySpan(_ change: NiriSizeChange, target: WindowTarget = .focused) -> Bool {
        performWindowSizing(on: target) { engine, windowNode, context, _ in
            engine.setWindowSecondarySpan(
                windowNode,
                change: change,
                in: context.workspaceId,
                geometry: NiriSizingGeometry(
                    workingFrame: context.workingFrame,
                    gaps: context.gaps,
                    orientation: context.orientation
                )
            )
            return .windowSizeChanged(token: windowNode.token)
        }
    }

    func balanceSizes() {
        withNiriWorkspaceContext { engine, wsId, motion, state, _, workingFrame, gaps, orientation in
            guard engine.balanceSizes(
                in: wsId,
                motion: motion,
                workingFrame: workingFrame,
                gaps: gaps,
                orientation: orientation
            ) else { return }
            engine.recoverSettledCoverage(
                context: .init(
                    workspaceId: wsId,
                    motion: motion,
                    workingFrame: workingFrame,
                    gaps: gaps,
                    orientation: orientation
                ),
                state: &state
            )
            engine.requestAutoFit(in: wsId)
            recordLayoutOperation(.sizesBalanced, in: wsId)
            requestLayoutCommandRelayout(in: wsId)
            startScrollAnimationIfNeeded(for: wsId, state: state, engine: engine)
        }
    }

    func balanceSizesAllWorkspaces(on monitorId: Monitor.ID? = nil, onlyAutomaticSpans: Bool = false) {
        guard let controller, let engine = controller.niriEngine,
              !controller.settings.niri.keepSizesOnSettingsChange
        else { return }
        var changed: Set<WorkspaceDescriptor.ID> = []
        for descriptor in controller.workspaceManager.workspaces {
            if let monitorId, controller.workspaceManager.monitorId(for: descriptor.id) != monitorId { continue }
            if onlyAutomaticSpans,
               engine.effectiveSettings(in: descriptor.id).defaultContainerPrimarySpan != nil { continue }
            withNiriWorkspaceContext(for: descriptor.id) {
                engine, wsId, motion, state, _, workingFrame, gaps, orientation in
                guard engine.balanceSizes(
                    in: wsId,
                    motion: motion,
                    workingFrame: workingFrame,
                    gaps: gaps,
                    orientation: orientation
                ) else { return }
                engine.recoverSettledCoverage(
                    context: .init(
                        workspaceId: wsId,
                        motion: motion,
                        workingFrame: workingFrame,
                        gaps: gaps,
                        orientation: orientation
                    ),
                    state: &state
                )
                changed.insert(wsId)
                recordLayoutOperation(.sizesBalanced, in: wsId)
                startScrollAnimationIfNeeded(for: wsId, state: state, engine: engine)
            }
        }
        if !changed.isEmpty {
            controller.layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: changed)
        }
    }

    @discardableResult
    func performWindowSizing(
        on target: WindowTarget,
        focusesWindowAfterLayout: Bool = false,
        _ operation: (NiriLayoutEngine, NiriWindow, NiriInteractionContext, inout ViewportState) -> LayoutOperation?
    ) -> Bool {
        var sized: (workspaceId: WorkspaceDescriptor.ID, token: WindowToken)?
        withNiriWindowContext(target) { engine, windowNode, context, state in
            guard let layoutOperation = operation(engine, windowNode, context, &state) else { return }
            let workspaceId = context.workspaceId
            recordLayoutOperation(layoutOperation, in: workspaceId)
            startScrollAnimationIfNeeded(for: workspaceId, state: state, engine: engine)
            sized = (workspaceId, windowNode.token)
        }
        guard let sized else { return false }
        requestLayoutCommandRelayout(
            in: sized.workspaceId,
            postLayout: focusesWindowAfterLayout
                ? controller?.focusWindowAfterLayout(sized.token, in: sized.workspaceId)
                : nil
        )
        return true
    }
}

extension NiriLayoutHandler {
    func selectedWindowHandleInActiveWorkspace() -> WindowHandle? {
        guard let controller,
              let workspaceId = controller.activeWorkspace()?.id,
              let engine = controller.niriEngine,
              let window = engine.projectedSelectedWindow(
                  state: controller.workspaceManager.niriViewportState(for: workspaceId),
                  in: workspaceId
              ),
              let handle = controller.workspaceManager.handle(for: window.token)
        else {
            return nil
        }
        return handle
    }

    func performStructuralMutation(
        handle: WindowHandle,
        preservesViewport: Bool = false,
        operation: (NiriOperationContext, inout ViewportState) -> NiriStructuralMutation?
    ) -> StructuralMutationOutcome {
        guard let context = structuralMutationContext(for: handle) else { return .unchanged }
        let controller = context.controller
        let engine = context.engine
        let workspaceId = context.wsId
        let windowNode = context.windowNode
        let monitor = context.monitor
        var completedMutation: NiriStructuralMutation?
        var committedState: ViewportState?

        controller.workspaceManager.withNiriViewportState(for: workspaceId) { state in
            let originalState = state
            if !preservesViewport { state.selectedNodeId = windowNode.id }
            guard let mutation = operation(context, &state) else {
                state = originalState
                return
            }

            let predictedState = state
            restoreStructuralSelection(context: context, state: &state, preservesViewport: preservesViewport)
            if let swap = mutation.stackSwap {
                context.preparePredictedAnimation(
                    state: predictedState, oldFrames: swap.oldFrames, yContainmentFrame: swap.yContainmentFrame,
                    edgeTuck: context.tuckForStackSwap(before: predictedState, after: state)
                )
            }
            completedMutation = mutation
            committedState = state
        }

        guard let completedMutation, let committedState else { return .unchanged }

        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: windowNode.id,
            focusedToken: handle.id,
            in: workspaceId,
            onMonitor: monitor.id
        )
        recordLayoutOperation(completedMutation.operation, in: workspaceId)

        let scrollWorkspaceId = hasPendingNiriAnimationWork(
            state: committedState,
            driver: controller.workspaceManager.animationDriver,
            engine: engine,
            workspaceId: workspaceId
        ) ? workspaceId : nil

        return .changed(
            StructuralMutation(
                sourceWorkspaceId: workspaceId,
                destinationWorkspaceId: workspaceId,
                selectedHandle: handle,
                scrollWorkspaceId: scrollWorkspaceId,
                preservesViewport: preservesViewport
            )
        )
    }

    @discardableResult
    func commitNormalStructuralMutation(_ outcome: StructuralMutationOutcome) -> Bool {
        guard let controller, case let .changed(mutation) = outcome else { return false }
        controller.layoutRefreshController.requestLayoutCommandRelayout(
            affectedWorkspaceIds: mutation.affectedWorkspaceIds
        )
        if let scrollWorkspaceId = mutation.scrollWorkspaceId {
            controller.layoutRefreshController.startScrollAnimation(for: scrollWorkspaceId)
        }
        return true
    }

    private func structuralMutationContext(for handle: WindowHandle) -> NiriOperationContext? {
        guard let controller,
              let entry = controller.workspaceManager.entry(for: handle.id),
              controller.workspaceManager.handle(for: handle.id) === handle,
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              let engine = controller.niriEngine,
              !engine.isExcludedFromProjection(handle.id, in: entry.workspaceId),
              let windowNode = engine.findNode(for: handle, in: entry.workspaceId)
        else {
            return nil
        }
        return operationContext(
            controller: controller, engine: engine, workspaceId: entry.workspaceId, windowNode: windowNode
        )
    }

    func operationContext(
        controller: WMController, engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID, windowNode: NiriWindow
    ) -> NiriOperationContext? {
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else { return nil }
        let geometry = controller.niriInteractionGeometry(for: monitor)
        let orientation = resolvedOrientation(
            for: workspaceId,
            monitor: monitor,
            engine: engine
        )
        return NiriOperationContext(
            controller: controller,
            engine: engine,
            motion: controller.motionPolicy.snapshot(),
            wsId: workspaceId,
            windowNode: windowNode,
            monitor: monitor,
            orientation: orientation,
            workingFrame: geometry.workingFrame,
            gaps: geometry.innerGap,
            layoutScale: geometry.scale
        )
    }

    private func restoreStructuralSelection(
        context: NiriOperationContext, state: inout ViewportState, preservesViewport: Bool
    ) {
        let engine = context.engine
        let workspaceId = context.wsId
        let windowNode = context.windowNode
        engine.activateWindow(windowNode.id, in: workspaceId)
        state.selectedNodeId = windowNode.id
        guard !preservesViewport else { return }
        if engine.projectionExclusions(in: workspaceId).isEmpty {
            engine.ensureSelectionVisible(
                node: windowNode,
                context: context.interactionContext(motion: context.motion),
                state: &state
            )
        } else {
            engine.ensureProjectedSelectionVisible(
                node: windowNode,
                context: context.interactionContext(motion: context.motion),
                state: &state,
                animationConfig: nil,
                fromContainerIndex: nil
            )
        }
    }
}

extension NiriLayoutHandler {
    func desiredTabRailInfos() -> [TabRailInfo] {
        guard let controller, let engine = controller.niriEngine else { return [] }

        var infos: [TabRailInfo] = []
        for monitor in controller.workspaceManager.monitors {
            guard let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
            else { continue }

            infos.append(contentsOf: niriTabRailInfos(
                engine: engine,
                workspaceId: workspace.id,
                monitor: monitor
            ))
        }
        return infos
    }

    func niriTabRailGeometryCommands(
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID,
        monitor: LayoutMonitorSnapshot,
        mode: TabRailMode
    ) -> [TabRailGeometryCommand] {
        guard mode != .hidden else { return [] }
        let columns = engine.columns(in: workspaceId)
        let columnSpan = columns.span
        var firstTabbedIndex = 0
        while firstTabbedIndex < columnSpan.count, !columnSpan[firstTabbedIndex].isTabbed {
            firstTabbedIndex += 1
        }
        guard firstTabbedIndex < columnSpan.count else { return [] }
        let tabbedColumns = columnSpan.extracting(droppingFirst: firstTabbedIndex)
        return tabRailCommands(
            columns: tabbedColumns, engine: engine, workspaceId: workspaceId, monitor: monitor, mode: mode
        )
    }

    private func tabRailCommands(
        columns: borrowing Span<NiriContainer>,
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID,
        monitor: LayoutMonitorSnapshot,
        mode: TabRailMode
    ) -> [TabRailGeometryCommand] {
        let overlaysWindow = mode == .overlay
        var commands: [TabRailGeometryCommand] = []
        for index in columns.indices where columns[index].isTabbed {
            let column = columns[index]
            guard !engine.isLiveDraggedColumn(column) else {
                commands.append(TabRailGeometryCommand(
                    key: TabRailKey(workspaceId: workspaceId, owner: .niriColumn(column.id)),
                    tileFrame: .zero,
                    visibleTileFrame: .null
                ))
                continue
            }
            var leadingOffset: CGFloat = 0
            if overlaysWindow,
               let activeWindow = engine.projectedActiveWindow(in: column, workspaceId: workspaceId)
            {
                leadingOffset = overlayLeadingOffset(column: column, activeWindow: activeWindow)
            }
            commands.append(tabRailGeometry(
                column: column, workspaceId: workspaceId, visibleFrame: monitor.visibleFrame,
                leadingOffset: leadingOffset
            ))
        }
        return commands
    }

    private func niriTabRailInfos(
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor
    ) -> [TabRailInfo] {
        guard let controller else { return [] }
        let overlaysWindow = controller.settings.tabRailModeUntracked == .overlay
        var infos: [TabRailInfo] = []
        for column in engine.columns(in: workspaceId) where column.isTabbed && !engine.isLiveDraggedColumn(column) {
            let windows = engine.projectedWindows(in: column, workspaceId: workspaceId)
            guard windows.count > 1 else { continue }

            guard let activeWindow = engine.projectedActiveWindow(
                in: column,
                workspaceId: workspaceId
            ) else { continue }
            let activeWindowId = controller.workspaceManager.entry(for: activeWindow.token)?.windowId
            guard let activeStorageIndex = windows.firstIndex(where: { $0 === activeWindow }) else { continue }
            let activeVisualIndex = windows.count - 1 - activeStorageIndex
            let tabs = tabbedColumnTabs(
                windows: windows,
                activeVisualIndex: activeVisualIndex,
                controller: controller
            ).map { tab in
                tab.token.map { engine.isLiveDraggedWindow($0, in: workspaceId) } == true ? Self.blankTab(tab) : tab
            }
            let geometry = tabRailGeometry(
                column: column, workspaceId: workspaceId, visibleFrame: monitor.visibleFrame,
                nativeFrame: column.renderedFrame ?? column.frame,
                leadingOffset: overlaysWindow ? overlayLeadingOffset(column: column, activeWindow: activeWindow) : 0
            )

            infos.append(
                TabRailInfo(
                    workspaceId: workspaceId,
                    owner: .niriColumn(column.id),
                    plannedSeq: controller.workspaceManager.worldSeq,
                    tileFrame: geometry.tileFrame,
                    visibleTileFrame: geometry.visibleTileFrame,
                    tabCount: windows.count,
                    activeVisualIndex: activeVisualIndex,
                    activeWindowId: activeWindowId,
                    tabs: tabs,
                    orderingWindowId: geometry.orderingWindowId,
                    displayFrame: geometry.displayFrame
                )
            )
        }
        return infos
    }

    private func tabRailGeometry(
        column: NiriContainer,
        workspaceId: WorkspaceDescriptor.ID,
        visibleFrame: CGRect,
        nativeFrame: CGRect? = nil,
        leadingOffset: CGFloat = 0
    ) -> TabRailGeometryCommand {
        var frame = column.edgeHiddenFrame.map { _ in CGRect.zero }
            ?? nativeFrame ?? column.renderedFrame ?? .zero
        if leadingOffset != 0, frame.width > leadingOffset {
            frame = CGRect(
                x: frame.minX + leadingOffset, y: frame.minY,
                width: frame.width - leadingOffset, height: frame.height
            )
        }
        let isValid = !frame.isNull && !frame.isInfinite && frame.width > 0 && frame.height > 0
        return TabRailGeometryCommand(
            key: TabRailKey(workspaceId: workspaceId, owner: .niriColumn(column.id)),
            tileFrame: isValid ? frame : .zero,
            visibleTileFrame: isValid ? frame.intersection(visibleFrame) : .null
        )
    }

    private func overlayLeadingOffset(column: NiriContainer, activeWindow: NiriWindow) -> CGFloat {
        guard let windowFrame = activeWindow.renderedFrame ?? activeWindow.frame,
              let columnFrame = column.renderedFrame ?? column.frame
        else { return 0 }
        return windowFrame.minX - columnFrame.minX
    }

    private static func blankTab(_ tab: TabRailTabInfo) -> TabRailTabInfo {
        TabRailTabInfo(
            visualIndex: tab.visualIndex,
            token: nil,
            windowId: nil,
            appName: nil,
            title: nil,
            isActive: tab.isActive
        )
    }

    private func tabbedColumnTabs(
        windows: [NiriWindow],
        activeVisualIndex: Int,
        controller: WMController
    ) -> [TabRailTabInfo] {
        guard !windows.isEmpty else { return [] }
        let clampedActiveVisualIndex = min(max(0, activeVisualIndex), windows.count - 1)
        var tabs: [TabRailTabInfo] = []
        tabs.reserveCapacity(windows.count)
        for visualIndex in 0 ..< windows.count {
            let storageIndex = windows.count - 1 - visualIndex
            let window = windows[storageIndex]
            let entry = controller.workspaceManager.entry(for: window.token)
            let presentation = entry.map { entry in
                controller.appInfoCache.presentation(
                    for: entry,
                    title: entry.managedReplacementMetadata?.title ?? UInt32(exactly: entry.windowId).flatMap {
                        AXWindowService.titlePreferFast(windowId: $0)
                    },
                    cachedProcessOnly: true
                )
            }
            tabs.append(
                TabRailTabInfo(
                    visualIndex: visualIndex,
                    token: window.token,
                    windowId: entry?.windowId,
                    appName: presentation?.name,
                    title: presentation?.title,
                    isActive: visualIndex == clampedActiveVisualIndex,
                    icon: presentation?.icon
                )
            )
        }
        return tabs
    }

    func selectTabInNiri(
        info: TabRailInfo,
        visualIndex: Int,
        expectedToken: WindowToken?
    ) {
        guard let controller, let engine = controller.niriEngine else { return }
        guard let selection = tabSelection(
            info: info,
            visualIndex: visualIndex,
            expectedToken: expectedToken,
            controller: controller,
            engine: engine
        ) else { return }
        let workspaceId = info.workspaceId
        let column = selection.column
        let target = selection.target
        let storageIndex = selection.storageIndex

        let activeTileChanged = column.activeTileIdx != storageIndex
        controller.surfaceReconciler.noteTabSelection(target.token)
        controller.workspaceManager.withEngineMutationScope {
            column.setActiveTileIdx(storageIndex)
            engine.updateTabbedColumnVisibility(column: column)
        }
        if activeTileChanged {
            recordLayoutOperation(.tabActivated(token: target.token), in: workspaceId, source: .mouse)
        }

        var state = controller.workspaceManager.niriViewportState(for: workspaceId)
        revealSelectedTab(target, workspaceId: workspaceId, engine: engine, controller: controller, state: &state)
        activateNode(
            target, in: workspaceId, state: &state,
            options: .init(
                activateWindow: false,
                ensureVisible: false,
                focusOrigin: .pointerSelection,
                startAnimation: false
            )
        )
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: state,
                rememberedFocusToken: nil,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
        if controller.workspaceManager.animationDriver.hasMotion(in: workspaceId)
            || engine.hasAnyWindowAnimationsRunning(in: workspaceId)
        {
            controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
        }
    }

    private struct TabSelection {
        let column: NiriContainer
        let target: NiriWindow
        let storageIndex: Int
    }

    private func tabSelection(
        info: TabRailInfo,
        visualIndex: Int,
        expectedToken: WindowToken?,
        controller: WMController,
        engine: NiriLayoutEngine
    ) -> TabSelection? {
        guard case let .niriColumn(columnId) = info.owner else { return nil }
        let workspaceId = info.workspaceId
        guard controller.workspaceManager.isSeqCurrent(
            info.plannedSeq,
            for: workspaceId,
            domains: .layoutCommit
        ) else {
            return nil
        }
        guard let column = engine.columns(in: workspaceId).first(where: { $0.id == columnId }) else { return nil }

        let windows = engine.projectedWindows(in: column, workspaceId: workspaceId)
        let target: NiriWindow
        if let expectedToken {
            guard let expectedWindow = windows.first(where: { $0.token == expectedToken }) else { return nil }
            target = expectedWindow
        } else {
            let storageIndex = windows.count - 1 - visualIndex
            guard windows.indices.contains(storageIndex) else { return nil }
            target = windows[storageIndex]
        }
        guard let storageIndex = column.windowNodes.firstIndex(where: { $0 === target }) else { return nil }

        return TabSelection(column: column, target: target, storageIndex: storageIndex)
    }

    private func revealSelectedTab(
        _ target: NiriWindow,
        workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        controller: WMController,
        state: inout ViewportState
    ) {
        controller.workspaceManager.withEngineMutationScope {
            if let monitor = controller.workspaceManager.monitor(for: workspaceId) {
                let gap = controller.innerGap(for: monitor)
                let workingFrame = controller.niriWorkingFrame(for: monitor)
                engine.ensureSelectionVisible(
                    node: target,
                    context: .init(
                        workspaceId: workspaceId,
                        motion: controller.motionPolicy.snapshot(),
                        workingFrame: workingFrame,
                        gaps: gap,
                        orientation: resolvedOrientation(
                            for: workspaceId,
                            monitor: monitor,
                            engine: engine
                        )
                    ),
                    state: &state
                )
            }
        }
    }
}

extension NiriLayoutHandler {
    func handleNewWindowArrival(
        pass: NiriLayoutPass,
        state: inout ViewportState,
        insertion: InsertionContext,
        existingHandleIds: Set<WindowToken>,
        snapshot: NiriWorkspaceSnapshot
    ) -> ArrivalContext {
        let wasEmpty = existingHandleIds.subtracting(snapshot.excludedTokens).isEmpty
        let newTokens = insertion.newTokens.filter { !snapshot.quietArrivalTokens.contains($0) }
        let nativeArrival = nativeArrivalToken(in: newTokens)

        var arrival = ArrivalContext(
            activateWindowToken: nil, rememberedFocusToken: nil,
            hasNewWindowArrival: false, shouldStartScrollForNewWindow: false
        )
        if snapshot.hasCompletedInitialRefresh,
           let newToken = nativeArrival ?? newTokens.last,
           let newNode = pass.engine.findNode(for: newToken, in: pass.wsId),
           snapshot.isActiveWorkspace
        {
            let isTabLocalArrival = insertion.tabLocalTokens.contains(newToken)
            if pass.engine.isLiveColumnMoveActive(in: pass.wsId) {
            }
            state.selectedNodeId = newNode.id

            if wasEmpty {
                activateFirstArrival(newNode, pass: pass, state: &state, excludedTokens: snapshot.excludedTokens)
            } else if isTabLocalArrival {
                activateTabLocalWindow(
                    newNode,
                    pass: pass,
                    state: &state,
                    viewOrigin: insertion.viewOriginBeforeInsertion
                )
            } else if let newCol = pass.engine.column(of: newNode),
                      let newColIdx = pass.engine.columnIndex(of: newCol, in: pass.wsId)
            {
                resolvePrimaryContainerSpansIfNeeded(pass: pass)

                let shouldRestorePrevOffset = newColIdx == state.activeColumnIndex + 1
                let offsetBeforeActivation = state.viewOffset

                pass.engine.ensureSelectionVisible(
                    node: newNode,
                    context: pass.interactionContext,
                    state: &state,
                    fromContainerIndex: state.activeColumnIndex
                )

                if shouldRestorePrevOffset {
                    state.activatePrevColumnOnRemoval = offsetBeforeActivation
                }
            }
            arrival.rememberedFocusToken = newToken
            pass.engine.updateFocusTimestamp(for: newNode.id, in: pass.wsId)
            arrival.activateWindowToken = newToken
            arrival.hasNewWindowArrival = true
            arrival.shouldStartScrollForNewWindow = !isTabLocalArrival
        }

        animateNewWindowArrivals(pass: pass, state: state, insertion: insertion, snapshot: snapshot)

        return arrival
    }

    private func activateTabLocalWindow(
        _ node: NiriNode,
        pass: NiriLayoutPass,
        state: inout ViewportState,
        viewOrigin: CGFloat?
    ) {
        guard let column = pass.engine.column(of: node),
              let columnIndex = pass.engine.columnIndex(of: column, in: pass.wsId)
        else { return }

        if let window = node as? NiriWindow,
           let tileIndex = column.windowNodes.firstIndex(where: { $0 === window })
        {
            column.setActiveTileIdx(tileIndex)
            pass.engine.updateTabbedColumnVisibility(column: column)
        }

        state.activeColumnIndex = columnIndex
        state.activatePrevColumnOnRemoval = nil
        state.fullscreenViewportRestore = nil

        if let viewOrigin {
            restoreViewOrigin(viewOrigin, pass: pass, state: &state)
        } else {
            state.jumpOffset(to: state.viewOffset)
        }
    }

    private func restoreViewOrigin(_ viewOrigin: CGFloat, pass: NiriLayoutPass, state: inout ViewportState) {
        let columns = pass.engine.columns(in: pass.wsId)
        guard !columns.isEmpty else { return }
        resolvePrimaryContainerSpansIfNeeded(pass: pass)
        let activeColumnIndex = state.activeColumnIndex.clamped(to: 0 ... columns.count - 1)
        state.activeColumnIndex = activeColumnIndex
        let activeContainerPosition = state.containerPosition(
            at: activeColumnIndex,
            containers: columns,
            gap: pass.gap,
            sizeKeyPath: pass.primarySpanKeyPath
        )
        state.jumpOffset(to: viewOrigin - activeContainerPosition)
    }

    private func activateFirstArrival(
        _ newNode: NiriWindow,
        pass: NiriLayoutPass,
        state: inout ViewportState,
        excludedTokens: Set<WindowToken>
    ) {
        if pass.engine.singleWindowLayoutContext(
            in: pass.wsId,
            excluding: excludedTokens
        ) != nil {
            resetViewportForSingleWindowFit(state: &state)
            if let column = pass.engine.column(of: newNode),
               let durableIndex = pass.engine.columnIndex(of: column, in: pass.wsId)
            {
                state.activeColumnIndex = durableIndex
            }
        } else {
            pass.engine.ensureSelectionVisible(
                node: newNode,
                context: .init(
                    workspaceId: pass.wsId,
                    motion: .disabled,
                    workingFrame: pass.insetFrame,
                    gaps: pass.gap,
                    orientation: pass.orientation
                ),
                state: &state
            )
        }
    }

    private func animateNewWindowArrivals(
        pass: NiriLayoutPass,
        state: ViewportState,
        insertion: InsertionContext,
        snapshot: NiriWorkspaceSnapshot
    ) {
        let animatedNewTokens = insertion.newTokens.filter { !insertion.tabLocalTokens.contains($0) }
        if snapshot.hasCompletedInitialRefresh,
           snapshot.isActiveWorkspace,
           !animatedNewTokens.isEmpty
        {
            for token in animatedNewTokens {
                guard let window = pass.engine.findNode(for: token, in: pass.wsId),
                      !window.isHiddenInTabbedMode else { continue }

                window.animateMoveFrom(
                    displacement: CGPoint(x: 0, y: -16),
                    clock: pass.engine.animationClock,
                    config: pass.motion.scaled(pass.engine.windowMovementAnimationConfig),
                    displayRefreshRate: state.displayRefreshRate,
                    animated: pass.motion.animationsEnabled
                )
            }
        }
    }

    private func nativeArrivalToken(in newTokens: [WindowToken]) -> WindowToken? {
        guard let controller else { return nil }
        guard controller.workspaceManager.pendingFocusedToken == nil,
              controller.intentLedger.activeManagedRequest == nil,
              let token = controller.workspaceManager.nativeManagedFocusToken,
              newTokens.contains(token)
        else { return nil }
        return token
    }
}
