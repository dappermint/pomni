// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension NiriLayoutHandler {
    func focusPreviousInNiri(observation: CommandFocusObservation) {
        guard let controller else { return }
        guard let engine = controller.niriEngine else { return }
        guard let wsId = controller.activeWorkspace()?.id else { return }
        let anchor = focusHistoryAnchor(
            controller: controller,
            engine: engine,
            fallbackWorkspaceId: wsId,
            observation: observation
        )
        if let anchor {
            _ = controller.workspaceManager.rememberFocus(
                anchor.token,
                in: anchor.workspaceId
            )
            if let nodeId = anchor.nodeId {
                controller.workspaceManager.withEngineMutationScope {
                    engine.updateFocusTimestamp(for: nodeId, in: anchor.workspaceId)
                }
            }
            if let target = controller.workspaceManager.mostRecentlyFocusedTiledToken(excluding: anchor.token),
               let targetWorkspaceId = controller.workspaceManager.entry(for: target)?.workspaceId,
               controller.windowActionHandler.navigateToWindowInternal(
                   token: target,
                   workspaceId: targetWorkspaceId
               )
            {
                return
            }
            if anchor.representsCurrentFocus {
                _ = focusGloballyPreviousNiriWindowIfNeeded(
                    controller: controller,
                    engine: engine,
                    anchor: anchor
                )
                return
            }
        }
        if focusGloballyPreviousNiriWindowIfNeeded(
            controller: controller,
            engine: engine,
            anchor: anchor
        ) {
            return
        }

        focusPreviousInCurrentNiriWorkspace(
            controller: controller,
            engine: engine,
            workspaceId: wsId
        )
    }

    private func focusPreviousInCurrentNiriWorkspace(
        controller: WMController,
        engine: NiriLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else { return }
        var state = controller.workspaceManager.niriViewportState(for: workspaceId)
        let motion = controller.motionPolicy.snapshot()
        let workingFrame = controller.niriWorkingFrame(for: monitor)
        let gaps = controller.innerGap(for: monitor)
        let orientation = controller.settings.monitors.effectiveOrientation(for: monitor)
        let context = NiriInteractionContext(
            workspaceId: workspaceId,
            motion: motion,
            workingFrame: workingFrame,
            gaps: gaps,
            orientation: orientation
        )

        let previousWindow = controller.workspaceManager.withEngineMutationScope { () -> NiriWindow? in
            if let selected = engine.reconcileProjectedSelection(state: &state, in: workspaceId) {
                let currentId = selected.id
                engine.updateFocusTimestamp(for: currentId, in: workspaceId)
                engine.activateWindow(currentId, in: workspaceId)
            }

            return engine.focusPrevious(
                currentNodeId: state.selectedNodeId,
                context: context,
                state: &state,
                limitToWorkspace: true
            )
        }
        guard let previousWindow else { return }

        controller.niriLayoutHandler.activateNode(
            previousWindow, in: workspaceId, state: &state,
            options: .init(
                ensureVisible: false,
                updateTimestamp: false,
                layoutRefresh: false,
                axFocus: false,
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
        controller.niriLayoutHandler.focusSelectedWindowAndRequestRelayout(in: workspaceId)

        if controller.workspaceManager.animationDriver.hasMotion(in: workspaceId) {
            controller.layoutRefreshController.startScrollAnimation(for: workspaceId)
        }
    }

    private func focusGloballyPreviousNiriWindowIfNeeded(
        controller: WMController,
        engine: NiriLayoutEngine,
        anchor: FocusHistoryAnchor?
    ) -> Bool {
        guard let anchor,
              let nodeId = anchor.nodeId,
              !controller.workspaceManager.isWindowSuppressedByMacOS(anchor.token),
              let target = engine.findMostRecentlyFocusedWindow(excluding: nodeId, in: nil),
              let targetWorkspaceId = controller.workspaceManager.entry(for: target.token)?.workspaceId,
              targetWorkspaceId != anchor.workspaceId
        else {
            return false
        }

        controller.workspaceManager.withEngineMutationScope {
            engine.updateFocusTimestamp(for: nodeId, in: anchor.workspaceId)
            engine.activateWindow(nodeId, in: anchor.workspaceId)
        }
        controller.windowActionHandler.navigateToWindowInternal(
            token: target.token,
            workspaceId: targetWorkspaceId
        )
        return true
    }

    private func focusHistoryAnchor(
        controller: WMController,
        engine: NiriLayoutEngine,
        fallbackWorkspaceId: WorkspaceDescriptor.ID,
        observation: CommandFocusObservation
    ) -> FocusHistoryAnchor? {
        let frontmostPid = observation.frontmostAppPidProvider?()
            ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        let observedToken = observation.frontmostFocusedWindowTokenProvider?()
            ?? frontmostPid.flatMap { controller.axEventHandler.focusedWindowToken(for: $0) }

        if let observedToken,
           let entry = controller.workspaceManager.entry(for: observedToken),
           !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token)
        {
            return FocusHistoryAnchor(
                workspaceId: entry.workspaceId,
                token: observedToken,
                nodeId: engine.findNode(for: observedToken, in: entry.workspaceId)?.id,
                representsCurrentFocus: true
            )
        }

        if let token = controller.workspaceManager.selectedManagedToken,
           let entry = controller.workspaceManager.entry(for: token),
           !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token)
        {
            return FocusHistoryAnchor(
                workspaceId: entry.workspaceId,
                token: token,
                nodeId: engine.findNode(for: token, in: entry.workspaceId)?.id,
                representsCurrentFocus: true
            )
        }

        let selectedNodeId = controller.workspaceManager
            .niriViewportState(for: fallbackWorkspaceId)
            .selectedNodeId
        guard let selectedNodeId,
              let node = engine.findNode(by: selectedNodeId, in: fallbackWorkspaceId) as? NiriWindow,
              !engine.isExcludedFromProjection(node.token, in: fallbackWorkspaceId)
        else {
            return nil
        }
        return FocusHistoryAnchor(
            workspaceId: fallbackWorkspaceId,
            token: node.token,
            nodeId: node.id,
            representsCurrentFocus: false
        )
    }

    private struct FocusHistoryAnchor {
        let workspaceId: WorkspaceDescriptor.ID
        let token: WindowToken
        let nodeId: NodeId?
        let representsCurrentFocus: Bool
    }
}

@MainActor
struct CommandFocusObservation {
    let frontmostAppPidProvider: (() -> pid_t?)?
    let frontmostFocusedWindowTokenProvider: (() -> WindowToken?)?
}

struct NiriLayoutDiffContext {
    let engine: NiriLayoutEngine
    let workspaceId: WorkspaceDescriptor.ID
    let canRestoreHiddenWorkspaceWindows: Bool
    let reassertHidden: Bool
    var excludedTokens: Set<WindowToken> = []
    var pendingParkWindowIds: Set<Int> = []
    var settledContext: (monitor: LayoutMonitorSnapshot, state: ViewportState)?
    var navigation: SpringAnimation.Navigation = .none
    var allowsPostConfirmationReversion = false
}

extension NiriLayoutHandler {
    func computeLayoutPlan(
        pass: NiriLayoutPass,
        state: ViewportState,
        selection: (viewportNeedsRecalc: Bool, rememberedFocusToken: WindowToken?),
        arrival: ArrivalContext,
        snapshot: NiriWorkspaceSnapshot,
        firstProjection: consuming [NiriProjectedColumn]? = nil
    ) -> WorkspaceLayoutPlan {
        let rememberedFocusToken = arrival.rememberedFocusToken ?? selection.rememberedFocusToken
        let stripStationary = relayoutStripIsStationary(pass: pass, state: state, snapshot: snapshot)
        let windowAxes = stripStationary ? pass.engine.windowAnimationAxes(in: pass.wsId) : []
        var isSettled = stripStationary && windowAxes.isEmpty
        var (frames, hiddenHandles) = calculateRelayoutFrames(
            pass: pass, state: state, snapshot: snapshot,
            isSettled: isSettled, edgeTuck: stripStationary ? .windowAnimations(windowAxes) : .settledOnly,
            projection: consume firstProjection
        )

        var directives = relayoutAnimationDirectives(
            pass: pass, state: state, snapshot: snapshot,
            viewportNeedsRecalc: selection.viewportNeedsRecalc, arrival: arrival
        )

        let updatedAxes = stripStationary && pass.motion.animationsEnabled
            ? pass.engine.windowAnimationAxes(in: pass.wsId) : []
        if pass.motion.animationsEnabled, stripStationary
            ? !updatedAxes.isEmpty : pass.engine.hasAnyWindowAnimationsRunning(in: pass.wsId)
        {
            isSettled = false
            (frames, hiddenHandles) = calculateRelayoutFrames(
                pass: pass, state: state, snapshot: snapshot, isSettled: isSettled,
                edgeTuck: stripStationary ? .windowAnimations(updatedAxes) : .settledOnly,
                animationTime: pass.engine.animationClock?.now() ?? CACurrentMediaTime()
            )
        }
        let diff = relayoutDiff(
            (frames, hiddenHandles), pass: pass, state: state, snapshot: snapshot, isSettled: isSettled
        )
        let hasPendingAnimationWork = completeAnimationDirectives(&directives, pass: pass, state: state)
        return WorkspaceLayoutPlan(
            workspaceId: pass.wsId,
            monitor: snapshot.monitor,
            sessionPatch: WorkspaceSessionPatch(
                workspaceId: pass.wsId,
                viewportState: state,
                rememberedFocusToken: rememberedFocusToken,
                plannedSeq: snapshot.plannedSeq
            ),
            diff: diff,
            animationDirectives: directives,
            isActiveWorkspace: snapshot.isActiveWorkspace,
            isSlideInFlight: hasPendingAnimationWork
        )
    }

    private func relayoutStripIsStationary(
        pass: NiriLayoutPass, state: ViewportState, snapshot: NiriWorkspaceSnapshot
    ) -> Bool {
        let animatesRemoval = pass.motion.animationsEnabled && snapshot.removalSeed?.oldFrames.isEmpty == false
        return !animatesRemoval && !state.hasPendingOffsetAnimation
            && controller?.workspaceManager.animationDriver.hasMotion(in: pass.wsId) == false
            && !pass.engine.hasAnyColumnAnimationsRunning(in: pass.wsId)
    }

    private func relayoutDiff(
        _ layout: (frames: [WindowToken: CGRect], hiddenHandles: [WindowToken: HideSide]),
        pass: NiriLayoutPass,
        state: ViewportState,
        snapshot: NiriWorkspaceSnapshot,
        isSettled: Bool
    ) -> WorkspaceLayoutDiff {
        var diff = layoutDiff(
            windows: snapshot.windows,
            frames: layout.frames,
            hiddenHandles: layout.hiddenHandles,
            context: NiriLayoutDiffContext(
                engine: pass.engine,
                workspaceId: pass.wsId,
                canRestoreHiddenWorkspaceWindows: snapshot.isActiveWorkspace,
                reassertHidden: true,
                excludedTokens: snapshot.excludedTokens,
                settledContext: isSettled ? (snapshot.monitor, state) : nil,
                navigation: !isSettled && snapshot.isActiveWorkspace
                    && !pass.engine.hasWidthPresetRechecks && hasScrollAnimation(for: pass.wsId)
                    ? controller?.workspaceManager.animationDriver.navigationSpring(in: pass.wsId) ?? .none : .none
            )
        )
        diff.parksFullWidthNeighbors = pass.engine.layoutPool.parksFullWidthNeighbors
        diff.edgeHiddenFrames = edgeHiddenFrames(engine: pass.engine, snapshot: snapshot)
        return diff
    }

    func edgeHiddenFrames(engine: NiriLayoutEngine, snapshot: NiriWorkspaceSnapshot) -> [WindowToken: CGRect] {
        engine.layoutPool.edgeHiddenFrames.filter { token, _ in
            snapshot.windows.contains { $0.token == token && !$0.isNativeFullscreenSuspended }
                && !snapshot.excludedTokens.contains(token)
        }
    }

    @inline(never)
    func layoutDiff(
        windows: [LayoutWindowSnapshot],
        frames: [WindowToken: CGRect],
        hiddenHandles: [WindowToken: HideSide],
        context: NiriLayoutDiffContext
    ) -> WorkspaceLayoutDiff {
        var diff: WorkspaceLayoutDiff
        if context.navigation != .none, let controller {
            diff = layoutDiff(
                windows: windows, frames: frames, hiddenHandles: hiddenHandles,
                context: context, movingAX: controller.axManager
            )
        } else {
            diff = layoutDiff(
                windows: windows, frames: frames, hiddenHandles: hiddenHandles, context: context, movingAX: nil
            )
        }
        if context.engine.hasWidthPresetRechecks {
            applyWidthPresetRechecks(to: &diff.frameChanges, context: context)
        }
        return diff
    }

    private func layoutDiff(
        windows: [LayoutWindowSnapshot], frames: [WindowToken: CGRect],
        hiddenHandles: [WindowToken: HideSide], context: NiriLayoutDiffContext, movingAX: AXManager?
    ) -> WorkspaceLayoutDiff {
        var diff = WorkspaceLayoutDiff()
        diff.frameChanges.reserveCapacity(windows.count)
        let workspace = context.engine.states[context.workspaceId]
        let liveDrag = projectedFloatingWindow(engine: context.engine, in: context.workspaceId)
        for window in windows {
            let token = window.token
            if window.isNativeFullscreenSuspended {
                appendNativeFullscreenSlot(
                    window, frames: frames, hiddenHandles: hiddenHandles, context: context, diff: &diff
                )
                continue
            }
            if let liveDrag, liveDrag.token == token {
                appendLiveFloatingFrame(
                    liveDrag.floatingFrame, for: window, in: workspace, context: context, diff: &diff
                )
                continue
            }
            if context.excludedTokens.contains(token) { continue }
            let previousOffscreenSide = window.hiddenState?.offscreenSide
            if let side = hiddenHandles[token] {
                if previousOffscreenSide != side || context.reassertHidden
                    || context.pendingParkWindowIds.contains(token.windowId)
                {
                    diff.visibilityChanges.append(.hide(token, side: side))
                }
                continue
            }
            if previousOffscreenSide != nil, frames[token] != nil {
                diff.visibilityChanges.append(.show(token))
            }
            if context.canRestoreHiddenWorkspaceWindows, let hidden = window.hiddenState, hidden.workspaceInactive {
                diff.restoreChanges.append(.init(token: token, hiddenState: hidden))
            }
            guard let frame = frames[token] else { continue }
            let node = workspace?.nodesByToken[token]
            if let movingAX, window.hiddenState == nil, node?.sizingMode == .normal,
               movingAX.animationFrameComponents(for: token.windowId, targetFrame: frame) == .position
            {
                var move = LayoutFrameChange(token: token, frame: frame, components: .position, forceApply: false)
                move.isForwardNavigationSample = context.navigation == .forward
                diff.frameChanges.append(move)
            } else {
                var single = context
                single.allowsPostConfirmationReversion = frames.count == 1 && window.layoutReason == .standard
                    && context.engine.effectiveSingleWindowFit(in: context.workspaceId).mode == .fill
                diff.frameChanges.append(layoutFrameChange(token: token, frame: frame, node: node, context: single))
            }
        }
        return diff
    }

    private func projectedFloatingWindow(
        engine: NiriLayoutEngine,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> (token: WindowToken, floatingFrame: CGRect?)? {
        if let liveDrag = engine.liveDraggedWindow(in: workspaceId) { return liveDrag }
        guard let move = engine.interactiveMove, move.workspaceId == workspaceId,
              let frame = move.floatingFrame
        else { return nil }
        return (move.windowToken, frame)
    }

    private func appendLiveFloatingFrame(
        _ floating: CGRect?,
        for window: LayoutWindowSnapshot,
        in workspace: NiriWorkspaceState?,
        context: NiriLayoutDiffContext,
        diff: inout WorkspaceLayoutDiff
    ) {
        let token = window.token
        guard let floating, !context.excludedTokens.contains(token) else { return }
        if window.hiddenState != nil {
            diff.visibilityChanges.append(.show(token))
        }
        diff.frameChanges.append(layoutFrameChange(
            token: token, frame: floating, node: workspace?.nodesByToken[token], context: context, isFloating: true
        ))
    }

    private func appendNativeFullscreenSlot(
        _ window: LayoutWindowSnapshot,
        frames: [WindowToken: CGRect],
        hiddenHandles: [WindowToken: HideSide],
        context: NiriLayoutDiffContext,
        diff: inout WorkspaceLayoutDiff
    ) {
        guard let originalToken = window.nativeFullscreenOriginalToken else { return }
        let token = window.token
        let frame = frames[token]
        let validFrame = frame.map { !$0.isNull && !$0.isInfinite && $0.width > 1 && $0.height > 1 } == true
        diff.nativeFullscreenSlots[originalToken] = NativeFullscreenSlotProjection(
            currentToken: token,
            frame: validFrame ? frame ?? .zero : .zero,
            visible: context.canRestoreHiddenWorkspaceWindows
                && !context.excludedTokens.contains(token)
                && hiddenHandles[token] == nil
                && validFrame
        )
    }

    private func layoutFrameChange(
        token: WindowToken,
        frame: CGRect,
        node: NiriWindow?,
        context: NiriLayoutDiffContext,
        isFloating: Bool = false
    ) -> LayoutFrameChange {
        var change = settledFrameChange(
            token: token, frame: frame, node: node, workspace: (context.workspaceId, context.engine),
            horizontalEdge: context.settledContext.flatMap {
                $0.monitor.orientation == .horizontal ? ($0.monitor.frame, $0.state) : nil
            },
            allowsReversion: !isFloating && context.allowsPostConfirmationReversion
        )
        if !isFloating, let monitor = context.settledContext?.monitor, monitor.scale > 1,
           node?.sizingMode == .normal, monitor.frame.contains(frame)
        {
            change.settledColumnAxis = monitor.orientation
        }
        return change
    }

    func settledFrameChange(
        token: WindowToken, frame: CGRect, node: NiriWindow?,
        workspace: (id: WorkspaceDescriptor.ID, engine: NiriLayoutEngine),
        horizontalEdge: (screen: CGRect, state: ViewportState)?, allowsReversion: Bool = false
    ) -> LayoutFrameChange {
        let change = LayoutFrameChange(
            token: token, frame: frame, forceApply: node?.sizingMode == .fullscreen,
            allowsPostConfirmationReversion: allowsReversion && node?.sizingMode == .normal
        )
        if let horizontalEdge,
           frame.minX < horizontalEdge.screen.minX,
           let node, node.sizingMode == .normal,
           node.id != horizontalEdge.state.selectedNodeId,
           let column = workspace.engine.column(of: node),
           workspace.engine.columnIndex(of: column, in: workspace.id) != horizontalEdge.state.activeColumnIndex,
           let axManager = controller?.axManager,
           let nativeFrame = axManager.lastAppliedFrame(for: token.windowId)
        {
            let screenFrame = horizontalEdge.screen
            let anchor = NiriMonitorPlaneGeometry.clampedFrame(
                frame.offsetBy(dx: screenFrame.minX - frame.maxX, dy: 0),
                screenClampRect: screenFrame,
                orientation: .horizontal
            )
            guard frame.minX == anchor.minX else { return change }
            let tucked = NiriMonitorPlaneGeometry.clampedFrame(
                CGRect(
                    x: screenFrame.minX - nativeFrame.width,
                    y: frame.maxY - nativeFrame.height,
                    width: nativeFrame.width,
                    height: nativeFrame.height
                ),
                screenClampRect: screenFrame,
                orientation: .horizontal
            )
            let deferShrink = nativeFrame.minX == tucked.minX && nativeFrame.width > frame.width
            if axManager.animationFrameComponents(
                for: token.windowId, targetFrame: deferShrink ? nativeFrame : frame
            ) == .position {
                return change.writing(tucked, components: .position)
            }
        }
        return change
    }

    @inline(never)
    private func calculateRelayoutFrames(
        pass: NiriLayoutPass,
        state: ViewportState,
        snapshot: NiriWorkspaceSnapshot,
        isSettled: Bool,
        edgeTuck: NiriEdgeTuck,
        animationTime: TimeInterval? = nil,
        projection: consuming [NiriProjectedColumn]? = nil
    ) -> (frames: [WindowToken: CGRect], hiddenHandles: [WindowToken: HideSide]) {
        let gaps = LayoutGaps(
            horizontal: pass.gap,
            vertical: pass.gap
        )

        let area = WorkingAreaContext(
            workingFrame: pass.insetFrame,
            singleWindowFrame: snapshot.monitor.workingFrame,
            fullscreenLayoutFrame: snapshot.fullscreenLayoutFrame,
            viewFrame: snapshot.monitor.frame,
            scale: snapshot.monitor.scale
        )

        let sample = controller.map {
            $0.workspaceManager.animationDriver.plannedRenderSample(
                in: pass.wsId,
                localState: state,
                storeOffset: $0.workspaceManager.niriViewportState(for: pass.wsId).viewOffset,
                at: animationTime ?? CACurrentMediaTime()
            )
        }
        return pass.engine.calculateCombinedLayoutUsingPools(
            in: pass.wsId,
            monitor: pass.monitor,
            gaps: gaps,
            state: state,
            workingArea: area,
            animationTime: sample?.time ?? animationTime,
            fitSpans: animationTime == nil,
            viewOffsetOverride: sample?.offset,
            isSettled: isSettled,
            edgeTuck: isSettled && !pass.motion.animationsEnabled && snapshot.isActiveWorkspace
                ? .parkFullWidthNeighbors : edgeTuck,
            excludedTokens: snapshot.excludedTokens,
            recordsPresentationGeometry: true,
            projection: consume projection
        )
    }

    private func relayoutAnimationDirectives(
        pass: NiriLayoutPass,
        state: ViewportState,
        snapshot: NiriWorkspaceSnapshot,
        viewportNeedsRecalc: Bool,
        arrival: ArrivalContext
    ) -> [AnimationDirective] {
        let activateWindowToken = arrival.activateWindowToken
        let hasNewWindowArrival = arrival.hasNewWindowArrival
        let shouldStartScrollForNewWindow = arrival.shouldStartScrollForNewWindow
        let hasColumnAnimations = pass.engine.hasAnyColumnAnimationsRunning(in: pass.wsId)
        var directives: [AnimationDirective] = []

        if viewportNeedsRecalc,
           !hasNewWindowArrival,
           !snapshot.useScrollAnimationPath || state.hasPendingOffsetAnimation
        {
            directives.append(.startNiriScroll(workspaceId: pass.wsId))
        } else if !snapshot.useScrollAnimationPath, hasColumnAnimations {
            directives.append(.startNiriScroll(workspaceId: pass.wsId))
        } else if state.hasPendingOffsetAnimation {
            directives.append(.startNiriScroll(workspaceId: pass.wsId))
        }

        if let activateWindowToken {
            if shouldStartScrollForNewWindow {
                directives.append(.startNiriScroll(workspaceId: pass.wsId))
            }
            directives.append(.activateWindow(token: activateWindowToken))
        }

        if let removalSeed = snapshot.removalSeed, !removalSeed.oldFrames.isEmpty,
           animateAfterRemoval(from: removalSeed.oldFrames, excluding: snapshot.excludedTokens, pass: pass)
        {
            directives.append(.startNiriScroll(workspaceId: pass.wsId))
        }

        if let oldFrames = stackFramesBeforeExclusion.removeValue(forKey: pass.wsId), !oldFrames.isEmpty,
           animateStacksAfterExclusion(from: oldFrames, excluding: snapshot.excludedTokens, pass: pass)
        {
            directives.append(.startNiriScroll(workspaceId: pass.wsId))
        }

        return directives
    }

    private func animateAfterRemoval(
        from oldFrames: [WindowToken: CGRect],
        excluding excludedTokens: Set<WindowToken>,
        pass: NiriLayoutPass
    ) -> Bool {
        let newFrames = pass.engine.captureWindowFrames(in: pass.wsId, excluding: excludedTokens)
        let movesTriggered = pass.engine.triggerMoveAnimations(
            in: pass.wsId,
            oldFrames: oldFrames,
            newFrames: newFrames,
            motion: pass.motion
        )
        let sizesTriggered = pass.engine.animateFilledSizeChanges(
            in: pass.wsId,
            oldFrames: oldFrames,
            newFrames: newFrames,
            motion: pass.motion,
            orientation: pass.orientation
        )
        let animationsTriggered = movesTriggered || sizesTriggered
        let hasWindowAnimations = pass.engine.hasAnyWindowAnimationsRunning(in: pass.wsId)
        let hasColumnAnimations = pass.engine.hasAnyColumnAnimationsRunning(in: pass.wsId)
        return animationsTriggered || hasWindowAnimations || hasColumnAnimations
    }

    private func animateStacksAfterExclusion(
        from oldFrames: [WindowToken: CGRect],
        excluding excludedTokens: Set<WindowToken>,
        pass: NiriLayoutPass
    ) -> Bool {
        let newFrames = pass.engine.captureWindowFrames(in: pass.wsId, excluding: excludedTokens)
        var moved = false
        for (token, oldFrame) in oldFrames {
            guard let newFrame = newFrames[token] else { continue }
            let shift = pass.orientation == .horizontal
                ? oldFrame.minY - newFrame.minY : oldFrame.minX - newFrame.minX
            guard abs(shift) > 1, let window = pass.engine.findNode(for: token, in: pass.wsId) else { continue }
            window.animateMoveFrom(
                displacement: pass.orientation == .horizontal ? CGPoint(x: 0, y: shift) : CGPoint(x: shift, y: 0),
                clock: pass.engine.animationClock,
                config: pass.motion.scaled(pass.engine.windowMovementAnimationConfig),
                displayRefreshRate: pass.engine.displayRefreshRate(in: pass.wsId),
                animated: pass.motion.animationsEnabled
            )
            moved = true
        }
        let resized = pass.engine.animateFilledSizeChanges(
            in: pass.wsId,
            oldFrames: oldFrames,
            newFrames: newFrames,
            motion: pass.motion,
            orientation: pass.orientation
        )
        return moved || resized
    }

    private func completeAnimationDirectives(
        _ directives: inout [AnimationDirective],
        pass: NiriLayoutPass,
        state: ViewportState
    ) -> Bool {
        let startsAnimation = directives.contains {
            if case .startNiriScroll = $0 { return true }
            return false
        }
        let hasPendingAnimationWork = controller.map {
            hasPendingNiriAnimationWork(
                state: state,
                driver: $0.workspaceManager.animationDriver,
                engine: pass.engine,
                workspaceId: pass.wsId
            )
        } == true
        let hasRegisteredAnimation = hasScrollAnimation(for: pass.wsId)
        if hasPendingAnimationWork, !startsAnimation, !hasRegisteredAnimation {
            directives.append(.startNiriScroll(workspaceId: pass.wsId))
        }
        return hasPendingAnimationWork
    }
}

struct NiriLayoutChangeStart {
    let workspaceId: WorkspaceDescriptor.ID
    let snapshots: [WorkspaceDescriptor.ID: NiriLayoutSnapshot]
    let startedAt: TimeInterval
    let userActionCount: UInt64
    let sizes: [WindowToken: CGSize]
    let coversEveryNiriWorkspace: Bool
}

extension NiriLayoutHandler {
    func layoutChangeStart(in workspaceId: WorkspaceDescriptor.ID?) -> NiriLayoutChangeStart? {
        layoutChangeStart(in: workspaceId, coveringEveryNiriWorkspace: false)
    }

    func layoutChangeStartCoveringEveryNiriWorkspace(
        in workspaceId: WorkspaceDescriptor.ID?
    ) -> NiriLayoutChangeStart? {
        layoutChangeStart(in: workspaceId, coveringEveryNiriWorkspace: true)
    }

    private func layoutChangeStart(
        in workspaceId: WorkspaceDescriptor.ID?,
        coveringEveryNiriWorkspace: Bool
    ) -> NiriLayoutChangeStart? {
        guard let controller,
              let workspaceId,
              controller.isNiriStrip(workspaceId),
              let engine = controller.niriEngine,
              let main = engine.layoutSnapshot(in: workspaceId, focused: focusedToken(in: workspaceId))
        else { return nil }
        var snapshots = [workspaceId: main]
        var sizes = engine.windowSizes(in: workspaceId)
        if coveringEveryNiriWorkspace {
            captureEveryOtherNiriWorkspace(into: &snapshots, sizes: &sizes, engine: engine, controller: controller)
        }
        return NiriLayoutChangeStart(
            workspaceId: workspaceId,
            snapshots: snapshots,
            startedAt: layoutStepClock(),
            userActionCount: controller.userActionCount,
            sizes: sizes,
            coversEveryNiriWorkspace: coveringEveryNiriWorkspace
        )
    }

    func coveringEveryNiriWorkspace(_ start: NiriLayoutChangeStart?) -> NiriLayoutChangeStart? {
        guard let start, !start.coversEveryNiriWorkspace, let controller, let engine = controller.niriEngine else {
            return start
        }
        var snapshots = start.snapshots
        var sizes = start.sizes
        captureEveryOtherNiriWorkspace(into: &snapshots, sizes: &sizes, engine: engine, controller: controller)
        return NiriLayoutChangeStart(
            workspaceId: start.workspaceId,
            snapshots: snapshots,
            startedAt: start.startedAt,
            userActionCount: start.userActionCount,
            sizes: sizes,
            coversEveryNiriWorkspace: true
        )
    }

    private func captureEveryOtherNiriWorkspace(
        into snapshots: inout [WorkspaceDescriptor.ID: NiriLayoutSnapshot],
        sizes: inout [WindowToken: CGSize],
        engine: NiriLayoutEngine,
        controller: WMController
    ) {
        for other in controller.workspaceManager.workspaces.map(\.id)
            where snapshots.index(forKey: other) == nil
        {
            snapshots[other] = engine.layoutSnapshot(in: other, focused: focusedToken(in: other))
            sizes.merge(engine.windowSizes(in: other)) { here, _ in here }
        }
    }

    func activeLayoutChangeStart() -> NiriLayoutChangeStart? {
        layoutChangeStart(in: controller?.activeWorkspace()?.id)
    }

    func recordLayoutChange(since start: NiriLayoutChangeStart?) {
        guard let start, let engine = controller?.niriEngine else { return }
        engine.recordLayoutChanges(
            in: start.workspaceId,
            since: start.snapshots,
            coveringEveryWorkspace: start.coversEveryNiriWorkspace,
            timing: NiriLayoutStepTiming(
                startedAt: start.startedAt,
                recordedAt: layoutStepClock(),
                sizesAtStart: start.sizes,
                userActionCountAtStart: start.userActionCount
            )
        )
        scheduleOverflowCheck()
    }

    @discardableResult
    func stepLayoutHistory(
        _ direction: NiriLayoutHistoryDirection,
        in requestedWorkspaceId: WorkspaceDescriptor.ID? = nil,
        keepingFocus: Bool = false
    ) -> Bool {
        guard let controller,
              let workspaceId = requestedWorkspaceId ?? layoutHistoryWorkspaceId(),
              controller.isNiriStrip(workspaceId),
              let engine = controller.niriEngine,
              !engine.isLiveColumnMoveActive(in: workspaceId),
              !engine.isLiveStackDropPending(in: workspaceId),
              !isMouseResizeUnderway(engine: engine)
        else { return false }
        if applyLayoutHistoryStep(
            in: workspaceId,
            keepingFocus: keepingFocus,
            frontsRestoredWindow: !keepingFocus,
            step: { engine, wsId, focused in
                engine.stepLayoutHistory(direction, in: wsId, focused: focused)
            }
        ) {
            return true
        }
        return stepLayoutHistoryAcrossWorkspaces(
            direction, in: workspaceId, keepingFocus: keepingFocus, engine: engine, controller: controller
        )
    }

    private func stepLayoutHistoryAcrossWorkspaces(
        _ direction: NiriLayoutHistoryDirection,
        in workspaceId: WorkspaceDescriptor.ID,
        keepingFocus: Bool,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> Bool {
        guard let entry = engine.peekLayoutHistory(direction, in: workspaceId) else { return false }
        let transfers = engine.layoutHistoryTransfers(entry, in: workspaceId)
        let focused = focusedToken(in: workspaceId)
        guard !transfers.isEmpty, var inverse = engine.layoutSnapshot(in: workspaceId, focused: focused) else {
            return false
        }
        inverse.away = engine.awayParts(for: transfers.bringIn)
        let drawn = engine.drawnLayout(in: workspaceId)
        for item in transfers.bringIn {
            transferWindow(item.token, to: workspaceId)
        }
        for away in transfers.sendAway {
            for token in away.tokens {
                transferWindow(token, to: away.workspaceId)
            }
        }
        let broughtBack = transfers.bringIn.last?.token
        let keyboardFocus = controller.focusedManagedTokenForCommand()
        let followed = broughtBack != nil ? nil : transfers.sendAway.last { isShownOnADisplay($0.workspaceId) }
            .flatMap { away in away.tokens.last.map { (token: $0, workspaceId: away.workspaceId) } }
            .flatMap { followed in !keepingFocus || followed.token == keyboardFocus ? followed : nil }
        let stepped = applyLayoutHistoryStep(
            in: workspaceId,
            drawn: drawn,
            focusedBefore: focused,
            keepingFocus: keepingFocus,
            frontsRestoredWindow: !keepingFocus && followed == nil
        ) { engine, wsId, _ in
            engine.commitTransferredLayoutHistoryStep(direction, in: wsId, inverse: inverse).map { step in
                broughtBack.map { NiriLayoutHistoryStep(focused: $0) } ?? step
            }
        }
        for other in Set(entry.away.map(\.workspaceId) + transfers.bringIn.map(\.from)) {
            requestLayoutCommandRelayout(in: other)
        }
        if stepped, let followed, let window = engine.findNode(for: followed.token, in: followed.workspaceId) {
            controller.workspaceManager
                .withNiriViewportState(for: followed.workspaceId) { $0.selectedNodeId = window.id }
            frontRestoredWindow(window, in: followed.workspaceId, controller: controller)
        }
        return stepped
    }

    func frontRestoredWindow(
        _ window: NiriWindow,
        in workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) {
        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: window.id,
            focusedToken: window.token,
            in: workspaceId,
            onMonitor: controller.workspaceManager.monitorId(for: workspaceId)
        )
        controller.focusWindow(window.token)
    }

    func isShownOnADisplay(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let manager = controller?.workspaceManager, let monitorId = manager.monitorId(for: workspaceId) else {
            return false
        }
        return manager.activeWorkspace(on: monitorId)?.id == workspaceId
    }

    func layoutHistoryWorkspaceId() -> WorkspaceDescriptor.ID? {
        guard let controller else { return nil }
        if let token = controller.focusedManagedTokenForCommand(),
           let workspaceId = controller.workspaceManager.entry(for: token)?.workspaceId,
           controller.workspaceManager.visibleWorkspaceIds().contains(workspaceId)
        {
            return workspaceId
        }
        return controller.activeWorkspace()?.id
    }

    func focusedToken(in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        guard let controller, let engine = controller.niriEngine else { return nil }
        let selected = controller.workspaceManager.niriViewportState(for: workspaceId).selectedNodeId
        return selected.flatMap { engine.findNode(by: $0, in: workspaceId) as? NiriWindow }?.token
    }

    private func transferWindow(_ token: WindowToken, to workspaceId: WorkspaceDescriptor.ID) {
        guard let controller, let handle = controller.workspaceManager.handle(for: token) else { return }
        let navigation = controller.workspaceNavigationHandler
        guard let mutation = navigation.moveWindow(handle: handle, toWorkspaceId: workspaceId).mutation else { return }
        navigation.finishWorkspaceMove(mutation, focusPolicy: .retainCurrent)
    }

    func applyLayoutHistoryStep(
        in workspaceId: WorkspaceDescriptor.ID,
        drawn earlierDrawn: NiriDrawnLayout? = nil,
        focusedBefore: WindowToken? = nil,
        keepingFocus: Bool = false,
        frontsRestoredWindow: Bool = true,
        step: (NiriLayoutEngine, WorkspaceDescriptor.ID, WindowToken?) -> NiriLayoutHistoryStep?
    ) -> Bool {
        guard let controller else { return false }
        var stepped = false
        var fronted: NiriWindow?
        withNiriWorkspaceContext(for: workspaceId) { engine, wsId, motion, state, monitor, workingFrame, gaps, orientation in
            let selected = state.selectedNodeId.flatMap { engine.findNode(by: $0, in: wsId) as? NiriWindow }?.token
            let focused = earlierDrawn == nil ? selected : focusedBefore
            let drawn = earlierDrawn ?? engine.drawnLayout(in: wsId)
            guard let step = step(engine, wsId, focused) else { return }
            let context = NiriInteractionContext(
                workspaceId: wsId,
                motion: motion,
                workingFrame: workingFrame,
                gaps: gaps,
                orientation: orientation
            )
            let kept = keepingFocus ? focused.flatMap { engine.findNode(for: $0, in: wsId) == nil ? nil : $0 } : nil
            if let token = kept ?? step.focused ?? focused, let window = engine.findNode(for: token, in: wsId) {
                if token != focused { fronted = window }
                selectRestoredWindow(window, engine: engine, context: context, state: &state)
            }
            let anchor = state.selectedNodeId.flatMap { engine.findNode(by: $0, in: wsId) as? NiriWindow }
                ?? engine.root(for: wsId)?.allWindows.first
            if let anchor {
                let operation = NiriOperationContext(
                    controller: controller,
                    engine: engine,
                    motion: motion,
                    wsId: wsId,
                    windowNode: anchor,
                    monitor: monitor,
                    orientation: orientation,
                    workingFrame: workingFrame,
                    gaps: gaps
                )
                animateRestoredLayout(from: drawn, operation: operation, context: context, state: state)
            }
            recordLayoutOperation(.columnMoved, in: wsId)
            requestLayoutCommandRelayout(in: wsId)
            startScrollAnimationIfNeeded(for: wsId, state: state, engine: engine)
            stepped = true
        }
        if frontsRestoredWindow, let fronted {
            frontRestoredWindow(fronted, in: workspaceId, controller: controller)
        }
        return stepped
    }

    private func selectRestoredWindow(
        _ window: NiriWindow,
        engine: NiriLayoutEngine,
        context: NiriInteractionContext,
        state: inout ViewportState
    ) {
        state.selectedNodeId = window.id
        let span = engine.findColumn(containing: window, in: context.workspaceId)
            .flatMap { engine.columnScreenSpan($0, context: context, state: state) }
        let shown = span.map {
            $0.lowerBound >= context.workingFrame.minX - 0.5 && $0.upperBound <= context.workingFrame.maxX + 0.5
        } ?? false
        if !shown {
            engine.ensureSelectionVisible(node: window, context: context, state: &state)
        }
    }

    private func animateRestoredLayout(
        from drawn: NiriDrawnLayout,
        operation: NiriOperationContext,
        context: NiriInteractionContext,
        state: ViewportState
    ) {
        let now = operation.engine.animationClock?.now() ?? CACurrentMediaTime()
        operation.engine.stopWindowMoveAnimations(in: operation.wsId)
        let settled = operation.settledFrames(state: state)
        operation.engine.animateRestoredWidths(from: drawn, settled: settled, context: context)
        var drawnView = state
        let manager = operation.controller.workspaceManager
        drawnView.viewOffset = manager.animationDriver.plannedRenderOffset(
            in: operation.wsId,
            localState: state,
            storeOffset: manager.niriViewportState(for: operation.wsId).viewOffset,
            at: now
        )
        operation.engine.animateRestoredWindows(
            from: drawn,
            start: operation.predictedFrames(state: drawnView, at: now),
            context: context
        )
    }
}
