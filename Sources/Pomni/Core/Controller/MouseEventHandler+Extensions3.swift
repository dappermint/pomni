// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

extension MouseEventHandler {
    var isLiveColumnDragActive: Bool {
        state.nativeTitleBarDrag?.liveDrag == true || liveDragSession?.carriedWindow != nil
    }

    func holdsSelectionScroll(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        if controller?.niriEngine?.isLiveColumnMoveActive(in: workspaceId) == true { return true }
        guard let token = state.deferredClickScroll,
              pressedMouseButtonsProvider() & MouseButton.left.pressedMask != 0
        else { return false }
        return controller?.workspaceManager.entry(for: token)?.workspaceId == workspaceId
    }

    func deferClickScrollIfPressed(on token: WindowToken) -> Bool {
        guard tracksNativeTitleBarDrag(windowId: token.windowId),
              pressedMouseButtonsProvider() & MouseButton.left.pressedMask != 0
        else { return false }
        if !isLiveColumnDragActive {
            state.deferredClickScroll = token
        }
        return true
    }

    func runDeferredClickScroll() {
        guard let token = state.deferredClickScroll else { return }
        state.deferredClickScroll = nil
        guard let controller,
              let engine = controller.niriEngine,
              let entry = controller.workspaceManager.entry(for: token),
              !engine.isLiveColumnMoveActive(in: entry.workspaceId)
        else { return }
        scrollSelectionIntoView(token, in: entry.workspaceId, engine: engine)
    }

    func trackLiveColumnDrag(at location: CGPoint, button: MouseButton) -> Bool {
        if button == .left, liveDragSession?.carriedWindow != nil {
            moveCarriedWindow(to: location)
            return true
        }
        guard button == .left,
              let drag = state.nativeTitleBarDrag,
              drag.canStartLiveNiriDrag || drag.liveDrag || drag.liveDragHandedOver
        else { return false }
        livePointer.location = location
        recordLivePointerSample(location)
        resumeHandedOverLiveColumnDrag(at: location)
        guard isLiveColumnDragActive else { return false }
        updateLiveColumnDrag(at: location)
        return true
    }

    func handleLiveColumnDragFrameChange(
        _ drag: inout MouseInputState.NativeTitleBarDrag,
        entry: WindowState
    ) -> Bool {
        if drag.liveDrag {
            if state.nativeTitleBarDrag != drag {
                state.nativeTitleBarDrag = drag
            }
            return true
        }
        guard beginLiveColumnDragIfEligible(&drag, entry: entry) else { return false }
        state.nativeTitleBarDrag = drag
        if let location = livePointer.location {
            updateLiveColumnDrag(at: location)
        }
        return true
    }

    func traceLiveDragDecline(_ reason: @autoclosure () -> String) {
        _ = reason
    }

    func beginLiveColumnDragIfEligible(
        _ drag: inout MouseInputState.NativeTitleBarDrag,
        entry: WindowState
    ) -> Bool {
        guard !drag.liveDrag, !drag.liveDragDeclined,
              drag.canStartLiveNiriDrag,
              let controller,
              controller.isNiriStrip(entry.workspaceId),
              let start = drag.liveStartFrame ?? drag.adoptionStartFrame,
              let observed = entry.axRef.flatMap(nativeWindowFrameProvider),
              Self.isNativeMove(from: start, to: observed),
              let engine = controller.niriEngine,
              let context = liveColumnContext(for: entry.workspaceId),
              let window = engine.findNode(for: entry.token, in: entry.workspaceId)
        else { return false }

        finishPendingLiveStackDrop()
        let layoutStart = liveCrossDisplayMove == nil ? controller.niriLayoutHandler
            .layoutChangeStartCoveringEveryNiriWorkspace(in: entry.workspaceId) : nil
        let began = controller.workspaceManager.withNiriViewportState(for: entry.workspaceId) { viewportState in
            engine.liveColumnMoveBegin(
                windowId: window.id,
                windowToken: entry.token,
                canCarry: liveCrossDisplayMove != nil || hasOtherLiveDisplay(than: context),
                context: context,
                state: &viewportState
            )
        }
        guard began else {
            drag.liveDragDeclined = true
            return false
        }
        state.liveDragLayoutStart = layoutStart
        let referenceFrame = livePointer.location == nil ? drag.pressFrame : observed
        let pointer = livePointer.location ?? state.leftPressLocation
        let referenceOffset: CGFloat? = if let referenceFrame, let pointer {
            context.primaryStart(of: referenceFrame) + context.primarySpan(of: referenceFrame) / 2
                - context.primaryCoordinate(of: pointer)
        } else { nil }
        liveDragSession = .init(referenceOffset: referenceOffset)
        drag.liveDrag = true
        drag.adoptionStartFrame = start
        state.deferredClickScroll = nil
        if let location = livePointer.location,
           let monitor = controller.workspaceManager.monitor(for: entry.workspaceId)
        {
            holdLiveEdgeZone(startingAt: location, monitorFrame: monitor.frame, orientation: context.orientation)
        }
        controller.syncLiveDragPointerHold(active: true)
        return true
    }

    nonisolated static func isNativeMove(from start: CGRect, to observed: CGRect) -> Bool {
        let tolerance = FrameTolerance.screenMatch
        let keptSize = abs(observed.width - start.width) <= tolerance
            && abs(observed.height - start.height) <= tolerance
        let moved = abs(observed.minX - start.minX) > tolerance || abs(observed.minY - start.minY) > tolerance
        return keptSize && moved
    }

    func handleNiriAnimationsSettled(in workspaceId: WorkspaceDescriptor.ID) {
        guard let engine = controller?.niriEngine else { return }
        if engine.isLiveStackDropPending(in: workspaceId), engine.liveColumnMove?.workspaceId != workspaceId {
            finishLiveStackDrop(in: workspaceId)
            return
        }
        if isLiveColumnDragActive, let move = engine.liveColumnMove, move.workspaceId == workspaceId {
            if move.phase == .settling {
                engine.liveColumnMoveSettled()
                if let location = livePointer.location {
                    updateLiveColumnDrag(at: location)
                }
            }
            startLiveEdgeHopInterval()
            startLiveEdgeScrollIfDue()
        }
        if state.liveDropScroll?.workspaceId == workspaceId {
            runLiveDropScroll()
        }
        if state.awaitsNativeTitleBarDragTarget {
            recheckUnannotatedDragAfterSlide(in: workspaceId)
        }
    }

    func finishLiveColumnDrag(
        token: WindowToken,
        releaseFrame releasedFrame: CGRect? = nil,
        startSize: CGSize? = nil
    ) -> Bool {
        guard let controller,
              let engine = controller.niriEngine,
              let move = engine.liveColumnMove,
              move.windowToken == token
        else {
            endLiveDragSession()
            return false
        }
        guard let (context, releasedAt) = endLiveDragSession(in: move.workspaceId) else {
            state.liveDragLayoutStart = nil
            cancelLiveColumnMove()
            return false
        }

        let workspaceId = move.workspaceId
        let carriedFrom = move.carry?.originalWorkspaceId
        let carriedTokens = move.isWholeColumn
            ? engine.liveDraggedColumn(for: move)?.windowNodes.map(\.token) ?? [token]
            : [token]
        let releaseFrame = (
            releasedFrame
                ?? controller.workspaceManager.entry(for: token).flatMap { $0.axRef.flatMap(nativeWindowFrameProvider) }
        ).map { frame in startSize.map { CGRect(origin: frame.origin, size: $0) } ?? frame }
        traceLiveStrip("release-before", in: workspaceId, at: livePointer.location)
        let ended = controller.workspaceManager.withNiriViewportState(for: workspaceId) { viewportState in
            engine.liveColumnMoveEnd(
                releasedFrame: releaseFrame,
                releasedAt: releasedAt,
                context: context,
                state: &viewportState
            )
        }
        guard ended else { return false }
        traceLiveStrip("release-ended", in: workspaceId, at: livePointer.location)
        controller.workspaceManager.recordLayoutOperation(
            .interactiveMoveEnded(token: token),
            in: workspaceId,
            source: .mouse
        )
        if let carriedFrom, carriedFrom != workspaceId {
            controller.finishLiveDragAcrossDisplays(
                token: token,
                carrying: carriedTokens,
                from: carriedFrom,
                to: workspaceId
            )
            traceLiveStrip("release-handed-to-workspace-move", in: workspaceId, at: nil)
        }
        settleLiveDrop(of: token, in: workspaceId, engine: engine)
        return true
    }

    private func endLiveDragSession(
        in workspaceId: WorkspaceDescriptor.ID
    ) -> (NiriInteractionContext, CGPoint?)? {
        defer { endLiveDragSession() }
        guard let context = liveColumnContext(for: workspaceId) else { return nil }
        let releasedAt = livePointer.location.map { liveDragReference($0, orientation: context.orientation) }
        return (context, releasedAt)
    }

    @inline(__always)
    private func settleLiveDrop(
        of token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine
    ) {
        if engine.isLiveStackDropPending(in: workspaceId) {
            refreshLiveColumnLayout(in: workspaceId, engine: engine)
            if !hasPendingLiveColumnAnimation(in: workspaceId, engine: engine) {
                finishLiveStackDrop(in: workspaceId)
            }
            return
        }
        recordLiveDragLayoutChange()
        state.liveDropScroll = .init(token: token, workspaceId: workspaceId)
        refreshLiveColumnLayout(in: workspaceId, engine: engine)
        if !hasPendingLiveColumnAnimation(in: workspaceId, engine: engine) {
            runLiveDropScroll()
        }
    }

    func finishInterruptedLiveStackDrop(in workspaceId: WorkspaceDescriptor.ID, whileSettling: Bool = false) {
        guard let controller,
              let engine = controller.niriEngine,
              engine.isLiveStackDropPending(in: workspaceId),
              !whileSettling || engine.isLiveStackDropSettling(in: workspaceId)
        else { return }
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { _ in
            engine.liveStackDropAbandon(in: workspaceId)
        }
        recordLiveDragLayoutChange()
    }

    func finishPendingLiveStackDrop() {
        guard let drop = controller?.niriEngine?.liveStackDrop else { return }
        finishLiveStackDrop(in: drop.workspaceId)
    }

    func finishLiveStackDrop(in workspaceId: WorkspaceDescriptor.ID) {
        guard let controller,
              let engine = controller.niriEngine,
              let context = liveColumnContext(for: workspaceId)
        else { return }
        let finished = controller.workspaceManager.withNiriViewportState(for: workspaceId) { viewportState in
            engine.liveStackDropFinish(context: context, state: &viewportState)
        }
        if finished {
            recordLiveDragLayoutChange()
            refreshLiveColumnLayout(in: workspaceId, engine: engine)
        }
    }

    func recordLiveDragLayoutChange() {
        if liveCrossDisplayMove?.released == true {
            recordLiveCrossDisplayMove()
        }
        controller?.niriLayoutHandler.recordLayoutChange(since: state.liveDragLayoutStart)
        state.liveDragLayoutStart = nil
    }

    func handOverLiveColumnDrag() {
        cancelLiveColumnDrag()
        state.nativeTitleBarDrag?.liveDragHandedOver = true
    }

    func cancelLiveColumnDrag(refresh: Bool = true) {
        guard isLiveColumnDragActive else { return }
        state.liveDragLayoutStart = nil
        endLiveDragSession()
        state.nativeTitleBarDrag?.liveDragDeclined = true
        cancelLiveColumnMove(refresh: refresh)
        controller?.niriLayoutHandler.scheduleOverflowCheck()
    }

    private func cancelLiveColumnMove(refresh: Bool = true) {
        returnCarriedLiveColumnDragHome()
        guard let controller,
              let engine = controller.niriEngine,
              let move = engine.liveColumnMove,
              let context = liveColumnContext(for: move.workspaceId)
        else {
            controller?.niriEngine?.endLiveColumnMove()
            return
        }
        let cancelled = controller.workspaceManager.withNiriViewportState(for: move.workspaceId) { viewportState in
            engine.liveColumnMoveCancel(context: context, state: &viewportState)
        }
        if cancelled, refresh {
            refreshLiveColumnLayout(in: move.workspaceId, engine: engine)
        }
    }

    func endLiveDragSession() {
        if state.isMoving {
            controller?.layoutRefreshController.carriedWindowDrawStamp = nil
            clearMoveInteractionState()
            livePointer.location = nil
            NSCursor.arrow.set()
        } else {
            controller?.syncLiveDragPointerHold(active: false)
        }
        endLiveEdgeScroll()
        liveDragSession?.hoverTimer?.invalidate()
        liveDragSession?.followUp?.invalidate()
        liveDragSession = nil
        state.nativeTitleBarDrag?.liveDrag = false
        livePointer.samples = []
    }

    private func runLiveDropScroll() {
        guard let pending = state.liveDropScroll else { return }
        state.liveDropScroll = nil
        guard let engine = controller?.niriEngine, engine.liveColumnMove == nil else { return }
        traceLiveStrip("drop-scroll-before", in: pending.workspaceId, at: nil)
        scrollSelectionIntoView(pending.token, in: pending.workspaceId, engine: engine)
        traceLiveStrip("drop-scroll-after", in: pending.workspaceId, at: nil)
    }

    private func scrollSelectionIntoView(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine
    ) {
        guard let controller,
              let window = engine.findNode(for: token, in: workspaceId),
              controller.workspaceManager.niriViewportState(for: workspaceId).selectedNodeId == window.id,
              let context = liveColumnContext(for: workspaceId)
        else { return }
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { viewportState in
            engine.ensureSelectionVisible(node: window, context: context, state: &viewportState)
        }
        refreshLiveColumnLayout(in: workspaceId, engine: engine)
    }

    func refreshLiveColumnLayout(in workspaceId: WorkspaceDescriptor.ID, engine: NiriLayoutEngine) {
        guard let controller else { return }
        let refresh = controller.layoutRefreshController
        refresh.carriedWindowDrawStamp = nil
        refresh.requestLayoutCommandRelayout(affectedWorkspaceIds: [workspaceId])
        controller.niriLayoutHandler.startScrollAnimationIfNeeded(
            for: workspaceId,
            state: controller.workspaceManager.niriViewportState(for: workspaceId),
            engine: engine
        )
    }

    func hasPendingLiveColumnAnimation(
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine
    ) -> Bool {
        guard let controller else { return false }
        return hasPendingNiriAnimationWork(
            state: controller.workspaceManager.niriViewportState(for: workspaceId),
            driver: controller.workspaceManager.animationDriver,
            engine: engine,
            workspaceId: workspaceId
        )
    }

    func liveColumnContext(for workspaceId: WorkspaceDescriptor.ID) -> NiriInteractionContext? {
        guard let controller,
              let engine = controller.niriEngine,
              let monitor = controller.workspaceManager.monitor(for: workspaceId)
        else { return nil }
        return liveColumnContext(for: workspaceId, engine: engine, monitor: monitor, controller: controller)
    }

    func liveColumnContext(
        for workspaceId: WorkspaceDescriptor.ID, engine: NiriLayoutEngine, monitor: Monitor, controller: WMController
    ) -> NiriInteractionContext {
        let geometry = controller.niriInteractionGeometry(for: monitor)
        return NiriInteractionContext(
            workspaceId: workspaceId,
            motion: controller.motionPolicy.snapshot(),
            workingFrame: geometry.workingFrame,
            gaps: geometry.innerGap,
            orientation: resolvedNiriOrientation(engine: engine, workspaceId: workspaceId, monitor: monitor)
        )
    }
}

struct LiveCrossDisplayMove: ~Copyable {
    let unit: CrossDisplayDragUnit
    let originWorkspaceId: WorkspaceDescriptor.ID
    var workspaceId: WorkspaceDescriptor.ID
    var snapshots: [WorkspaceDescriptor.ID: LiveCrossDisplaySnapshot]?
    var released = false
}

extension MouseEventHandler {
    func carryLiveDragAcrossDisplays(
        at location: CGPoint,
        crossingTo targetWorkspaceId: WorkspaceDescriptor.ID? = nil
    ) -> Bool {
        guard let controller, let token = liveCrossDisplayToken,
              let entry = controller.workspaceManager.entry(for: token)
        else { return false }
        guard let target = targetWorkspaceId ?? liveCrossDisplayDestination(at: location, controller: controller)
        else { return liveCrossDisplayMove != nil }
        guard target != entry.workspaceId,
              targetWorkspaceId != nil || liveCrossDisplayMove != nil
        else { return false }
        let carriedWindow = liveDragSession?.carriedWindow
        let unit = liveCrossDisplayMove?.unit
            ?? liveCrossDisplayUnit(for: token, in: entry.workspaceId, controller: controller)
        guard let unit,
              let preflight = liveCrossDisplayDrop(
                  at: location, source: entry.workspaceId, unit: unit,
                  pullsTab: carriedWindow != nil, controller: controller
              ),
              let prepared = controller.crossDisplayDropPlan(for: preflight, unit: unit)
        else { return true }

        cancelLocalCrossDisplayDriver()
        guard let source = controller.workspaceManager.workspace(for: token) else {
            cancelLiveCrossDisplayMove()
            return true
        }
        let resolved: CrossDisplayDropPlan? = if source == preflight.sourceWorkspaceId {
            prepared
        } else if let drop = liveCrossDisplayDrop(
            at: location, source: source, unit: unit,
            pullsTab: carriedWindow != nil, controller: controller
        ) {
            controller.crossDisplayDropPlan(for: drop, unit: unit)
        } else { nil }
        guard let plan = resolved else {
            cancelLiveCrossDisplayMove()
            return true
        }
        applyLiveCrossDisplayDrop(plan, at: location, carriedWindow: carriedWindow, controller: controller)
        return true
    }

    private var liveCrossDisplayToken: WindowToken? {
        if let pull = liveDragSession?.carriedWindow { return pull.token }
        guard let drag = state.nativeTitleBarDrag, drag.liveDrag else { return nil }
        return drag.token
    }

    private func liveCrossDisplayDestination(
        at location: CGPoint,
        controller: borrowing WMController
    ) -> WorkspaceDescriptor.ID? {
        for monitor in controller.workspaceManager.monitors where monitor.frame.contains(location) {
            return controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id
        }
        return nil
    }

    private func applyLiveCrossDisplayDrop(
        _ plan: borrowing CrossDisplayDropPlan,
        at location: CGPoint,
        carriedWindow: MouseInputState.CarriedWindow?,
        controller: borrowing WMController
    ) {
        let drop = plan.drop
        let source = drop.sourceWorkspaceId
        if liveCrossDisplayMove == nil {
            liveCrossDisplayMove = LiveCrossDisplayMove(
                unit: plan.unit, originWorkspaceId: source, workspaceId: source, snapshots: [:]
            )
        }
        guard captureLiveCrossDisplayWorkspace(source), captureLiveCrossDisplayWorkspace(drop.workspaceId),
              controller.performLiveCrossDisplayDrop(plan)
        else {
            cancelLiveCrossDisplayMove()
            return
        }
        liveCrossDisplayMove?.workspaceId = drop.workspaceId
        state.nativeCrossDisplayMove = nil
        let region: CGRect? = switch plan.operation {
        case .swap: drop.previewFrame
        default: nil
        }
        guard startCrossDisplayDriver(
            for: plan.unit.activeToken, in: drop.workspaceId, at: location, holding: region,
            carriedWindow: carriedWindow
        )
        else {
            cancelLiveCrossDisplayMove()
            return
        }
        controller.layoutRefreshController.requestImmediateRelayout(
            reason: .interactiveGesture, affectedWorkspaceIds: [source, drop.workspaceId]
        )
    }

    private func liveCrossDisplayDrop(
        at location: CGPoint,
        source: WorkspaceDescriptor.ID,
        unit: borrowing CrossDisplayDragUnit,
        pullsTab: Bool,
        controller: borrowing WMController
    ) -> CrossDisplayDrop? {
        let token = unit.activeToken
        guard case let .crossDisplay(drop) = classifyMoveLocation(
            location, sourceToken: token, sourceWorkspaceId: source
        )
        else { return nil }
        if pullsTab { return tabPullCrossDisplayDrop(drop, at: location) }
        guard unit.isGroup else { return drop }
        let target: WindowToken
        switch drop.placement {
        case let .swap(token),
             let .niriStack(token, _): target = token
        default: return drop
        }
        let placement: CrossDisplayDrop.Placement
        let preview = drop.previewFrame
        guard let engine = controller.niriEngine,
              let window = engine.findNode(for: target, in: drop.workspaceId),
              let column = engine.findColumn(containing: window, in: drop.workspaceId),
              let index = engine.columnIndex(of: column, in: drop.workspaceId),
              let context = liveColumnContext(for: drop.workspaceId)
        else { return nil }
        let trailing = context.primaryCoordinate(of: location)
            >= context.primaryStart(of: drop.previewFrame) + context.primarySpan(of: drop.previewFrame) / 2
        placement = .niriNewColumn(durableIndex: index + (trailing ? 1 : 0))
        return CrossDisplayDrop(
            sourceToken: token, sourceWorkspaceId: source, workspaceId: drop.workspaceId,
            monitor: drop.monitor, placement: placement, previewFrame: preview
        )
    }

    private func liveCrossDisplayUnit(
        for token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        controller: borrowing WMController
    ) -> CrossDisplayDragUnit? {
        if liveDragSession?.carriedWindow?.token == token {
            return CrossDisplayDragUnit(tokens: [token], activeIndex: 0)
        }
        if let engine = controller.niriEngine, let move = engine.liveColumnMove,
           move.windowToken == token, move.isWholeColumn,
           let column = engine.liveDraggedColumn(for: move)
        {
            let windows = column.windowNodes
            guard let active = windows.firstIndex(where: { $0.token == token }) else { return nil }
            return CrossDisplayDragUnit(
                tokens: windows.reversed().map(\.token),
                activeIndex: windows.count - 1 - active
            )
        }
        return controller.crossDisplayDragUnit(for: token, in: workspaceId)
    }

    private func captureLiveCrossDisplayWorkspace(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard liveCrossDisplayMove?.snapshots?[workspaceId] == nil else { return true }
        guard let controller else { return false }
        let snapshot = controller.workspaceManager.withEngineMutationScope(in: workspaceId, source: .mouse) {
            controller.captureLiveCrossDisplayLayout(in: workspaceId)
        }
        guard let snapshot else { return false }
        liveCrossDisplayMove?.snapshots?[workspaceId] = snapshot
        return true
    }

    private func cancelLocalCrossDisplayDriver() {
        finishPendingLiveStackDrop()
        cancelLiveColumnDrag()
        state.liveDragLayoutStart = nil
    }

    private func startCrossDisplayDriver(
        for token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        at location: CGPoint,
        holding region: CGRect?,
        carriedWindow: MouseInputState.CarriedWindow?
    ) -> Bool {
        if var carriedWindow {
            return startCrossDisplayTabPull(&carriedWindow, in: workspaceId, at: location, holding: region)
        }
        guard let controller, var drag = state.nativeTitleBarDrag else { return false }
        drag.liveDragDeclined = false
        drag.liveDragHandedOver = false
        drag.canStartLiveNiriDrag = true
        state.nativeTitleBarDrag = drag
        guard let entry = controller.workspaceManager.entry(for: token),
              beginLiveColumnDragIfEligible(&drag, entry: entry)
        else { return false }
        state.nativeTitleBarDrag = drag
        return true
    }

    func finishLiveCrossDisplayMove(token: WindowToken, releaseFrame: CGRect? = nil) -> Bool {
        guard liveCrossDisplayMove?.unit.activeToken == token else { return false }
        liveCrossDisplayMove?.released = true
        let finished = finishLiveColumnDrag(
            token: token, releaseFrame: releaseFrame, startSize: state.nativeTitleBarDrag?.adoptionStartFrame?.size
        )
        if !finished {
            liveCrossDisplayMove?.released = false
            cancelLiveCrossDisplayMove()
        }
        return finished
    }

    func recordLiveCrossDisplayMove() {
        guard liveCrossDisplayMove?.released == true, let controller,
              var move = liveCrossDisplayMove.take(), let snapshots = move.snapshots.take()
        else { return }
        let source = move.originWorkspaceId
        let target = move.workspaceId
        controller.recordLiveCrossDisplayLayouts(consume snapshots)
        if source != target {
            controller.finishLiveDragAcrossDisplays(
                token: move.unit.activeToken, carrying: move.unit.tokens, from: source, to: target
            )
        }
    }

    func cancelLiveCrossDisplayMove() {
        guard liveCrossDisplayMove != nil else { return }
        if liveCrossDisplayMove?.released == true {
            finishPendingLiveStackDrop()
            recordLiveCrossDisplayMove()
            return
        }
        guard var move = liveCrossDisplayMove.take(), let snapshots = move.snapshots.take() else { return }
        cancelLocalCrossDisplayDriver()
        controller?.restoreLiveCrossDisplayLayouts(snapshots, into: move.originWorkspaceId)
    }
}

extension MouseEventHandler {
    func carryLiveColumnDrag(from sourceWorkspaceId: WorkspaceDescriptor.ID, at location: CGPoint) -> Bool {
        guard let controller,
              let targetWorkspaceId = liveStripWorkspace(at: location, requiringNiriEligibility: false),
              targetWorkspaceId != sourceWorkspaceId
        else { return liveCrossDisplayMove != nil }
        if liveCrossDisplayMove != nil || !controller.isNiriStrip(targetWorkspaceId) {
            return carryLiveDragAcrossDisplays(at: location, crossingTo: targetWorkspaceId)
        }
        guard !hasPendingNativeFullscreenTransition(at: location),
              !isPointerDisplayShowingFullscreenSpace(at: location),
              let engine = controller.niriEngine,
              let move = engine.liveColumnMove,
              let source = liveColumnContext(for: sourceWorkspaceId),
              let target = liveColumnContext(for: targetWorkspaceId),
              engine.liveColumnMoveCanCarry(from: source, to: target)
        else { return false }
        let observed = move.floatingFrame ?? controller.workspaceManager.entry(for: move.windowToken)
            .flatMap { $0.axRef.flatMap(nativeWindowFrameProvider) }
        let windowPrimarySpan: CGFloat? = if let observed { target.primarySpan(of: observed) } else { nil }
        endLiveEdgeScroll()
        cancelLiveHoverCheck()
        var carried: [WindowToken] = []
        controller.workspaceManager.withBatchedCrossWorkspaceDrop(
            into: targetWorkspaceId,
            niriWorkspaceIds: [sourceWorkspaceId, targetWorkspaceId]
        ) { viewports in
            carried = engine.liveColumnMoveCarry(
                cursor: location,
                windowPrimarySpan: windowPrimarySpan,
                from: source,
                to: target,
                viewports: &viewports
            )
            return carried.map { .init(token: $0, workspaceId: targetWorkspaceId) }
        }
        guard !carried.isEmpty else { return false }
        if source.orientation != target.orientation, liveDragSession?.carriedWindow == nil {
            liveDragSession?.referenceOffset = if let observed {
                target.primaryStart(of: observed) + target.primarySpan(of: observed) / 2
                    - target.primaryCoordinate(of: location)
            } else { nil }
        }
        refreshLiveColumnLayout(in: sourceWorkspaceId, engine: engine)
        refreshLiveColumnLayout(in: targetWorkspaceId, engine: engine)
        if let monitor = controller.workspaceManager.monitor(for: targetWorkspaceId) {
            holdLiveEdgeZone(startingAt: location, monitorFrame: monitor.frame, orientation: target.orientation)
            publishLiveDragHold(on: monitor, workspaceId: targetWorkspaceId)
        }
        traceLiveDrag("carried from=\(sourceWorkspaceId)", at: location)
        return true
    }

    func resumeHandedOverLiveColumnDrag(at location: CGPoint) {
        guard var drag = state.nativeTitleBarDrag,
              drag.liveDragHandedOver,
              !drag.liveDrag,
              liveStripWorkspace(at: location) != nil,
              let entry = controller?.workspaceManager.entry(for: drag.token)
        else { return }
        drag.liveDragHandedOver = false
        drag.liveDragDeclined = false
        guard beginLiveColumnDragIfEligible(&drag, entry: entry) else { return }
        state.nativeTitleBarDrag = drag
        traceLiveDrag("resumed after hand-over", at: location)
    }

    func traceLiveDrag(_ label: String, at location: CGPoint) {
        _ = (label, location)
    }

    func traceLiveStrip(_ label: String, in workspaceId: WorkspaceDescriptor.ID, at location: CGPoint?) {
        _ = (label, workspaceId, location)
    }

    func traceLiveStrip(
        _ label: String,
        in workspaceId: WorkspaceDescriptor.ID,
        at location: CGPoint?,
        strip: [LiveColumnMove.StripColumn],
        viewport: ViewportState
    ) {
        guard false,
              let controller,
              let engine = controller.niriEngine
        else { return }
        let move = engine.liveColumnMove
        let live = controller.workspaceManager.animationDriver.liveViewOffset(
            in: workspaceId,
            semanticOffset: viewport.viewOffset
        )
        let trace = LiveStripTrace(
            label: label,
            workspaceId: workspaceId,
            activeColumnIndex: viewport.activeColumnIndex,
            viewOffset: String(format: "%.0f", viewport.viewOffset),
            liveOffset: live.map { String(format: "%.0f", $0) },
            lock: move?.lockedTarget.map { lock in
                .init(
                    windowIds: engine.liveColumn(withId: lock.columnId, in: workspaceId)?.windowNodes
                        .map(\.token.windowId),
                    side: lock.side
                )
            },
            columns: strip.map { placed in
                .init(
                    windowIds: placed.column.windowNodes.map(\.token.windowId),
                    isHomeSpot: placed.column.isLiveHomeSpot,
                    isDropSpace: placed.column.isLiveDropSpace,
                    minX: Int(placed.minX),
                    maxX: Int(placed.maxX)
                )
            },
            phase: move?.phase
        )
        guard !label.hasPrefix("update") || trace != liveDragSession?.tracedView else { return }
        liveDragSession?.tracedView = trace
    }

    func returnCarriedLiveColumnDragHome() {
        guard let controller,
              let engine = controller.niriEngine,
              let move = engine.liveColumnMove,
              let carry = move.carry
        else { return }
        let originalWorkspaceId = carry.originalWorkspaceId
        var workspaceIds = [move.workspaceId]
        for workspaceId in carry.visitedStrips.map(\.workspaceId) + [originalWorkspaceId]
            where !workspaceIds.contains(workspaceId)
        {
            workspaceIds.append(workspaceId)
        }
        let contexts = Dictionary(uniqueKeysWithValues: workspaceIds.compactMap { workspaceId in
            liveColumnContext(for: workspaceId).map { (workspaceId, $0) }
        })
        controller.workspaceManager.withBatchedCrossWorkspaceDrop(
            into: originalWorkspaceId,
            niriWorkspaceIds: workspaceIds
        ) { viewports in
            engine.liveColumnMoveReturnHome(contexts: contexts, viewports: &viewports)
                .map { .init(token: $0, workspaceId: originalWorkspaceId) }
        }
        for workspaceId in workspaceIds {
            refreshLiveColumnLayout(in: workspaceId, engine: engine)
        }
    }

    func hasOtherLiveDisplay(than context: NiriInteractionContext) -> Bool {
        guard let controller else { return false }
        let manager = controller.workspaceManager
        return manager.monitors.contains { monitor in
            guard let other = manager.activeWorkspaceOrFirst(on: monitor.id)?.id, other != context.workspaceId else {
                return false
            }
            return true
        }
    }

    private func liveStripWorkspace(
        at location: CGPoint,
        requiringNiriEligibility: Bool = true
    ) -> WorkspaceDescriptor.ID? {
        guard let controller,
              let monitor = controller.workspaceManager.monitors.first(where: { $0.frame.contains(location) }),
              let workspaceId = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id,
              !requiringNiriEligibility || controller.isNiriStrip(workspaceId),
              !requiringNiriEligibility || !hasPendingNativeFullscreenTransition(at: location),
              !requiringNiriEligibility || !isPointerDisplayShowingFullscreenSpace(at: location)
        else { return nil }
        return workspaceId
    }
}

extension MouseEventHandler {
    func liveDragReference(_ location: CGPoint, orientation: Monitor.Orientation = .horizontal) -> CGPoint {
        guard liveDragSession?.carriedWindow == nil || state.isMoving,
              liveDragSession?.edgeScroll == nil,
              let offset = liveDragSession?.referenceOffset
        else { return location }
        let primary = orientation == .horizontal ? location.x : location.y
        var adjusted = primary + offset
        if let display = controller?.workspaceManager.monitors.first(where: { $0.frame.contains(location) })?.frame {
            let start = orientation == .horizontal ? display.minX : display.minY
            let end = orientation == .horizontal ? display.maxX : display.maxY
            let toEdge = max(0, min(primary - start, end - primary))
            let ease = abs(offset) > 0 ? min(1, toEdge / abs(offset)) : 1
            adjusted = min(max(primary + offset * ease, start), end - 1)
        }
        return orientation == .horizontal
            ? CGPoint(x: adjusted, y: location.y)
            : CGPoint(x: location.x, y: adjusted)
    }

    func liveDragWindowMidX(_ location: CGPoint, orientation: Monitor.Orientation = .horizontal) -> CGFloat? {
        guard liveDragSession?.carriedWindow == nil || state.isMoving,
              let offset = liveDragSession?.referenceOffset else { return nil }
        return (orientation == .horizontal ? location.x : location.y) + offset
    }

    func recordLivePointerSample(_ location: CGPoint) {
        let now = liveDragClock()
        let window = MoveConfiguration.liveSlowDownWindow
        livePointer.samples.append(.init(location: location, time: now))
        while livePointer.samples.count > 1, livePointer.samples[1].time <= now - window {
            livePointer.samples.removeFirst()
        }
    }

    func livePointerHasSlowed(at now: TimeInterval) -> Bool {
        guard let current = livePointer.samples.last,
              let earlier = livePointer.samples.last(where: {
                  $0.time <= now - MoveConfiguration.liveSlowDownWindow + 0.005
              })
        else { return false }
        let moved = hypot(current.location.x - earlier.location.x, current.location.y - earlier.location.y)
        return moved < MoveConfiguration.liveSlowDownDistance
    }

    func livePointerStopCheckDelay(at now: TimeInterval) -> TimeInterval? {
        guard let last = livePointer.samples.last else { return nil }
        let delay = last.time + MoveConfiguration.liveSlowDownWindow - now
        return delay > 0.005 ? delay : nil
    }

    func pointerHasLeft(_ monitor: Monitor, at location: CGPoint) -> Bool {
        let monitors = controller?.workspaceManager.monitors ?? []
        if monitors.contains(where: { $0.id != monitor.id && $0.frame.contains(location) }) { return true }
        let frame = monitor.frame
        return location.x < frame.minX || location.x > frame.maxX
            || location.y < frame.minY || location.y > frame.maxY
    }
}

extension MouseEventHandler {
    var isLiveEdgeScrolling: Bool {
        liveDragSession?.edgeScroll?.isScrolling == true
    }

    func trackLiveEdgeZone(
        at location: CGPoint,
        monitorFrame: CGRect,
        orientation: Monitor.Orientation = .horizontal
    ) {
        guard let edge = liveEdgeZone(containing: location, monitorFrame: monitorFrame, orientation: orientation) else {
            controller?.niriEngine?.liveColumnMovePointerInEdgeZone(false)
            controller?.niriEngine?.liveColumnMoveEdgeScrolls(toward: nil)
            clearLiveEdgeZone()
            return
        }
        controller?.niriEngine?.liveColumnMovePointerInEdgeZone(true)
        let primary = orientation == .horizontal ? location.x : location.y
        if let hold = liveDragSession?.edgeZoneHold, hold.edge == edge, !hold.isPassed(by: primary) { return }
        liveDragSession?.edgeZoneHold = nil
        guard liveDragSession?.edgeScroll?.edge != edge else { return }
        endLiveEdgeScroll()
        controller?.niriEngine?.liveColumnMoveEdgeScrolls(toward: nil)
        guard let engine = controller?.niriEngine, let workspaceId = engine.liveColumnMove?.workspaceId else { return }
        let timer = scheduleLiveDragTimer(after: MoveConfiguration.liveEdgeScrollDelay) { [weak self] in
            self?.startLiveEdgeScrollIfDue()
        }
        liveDragSession?.edgeScroll = .init(
            edge: edge,
            workspaceId: workspaceId,
            enteredAt: liveDragClock(),
            delayTimer: timer
        )
    }

    func holdLiveEdgeZone(
        startingAt location: CGPoint,
        monitorFrame: CGRect,
        orientation: Monitor.Orientation = .horizontal
    ) {
        liveDragSession?.edgeZoneHold = liveEdgeZone(
            containing: location,
            monitorFrame: monitorFrame,
            orientation: orientation
        )
        .map { .init(edge: $0, primaryPosition: orientation == .horizontal ? location.x : location.y) }
    }

    func startLiveEdgeScrollIfDue() {
        guard var edgeScroll = liveDragSession?.edgeScroll,
              !edgeScroll.isScrolling,
              !edgeScroll.hopping,
              !edgeScroll.hopsDone,
              isLiveColumnDragActive,
              let controller,
              let engine = controller.niriEngine,
              let move = engine.liveColumnMove,
              move.phase == .dragging || move.home != .stackSlot,
              liveDragClock() - edgeScroll.enteredAt >= MoveConfiguration.liveEdgeScrollDelay - 0.005,
              let context = liveColumnContext(for: move.workspaceId)
        else { return }

        let workspaceId = move.workspaceId
        if move.home != .stackSlot {
            if move.phase == .settling {
                engine.liveColumnMoveSettled()
            }
            edgeScroll.hopping = true
            liveDragSession?.edgeScroll = edgeScroll
            runLiveEdgeHop()
            return
        }
        guard let limit = engine.liveEdgeScrollLimit(
            towardTrailingEdge: edgeScroll.edge == .trailing,
            context: context,
            state: controller.workspaceManager.niriViewportState(for: workspaceId)
        ) else { return }
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { viewportState in
            viewportState.edgeScrollOffset(to: limit, speed: MoveConfiguration.liveEdgeScrollSpeed)
        }
        edgeScroll.isScrolling = true
        edgeScroll.strip = nil
        liveDragSession?.edgeScroll = edgeScroll
        engine.liveColumnMoveEdgeScrolls(toward: edgeScroll.edge == .trailing ? .after : .before)
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { viewportState in
            _ = engine.liveColumnMoveCloseLandingForEdgeScroll(context: context, state: &viewportState)
        }
        controller.layoutRefreshController.startScrollAnimation(for: workspaceId, forGesture: true)
    }

    func runLiveEdgeHop() {
        guard var edgeScroll = liveDragSession?.edgeScroll,
              edgeScroll.hopping,
              isLiveColumnDragActive,
              let controller,
              let engine = controller.niriEngine,
              let move = engine.liveColumnMove,
              let context = liveColumnContext(for: move.workspaceId)
        else { return }
        let workspaceId = move.workspaceId
        let towardTrailingEdge = edgeScroll.edge == .trailing
        engine.liveColumnMoveEdgeScrolls(toward: towardTrailingEdge ? .after : .before)
        let hopped = controller.workspaceManager.withNiriViewportState(
            for: workspaceId,
            committingIf: { $0 != nil },
            { engine.liveColumnMoveHop(towardTrailingEdge: towardTrailingEdge, context: context, state: &$0) }
        )
        guard hopped != nil else {
            edgeScroll.hopping = false
            edgeScroll.hopsDone = true
            liveDragSession?.edgeScroll = edgeScroll
            return
        }
        refreshLiveColumnLayout(in: workspaceId, engine: engine)
        liveDragSession?.edgeScroll?.delayTimer?.invalidate()
        liveDragSession?.edgeScroll?.delayTimer = nil
        if !hasPendingLiveColumnAnimation(in: workspaceId, engine: engine)
            || livePointerIsOverTheGap(in: workspaceId, engine: engine, at: CACurrentMediaTime())
        {
            startLiveEdgeHopInterval()
        }
    }

    func startLiveEdgeHopInterval() {
        guard let edgeScroll = liveDragSession?.edgeScroll, edgeScroll.hopping, edgeScroll.delayTimer == nil
        else { return }
        liveDragSession?.edgeScroll?.delayTimer = scheduleLiveDragTimer(
            after: MoveConfiguration.liveEdgeHopInterval
        ) { [weak self] in
            self?.runNextLiveEdgeHop()
        }
    }

    private func startLiveEdgeHopIntervalIfThePointerIsOverTheGap(
        in workspaceId: WorkspaceDescriptor.ID,
        at time: TimeInterval
    ) {
        guard let edgeScroll = liveDragSession?.edgeScroll,
              edgeScroll.hopping,
              edgeScroll.delayTimer == nil,
              edgeScroll.workspaceId == workspaceId,
              let engine = controller?.niriEngine,
              livePointerIsOverTheGap(in: workspaceId, engine: engine, at: time)
        else { return }
        startLiveEdgeHopInterval()
    }

    private func livePointerIsOverTheGap(
        in workspaceId: WorkspaceDescriptor.ID,
        engine: NiriLayoutEngine,
        at time: TimeInterval
    ) -> Bool {
        guard let controller,
              let move = engine.liveColumnMove,
              let gap = engine.liveDropSpace(for: move),
              let pointer = livePointer.location,
              let context = liveColumnContext(for: workspaceId)
        else { return false }
        var probe = controller.workspaceManager.niriViewportState(for: workspaceId)
        probe.viewOffset = controller.workspaceManager.animationDriver.liveViewOffset(
            in: workspaceId,
            semanticOffset: probe.viewOffset,
            at: time
        ) ?? probe.viewOffset
        let strip = engine.liveColumnStrip(context: context, state: probe)
            .filter { $0.maxX > $0.minX || $0.column === gap }
        guard let index = strip.firstIndex(where: { $0.column === gap }) else { return false }
        let shift: (LiveColumnMove.StripColumn) -> CGFloat = {
            context.primaryCoordinate(of: $0.column.renderOffset(at: time))
        }
        let before = strip[..<index].last.map { $0.maxX + shift($0) } ?? -.infinity
        let after = strip[(index + 1)...].first.map { $0.minX + shift($0) } ?? .infinity
        let primary = context.primaryCoordinate(of: pointer)
        return before <= primary && primary < after
    }

    private func hiddenColumnIds(in workspaceId: WorkspaceDescriptor.ID, engine: NiriLayoutEngine) -> String {
        engine.columns(in: workspaceId)
            .filter { column in
                !column.isLiveDropSpace && !column.isLiveHomeSpot
                    && engine.projectedWindows(in: column, workspaceId: workspaceId).isEmpty
            }
            .map(\.traceWindowIds)
            .joined(separator: ",")
    }

    private func runNextLiveEdgeHop() {
        liveDragSession?.edgeScroll?.delayTimer = nil
        guard liveDragSession?.edgeScroll?.hopping == true,
              let engine = controller?.niriEngine,
              let move = engine.liveColumnMove
        else { return }
        if move.phase == .settling {
            engine.liveColumnMoveSettled()
        }
        runLiveEdgeHop()
    }

    func handleLiveEdgeScrollTick(in workspaceId: WorkspaceDescriptor.ID, at time: TimeInterval) {
        startLiveEdgeHopIntervalIfThePointerIsOverTheGap(in: workspaceId, at: time)
        guard isLiveEdgeScrolling,
              let controller,
              let engine = controller.niriEngine,
              let move = engine.liveColumnMove,
              move.workspaceId == workspaceId,
              let location = livePointer.location
        else { return }

        guard !controller.workspaceManager.animationDriver.hasEdgeScroll(in: workspaceId)
            || liveEdgeScrollReachesColumn(
                at: location,
                time: time,
                engine: engine,
                workspaceId: workspaceId
            )
        else { return }
        stopLiveEdgeScroll(at: time)
        updateLiveColumnDrag(at: location, immediate: true)
    }

    func liveEdgeScrollReachesColumn(
        at location: CGPoint,
        time: TimeInterval,
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let controller else { return false }
        var probe = controller.workspaceManager.niriViewportState(for: workspaceId)
        probe.viewOffset = controller.workspaceManager.animationDriver.liveViewOffset(
            in: workspaceId,
            semanticOffset: probe.viewOffset,
            at: time
        ) ?? probe.viewOffset
        guard let strip = liveEdgeScrollStrip(at: probe, engine: engine, workspaceId: workspaceId) else { return false }
        return engine.liveColumnMoveWouldChange(cursor: location, strip: strip.columns, context: strip.context)
    }

    private func liveEdgeScrollStrip(
        at viewport: ViewportState,
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID
    ) -> (columns: [LiveColumnMove.StripColumn], context: NiriInteractionContext)? {
        if let cached = liveDragSession?.edgeScroll?.strip, let context = liveDragSession?.edgeScroll?.stripContext {
            let shift = cached.viewOffset - viewport.viewOffset
            let columns = cached.columns.map { LiveColumnMove.StripColumn(
                column: $0.column,
                minX: $0.minX + shift,
                maxX: $0.maxX + shift
            ) }
            return (columns, context)
        }
        guard let context = liveColumnContext(for: workspaceId) else { return nil }
        let columns = engine.liveColumnStrip(context: context, state: viewport)
        liveDragSession?.edgeScroll?.strip = (columns, viewport.viewOffset)
        liveDragSession?.edgeScroll?.stripContext = context
        return (columns, context)
    }

    func stopLiveEdgeScroll(at time: TimeInterval = CACurrentMediaTime()) {
        guard let workspaceId = liveDragSession?.edgeScroll?.workspaceId, isLiveEdgeScrolling else { return }
        liveDragSession?.edgeScroll?.isScrolling = false
        guard let controller else { return }
        let driver = controller.workspaceManager.animationDriver
        guard driver.hasEdgeScroll(in: workspaceId) else { return }
        controller.workspaceManager.withNiriViewportState(for: workspaceId) { viewportState in
            let live = driver.liveViewOffset(in: workspaceId, semanticOffset: viewportState.viewOffset, at: time)
            viewportState.jumpOffset(to: live ?? viewportState.viewOffset)
        }
    }

    func clearLiveEdgeZone() {
        liveDragSession?.edgeZoneHold = nil
        endLiveEdgeScroll()
    }

    func publishLiveDragHold(on _: Monitor, workspaceId _: WorkspaceDescriptor.ID) {}

    func publishLiveDragHold(
        on _: Monitor,
        strip _: [LiveColumnMove.StripColumn],
        context _: NiriInteractionContext,
        state _: ViewportState
    ) {}

    func endLiveEdgeScroll() {
        stopLiveEdgeScroll()
        liveDragSession?.edgeScroll?.delayTimer?.invalidate()
        liveDragSession?.edgeScroll = nil
    }

    private func liveEdgeZone(
        containing location: CGPoint,
        monitorFrame: CGRect,
        orientation: Monitor.Orientation
    ) -> MouseInputState.LiveEdge? {
        guard controller?.niriEngine != nil else { return nil }
        let span = orientation == .horizontal ? monitorFrame.width : monitorFrame.height
        let start = orientation == .horizontal ? monitorFrame.minX : monitorFrame.minY
        let end = orientation == .horizontal ? monitorFrame.maxX : monitorFrame.maxY
        let primary = orientation == .horizontal ? location.x : location.y
        let width = MoveConfiguration.liveEdgeZoneWidth(forDisplayWidth: span)
        if primary < start + width { return .leading }
        if primary >= end - width { return .trailing }
        return nil
    }
}

extension MouseEventHandler {
    func tabPullCrossDisplayDrop(_ drop: CrossDisplayDrop, at _: CGPoint) -> CrossDisplayDrop {
        guard case let .swap(target) = drop.placement else { return drop }
        return CrossDisplayDrop(
            sourceToken: drop.sourceToken, sourceWorkspaceId: drop.sourceWorkspaceId,
            workspaceId: drop.workspaceId, monitor: drop.monitor,
            placement: .niriStack(target: target, after: true), previewFrame: drop.previewFrame
        )
    }

    func startCrossDisplayTabPull(
        _ pull: inout MouseInputState.CarriedWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        at location: CGPoint,
        holding _: CGRect?
    ) -> Bool {
        guard let controller else { return false }
        let frame = pull.startFrame.offsetBy(
            dx: location.x - pull.anchorLocation.x, dy: location.y - pull.anchorLocation.y
        )
        guard let engine = controller.niriEngine, let context = liveColumnContext(for: workspaceId),
              let window = engine.findNode(for: pull.token, in: workspaceId),
              let column = engine.findColumn(containing: window, in: workspaceId)
        else { return false }
        let began = controller.workspaceManager.withNiriViewportState(for: workspaceId) { state in
            guard engine.liveColumnMoveBegin(
                windowId: window.id, windowToken: pull.token, pullsTab: column.isTabbed, canCarry: true,
                context: context, state: &state
            ) else { return false }
            engine.liveColumnMove?.floatingFrame = frame
            return true
        }
        guard began else { return false }
        liveDragSession = .init(carriedWindow: pull)
        if let monitor = controller.workspaceManager.monitor(for: workspaceId) {
            holdLiveEdgeZone(startingAt: location, monitorFrame: monitor.frame, orientation: context.orientation)
        }
        controller.syncLiveDragPointerHold(active: true)
        return true
    }
}
