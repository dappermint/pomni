// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniAutomation
import PomniIPC

extension WorkspaceNavigationHandler {
    @discardableResult
    func moveWindowsFromBar(
        _ tokens: [WindowToken],
        toWorkspaceId targetWorkspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let controller else { return false }
        let selectedToken = controller.workspaceManager.selectedManagedToken
        var mutations: [StructuralMutation] = []
        for token in tokens {
            guard let handle = controller.workspaceManager.handle(for: token),
                  let mutation = moveWindow(handle: handle, toWorkspaceId: targetWorkspaceId).mutation
            else {
                continue
            }
            mutations.append(mutation)
        }
        guard let first = mutations.first else { return false }
        let movedSelection = mutations.first { $0.selectedHandle.id == selectedToken }
        let selected = movedSelection ?? first
        let followsMove = movedSelection != nil || controller.settings.focus.followsWindowToMonitor
        finishWorkspaceMove(
            StructuralMutation(
                sourceWorkspaceId: first.sourceWorkspaceId,
                destinationWorkspaceId: targetWorkspaceId,
                selectedHandle: selected.selectedHandle,
                scrollWorkspaceId: mutations.lazy.compactMap(\.scrollWorkspaceId).first
            ),
            focusPolicy: followsMove ? .configured : .retainCurrent,
            focusOrigin: .pointerSelection
        )
        return true
    }

    @discardableResult
    func moveFocusedWindowFromBar(toWorkspaceId targetWorkspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let token = controller?.workspaceManager.selectedManagedToken else { return false }
        return moveWindowsFromBar([token], toWorkspaceId: targetWorkspaceId)
    }
}

extension WorkspaceNavigationHandler {
    func moveColumnToAdjacentWorkspace(direction: Direction) {
        guard let controller else { return }
        guard let token = controller.workspaceManager.selectedManagedToken else { return }
        guard let sourceWorkspaceId = controller.workspaceManager.workspace(for: token) else { return }

        saveNiriViewportState(for: sourceWorkspaceId)
        guard case let .changed(mutation) = moveColumnToAdjacentWorkspace(
            containing: WindowHandle(id: token),
            direction: direction
        ) else { return }

        finishWorkspaceMove(mutation)
    }

    func moveColumnToWorkspaceByIndex(index: Int) {
        guard let rawWorkspaceID = WorkspaceIDPolicy.rawID(from: max(0, index) + 1) else { return }
        moveColumnToWorkspace(rawWorkspaceID: rawWorkspaceID)
    }

    func moveColumnToWorkspace(rawWorkspaceID: String) {
        guard let controller else { return }
        guard let token = controller.workspaceManager.selectedManagedToken else { return }
        guard let sourceWorkspaceId = controller.workspaceManager.workspace(for: token),
              let targetWorkspaceId = controller.workspaceManager.workspaceId(
                  for: rawWorkspaceID,
                  createIfMissing: false
              )
        else { return }

        saveNiriViewportState(for: sourceWorkspaceId)
        guard case let .changed(mutation) = moveColumn(
            containing: WindowHandle(id: token),
            toWorkspaceId: targetWorkspaceId
        ) else { return }

        finishWorkspaceMove(mutation)
    }

    func moveColumn(
        containing handle: WindowHandle,
        toWorkspaceId targetWorkspaceId: WorkspaceDescriptor.ID
    ) -> StructuralMutationOutcome {
        guard let controller,
              let engine = controller.niriEngine,
              !controller.workspaceManager.isWindowSuppressedByMacOS(handle.id),
              let sourceWorkspaceId = controller.workspaceManager.workspace(for: handle.id),
              sourceWorkspaceId != targetWorkspaceId,
              let targetMonitor = controller.workspaceManager.monitorForWorkspace(targetWorkspaceId),
              let windowNode = engine.findNode(for: handle, in: sourceWorkspaceId),
              let column = engine.findColumn(containing: windowNode, in: sourceWorkspaceId)
        else {
            return .unchanged
        }

        let movedTokens = column.windowNodes.map(\.token)
        let targetWorkingFrame = controller.niriWorkingFrame(for: targetMonitor)
        let gaps = controller.innerGap(for: targetMonitor)
        let motion = controller.motionPolicy.snapshot()
        let orientation = controller.settings.monitors.effectiveOrientation(for: targetMonitor)
        let transfer = ColumnTransferLayout(
            column: column,
            selectedWindow: windowNode,
            sourceWorkspaceId: sourceWorkspaceId,
            target: NiriInteractionContext(
                workspaceId: targetWorkspaceId,
                motion: motion,
                workingFrame: targetWorkingFrame,
                gaps: gaps,
                orientation: orientation
            ),
            movedTokens: movedTokens
        )
        guard let result = applyColumnTransfer(transfer, engine: engine, controller: controller)
        else { return .unchanged }

        return completeColumnTransfer(
            handle,
            from: sourceWorkspaceId,
            to: targetWorkspaceId,
            sourceFocusNodeId: result.newFocusNodeId
        )
    }

    func moveColumn(
        containing handle: WindowHandle,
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
        return moveColumn(containing: handle, toWorkspaceId: targetWorkspaceId)
    }

    func moveColumnToAdjacentWorkspace(
        containing handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        guard direction == .up || direction == .down,
              let controller,
              let sourceWorkspaceId = controller.workspaceManager.workspace(for: handle.id),
              let sourceNode = controller.niriEngine?.findNode(for: handle, in: sourceWorkspaceId),
              controller.niriEngine?.findColumn(containing: sourceNode, in: sourceWorkspaceId) != nil,
              let sourceMonitorId = controller.workspaceManager.monitorId(for: sourceWorkspaceId),
              let targetWorkspace = resolveOrCreateAdjacentWorkspace(
                  from: sourceWorkspaceId,
                  direction: direction,
                  on: sourceMonitorId
              )
        else {
            return .unchanged
        }
        return moveColumn(containing: handle, toWorkspaceId: targetWorkspace.id)
    }

    private func completeColumnTransfer(
        _ handle: WindowHandle,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to targetWorkspaceId: WorkspaceDescriptor.ID,
        sourceFocusNodeId: NodeId?
    ) -> StructuralMutationOutcome {
        guard let controller else { return .unchanged }
        recordLayoutOperation(.columnMovedToWorkspace(to: targetWorkspaceId), in: sourceWorkspaceId)
        applySessionPatch(workspaceId: targetWorkspaceId, rememberedFocusToken: handle.id)
        controller.recoverSourceFocusAfterMove(
            in: sourceWorkspaceId,
            preferredNodeId: sourceFocusNodeId
        )

        let targetState = controller.workspaceManager.niriViewportState(for: targetWorkspaceId)
        return .changed(
            StructuralMutation(
                sourceWorkspaceId: sourceWorkspaceId,
                destinationWorkspaceId: targetWorkspaceId,
                selectedHandle: handle,
                scrollWorkspaceId: targetState.hasPendingOffsetAnimation ? targetWorkspaceId : nil
            )
        )
    }

    private struct ColumnTransferLayout {
        let column: NiriContainer
        let selectedWindow: NiriWindow
        let sourceWorkspaceId: WorkspaceDescriptor.ID
        let target: NiriInteractionContext
        let movedTokens: [WindowToken]
    }

    private func applyColumnTransfer(
        _ transfer: ColumnTransferLayout,
        engine: NiriLayoutEngine,
        controller: WMController
    ) -> NiriLayoutEngine.WorkspaceMoveResult? {
        return controller.workspaceManager.withBatchedWorkspaceMove(
            sourceWorkspaceId: transfer.sourceWorkspaceId,
            targetWorkspaceId: transfer.target.workspaceId,
            { sourceState, targetState in
                guard let moveResult = engine.moveColumnToWorkspace(
                    transfer.column,
                    from: transfer.sourceWorkspaceId,
                    to: NiriWorkspaceDestination(
                        workspaceId: transfer.target.workspaceId,
                        orientation: transfer.target.orientation
                    ),
                    sourceState: &sourceState,
                    targetState: &targetState
                ) else { return nil }
                engine.activateWindow(transfer.selectedWindow.id, in: transfer.target.workspaceId)
                targetState.selectedNodeId = transfer.selectedWindow.id
                engine.ensureSelectionVisible(
                    node: transfer.selectedWindow,
                    context: transfer.target,
                    state: &targetState
                )
                return (moveResult, transfer.movedTokens)
            }
        )
    }
}

extension WorkspaceNavigationHandler {
    @discardableResult
    func rebindFloatingWindow(
        handle: WindowHandle,
        toWorkspaceId targetWorkspaceId: WorkspaceDescriptor.ID,
        onMonitor targetMonitor: Monitor
    ) -> Bool {
        guard let controller else { return false }
        let workspaceManager = controller.workspaceManager
        let token = handle.id
        guard let entry = floatingTransferEntry(
            handle,
            targetWorkspaceId: targetWorkspaceId,
            targetMonitor: targetMonitor,
            controller: controller
        ) else { return false }

        let sourceWorkspaceId = entry.workspaceId
        let activeRequest = controller.intentLedger.activeManagedRequest
        let matchingRequest = activeRequest?.token == token ? activeRequest : nil
        let hasNewerUnrelatedRequest = activeRequest.map { $0.token != token } ?? false
        let hasUnrelatedPendingFocus = workspaceManager.pendingFocusedToken.map { $0 != token } ?? false
        let shouldRehomeFocusedWindow = workspaceManager.selectedManagedToken == token
            && !hasNewerUnrelatedRequest
            && !hasUnrelatedPendingFocus

        controller.reassignManagedWindow(token, to: targetWorkspaceId)
        guard workspaceManager.workspace(for: token) == targetWorkspaceId else { return false }

        _ = workspaceManager.resolveAndSetWorkspaceFocusToken(in: sourceWorkspaceId)

        retargetFloatingTransferFocus(
            token,
            workspaceId: targetWorkspaceId,
            monitorId: targetMonitor.id,
            matchingRequest: matchingRequest,
            shouldRehomeFocusedWindow: shouldRehomeFocusedWindow
        )

        return true
    }

    private func floatingTransferEntry(
        _ handle: WindowHandle,
        targetWorkspaceId: WorkspaceDescriptor.ID,
        targetMonitor: Monitor,
        controller: WMController
    ) -> WindowState? {
        let workspaceManager = controller.workspaceManager
        let token = handle.id
        guard let entry = workspaceManager.entry(for: token),
              workspaceManager.handle(for: token) === handle,
              !workspaceManager.isWindowSuppressedByMacOS(entry.token),
              entry.mode == .floating,
              entry.workspaceId != targetWorkspaceId,
              workspaceManager.descriptor(for: targetWorkspaceId) != nil,
              workspaceManager.monitor(byId: targetMonitor.id) != nil,
              workspaceManager.monitorId(for: entry.workspaceId) != targetMonitor.id,
              workspaceManager.monitorId(for: targetWorkspaceId) == targetMonitor.id,
              workspaceManager.activeWorkspaceOrFirst(on: targetMonitor.id)?.id == targetWorkspaceId
        else {
            return nil
        }

        return entry
    }

    private func retargetFloatingTransferFocus(
        _ token: WindowToken,
        workspaceId targetWorkspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID,
        matchingRequest: ManagedFocusRequest?,
        shouldRehomeFocusedWindow: Bool
    ) {
        guard let controller else { return }
        let workspaceManager = controller.workspaceManager
        if let matchingRequest {
            guard let retargetedRequest = controller.intentLedger.retargetManagedRequest(
                requestId: matchingRequest.requestId,
                token: token,
                to: targetWorkspaceId
            ) else {
                return
            }
            if shouldRehomeFocusedWindow {
                _ = workspaceManager.rehomeManagedFocusRequest(
                    token,
                    in: targetWorkspaceId,
                    onMonitor: monitorId,
                    requestId: retargetedRequest.requestId
                )
            } else {
                _ = workspaceManager.beginManagedFocusRequest(
                    token,
                    in: targetWorkspaceId,
                    onMonitor: monitorId,
                    requestId: retargetedRequest.requestId
                )
            }
        } else if shouldRehomeFocusedWindow {
            _ = workspaceManager.setManagedFocus(
                token,
                in: targetWorkspaceId,
                onMonitor: monitorId
            )
        }
    }
}

extension WorkspaceNavigationHandler {
    @discardableResult
    func focusMonitorCyclic(previous: Bool, from originatingMonitor: Monitor.ID? = nil) -> Bool {
        guard let controller else { return false }
        guard let currentMonitorId = originatingMonitor ?? interactionMonitorId(for: controller)
        else { return false }

        let targetMonitor: Monitor? = if previous {
            controller.workspaceManager.previousMonitor(from: currentMonitorId)
        } else {
            controller.workspaceManager.nextMonitor(from: currentMonitorId)
        }

        guard let target = targetMonitor else { return false }
        return switchToMonitor(target.id, fromMonitor: currentMonitorId)
    }

    @discardableResult
    func focusLastMonitor() -> Bool {
        guard let controller else { return false }
        guard let previousId = controller.workspaceManager.previousInteractionMonitorId else { return false }
        guard let currentMonitorId = interactionMonitorId(for: controller)
        else { return false }

        guard controller.workspaceManager.monitors.contains(where: { $0.id == previousId }) else { return false }

        return switchToMonitor(previousId, fromMonitor: currentMonitorId)
    }

    @discardableResult
    func focusMonitor(direction: Direction) -> Bool {
        guard let controller else { return false }
        guard let currentMonitorId = interactionMonitorId(for: controller) else { return false }
        guard let target = controller.workspaceManager.adjacentMonitor(
            from: currentMonitorId,
            direction: direction
        ) else { return false }
        guard let targetWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: target.id)
        else { return false }

        let sourceFrame = controller.workspaceManager.selectedManagedToken
            .flatMap { controller.preferredKeyboardFocusFrame(for: $0) }
        let candidates = controller.workspaceManager.tiledEntries(in: targetWorkspace.id)
            .lazy
            .compactMap { entry -> (token: WindowToken, frame: CGRect)? in
                if controller.isManagedWindowSuppressedByMacOS(entry.token) {
                    return nil
                }
                return controller.preferredKeyboardFocusFrame(for: entry.token).map {
                    (token: entry.token, frame: $0)
                }
            }
        guard let chosen = Self.spatialNeighborToken(
            from: sourceFrame,
            candidates: candidates,
            direction: direction,
            targetFrame: controller.insetWorkingFrame(for: target)
        ) else { return false }
        _ = controller.workspaceManager.rememberFocus(chosen, in: targetWorkspace.id)
        return switchToMonitor(target.id, fromMonitor: currentMonitorId)
    }

    static func spatialNeighborToken<Candidates: Sequence>(
        from sourceFrame: CGRect?,
        candidates: Candidates,
        direction: Direction,
        targetFrame: @autoclosure () -> CGRect
    ) -> WindowToken? where Candidates.Element == (token: WindowToken, frame: CGRect) {
        var iterator = candidates.makeIterator()
        guard var chosen = iterator.next() else { return nil }
        let targetFrame = targetFrame()

        func crossOverlaps(_ frame: CGRect) -> Bool {
            guard let sourceFrame else { return true }
            switch direction {
            case .left,
                 .right:
                return frame.maxY > sourceFrame.minY && frame.minY < sourceFrame.maxY
            case .up,
                 .down:
                return frame.maxX > sourceFrame.minX && frame.minX < sourceFrame.maxX
            }
        }
        func edgeDistance(_ frame: CGRect) -> CGFloat {
            switch direction {
            case .left: targetFrame.maxX - frame.maxX
            case .right: frame.minX - targetFrame.minX
            case .up: frame.minY - targetFrame.minY
            case .down: targetFrame.maxY - frame.maxY
            }
        }
        func crossCenter(_ frame: CGRect) -> CGFloat {
            switch direction {
            case .left,
                 .right: frame.midY
            case .up,
                 .down: frame.midX
            }
        }

        let anchor = sourceFrame.map(crossCenter) ?? crossCenter(targetFrame)
        func outranks(_ lhs: Candidates.Element, _ rhs: Candidates.Element) -> Bool {
            let lhsOverlap = crossOverlaps(lhs.frame) ? 0 : 1
            let rhsOverlap = crossOverlaps(rhs.frame) ? 0 : 1
            if lhsOverlap != rhsOverlap { return lhsOverlap < rhsOverlap }
            let lhsEdge = edgeDistance(lhs.frame)
            let rhsEdge = edgeDistance(rhs.frame)
            if lhsEdge != rhsEdge { return lhsEdge < rhsEdge }
            return abs(crossCenter(lhs.frame) - anchor) < abs(crossCenter(rhs.frame) - anchor)
        }
        while let candidate = iterator.next() {
            if outranks(candidate, chosen) { chosen = candidate }
        }
        return chosen.token
    }

    @discardableResult
    private func switchToMonitor(
        _ targetMonitorId: Monitor.ID,
        fromMonitor currentMonitorId: Monitor.ID
    ) -> Bool {
        guard let controller, targetMonitorId != currentMonitorId else { return false }

        guard let targetWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: targetMonitorId)
        else {
            return false
        }

        _ = controller.workspaceManager.setInteractionMonitor(targetMonitorId)
        let focusToken = controller.resolveAndSetWorkspaceFocusToken(for: targetWorkspace.id)

        controller.layoutRefreshController.commitWorkspaceTransition(
            affectedWorkspaces: [targetWorkspace.id],
            reason: .workspaceTransition
        ) { [weak controller] in
            if let focusToken {
                controller?.focusWindow(focusToken)
            }
        }
        return true
    }
}

extension WorkspaceNavigationHandler {
    @discardableResult
    func moveWindowToMonitor(direction: Direction) -> ExternalCommandResult {
        moveFocusedWindowToMonitor(direction: direction, focusPolicy: .configured)
    }

    func moveWindowAcrossMonitorAtEdge(direction: Direction) -> ExternalCommandResult {
        let result = moveFocusedWindowToMonitor(direction: direction, focusPolicy: .alwaysFollow)
        return result == .notFound ? .noChange : result
    }

    private func moveFocusedWindowToMonitor(
        direction: Direction,
        focusPolicy: WorkspaceMoveFocusPolicy
    ) -> ExternalCommandResult {
        guard let controller,
              let token = controller.workspaceManager.selectedManagedToken,
              let source = controller.workspaceManager.workspace(for: token),
              let monitor = controller.workspaceManager.monitorId(for: source),
              let adjacent = controller.workspaceManager.adjacentMonitor(from: monitor, direction: direction)
        else { return .notFound }

        saveNiriViewportState(for: source)
        guard case let .changed(mutation) = moveWindow(
            handle: WindowHandle(id: token), from: source, to: adjacent, direction: direction, controller: controller
        ) else { return .noChange }
        finishWorkspaceMove(mutation, focusPolicy: focusPolicy)
        return .executed
    }

    func moveWindowToMonitor(
        handle: WindowHandle,
        direction: Direction
    ) -> StructuralMutationOutcome {
        guard let controller,
              let source = controller.workspaceManager.workspace(for: handle.id),
              let monitor = controller.workspaceManager.monitorId(for: source),
              let adjacent = controller.workspaceManager.adjacentMonitor(from: monitor, direction: direction)
        else { return .unchanged }
        return moveWindow(handle: handle, from: source, to: adjacent, direction: direction, controller: controller)
    }

    private func moveWindow(
        handle: WindowHandle,
        from sourceWorkspaceId: WorkspaceDescriptor.ID,
        to targetMonitor: Monitor,
        direction: Direction,
        controller: WMController
    ) -> StructuralMutationOutcome {
        guard controller.workspaceManager.entry(for: handle.id)?.target.hostedMetadata?.role.parent == nil,
              let targetWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(on: targetMonitor.id),
              targetWorkspace.id != sourceWorkspaceId
        else { return .unchanged }

        let targetIsNiri = true
        let stacksIntoColumn = targetIsNiri && controller.settings.niri.moveWindowStacksIntoColumn
        let anchorToken: WindowToken? = stacksIntoColumn ? Self.spatialNeighborToken(
            from: controller.preferredKeyboardFocusFrame(for: handle.id),
            candidates: controller.workspaceManager.tiledEntries(in: targetWorkspace.id)
                .filter { !controller.isManagedWindowSuppressedByMacOS($0.token) }
                .compactMap { entry in
                    controller.preferredKeyboardFocusFrame(for: entry.token).map { (token: entry.token, frame: $0) }
                },
            direction: direction,
            targetFrame: controller.insetWorkingFrame(for: targetMonitor)
        ) : nil

        let outcome = moveWindow(handle: handle, toWorkspaceId: targetWorkspace.id)
        guard case let .changed(mutation) = outcome else { return outcome }

        if targetIsNiri,
           controller.niriEngine?.findNode(for: handle, in: targetWorkspace.id) != nil
        {
            controller.niriLayoutHandler.consumeTransferredWindow(
                handle.id,
                in: targetWorkspace.id,
                enteringFrom: direction,
                anchorToken: anchorToken
            )
        }

        return .changed(
            StructuralMutation(
                sourceWorkspaceId: mutation.sourceWorkspaceId,
                destinationWorkspaceId: mutation.destinationWorkspaceId,
                selectedHandle: mutation.selectedHandle,
                scrollWorkspaceId: nil
            )
        )
    }

    @discardableResult
    func swapCurrentWorkspaceWithMonitor(
        direction: Direction, on originatingMonitor: Monitor.ID? = nil
    ) -> ExternalCommandResult {
        guard let controller else { return .notFound }
        guard let currentMonitorId = originatingMonitor ?? interactionMonitorId(for: controller)
        else { return .notFound }

        guard let targetMonitor = controller.workspaceManager.adjacentMonitor(
            from: currentMonitorId,
            direction: direction
        ) else { return .notFound }

        let currentWorkspace = if originatingMonitor != nil {
            controller.workspaceManager.activeWorkspaceOrFirst(on: currentMonitorId)
        } else {
            controller.activeWorkspace()
        }
        guard let currentWsId = currentWorkspace?.id,
              let targetWsId = controller.workspaceManager.activeWorkspace(on: targetMonitor.id)?.id
        else { return .noChange }

        saveNiriViewportState(for: currentWsId)
        restoreRememberedSelection(in: targetWsId)

        guard controller.workspaceManager.swapWorkspaces(
            currentWsId, on: currentMonitorId,
            with: targetWsId, on: targetMonitor.id
        ) else { return .noChange }

        controller.syncMonitorsToNiriEngine()

        let focusToken = controller.resolveAndSetWorkspaceFocusToken(for: targetWsId)

        controller.layoutRefreshController.commitWorkspaceTransition(
            affectedWorkspaces: [currentWsId, targetWsId],
            reason: .workspaceTransition
        ) { [weak controller] in
            if let focusToken {
                controller?.focusWindow(focusToken)
            }
        }
        return .executed
    }

    func moveWorkspaceToMonitor(
        _ workspaceId: WorkspaceDescriptor.ID,
        direction: Direction,
        force: Bool
    ) -> WorkspaceMonitorMoveOutcome? {
        guard let controller,
              let sourceMonitor = controller.workspaceManager.monitorForWorkspace(workspaceId),
              let targetMonitor = controller.workspaceManager.adjacentMonitor(
                  from: sourceMonitor.id,
                  direction: direction
              )
        else {
            return nil
        }
        return moveWorkspaceToMonitor(workspaceId, to: targetMonitor.id, force: force)
    }

    func moveWorkspaceToMonitor(
        _ workspaceId: WorkspaceDescriptor.ID,
        to targetMonitorId: Monitor.ID,
        force: Bool
    ) -> WorkspaceMonitorMoveOutcome? {
        guard let controller else { return nil }
        let outcome = controller.workspaceManager.moveWorkspaceToMonitor(
            workspaceId,
            to: targetMonitorId,
            force: force
        )
        controller.layoutRefreshController.commitWorkspaceMonitorTransition(outcome)
        return outcome
    }

    func moveWindowToWorkspaceOnMonitor(
        handle: WindowHandle,
        workspaceIndex: Int,
        monitorDirection: Direction
    ) -> StructuralMutationOutcome {
        guard let rawWorkspaceId = WorkspaceIDPolicy.rawID(from: max(0, workspaceIndex) + 1) else {
            return .unchanged
        }
        return moveWindowToWorkspaceOnMonitor(
            handle: handle,
            rawWorkspaceId: rawWorkspaceId,
            monitorDirection: monitorDirection
        )
    }

    func moveWindowToWorkspaceOnMonitor(
        handle: WindowHandle,
        rawWorkspaceId: String,
        monitorDirection: Direction
    ) -> StructuralMutationOutcome {
        guard let controller,
              let sourceWorkspaceId = controller.workspaceManager.workspace(for: handle.id),
              let sourceMonitorId = controller.workspaceManager.monitorId(for: sourceWorkspaceId),
              let targetMonitor = controller.workspaceManager.adjacentMonitor(
                  from: sourceMonitorId,
                  direction: monitorDirection
              ),
              let targetWorkspaceId = controller.workspaceManager.workspaceId(
                  for: rawWorkspaceId,
                  createIfMissing: false
              ),
              controller.workspaceManager.monitorId(for: targetWorkspaceId) == targetMonitor.id
        else {
            return .unchanged
        }
        return moveWindow(handle: handle, toWorkspaceId: targetWorkspaceId)
    }

    @discardableResult
    func moveFocusedWindow(toWorkspaceIndex index: Int, onMonitor direction: Direction) -> ExternalCommandResult {
        guard index >= 0, index < Int.max else { return .invalidArguments }
        let rawWorkspaceID = String(index + 1)
        guard let controller, let token = controller.workspaceManager.selectedManagedToken else { return .notFound }
        if let source = controller.workspaceManager.workspace(for: token),
           controller.workspaceManager.descriptor(for: source)?.name == rawWorkspaceID
        {
            return .noChange
        }
        guard case let .changed(mutation) = moveWindowToWorkspaceOnMonitor(
            handle: WindowHandle(id: token),
            rawWorkspaceId: rawWorkspaceID,
            monitorDirection: direction
        ) else { return .notFound }

        finishWorkspaceMove(mutation)
        return .executed
    }
}

extension WorkspaceNavigationHandler {
    func finishWorkspaceMove(
        _ mutation: StructuralMutation,
        focusPolicy: WorkspaceMoveFocusPolicy = .configured,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) {
        guard let controller else { return }
        let sourceWorkspaceId = mutation.sourceWorkspaceId

        if let sourceMonitor = controller.workspaceManager.monitor(for: sourceWorkspaceId) {
            controller.layoutRefreshController.stopScrollAnimation(for: sourceMonitor.displayId)
        }
        if focusPolicy == .retainCurrent {
            controller.layoutRefreshController.commitWorkspaceTransition(
                affectedWorkspaces: mutation.affectedWorkspaceIds,
                reason: .workspaceTransition
            )
            return
        }

        let completion = workspaceMoveFocusCompletion(
            mutation,
            focusPolicy: focusPolicy,
            focusOrigin: focusOrigin,
            controller: controller
        )
        let postLayout = completion.postLayout

        let newestFocusIntentId = controller.intentLedger.newestFocusIntentId()
        let focusEpochSeq = controller.workspaceManager.worldSeq
        let postLayoutIfFocusStillCurrent: LayoutRefreshController.PostLayoutAction = { [weak controller] in
            guard let controller,
                  controller.intentLedger.newestFocusIntentId() == newestFocusIntentId
            else {
                return
            }
            postLayout()
        }
        controller.layoutRefreshController.commitWorkspaceTransition(
            affectedWorkspaces: mutation.affectedWorkspaceIds,
            reason: .workspaceTransition,
            postLayoutGateWorkspaceIds: completion.gateWorkspaceIds,
            postLayout: postLayoutIfFocusStillCurrent,
            postLayoutInvalidated: { [weak controller] in
                guard let controller,
                      controller.workspaceManager.isSeqEpochCurrent(focusEpochSeq, domains: .focus)
                else { return }
                postLayoutIfFocusStillCurrent()
            }
        )
    }

    func recoverSourceFocus(
        after transfer: WindowTransferResult,
        from workspaceId: WorkspaceDescriptor.ID
    ) {
        controller?.recoverSourceFocusAfterMove(
            in: workspaceId,
            preferredToken: transfer.newSourceFocusToken
        )
    }

    func restoreRememberedSelection(in workspaceId: WorkspaceDescriptor.ID) {
        guard let controller,
              let token = controller.workspaceManager.lastFocusedToken(in: workspaceId)
        else { return }

        guard let node = controller.niriEngine?.findNode(for: token, in: workspaceId) else { return }
        commitWorkspaceSelection(nodeId: node.id, focusedToken: token, in: workspaceId)
    }

    func transferredWindowNiriViewportState(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) -> ViewportState? {
        guard let controller else { return nil }
        guard let engine = controller.niriEngine,
              let movedNode = engine.findNode(for: token, in: workspaceId),
              let monitor = controller.workspaceManager.monitor(for: workspaceId)
        else {
            return nil
        }

        var state = controller.workspaceManager.niriViewportState(for: workspaceId)
        state.selectedNodeId = movedNode.id
        controller.workspaceManager.withEngineMutationScope {
            engine.activateWindow(movedNode.id, in: workspaceId)
            if engine.singleWindowLayoutContext(in: workspaceId) != nil {
                controller.niriLayoutHandler.resetViewportForSingleWindowFit(state: &state)
            } else {
                engine.ensureSelectionVisible(
                    node: movedNode,
                    context: .init(
                        workspaceId: workspaceId,
                        motion: controller.motionPolicy.snapshot(),
                        workingFrame: controller.niriWorkingFrame(for: monitor),
                        gaps: controller.innerGap(for: monitor),
                        orientation: controller.settings.monitors.effectiveOrientation(for: monitor)
                    ),
                    state: &state
                )
            }
        }
        return state
    }

    private struct WorkspaceMoveFocusCompletion {
        let gateWorkspaceIds: Set<WorkspaceDescriptor.ID>
        let postLayout: LayoutRefreshController.PostLayoutAction
    }

    private func workspaceMoveFocusCompletion(
        _ mutation: StructuralMutation,
        focusPolicy: WorkspaceMoveFocusPolicy,
        focusOrigin: ManagedFocusOrigin,
        controller: WMController
    ) -> WorkspaceMoveFocusCompletion {
        let sourceWorkspaceId = mutation.sourceWorkspaceId
        let destinationWorkspaceId = mutation.destinationWorkspaceId
        let gateWorkspaceIds: Set<WorkspaceDescriptor.ID>
        let postLayout: LayoutRefreshController.PostLayoutAction
        if focusPolicy == .alwaysFollow || controller.settings.focus.followsWindowToMonitor {
            controller.isTransferringWindow = true
            defer { controller.isTransferringWindow = false }

            if let targetMonitor = controller.workspaceManager.monitorForWorkspace(destinationWorkspaceId) {
                _ = controller.workspaceManager.setActiveWorkspace(
                    destinationWorkspaceId,
                    on: targetMonitor.id
                )
            }

            let focusToken = mutation.selectedHandle.id
            gateWorkspaceIds = [destinationWorkspaceId]
            postLayout = { [weak controller] in
                guard let controller,
                      controller.activeWorkspace()?.id == destinationWorkspaceId,
                      controller.workspaceManager.entry(for: focusToken)?.workspaceId == destinationWorkspaceId
                else {
                    return
                }
                controller.focusWindow(focusToken, origin: focusOrigin)
            }
        } else {
            gateWorkspaceIds = [sourceWorkspaceId]
            postLayout = { [weak self, weak controller] in
                guard let controller,
                      controller.activeWorkspace()?.id == sourceWorkspaceId
                else {
                    return
                }
                if let focusToken = controller.resolveAndSetWorkspaceFocusToken(for: sourceWorkspaceId),
                   controller.workspaceManager.entry(for: focusToken)?.workspaceId == sourceWorkspaceId
                {
                    controller.focusWindow(focusToken, origin: focusOrigin)
                } else if controller.workspaceManager.entries(in: sourceWorkspaceId).isEmpty {
                    self?.clearManagedFocusAfterEmptyWorkspaceSwitch()
                }
            }
        }

        return WorkspaceMoveFocusCompletion(gateWorkspaceIds: gateWorkspaceIds, postLayout: postLayout)
    }
}

extension WorkspaceNavigationHandler {
    func activateOverviewWorkspace(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let controller,
              let workspace = controller.workspaceManager.descriptor(for: workspaceId)
        else { return false }
        return switchWorkspace(rawWorkspaceID: workspace.name, affectedWorkspaces: [workspaceId])
    }

    func createOverviewWorkspace(on monitorId: Monitor.ID) -> WorkspaceDescriptor? {
        guard let controller,
              controller.workspaceManager.monitor(byId: monitorId) != nil
        else { return nil }
        let manager = controller.workspaceManager
        var candidate = manager.workspaces(on: monitorId).last.flatMap { Int($0.name) } ?? 0
        while true {
            let next = candidate.addingReportingOverflow(1)
            guard !next.overflow else { return nil }
            candidate = next.partialValue
            let name = String(candidate)
            guard manager.workspaceId(named: name) == nil else { continue }
            guard let workspace = manager.createDynamicWorkspace(named: name, on: monitorId) else { return nil }
            controller.syncMonitorsToNiriEngine()
            return workspace
        }
    }
}

extension WorkspaceNavigationHandler {
    private struct WorkspaceTransitionFocusHandoff {
        let focusToken: WindowToken?
        let shouldClearManagedFocus: Bool
    }

    private func resolveWorkspaceTransitionFocusHandoff(
        for workspaceId: WorkspaceDescriptor.ID
    ) -> WorkspaceTransitionFocusHandoff {
        guard let controller else {
            return WorkspaceTransitionFocusHandoff(
                focusToken: nil,
                shouldClearManagedFocus: false
            )
        }
        let focusToken = controller.resolveAndSetWorkspaceFocusToken(for: workspaceId)
        let shouldClearManagedFocus = focusToken == nil && controller.workspaceManager.entries(in: workspaceId).isEmpty
        return WorkspaceTransitionFocusHandoff(
            focusToken: focusToken,
            shouldClearManagedFocus: shouldClearManagedFocus
        )
    }

    func clearManagedFocusAfterEmptyWorkspaceSwitch() {
        guard let controller else { return }
        let canceledRequest = controller.intentLedger.cancelManagedRequest()
        if let canceledRequest {
            _ = controller.workspaceManager.cancelManagedFocusRequest(
                matching: canceledRequest.token,
                workspaceId: canceledRequest.workspaceId,
                requestId: canceledRequest.requestId
            )
            controller.intentLedger.discardPendingFocus(canceledRequest.token)
        }
        _ = controller.workspaceManager.clearNativeFocusOwner()
        controller.windowFocusOperations.activateApp(getpid())
    }

    func commitWorkspaceTransitionFocusHandoff(
        targetWorkspaceId: WorkspaceDescriptor.ID,
        monitor: Monitor?,
        startScrollAnimation: Bool,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = [],
        placementSubmitted: LayoutRefreshController.PostLayoutAction? = nil,
        placementInvalidated: LayoutRefreshController.PostLayoutAction? = nil,
        keyboardFlight: ObjectIdentifier? = nil
    ) {
        guard let controller else { return }
        let handoff = resolveWorkspaceTransitionFocusHandoff(for: targetWorkspaceId)
        if let monitor {
            controller.layoutRefreshController.stopScrollAnimation(for: monitor.displayId)
        }
        let newestFocusIntentId = controller.intentLedger.newestFocusIntentId()
        let focusEpochSeq = controller.workspaceManager.worldSeq
        let handoffAction: LayoutRefreshController.PostLayoutAction = { [weak self, weak controller] in
            guard let controller else { return }
            if let focusToken = handoff.focusToken {
                controller.focusWindow(focusToken)
            } else if handoff.shouldClearManagedFocus {
                self?.clearManagedFocusAfterEmptyWorkspaceSwitch()
            }
            if startScrollAnimation {
                controller.layoutRefreshController.startScrollAnimation(for: targetWorkspaceId)
            }
        }
        let invalidated: LayoutRefreshController.PostLayoutAction = { [weak controller] in
            placementInvalidated?()
            guard let controller,
                  controller.intentLedger.newestFocusIntentId() == newestFocusIntentId,
                  controller.workspaceManager.isSeqEpochCurrent(focusEpochSeq, domains: .focus)
            else { return }
            handoffAction()
        }
        let keyboardFocusTarget = RefreshPostLayoutAction.KeyboardFocusTarget(
            workspaceId: targetWorkspaceId, token: handoff.focusToken, monitorId: monitor?.id,
            flight: startScrollAnimation || placementSubmitted == nil ? nil : keyboardFlight,
            focusIntent: newestFocusIntentId
        )
        controller.layoutRefreshController.commitWorkspaceTransition(
            affectedWorkspaces: affectedWorkspaces,
            reason: .workspaceTransition,
            postLayout: workspacePlacementAction(
                handoffAction,
                placementSubmitted,
                keyboardFocusTarget: keyboardFocusTarget
            ),
            postLayoutInvalidated: invalidated,
            keyboardFocusTarget: keyboardFocusTarget
        )
    }

    private func workspacePlacementAction(
        _ handoff: @escaping LayoutRefreshController.PostLayoutAction,
        _ placementSubmitted: LayoutRefreshController.PostLayoutAction?,
        keyboardFocusTarget: RefreshPostLayoutAction.KeyboardFocusTarget?
    ) -> LayoutRefreshController.PostLayoutAction? {
        if keyboardFocusTarget != nil { return placementSubmitted }
        return {
            handoff()
            placementSubmitted?()
        }
    }
}
