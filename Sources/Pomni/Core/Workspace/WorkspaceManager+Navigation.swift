// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    @discardableResult
    func swapWorkspaces(
        _ workspace1Id: WorkspaceDescriptor.ID,
        on monitor1Id: Monitor.ID,
        with workspace2Id: WorkspaceDescriptor.ID,
        on monitor2Id: Monitor.ID
    ) -> Bool {
        guard let monitor1 = monitor(byId: monitor1Id),
              let monitor2 = monitor(byId: monitor2Id),
              monitor1Id != monitor2Id else { return false }

        guard isValidAssignment(workspaceId: workspace1Id, monitorId: monitor2.id),
              isValidAssignment(workspaceId: workspace2Id, monitorId: monitor1.id) else { return false }
        let previousWorkspace1 = visibleWorkspaceId(on: monitor1.id)
        let previousWorkspace2 = visibleWorkspaceId(on: monitor2.id)

        updateMonitorSession(monitor1.id) { session in
            session.previousVisibleWorkspaceId = previousWorkspace1
            session.visibleWorkspaceId = workspace2Id
        }
        updateWorkspace(workspace2Id) { workspace in
            workspace.assignedMonitorPoint = monitor1.workspaceAnchorPoint
        }

        updateMonitorSession(monitor2.id) { session in
            session.previousVisibleWorkspaceId = previousWorkspace2
            session.visibleWorkspaceId = workspace1Id
        }
        updateWorkspace(workspace1Id) { workspace in
            workspace.assignedMonitorPoint = monitor2.workspaceAnchorPoint
        }

        noteInvalidation(workspaceId: workspace1Id, domains: [.workspace, .layout, .focus])
        noteInvalidation(workspaceId: workspace2Id, domains: [.workspace, .layout, .focus])
        notifySessionStateChanged()
        return true
    }

    func setActiveWorkspace(
        _ workspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID,
        updateInteractionMonitor: Bool = true
    ) -> Bool {
        guard let monitor = monitor(byId: monitorId) else { return false }
        return setActiveWorkspaceInternal(
            workspaceId,
            on: monitor.id,
            anchorPoint: monitor.workspaceAnchorPoint,
            updateInteractionMonitor: updateInteractionMonitor
        )
    }

    func assignWorkspaceToMonitor(_ workspaceId: WorkspaceDescriptor.ID, monitorId: Monitor.ID) {
        guard let monitor = monitor(byId: monitorId) else { return }
        guard isValidAssignment(workspaceId: workspaceId, monitorId: monitor.id) else { return }
        updateWorkspace(workspaceId) { $0.assignedMonitorPoint = monitor.workspaceAnchorPoint }
    }
}

extension WorkspaceManager {
    func rearrangeWorkspacesOnMonitors(
        previousMonitorSessions: [Monitor.ID: MonitorSession]
    ) {
        let context = monitorResolutionContext()
        let oldForward = activeVisibleWorkspaceMap(from: previousMonitorSessions)
        var oldMonitorById: [Monitor.ID: Monitor] = [:]

        for monitor in monitors {
            oldMonitorById[monitor.id] = monitor
        }
        let visibleSnapshots = oldForward.compactMap { monitorId, workspaceId -> WorkspaceRestoreSnapshot? in
            guard let monitor = oldMonitorById[monitorId] else { return nil }
            return WorkspaceRestoreSnapshot(
                monitor: MonitorRestoreKey(monitor: monitor),
                workspaceId: workspaceId
            )
        }
        let restoredAssignments = resolveWorkspaceRestoreAssignments(
            snapshots: visibleSnapshots,
            monitors: monitors,
            workspaceExists: { descriptor(for: $0) != nil }
        )

        commitMonitorSessions(monitorSessionSnapshots.mapValues { session in
            var pruned = session
            pruned.visibleWorkspaceId = nil
            return pruned
        })

        for newMonitor in context.sortedMonitors {
            if let existingWorkspaceId = restoredAssignments[newMonitor.id],
               workspaceMonitorId(for: existingWorkspaceId, context: context) == newMonitor.id,
               setActiveWorkspaceInternal(
                   existingWorkspaceId,
                   on: newMonitor.id,
                   anchorPoint: newMonitor.workspaceAnchorPoint,
                   notify: false,
                   context: context
               )
            {
                continue
            }
            if let defaultWorkspaceId = defaultVisibleWorkspaceId(on: newMonitor.id) {
                _ = setActiveWorkspaceInternal(
                    defaultWorkspaceId,
                    on: newMonitor.id,
                    anchorPoint: newMonitor.workspaceAnchorPoint,
                    notify: false,
                    context: context
                )
            }
        }

        notifySessionStateChanged()
    }

    func defaultVisibleWorkspaceId(on monitorId: Monitor.ID) -> WorkspaceDescriptor.ID? {
        let assigned = workspaces(on: monitorId)
        guard !assigned.isEmpty else { return nil }
        return assigned.first?.id
    }

    func expectedVisibleMonitorIds() -> Set<Monitor.ID> {
        Set(monitors.compactMap { monitor in
            defaultVisibleWorkspaceId(on: monitor.id) == nil ? nil : monitor.id
        })
    }

    func sourceReplacementWorkspaceId(
        for movedWorkspaceId: WorkspaceDescriptor.ID,
        on sourceMonitorId: Monitor.ID,
        context: MonitorResolutionContext
    ) -> WorkspaceDescriptor.ID? {
        let isEligible: (WorkspaceDescriptor.ID) -> Bool = { workspaceId in
            guard workspaceId != movedWorkspaceId,
                  self.effectiveMonitor(for: workspaceId, context: context)?.id == sourceMonitorId
            else {
                return false
            }
            guard let visibleMonitorId = self.monitorIdShowingWorkspace(workspaceId) else {
                return true
            }
            return visibleMonitorId == sourceMonitorId
        }

        if let previousWorkspaceId = previousVisibleWorkspaceId(on: sourceMonitorId),
           isEligible(previousWorkspaceId)
        {
            return previousWorkspaceId
        }
        return sortedWorkspaces().first { isEligible($0.id) }?.id
    }
}

extension WorkspaceManager {
    func commitWorkspaceMonitorMove(
        _ workspace: WorkspaceDescriptor,
        to targetMonitor: Monitor,
        monitorSessions nextMonitorSessions: [Monitor.ID: MonitorSession],
        floatingStates: [WindowToken: FloatingState],
        transfersManagedFocus: Bool
    ) {
        let workspaceId = workspace.id
        removeAnimationMotions(for: [workspaceId])
        commitWorldEvent(
            .userCommand(
                workspaceId: workspaceId,
                label: "workspace_monitor_move",
                source: .command
            ),
            monitors: monitors,
            preMutate: {
                self.workspaceCatalog.storeRelocatedWorkspace(workspace)
                self.pendingRuntimeMonitorOverrideClearWorkspaceIds.remove(workspaceId)
                self.applyWorkspaceMonitorRelocation(
                    WorkspaceMonitorRelocation(
                        workspaceId: workspaceId,
                        targetMonitor: targetMonitor,
                        floatingStates: floatingStates
                    ),
                    sessions: nextMonitorSessions,
                    transferInteraction: transfersManagedFocus
                )
                self.invalidateWorkspaceProjectionCaches()
            },
            resolvePlan: { plan, _, _ in plan }
        )
    }
}

extension WorkspaceManager {
    func workspaces(on monitorId: Monitor.ID) -> [WorkspaceDescriptor] {
        workspaceIdsByMonitor()[monitorId]?.compactMap(descriptor(for:)) ?? []
    }

    func primaryWorkspace() -> WorkspaceDescriptor? {
        let monitor = monitors.first(where: { $0.isMain }) ?? monitors.first
        guard let monitor else { return nil }
        return activeWorkspaceOrFirst(on: monitor.id)
    }

    func activeWorkspace(on monitorId: Monitor.ID) -> WorkspaceDescriptor? {
        guard let mon = monitor(byId: monitorId) else { return nil }
        guard let workspaceId = visibleWorkspaceId(on: mon.id) else { return nil }
        return descriptor(for: workspaceId)
    }

    func previousWorkspace(on monitorId: Monitor.ID) -> WorkspaceDescriptor? {
        guard let monitor = monitor(byId: monitorId) else { return nil }
        guard let prevId = previousVisibleWorkspaceId(on: monitor.id) else { return nil }
        guard prevId != visibleWorkspaceId(on: monitor.id) else { return nil }
        return descriptor(for: prevId)
    }

    func nextWorkspaceInOrder(
        on monitorId: Monitor.ID,
        from workspaceId: WorkspaceDescriptor.ID,
        wrapAround: Bool,
        skipEmpty: Bool = false
    ) -> WorkspaceDescriptor? {
        adjacentWorkspaceInOrder(
            on: monitorId,
            from: workspaceId,
            offset: 1,
            wrapAround: wrapAround,
            skipEmpty: skipEmpty
        )
    }

    func previousWorkspaceInOrder(
        on monitorId: Monitor.ID,
        from workspaceId: WorkspaceDescriptor.ID,
        wrapAround: Bool,
        skipEmpty: Bool = false
    ) -> WorkspaceDescriptor? {
        adjacentWorkspaceInOrder(
            on: monitorId,
            from: workspaceId,
            offset: -1,
            wrapAround: wrapAround,
            skipEmpty: skipEmpty
        )
    }

    func isOccupied(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        !barVisibleEntries(in: workspaceId, showFloatingWindows: true).isEmpty
    }

    func activeWorkspaceOrFirst(on monitorId: Monitor.ID) -> WorkspaceDescriptor? {
        if let active = activeWorkspace(on: monitorId) {
            return active
        }
        guard let defaultWorkspaceId = defaultVisibleWorkspaceId(on: monitorId) else { return nil }
        return descriptor(for: defaultWorkspaceId)
    }

    private func adjacentWorkspaceInOrder(
        on monitorId: Monitor.ID,
        from workspaceId: WorkspaceDescriptor.ID,
        offset: Int,
        wrapAround: Bool,
        skipEmpty: Bool
    ) -> WorkspaceDescriptor? {
        var ordered = workspaces(on: monitorId)
        if skipEmpty {
            ordered = ordered.filter { $0.id == workspaceId || isOccupied($0.id) }
        }
        guard ordered.count > 1 else { return nil }
        guard let currentIdx = ordered.firstIndex(where: { $0.id == workspaceId }) else { return nil }

        let targetIdx = currentIdx + offset
        if wrapAround {
            let wrappedIdx = (targetIdx % ordered.count + ordered.count) % ordered.count
            return ordered[wrappedIdx]
        }
        guard ordered.indices.contains(targetIdx) else { return nil }
        return ordered[targetIdx]
    }

    func focusWorkspace(named name: String) -> (workspace: WorkspaceDescriptor, monitor: Monitor)? {
        ensureVisibleWorkspaces()
        guard let workspaceId = workspaceId(for: name, createIfMissing: false) else { return nil }
        return focusWorkspace(id: workspaceId)
    }

    func focusWorkspace(id workspaceId: WorkspaceDescriptor.ID) -> (workspace: WorkspaceDescriptor, monitor: Monitor)? {
        ensureVisibleWorkspaces()
        guard let targetMonitor = monitorForWorkspace(workspaceId) else { return nil }
        guard setActiveWorkspace(workspaceId, on: targetMonitor.id) else { return nil }
        guard let workspace = descriptor(for: workspaceId),
              let resolvedMonitor = monitorForWorkspace(workspaceId)
        else {
            return nil
        }
        return (workspace, resolvedMonitor)
    }
}

extension WorkspaceManager {
    func restoreClearedRuntimeOverrideVisibility(
        visibleMonitorByWorkspace: [WorkspaceDescriptor.ID: Monitor.ID]
    ) -> Bool {
        guard !visibleMonitorByWorkspace.isEmpty else { return false }
        let context = monitorResolutionContext()
        var sessions = monitorSessionSnapshots
        let managedFocusedWorkspaceId = nativeManagedFocusToken
            .flatMap { windowQueries.entry(for: $0)?.workspaceId }

        for workspaceId in visibleMonitorByWorkspace.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let sourceMonitorId = visibleMonitorByWorkspace[workspaceId],
                  sessions[sourceMonitorId]?.visibleWorkspaceId == workspaceId,
                  let targetMonitorId = effectiveMonitor(for: workspaceId, context: context)?.id,
                  targetMonitorId != sourceMonitorId
            else {
                continue
            }

            let sourceReplacementWorkspaceId = sourceReplacementWorkspaceId(
                for: workspaceId,
                on: sourceMonitorId,
                context: context
            )
            var sourceSession = sessions[sourceMonitorId] ?? MonitorSession()
            sourceSession.visibleWorkspaceId = sourceReplacementWorkspaceId
            sourceSession.previousVisibleWorkspaceId = nil
            if sourceSession.visibleWorkspaceId == nil {
                sessions.removeValue(forKey: sourceMonitorId)
            } else {
                sessions[sourceMonitorId] = sourceSession
            }

            let destinationWorkspaceId = sessions[targetMonitorId]?.visibleWorkspaceId
            let destinationIsProtected = targetMonitorId == focusSessionSnapshot.interactionMonitorId
                || destinationWorkspaceId.map {
                    $0 == managedFocusedWorkspaceId
                        || $0 == focusSessionSnapshot.pendingManagedFocus.workspaceId
                } ?? false
            if managedFocusedWorkspaceId == workspaceId || !destinationIsProtected {
                var targetSession = sessions[targetMonitorId] ?? MonitorSession()
                targetSession.previousVisibleWorkspaceId = targetSession.visibleWorkspaceId
                targetSession.visibleWorkspaceId = workspaceId
                sessions[targetMonitorId] = targetSession
            }
        }

        guard sessions != monitorSessionSnapshots else { return false }
        commitMonitorSessions(sessions)
        return true
    }

    func reconcileConfiguredVisibleWorkspaces(notify: Bool = true) {
        var changed = false
        let context = monitorResolutionContext()

        for monitor in context.sortedMonitors {
            let assigned = workspaces(on: monitor.id)
            guard !assigned.isEmpty else {
                if visibleWorkspaceId(on: monitor.id) != nil || previousVisibleWorkspaceId(on: monitor.id) != nil {
                    updateMonitorSession(monitor.id) { session in
                        session.visibleWorkspaceId = nil
                        session.previousVisibleWorkspaceId = nil
                    }
                    changed = true
                }
                continue
            }

            if let currentVisibleId = visibleWorkspaceId(on: monitor.id),
               assigned.contains(where: { $0.id == currentVisibleId })
            {
                continue
            }

            guard let defaultWorkspaceId = assigned.first?.id else { continue }
            if setActiveWorkspaceInternal(
                defaultWorkspaceId,
                on: monitor.id,
                anchorPoint: monitor.workspaceAnchorPoint,
                notify: false,
                context: context
            ) {
                changed = true
            }
        }

        if notify, changed {
            notifySessionStateChanged()
        }
    }

    func ensureVisibleWorkspaces() {
        let currentMonitorIds = Set(monitors.map(\.id))
        let expectedVisibleMonitorIds = expectedVisibleMonitorIds()
        let previousMonitorSessions = monitorSessionSnapshots
        commitMonitorSessions(previousMonitorSessions.filter {
            currentMonitorIds.contains($0.key) && expectedVisibleMonitorIds.contains($0.key)
        })

        let currentVisibleMonitorIds = Set(activeVisibleWorkspaceMap(from: monitorSessionSnapshots).keys)
        if currentVisibleMonitorIds != expectedVisibleMonitorIds {
            rearrangeWorkspacesOnMonitors(previousMonitorSessions: previousMonitorSessions)
        }
    }
}

struct CrossWorkspaceDropAssignment {
    let token: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
}

extension WorkspaceManager {
    func withBatchedCrossWorkspaceDrop(
        into targetWorkspaceId: WorkspaceDescriptor.ID,
        niriWorkspaceIds: [WorkspaceDescriptor.ID],
        _ apply: (inout [WorkspaceDescriptor.ID: ViewportState]) -> [CrossWorkspaceDropAssignment]
    ) {
        var states = Dictionary(uniqueKeysWithValues: niriWorkspaceIds.map { ($0, niriViewportState(for: $0)) })
        commitWorldEvent(
            .userCommand(workspaceId: targetWorkspaceId, label: "cross_display_drop", source: .mouse),
            monitors: monitors,
            preMutate: {
                let assignments = apply(&states)
                for workspaceId in niriWorkspaceIds {
                    guard var state = states[workspaceId] else { continue }
                    self.normalizeNiriRefreshRate(&state, for: workspaceId)
                    self.applyViewportInBatch(state, for: workspaceId)
                }
                for assignment in assignments {
                    self.setWorkspace(for: assignment.token, to: assignment.workspaceId)
                }
                for workspaceId in niriWorkspaceIds {
                    let arrived = assignments.filter { $0.workspaceId == workspaceId }.map(\.token)
                    if !arrived.isEmpty {
                        self.captureLiveNiriPlacements(containing: arrived, in: workspaceId)
                    }
                }
            },
            resolvePlan: { plan, _, _ in plan }
        )
    }
}

extension WorkspaceManager {
    func setActiveWorkspaceInternal(
        _ workspaceId: WorkspaceDescriptor.ID,
        on monitorId: Monitor.ID,
        anchorPoint: CGPoint? = nil,
        updateInteractionMonitor: Bool = false,
        notify: Bool = true,
        context: MonitorResolutionContext? = nil
    ) -> Bool {
        let resolutionContext = context ?? monitorResolutionContext()
        guard isValidAssignment(workspaceId: workspaceId, monitorId: monitorId, context: resolutionContext) else {
            return false
        }
        let effectiveAnchorPoint = anchorPoint ?? monitor(byId: monitorId)?.workspaceAnchorPoint
        let visibleMonitor = monitorIdShowingWorkspace(workspaceId)
        var workspaceVisibilityChanged = false

        if let prevMonitorId = visibleMonitor,
           prevMonitorId != monitorId
        {
            updateMonitorSession(prevMonitorId) { session in
                session.previousVisibleWorkspaceId = workspaceId
                session.visibleWorkspaceId = nil
            }
            workspaceVisibilityChanged = true
        }

        let previousWorkspaceOnMonitor = visibleWorkspaceId(on: monitorId)
        if previousWorkspaceOnMonitor != workspaceId {
            updateMonitorSession(monitorId) { session in
                if let previousWorkspaceOnMonitor {
                    session.previousVisibleWorkspaceId = previousWorkspaceOnMonitor
                }
                session.visibleWorkspaceId = workspaceId
            }
            workspaceVisibilityChanged = true
        }

        updateWorkspace(workspaceId) { workspace in
            workspace.assignedMonitorPoint = effectiveAnchorPoint
        }

        let interactionChanged = updateInteractionMonitor
            ? self.updateInteractionMonitor(monitorId, preservePrevious: true, notify: false)
            : false
        if workspaceVisibilityChanged || interactionChanged {
            invalidateWorkspaceActivation(workspaceId, previous: previousWorkspaceOnMonitor, notify: notify)
        }

        if workspaceVisibilityChanged {
            drainPendingRuntimeMonitorOverrideClears()
        }
        return true
    }

    private func invalidateWorkspaceActivation(
        _ workspaceId: WorkspaceDescriptor.ID, previous: WorkspaceDescriptor.ID?, notify: Bool
    ) {
        noteInvalidation(workspaceId: workspaceId, domains: [.workspace, .layout, .focus])
        if let previous { noteInvalidation(workspaceId: previous, domains: [.workspace, .layout, .focus]) }
        if notify { notifySessionStateChanged() }
    }
}

extension WorkspaceManager {
    func indexWindowFocusRanks(into ranks: inout [WindowToken: Int]) {
        Self.indexWindowFocusRanks(focusSession.windowFocusHistory, into: &ranks)
    }

    private static func indexWindowFocusRanks(
        _ history: borrowing [WindowToken],
        into ranks: inout [WindowToken: Int]
    ) {
        ranks.removeAll(keepingCapacity: true)
        let tokens = history.span
        ranks.reserveCapacity(tokens.count)
        for rank in tokens.indices {
            let token = tokens[rank]
            if ranks[token] == nil { ranks[token] = rank }
        }
    }

    var interactionMonitorId: Monitor.ID? {
        focusSessionSnapshot.interactionMonitorId
    }

    var previousInteractionMonitorId: Monitor.ID? {
        focusSessionSnapshot.previousInteractionMonitorId
    }

    var selectedManagedToken: WindowToken? {
        focusSessionSnapshot.selectedManagedToken
    }

    var nativeFocusOwner: NativeFocusOwner {
        focusSession.nativeFocusOwner
    }

    var nativeManagedFocusToken: WindowToken? {
        focusSessionSnapshot.nativeFocusOwner.managedToken
    }

    var lastTiledFocusedToken: WindowToken? {
        focusSessionSnapshot.lastTiledFocusedToken
    }

    var windowFocusRecencyOrder: [WindowToken] {
        var candidates = [selectedManagedToken].compactMap { $0 }
        candidates.append(contentsOf: focusSessionSnapshot.windowFocusHistory)
        candidates.append(contentsOf: focusSessionSnapshot.tiledFocusHistory)
        let workspaceOrder = focusSessionSnapshot.lastFocusedByWorkspace.keys.sorted {
            $0.uuidString < $1.uuidString
        }
        candidates.append(contentsOf: workspaceOrder.compactMap {
            focusSessionSnapshot.lastFocusedByWorkspace[$0]
        })

        var seen = Set<WindowToken>()
        return candidates.filter { seen.insert($0).inserted }
    }

    func mostRecentlyFocusedTiledToken(excluding token: WindowToken) -> WindowToken? {
        focusSessionSnapshot.tiledFocusHistory.first { candidate in
            candidate != token && (windowMode(for: candidate) ?? .tiling) == .tiling && entry(for: candidate) != nil
        }
    }

    func mostRecentlyFocusedHandle(forPid pid: pid_t) -> WindowHandle? {
        let entries = entries(forPid: pid).filter { $0.layoutReason == .standard }
        let eligibleTokens = Set(entries.map(\.token))
        guard !eligibleTokens.isEmpty else { return nil }

        func handleIfEligible(_ token: WindowToken?) -> WindowHandle? {
            guard let token, eligibleTokens.contains(token) else { return nil }
            return handle(for: token)
        }

        if let handle = handleIfEligible(selectedManagedToken) { return handle }
        for token in focusSessionSnapshot.windowFocusHistory {
            if let handle = handleIfEligible(token) { return handle }
        }
        if let interactionMonitorId,
           let workspaceId = activeWorkspace(on: interactionMonitorId)?.id,
           let handle = handleIfEligible(focusSessionSnapshot.lastFocusedByWorkspace[workspaceId])
        {
            return handle
        }
        for monitor in monitors where monitor.id != interactionMonitorId {
            if let workspaceId = activeWorkspace(on: monitor.id)?.id,
               let handle = handleIfEligible(focusSessionSnapshot.lastFocusedByWorkspace[workspaceId])
            {
                return handle
            }
        }
        for workspaceId in focusSessionSnapshot.lastFocusedByWorkspace.keys.sorted(by: {
            $0.uuidString < $1.uuidString
        }) {
            if let handle = handleIfEligible(focusSessionSnapshot.lastFocusedByWorkspace[workspaceId]) {
                return handle
            }
        }
        return entries.min { $0.windowId < $1.windowId }.flatMap { handle(for: $0.token) }
    }

    var selectedManagedHandle: WindowHandle? {
        selectedManagedToken.flatMap { windowQueries.handle(for: $0) }
    }

    var pendingFocusedToken: WindowToken? {
        focusSession.pendingManagedFocus.token
    }

    var pendingFocusedHandle: WindowHandle? {
        pendingFocusedToken.flatMap { windowQueries.handle(for: $0) }
    }

    var pendingFocusedWorkspaceId: WorkspaceDescriptor.ID? {
        focusSessionSnapshot.pendingManagedFocus.workspaceId
    }

    var pendingFocusedMonitorId: Monitor.ID? {
        focusSessionSnapshot.pendingManagedFocus.monitorId
    }
}
