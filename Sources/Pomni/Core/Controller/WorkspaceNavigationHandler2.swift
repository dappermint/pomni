// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniAutomation
import PomniIPC

extension WorkspaceNavigationHandler {
    struct WindowTransferResult {
        let succeeded: Bool
        let newSourceFocusToken: WindowToken?
    }

    @discardableResult
    func moveFocusedWindow(toWorkspaceSlot slot: Int) -> Bool {
        moveFocusedWindowToWorkspaceSlot(slot) == .executed
    }

    func moveFocusedWindowToWorkspaceSlot(
        _ slot: Int, on originatingMonitor: Monitor.ID? = nil
    ) -> ExternalCommandResult {
        guard slot >= 1 else { return .invalidArguments }
        guard let controller,
              let token = controller.workspaceManager.selectedManagedToken,
              let targetWorkspace = workspaceSlot(slot, on: originatingMonitor)
        else { return .notFound }
        guard controller.workspaceManager.workspace(for: token) != targetWorkspace.id else { return .noChange }
        if case .changed = commitWindowMove(handle: WindowHandle(id: token), toWorkspaceId: targetWorkspace.id) {
            return .executed
        }
        return .workspaceStateConflict
    }

    private func transferWindowFromSourceEngine(
        token: WindowToken,
        from sourceWsId: WorkspaceDescriptor.ID?,
        to targetWsId: WorkspaceDescriptor.ID,
        placement: NiriColumnPlacement?
    ) -> WindowTransferResult {
        guard let controller else { return WindowTransferResult(succeeded: false, newSourceFocusToken: nil) }
        let transfer = WindowEngineTransfer(
            token: token,
            sourceWorkspaceId: sourceWsId,
            targetWorkspaceId: targetWsId,
            placement: placement,
            controller: controller
        )
        var progress = WindowEngineTransferProgress()
        if controller.workspaceManager.windowMode(for: token) == .floating {
            controller.reassignManagedWindow(token, to: targetWsId)
            relocateFloatingWindow(token, to: targetWsId, controller: controller)
            if let sourceWsId {
                recordLayoutOperation(.windowMovedToWorkspace(token: token, to: targetWsId), in: sourceWsId)
            }
            return WindowTransferResult(succeeded: true, newSourceFocusToken: nil)
        }
        transferNiriWindow(transfer, controller: controller, progress: &progress)
        detachTransferredWindow(transfer, controller: controller, progress: &progress)
        let succeeded = progress.movedWithNiri || sourceWsId == nil
        if succeeded {
            if !progress.movedWithNiri {
                controller.reassignManagedWindow(token, to: targetWsId)
            }
            if let sourceWsId {
                recordLayoutOperation(.windowMovedToWorkspace(token: token, to: targetWsId), in: sourceWsId)
            }
        }

        return WindowTransferResult(succeeded: succeeded, newSourceFocusToken: progress.newSourceFocusToken)
    }

    private func relocateFloatingWindow(
        _ token: WindowToken,
        to workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) {
        let workspaceManager = controller.workspaceManager
        guard let monitor = workspaceManager.monitor(for: workspaceId),
              let state = workspaceManager.floatingState(for: token),
              state.referenceMonitorId != monitor.id,
              let frame = workspaceManager.resolvedFloatingFrame(for: token, preferredMonitor: monitor)
        else { return }
        workspaceManager.updateFloatingGeometry(
            frame: frame,
            for: token,
            referenceMonitor: monitor,
            restoreToFloating: state.restoreToFloating
        )
        controller.layoutRefreshController.enqueueRefresh(
            .init(
                kind: .immediateRelayout,
                reason: .workspaceTransition,
                affectedWorkspaceIds: [workspaceId],
                workspaceMonitorRelocations: [
                    .init(
                        relocation: WorkspaceFloatingRelocation(workspaceId: workspaceId, token: token, frame: frame),
                        allowsTerminalRecovery: true
                    )
                ]
            )
        )
    }

    @discardableResult
    func moveWindowToAdjacentWorkspace(direction: Direction) -> ExternalCommandResult {
        guard let controller, let token = controller.workspaceManager.selectedManagedToken,
              let sourceWorkspaceId = controller.workspaceManager.workspace(for: token)
        else { return .notFound }

        saveNiriViewportState(for: sourceWorkspaceId)
        guard case let .changed(mutation) = moveWindowToAdjacentWorkspace(
            handle: WindowHandle(id: token),
            direction: direction
        ) else { return .noChange }

        finishWorkspaceMove(mutation)
        return .executed
    }

    @discardableResult
    func moveFocusedWindow(toWorkspaceIndex index: Int) -> ExternalCommandResult {
        guard index >= 0, index < Int.max else { return .invalidArguments }
        return moveFocusedWindow(toRawWorkspaceID: String(index + 1))
    }

    @discardableResult
    func moveFocusedWindow(toRawWorkspaceID rawWorkspaceID: String) -> ExternalCommandResult {
        guard let controller,
              let token = controller.workspaceManager.selectedManagedToken,
              let targetWorkspaceId = controller.workspaceManager.workspaceId(named: rawWorkspaceID)
        else { return .notFound }
        guard controller.workspaceManager.workspace(for: token) != targetWorkspaceId else { return .noChange }
        if case .changed = commitWindowMove(handle: WindowHandle(id: token), toWorkspaceId: targetWorkspaceId) {
            return .executed
        }
        return .notFound
    }

    @discardableResult
    func commitWindowMove(
        handle: WindowHandle,
        toWorkspaceId targetWorkspaceId: WorkspaceDescriptor.ID,
        placement: NiriColumnPlacement? = nil
    ) -> StructuralMutationOutcome {
        let outcome = moveWindow(handle: handle, toWorkspaceId: targetWorkspaceId, placement: placement)
        if case let .changed(mutation) = outcome, let controller {
            let movesSelection = controller.workspaceManager.selectedManagedToken == handle.id
            finishWorkspaceMove(mutation, focusPolicy: movesSelection ? .configured : .retainCurrent)
        }
        return outcome
    }

    @discardableResult
    func moveWindow(
        handle: WindowHandle,
        toWorkspaceId targetWsId: WorkspaceDescriptor.ID,
        placement: NiriColumnPlacement? = nil
    ) -> StructuralMutationOutcome {
        guard let controller,
              controller.workspaceManager.descriptor(for: targetWsId) != nil,
              controller.workspaceManager.monitorForWorkspace(targetWsId) != nil,
              !controller.workspaceManager.isWindowSuppressedByMacOS(handle.id)
        else {
            return .unchanged
        }
        let token = handle.id
        guard controller.workspaceManager.entry(for: token)?.target.hostedMetadata?.role.parent == nil else {
            return .unchanged
        }

        guard let currentWorkspaceId = controller.workspaceManager.workspace(for: token),
              currentWorkspaceId != targetWsId
        else {
            return .unchanged
        }
        let transferResult = transferWindowFromSourceEngine(
            token: token,
            from: currentWorkspaceId,
            to: targetWsId,
            placement: placement
        )
        guard transferResult.succeeded else { return .unchanged }

        let targetViewportState = transferredWindowNiriViewportState(
            token: token,
            workspaceId: targetWsId
        )
        applySessionPatch(
            workspaceId: targetWsId,
            viewportState: targetViewportState,
            rememberedFocusToken: token
        )

        recoverSourceFocus(after: transferResult, from: currentWorkspaceId)

        return .changed(
            StructuralMutation(
                sourceWorkspaceId: currentWorkspaceId,
                destinationWorkspaceId: targetWsId,
                selectedHandle: handle,
                scrollWorkspaceId: targetViewportState?.hasPendingOffsetAnimation == true ? targetWsId : nil
            )
        )
    }

    func moveWindow(
        handle: WindowHandle,
        toWorkspaceIndex index: Int
    ) -> StructuralMutationOutcome {
        guard let controller,
              let rawWorkspaceId = WorkspaceIDPolicy.rawID(from: max(0, index) + 1),
              let targetWorkspaceId = controller.workspaceManager.workspaceId(
                  for: rawWorkspaceId,
                  createIfMissing: false
              )
        else {
            return .unchanged
        }
        return moveWindow(handle: handle, toWorkspaceId: targetWorkspaceId)
    }

    func moveWindowToAdjacentWorkspace(
        handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        guard direction == .up || direction == .down,
              let controller,
              let sourceWorkspaceId = controller.workspaceManager.workspace(for: handle.id),
              canTransferWindow(handle, from: sourceWorkspaceId),
              let sourceMonitorId = controller.workspaceManager.monitorId(for: sourceWorkspaceId),
              let targetWorkspace = resolveOrCreateAdjacentWorkspace(
                  from: sourceWorkspaceId,
                  direction: direction,
                  on: sourceMonitorId
              )
        else {
            return .unchanged
        }
        return moveWindow(handle: handle, toWorkspaceId: targetWorkspace.id)
    }

    private func canTransferWindow(
        _ handle: WindowHandle,
        from workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let controller else { return false }
        if controller.workspaceManager.windowMode(for: handle.id) == .floating {
            return true
        }
        return controller.niriEngine?.findNode(for: handle, in: workspaceId) != nil
    }

    private func transferNiriWindow(
        _ transfer: WindowEngineTransfer,
        controller: WMController,
        progress: inout WindowEngineTransferProgress
    ) {
        let token = transfer.token
        let sourceWsId = transfer.sourceWorkspaceId
        let targetWsId = transfer.targetWorkspaceId
        if let sourceWsId,
           let engine = controller.niriEngine,
           let windowNode = engine.findNode(for: token, in: sourceWsId)
        {
            let result = controller.workspaceManager.withBatchedWorkspaceMove(
                sourceWorkspaceId: sourceWsId,
                targetWorkspaceId: targetWsId
            ) { sourceState, targetState in
                guard let moveResult = engine.moveWindowToWorkspace(
                    windowNode,
                    from: sourceWsId,
                    to: targetWsId,
                    placement: transfer.placement,
                    sourceState: &sourceState,
                    targetState: &targetState
                ) else { return nil }
                return (moveResult, [token])
            }
            if let result {
                if let newFocusId = result.newFocusNodeId,
                   let newFocusNode = engine.findNode(by: newFocusId, in: sourceWsId) as? NiriWindow
                {
                    progress.newSourceFocusToken = newFocusNode.token
                }
                progress.movedWithNiri = true
            }
        }
    }

    private func detachTransferredWindow(
        _ transfer: WindowEngineTransfer,
        controller: WMController,
        progress: inout WindowEngineTransferProgress
    ) {
        let token = transfer.token
        let sourceWsId = transfer.sourceWorkspaceId
        if !progress.movedWithNiri,
           let sourceWsId,
           let engine = controller.niriEngine
        {
            controller.workspaceManager.withBatchedNiriSourceMutation(workspaceId: sourceWsId) { sourceState in
                if let currentNode = engine.findNode(for: token, in: sourceWsId),
                   sourceState.selectedNodeId == currentNode.id
                {
                    sourceState.selectedNodeId = engine.fallbackSelectionOnRemoval(
                        removing: currentNode.id,
                        in: sourceWsId
                    )
                }

                if let selectedId = sourceState.selectedNodeId,
                   engine.findNode(by: selectedId, in: sourceWsId) == nil
                {
                    sourceState.selectedNodeId = engine.validateSelection(selectedId, in: sourceWsId)
                }

                if let selectedId = sourceState.selectedNodeId,
                   let selectedNode = engine.findNode(by: selectedId, in: sourceWsId) as? NiriWindow
                {
                    progress.newSourceFocusToken = selectedNode.token
                }
            }
        }
    }
}

extension WorkspaceNavigationHandler {
    @discardableResult
    func switchWorkspace(index: Int, autoBackAndForth: Bool = false, anywhere: Bool = false) -> ExternalCommandResult {
        guard index >= 0, index < Int.max else { return .invalidArguments }
        return selectWorkspace(rawID: String(index + 1), anywhere: anywhere, autoBackAndForth: autoBackAndForth)
    }

    func canSkipSwitch(toVisibleWorkspace workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let controller else { return true }
        let nativeFocusWorkspaceId = controller.workspaceManager.nativeManagedFocusToken
            .flatMap { controller.workspaceManager.workspace(for: $0) }
        return nativeFocusWorkspaceId == nil || nativeFocusWorkspaceId == workspaceId
    }

    @discardableResult
    func switchWorkspace(
        rawWorkspaceID: String,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = []
    ) -> Bool {
        selectWorkspace(rawID: rawWorkspaceID, affectedWorkspaces: affectedWorkspaces) == .executed
    }

    private func selectWorkspace(
        rawID: String,
        anywhere: Bool = false,
        autoBackAndForth: Bool = false,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = []
    ) -> ExternalCommandResult {
        guard let controller,
              let targetId = controller.workspaceManager.workspaceId(named: rawID)
        else { return .notFound }
        let current = controller.activeWorkspace()
        if let current, current.id == targetId, canSkipSwitch(toVisibleWorkspace: current.id) {
            guard autoBackAndForth else { return .noChange }
            workspaceBackAndForth()
            return .executed
        }
        guard let targetMonitor = controller.workspaceManager.monitorForWorkspace(targetId) else { return .notFound }
        if anywhere {
            return focusWorkspaceAnywhere(targetId, on: targetMonitor, from: current, controller: controller)
        }
        if controller.settings.slideWorkspaceSwitchesUntracked, affectedWorkspaces.isEmpty,
           let monitorId = interactionMonitorId(for: controller),
           let current,
           controller.workspaceManager.monitor(for: current.id)?.id == monitorId,
           targetMonitor.id == monitorId,
           controller.layoutRefreshController.workspaceSwipe.animateSwitch(to: targetId, on: monitorId, isNext: nil)
        {
            return .executed
        }
        if let current { saveNiriViewportState(for: current.id) }
        guard let result = controller.workspaceManager.focusWorkspace(named: rawID) else { return .notFound }
        commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: result.workspace.id, monitor: result.monitor, startScrollAnimation: false,
            affectedWorkspaces: affectedWorkspaces
        )
        return .executed
    }

    struct SwitchOrigin {
        let id: WorkspaceDescriptor.ID?
    }

    @discardableResult
    func switchWorkspaceRelative(
        isNext: Bool,
        wrapAround: Bool = true,
        monitorId explicitMonitorId: Monitor.ID? = nil,
        interactionOrigin: @autoclosure () -> SwitchOrigin? = nil
    ) -> SwitchOrigin? {
        guard let controller else { return nil }
        guard let currentMonitorId = explicitMonitorId ?? interactionMonitorId(for: controller)
        else { return nil }
        let slides = controller.settings.slideWorkspaceSwitchesUntracked
        let pendingId = slides
            ? controller.layoutRefreshController.workspaceSwipe.pendingSwitchTarget(on: currentMonitorId)
            : nil
        let pendingWorkspace = pendingId.flatMap { controller.workspaceManager.descriptor(for: $0) }
        let resolvedWorkspace = pendingWorkspace ?? (explicitMonitorId == nil
            ? controller.activeWorkspace()
            : controller.workspaceManager.activeWorkspaceOrFirst(on: currentMonitorId))
        guard let currentWorkspace = resolvedWorkspace else { return nil }
        let skipEmpty = skipsEmptyWorkspaces(on: currentMonitorId)

        let targetWorkspace: WorkspaceDescriptor? = if isNext {
            controller.workspaceManager.nextWorkspaceInOrder(
                on: currentMonitorId,
                from: currentWorkspace.id,
                wrapAround: wrapAround,
                skipEmpty: skipEmpty
            )
        } else {
            controller.workspaceManager.previousWorkspaceInOrder(
                on: currentMonitorId,
                from: currentWorkspace.id,
                wrapAround: wrapAround,
                skipEmpty: skipEmpty
            )
        }

        guard let targetWorkspace else { return nil }
        let origin = pendingWorkspace == nil && explicitMonitorId == nil
            ? SwitchOrigin(id: currentWorkspace.id)
            : interactionOrigin()
        activateWorkspaceInOrder(
            targetWorkspace, from: currentWorkspace.id, on: currentMonitorId, isNext: isNext, animated: slides
        )
        return origin
    }

    func switchWorkspaceBySwipe(isNext: Bool, monitorId: Monitor.ID) {
        guard let controller,
              let currentWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId),
              let targetWorkspace = swipeTargetWorkspace(
                  isNext: isNext, from: currentWorkspace.id, on: monitorId, createIfNeeded: true
              )
        else { return }
        controller.layoutRefreshController.workspaceSwipe.noteSwitchWithoutPresentation(on: monitorId)
        activateWorkspaceInOrder(targetWorkspace, from: currentWorkspace.id, on: monitorId)
    }

    func swipeTargetWorkspace(
        isNext: Bool,
        from workspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID,
        createIfNeeded: Bool
    ) -> WorkspaceDescriptor? {
        guard let controller else { return nil }
        let manager = controller.workspaceManager
        let edgeBehavior = controller.settings.gestures.workspaceSwipeEdgeBehavior
        let skipEmpty = skipsEmptyWorkspaces(on: monitorId)
        let wrapAround = edgeBehavior == .cycle
        let adjacent = isNext
            ? manager.nextWorkspaceInOrder(
                on: monitorId,
                from: workspaceId,
                wrapAround: wrapAround,
                skipEmpty: skipEmpty
            )
            : manager.previousWorkspaceInOrder(
                on: monitorId, from: workspaceId, wrapAround: wrapAround, skipEmpty: skipEmpty
            )
        guard adjacent == nil, edgeBehavior == .onePast, isNext, manager.isOccupied(workspaceId) else {
            return adjacent
        }
        let ordered = manager.workspaces(on: monitorId)
        if let index = ordered.firstIndex(where: { $0.id == workspaceId }),
           let empty = ordered[(index + 1)...].first(where: { !manager.isOccupied($0.id) })
        {
            return empty
        }
        return createIfNeeded ? createOverviewWorkspace(on: monitorId) : nil
    }

    func skipsEmptyWorkspaces(on monitorId: Monitor.ID) -> Bool {
        guard let controller, let monitor = controller.workspaceManager.monitor(byId: monitorId) else {
            return false
        }
        return controller.settings.workspaceBar.resolved(for: monitor).hideEmptyWorkspaces
    }

    func workspaceSlot(_ slot: Int, on originatingMonitor: Monitor.ID? = nil) -> WorkspaceDescriptor? {
        guard let controller, slot >= 1,
              let monitorId = originatingMonitor ?? interactionMonitorId(for: controller)
        else { return nil }
        let ordered = controller.workspaceManager.workspaces(on: monitorId)
        return ordered.indices.contains(slot - 1) ? ordered[slot - 1] : nil
    }

    @discardableResult
    func switchWorkspaceSlot(_ slot: Int) -> Bool {
        switchWorkspaceSlotResult(slot, autoBackAndForth: false) == .executed
    }

    func switchWorkspaceSlotResult(
        _ slot: Int, autoBackAndForth: Bool, on originatingMonitor: Monitor.ID? = nil
    ) -> ExternalCommandResult {
        guard slot >= 1 else { return .invalidArguments }
        guard let controller,
              let monitorId = originatingMonitor ?? interactionMonitorId(for: controller),
              let targetWorkspace = workspaceSlot(slot, on: monitorId),
              let currentWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId)
        else { return .notFound }
        if currentWorkspace.id == targetWorkspace.id, canSkipSwitch(toVisibleWorkspace: targetWorkspace.id) {
            guard autoBackAndForth else { return .noChange }
            workspaceBackAndForth(on: originatingMonitor)
            return .executed
        }
        return activateWorkspaceInOrder(
            targetWorkspace, from: currentWorkspace.id, on: monitorId,
            animated: controller.settings.slideWorkspaceSwitchesUntracked
        ) ? .executed : .notFound
    }

    @discardableResult
    private func activateWorkspaceInOrder(
        _ targetWorkspace: WorkspaceDescriptor,
        from currentWorkspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID,
        isNext: Bool? = nil,
        animated: Bool = false
    ) -> Bool {
        guard let controller else { return false }
        if animated, controller.layoutRefreshController.workspaceSwipe.animateSwitch(
            to: targetWorkspace.id, on: monitorId, isNext: isNext
        ) {
            return true
        }
        saveNiriViewportState(for: currentWorkspaceId)
        guard controller.workspaceManager.setActiveWorkspace(targetWorkspace.id, on: monitorId) else {
            return false
        }

        let monitor = controller.workspaceManager.monitor(for: targetWorkspace.id)
            ?? controller.workspaceManager.monitor(byId: monitorId)
        commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: targetWorkspace.id,
            monitor: monitor,
            startScrollAnimation: false
        )
        return true
    }

    func saveNiriViewportState(for workspaceId: WorkspaceDescriptor.ID) {
        guard let controller else { return }
        guard let engine = controller.niriEngine else { return }

        if let focusedToken = controller.workspaceManager.selectedManagedToken,
           controller.workspaceManager.workspace(for: focusedToken) == workspaceId,
           let focusedNode = engine.findNode(for: focusedToken, in: workspaceId)
        {
            commitWorkspaceSelection(
                nodeId: focusedNode.id,
                focusedToken: focusedToken,
                in: workspaceId
            )
        }
    }

    private func focusWorkspaceAnywhere(
        _ targetWsId: WorkspaceDescriptor.ID,
        on targetMonitor: Monitor,
        from currentWorkspace: WorkspaceDescriptor?,
        controller: WMController
    ) -> ExternalCommandResult {
        if let currentWorkspace {
            saveNiriViewportState(for: currentWorkspace.id)
        }

        let currentMonitorId = interactionMonitorId(for: controller)

        if let currentMonitorId, currentMonitorId != targetMonitor.id {
            if let currentTargetWs = controller.workspaceManager.activeWorkspace(on: targetMonitor.id) {
                saveNiriViewportState(for: currentTargetWs.id)
            }
        }

        guard controller.workspaceManager.setActiveWorkspace(targetWsId, on: targetMonitor.id) else { return .notFound }

        controller.syncMonitorsToNiriEngine()

        commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: targetWsId,
            monitor: targetMonitor,
            startScrollAnimation: false
        )
        return .executed
    }

    @discardableResult
    func workspaceBackAndForth(on originatingMonitor: Monitor.ID? = nil) -> SwitchOrigin? {
        guard let controller else { return nil }
        guard let currentMonitorId = originatingMonitor ?? interactionMonitorId(for: controller)
        else { return nil }

        guard let prevWorkspace = controller.workspaceManager.previousWorkspace(on: currentMonitorId) else {
            return nil
        }

        let currentWorkspace = if originatingMonitor != nil {
            controller.workspaceManager.activeWorkspaceOrFirst(on: currentMonitorId)
        } else {
            controller.activeWorkspace()
        }
        let origin = SwitchOrigin(id: currentWorkspace?.id)
        if controller.settings.slideWorkspaceSwitchesUntracked, let currentWorkspace,
           controller.workspaceManager.monitor(for: currentWorkspace.id)?.id == currentMonitorId,
           controller.workspaceManager.monitor(for: prevWorkspace.id)?.id == currentMonitorId
        {
            activateWorkspaceInOrder(prevWorkspace, from: currentWorkspace.id, on: currentMonitorId, animated: true)
            return origin
        }
        if let currentWorkspace {
            saveNiriViewportState(for: currentWorkspace.id)
        }

        guard controller.workspaceManager.setActiveWorkspace(prevWorkspace.id, on: currentMonitorId) else {
            return origin
        }

        let monitor = controller.workspaceManager.monitor(for: prevWorkspace.id)
            ?? controller.workspaceManager.monitor(byId: currentMonitorId)
        commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: prevWorkspace.id,
            monitor: monitor,
            startScrollAnimation: false
        )
        return origin
    }

    func resolveOrCreateAdjacentWorkspace(
        from workspaceId: WorkspaceDescriptor.ID,
        direction: Direction,
        on monitorId: Monitor.ID
    ) -> WorkspaceDescriptor? {
        guard let controller else { return nil }
        let wm = controller.workspaceManager

        let existing: WorkspaceDescriptor? = if direction == .down {
            wm.nextWorkspaceInOrder(on: monitorId, from: workspaceId, wrapAround: false)
        } else {
            wm.previousWorkspaceInOrder(on: monitorId, from: workspaceId, wrapAround: false)
        }
        if let existing { return existing }

        guard let currentName = wm.descriptor(for: workspaceId)?.name,
              let currentNumber = Int(currentName)
        else { return nil }

        var candidateNumber = direction == .down ? currentNumber + 1 : currentNumber - 1
        while candidateNumber > 0 {
            let candidateName = String(candidateNumber)
            if wm.workspaceId(named: candidateName) == nil {
                guard let workspace = wm.createDynamicWorkspace(named: candidateName, on: monitorId) else {
                    return nil
                }
                controller.syncMonitorsToNiriEngine()
                return workspace
            }
            let delta = direction == .down ? 1 : -1
            let next = candidateNumber.addingReportingOverflow(delta)
            guard !next.overflow else { return nil }
            candidateNumber = next.partialValue
        }
        return nil
    }
}

@MainActor
final class WorkspaceNavigationHandler {
    weak var controller: WMController?

    enum WorkspaceMoveFocusPolicy {
        case configured
        case alwaysFollow
        case retainCurrent
    }

    init(controller: WMController) {
        self.controller = controller
    }

    func applySessionPatch(
        workspaceId: WorkspaceDescriptor.ID,
        viewportState: ViewportState? = nil,
        rememberedFocusToken: WindowToken? = nil
    ) {
        guard let controller else { return }
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: viewportState,
                rememberedFocusToken: rememberedFocusToken,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
    }

    func recordLayoutOperation(
        _ operation: LayoutOperation,
        in workspaceId: WorkspaceDescriptor.ID
    ) {
        controller?.workspaceManager.recordLayoutOperation(operation, in: workspaceId)
    }

    func commitWorkspaceSelection(
        nodeId: NodeId?,
        focusedToken: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor monitorId: Monitor.ID? = nil
    ) {
        guard let controller else { return }
        _ = controller.workspaceManager.commitWorkspaceSelection(
            nodeId: nodeId,
            focusedToken: focusedToken,
            in: workspaceId,
            onMonitor: monitorId
        )
    }

    func interactionMonitorId(for controller: WMController) -> Monitor.ID? {
        controller.workspaceManager.interactionMonitorId ?? controller.monitorForInteraction()?.id
    }
}
