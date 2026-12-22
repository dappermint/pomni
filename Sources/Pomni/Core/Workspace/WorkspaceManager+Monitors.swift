// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func monitorResolutionContext() -> MonitorResolutionContext {
        let projections = projections
        return MonitorResolutionContext(
            monitors: monitors,
            sortedMonitors: projections.sortedMonitors(),
            topologyProfile: projections.currentTopologyProfile(),
            configuredWorkspaceNames: projections.configuredWorkspaceNameSet(),
            monitorDescriptionByWorkspaceName: projections.monitorDescriptionByWorkspaceName(),
            monitorRanking: settings.monitors.ranking
        )
    }

    func monitorResolutionContext(for monitors: [Monitor]) -> MonitorResolutionContext {
        if monitors == self.monitors {
            return monitorResolutionContext()
        }
        let sortedMonitors = Monitor.sortedByPosition(monitors)
        return MonitorResolutionContext(
            monitors: monitors,
            sortedMonitors: sortedMonitors,
            topologyProfile: TopologyProfile(sortedMonitors: sortedMonitors),
            configuredWorkspaceNames: configuredWorkspaceNameSet(),
            monitorDescriptionByWorkspaceName: monitorDescriptionByWorkspaceName(),
            monitorRanking: settings.monitors.ranking
        )
    }
}

extension WorkspaceManager {
    @discardableResult
    func moveWorkspaceToMonitor(
        _ workspaceId: WorkspaceDescriptor.ID,
        to targetMonitorId: Monitor.ID,
        force: Bool = false
    ) -> WorkspaceMonitorMoveOutcome {
        guard let workspace = descriptor(for: workspaceId),
              let targetMonitor = monitor(byId: targetMonitorId)
        else {
            return WorkspaceMonitorMoveOutcome(unchanged: .notFound)
        }

        let context = monitorResolutionContext()
        guard let sourceMonitorId = resolvedWorkspaceMonitorId(for: workspaceId, context: context) else {
            return WorkspaceMonitorMoveOutcome(unchanged: .notFound)
        }
        guard sourceMonitorId != targetMonitor.id else {
            return WorkspaceMonitorMoveOutcome(unchanged: .executed)
        }

        let isConfigured = context.configuredWorkspaceNames.contains(workspace.name)
        let homeMonitorId = homeMonitorId(for: workspaceId, context: context)
        if isConfigured, homeMonitorId != targetMonitor.id, !force {
            return WorkspaceMonitorMoveOutcome(unchanged: .conflict)
        }

        return moveWorkspaceToResolvedMonitor(
            workspace,
            from: sourceMonitorId,
            to: targetMonitor,
            homeMonitorId: homeMonitorId,
            context: context
        )
    }

    private func moveWorkspaceToResolvedMonitor(
        _ workspace: WorkspaceDescriptor,
        from sourceMonitorId: Monitor.ID,
        to targetMonitor: Monitor,
        homeMonitorId: Monitor.ID?,
        context: MonitorResolutionContext
    ) -> WorkspaceMonitorMoveOutcome {
        var workspace = workspace
        let workspaceId = workspace.id
        guard let visibility = plannedWorkspaceMonitorMoveVisibility(
            workspaceId,
            from: sourceMonitorId,
            to: targetMonitor.id,
            context: context
        ) else {
            return WorkspaceMonitorMoveOutcome(unchanged: .stateConflict)
        }

        let nextMonitorSessions = plannedWorkspaceMonitorMoveSessions(
            workspaceId,
            from: sourceMonitorId,
            to: targetMonitor.id,
            visibility: visibility
        )

        let floatingStates = translatedFloatingStates(in: workspaceId, to: targetMonitor)
        let floatingRelocations = self.floatingRelocations(in: workspaceId, from: floatingStates)
            .sorted(by: WorkspaceFloatingRelocation.precedes)

        workspace.assignedMonitorPoint = targetMonitor.workspaceAnchorPoint
        workspace.runtimeMonitorOverride = homeMonitorId == targetMonitor.id
            ? nil
            : OutputId(from: targetMonitor)

        commitWorkspaceMonitorMove(
            workspace,
            to: targetMonitor,
            monitorSessions: nextMonitorSessions,
            floatingStates: floatingStates,
            transfersManagedFocus: visibility.transfersManagedFocus
        )

        var affectedWorkspaces: Set<WorkspaceDescriptor.ID> = [workspaceId]
        if let sourceReplacementWorkspaceId = visibility.sourceReplacementWorkspaceId {
            affectedWorkspaces.insert(sourceReplacementWorkspaceId)
        }
        noteInvalidation(
            workspaceIds: affectedWorkspaces,
            domains: [.workspace, .layout, .focus]
        )
        schedulePersistedWindowRestoreCatalogSave()
        notifySessionStateChanged()

        return WorkspaceMonitorMoveOutcome(
            status: .executed,
            affectedWorkspaces: affectedWorkspaces,
            floatingRelocations: visibility.makesMovedWorkspaceVisible ? floatingRelocations : []
        )
    }

    private func plannedWorkspaceMonitorMoveVisibility(
        _ workspaceId: WorkspaceDescriptor.ID,
        from sourceMonitorId: Monitor.ID,
        to targetMonitorId: Monitor.ID,
        context: MonitorResolutionContext
    ) -> WorkspaceMonitorMoveVisibility? {
        let visibleBefore = activeVisibleWorkspaceMap()
        let movedWorkspaceWasVisible = visibleBefore[sourceMonitorId] == workspaceId
        let managedFocusedEntry = nativeManagedFocusToken.flatMap { windowQueries.entry(for: $0) }
        let managedFocusedWorkspaceId = managedFocusedEntry?.workspaceId
        let transfersManagedFocus = managedFocusedWorkspaceId == workspaceId
        guard !isWorkspaceMonitorMoveUnsafe(
            workspaceId,
            sourceMonitorId: sourceMonitorId,
            visibleWorkspaces: visibleBefore
        ) else {
            return nil
        }

        let destinationWorkspaceId = visibleBefore[targetMonitorId]
        let destinationIsProtected = targetMonitorId == focusSessionSnapshot.interactionMonitorId
            || destinationWorkspaceId.map {
                $0 == managedFocusedWorkspaceId
                    || $0 == focusSessionSnapshot.pendingManagedFocus.workspaceId
            } ?? false
        let makesMovedWorkspaceVisible = transfersManagedFocus || !destinationIsProtected
        let sourceReplacementWorkspaceId = movedWorkspaceWasVisible
            ? sourceReplacementWorkspaceId(
                for: workspaceId,
                on: sourceMonitorId,
                context: context
            )
            : nil
        return WorkspaceMonitorMoveVisibility(
            sourceWasVisible: movedWorkspaceWasVisible,
            destinationWorkspaceId: destinationWorkspaceId,
            sourceReplacementWorkspaceId: sourceReplacementWorkspaceId,
            makesMovedWorkspaceVisible: makesMovedWorkspaceVisible,
            transfersManagedFocus: transfersManagedFocus
        )
    }

    private func plannedWorkspaceMonitorMoveSessions(
        _ workspaceId: WorkspaceDescriptor.ID,
        from sourceMonitorId: Monitor.ID,
        to targetMonitorId: Monitor.ID,
        visibility: WorkspaceMonitorMoveVisibility
    ) -> [Monitor.ID: MonitorSession] {
        var nextMonitorSessions = monitorSessionSnapshots
        for monitorId in Array(nextMonitorSessions.keys) where monitorId != targetMonitorId {
            guard var session = nextMonitorSessions[monitorId],
                  session.previousVisibleWorkspaceId == workspaceId
            else {
                continue
            }
            session.previousVisibleWorkspaceId = nil
            if session.visibleWorkspaceId == nil {
                nextMonitorSessions.removeValue(forKey: monitorId)
            } else {
                nextMonitorSessions[monitorId] = session
            }
        }
        if visibility.sourceWasVisible {
            var sourceSession = nextMonitorSessions[sourceMonitorId] ?? MonitorSession()
            sourceSession.visibleWorkspaceId = visibility.sourceReplacementWorkspaceId
            sourceSession.previousVisibleWorkspaceId = nil
            if sourceSession.visibleWorkspaceId == nil {
                nextMonitorSessions.removeValue(forKey: sourceMonitorId)
            } else {
                nextMonitorSessions[sourceMonitorId] = sourceSession
            }
        }
        if visibility.makesMovedWorkspaceVisible {
            var targetSession = nextMonitorSessions[targetMonitorId] ?? MonitorSession()
            targetSession.visibleWorkspaceId = workspaceId
            targetSession.previousVisibleWorkspaceId = visibility.destinationWorkspaceId
            nextMonitorSessions[targetMonitorId] = targetSession
        }
        return nextMonitorSessions
    }

    func floatingRelocations(
        in workspaceId: WorkspaceDescriptor.ID,
        from floatingStates: [WindowToken: FloatingState]
    ) -> [WorkspaceFloatingRelocation] {
        return floatingStates.compactMap { token, state -> WorkspaceFloatingRelocation? in
            guard windowQueries.entry(for: token)?.hiddenState == nil else { return nil }
            return WorkspaceFloatingRelocation(
                workspaceId: workspaceId,
                token: token,
                frame: state.lastFrame
            )
        }
    }
}

private struct MonitorOverrideClearPlan {
    let moves: [WorkspaceMonitorRelocation]
    let floatingRelocations: [WorkspaceFloatingRelocation]
}

extension WorkspaceManager {
    func commitRuntimeMonitorOverrideClears(
        _ workspaceIds: Set<WorkspaceDescriptor.ID>,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> [WorkspaceFloatingRelocation] {
        let relocationPlan = planMonitorOverrideClears(workspaceIds)
        removeAnimationMotions(for: relocationPlan.moves.lazy.map(\.workspaceId))
        commitWorldEvent(
            .userCommand(
                workspaceId: nil,
                label: "workspace_monitor_overrides_cleared",
                source: .workspaceManager
            ),
            monitors: monitors,
            preMutate: {
                for move in relocationPlan.moves {
                    let transfersManagedFocus = self.nativeManagedFocusToken
                        .flatMap { self.windowQueries.entry(for: $0)?.workspaceId } == move.workspaceId
                    self.applyWorkspaceMonitorRelocation(
                        move,
                        sessions: self.monitorSessionSnapshots,
                        transferInteraction: transfersManagedFocus
                    )
                }
            },
            resolvePlan: { plan, _, _ in plan }
        )
        noteInvalidation(
            workspaceIds: affectedWorkspaceIds,
            domains: [.workspace, .layout, .focus]
        )
        schedulePersistedWindowRestoreCatalogSave()
        notifySessionStateChanged()
        return relocationPlan.floatingRelocations
    }

    private func planMonitorOverrideClears(
        _ workspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> MonitorOverrideClearPlan {
        let context = monitorResolutionContext()
        let moves: [WorkspaceMonitorRelocation] = workspaceIds.sorted { $0.uuidString < $1.uuidString }
            .compactMap { workspaceId in
                guard let targetMonitor = effectiveMonitor(for: workspaceId, context: context) else {
                    return nil
                }
                return WorkspaceMonitorRelocation(
                    workspaceId: workspaceId,
                    targetMonitor: targetMonitor,
                    floatingStates: translatedFloatingStates(in: workspaceId, to: targetMonitor)
                )
            }
        let visibleWorkspaces = Set(activeVisibleWorkspaceMap().values)
        let floatingRelocations = moves.flatMap { move -> [WorkspaceFloatingRelocation] in
            guard visibleWorkspaces.contains(move.workspaceId) else { return [] }
            return self.floatingRelocations(in: move.workspaceId, from: move.floatingStates)
        }.sorted(by: WorkspaceFloatingRelocation.precedes)

        return MonitorOverrideClearPlan(moves: moves, floatingRelocations: floatingRelocations)
    }
}

extension WorkspaceManager {
    func resolvedWorkspaceMonitorId(for workspaceId: WorkspaceDescriptor.ID) -> Monitor.ID? {
        resolvedWorkspaceMonitorId(for: workspaceId, context: monitorResolutionContext())
    }

    func resolvedWorkspaceMonitorId(
        for workspaceId: WorkspaceDescriptor.ID,
        context: MonitorResolutionContext
    ) -> Monitor.ID? {
        return monitorIdShowingWorkspace(workspaceId)
            ?? effectiveMonitor(for: workspaceId, context: context)?.id
    }

    func workspaceMonitorId(for workspaceId: WorkspaceDescriptor.ID) -> Monitor.ID? {
        resolvedWorkspaceMonitorId(for: workspaceId)
    }

    func workspaceMonitorId(
        for workspaceId: WorkspaceDescriptor.ID,
        context: MonitorResolutionContext
    ) -> Monitor.ID? {
        resolvedWorkspaceMonitorId(for: workspaceId, context: context)
    }

    func configuredMonitorDescription(
        for workspaceName: String,
        context: MonitorResolutionContext
    ) -> MonitorDescription? {
        context.monitorDescriptionByWorkspaceName[workspaceName]
    }

    func homeMonitor(for workspaceId: WorkspaceDescriptor.ID) -> Monitor? {
        homeMonitor(for: workspaceId, context: monitorResolutionContext())
    }

    func homeMonitor(
        for workspaceId: WorkspaceDescriptor.ID,
        context: MonitorResolutionContext
    ) -> Monitor? {
        guard let workspace = descriptor(for: workspaceId) else { return nil }
        guard let description = configuredMonitorDescription(for: workspace.name, context: context) else { return nil }
        return description.resolveMonitor(sortedMonitors: context.sortedMonitors, ranking: context.monitorRanking)
    }

    func homeMonitorId(for workspaceId: WorkspaceDescriptor.ID) -> Monitor.ID? {
        homeMonitorId(for: workspaceId, context: monitorResolutionContext())
    }

    func homeMonitorId(
        for workspaceId: WorkspaceDescriptor.ID,
        context: MonitorResolutionContext
    ) -> Monitor.ID? {
        homeMonitor(for: workspaceId, context: context)?.id
    }

    func effectiveMonitor(for workspaceId: WorkspaceDescriptor.ID) -> Monitor? {
        effectiveMonitor(for: workspaceId, context: monitorResolutionContext())
    }

    func effectiveMonitor(
        for workspaceId: WorkspaceDescriptor.ID,
        context: MonitorResolutionContext
    ) -> Monitor? {
        effectiveMonitor(for: workspaceId, context: context, visibleMonitorId: monitorIdShowingWorkspace(workspaceId))
    }

    func effectiveMonitor(
        for workspaceId: WorkspaceDescriptor.ID, context: MonitorResolutionContext,
        visibleMonitorId: @autoclosure () -> Monitor.ID?
    ) -> Monitor? {
        guard let workspace = descriptor(for: workspaceId) else { return nil }
        return effectiveMonitor(
            for: workspace, sortedMonitors: context.sortedMonitors, ranking: context.monitorRanking,
            description: configuredMonitorDescription(for: workspace.name, context: context),
            visibleMonitorId: visibleMonitorId()
        )
    }

    func effectiveMonitor(
        for workspace: WorkspaceDescriptor, sortedMonitors: [Monitor], ranking: @autoclosure () -> [OutputId],
        description: @autoclosure () -> MonitorDescription?, visibleMonitorId: @autoclosure () -> Monitor.ID?
    ) -> Monitor? {
        if let runtimeOverride = workspace.runtimeMonitorOverride,
           let monitor = runtimeOverride.resolveMonitor(in: sortedMonitors)
        {
            return monitor
        }

        if let home = description()?.resolveMonitor(sortedMonitors: sortedMonitors, ranking: ranking()) {
            return home
        }

        guard !sortedMonitors.isEmpty else { return nil }

        let anchorPoint = workspace.assignedMonitorPoint
            ?? visibleMonitorId().flatMap { monitor(byId: $0)?.workspaceAnchorPoint }
        guard let anchorPoint else { return sortedMonitors.first }
        return sortedMonitors.min { lhs, rhs in
            let lhsDistance = lhs.workspaceAnchorPoint.distanceSquared(to: anchorPoint)
            let rhsDistance = rhs.workspaceAnchorPoint.distanceSquared(to: anchorPoint)
            if lhsDistance != rhsDistance {
                return lhsDistance < rhsDistance
            }
            return MonitorRestoreOrder(monitor: lhs) < MonitorRestoreOrder(monitor: rhs)
        }
    }

    func isValidAssignment(workspaceId: WorkspaceDescriptor.ID, monitorId: Monitor.ID) -> Bool {
        isValidAssignment(workspaceId: workspaceId, monitorId: monitorId, context: monitorResolutionContext())
    }

    func isValidAssignment(
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID,
        context: MonitorResolutionContext
    ) -> Bool {
        guard descriptor(for: workspaceId) != nil else { return false }
        return effectiveMonitor(for: workspaceId, context: context)?.id == monitorId
    }

    func monitor(
        for workspaceId: WorkspaceDescriptor.ID,
        context: MonitorResolutionContext
    ) -> Monitor? {
        guard let monitorId = workspaceMonitorId(for: workspaceId, context: context) else { return nil }
        return monitor(byId: monitorId)
    }

    func monitorId(
        for workspaceId: WorkspaceDescriptor.ID,
        context: MonitorResolutionContext
    ) -> Monitor.ID? {
        monitor(for: workspaceId, context: context)?.id
    }
}

private enum MonitorSelectionMode {
    case directional
    case wrapped
}

private struct MonitorSelectionRank {
    let primary: CGFloat
    let secondary: CGFloat
    let distance: CGFloat?
}

extension WorkspaceManager {
    func matchesDisplayFrame(_ frame: CGRect) -> Bool {
        for index in monitors.indices
            where frame.approximatelyEqual(to: monitors[index].frame, tolerance: FrameTolerance.screenMatch)
        {
            return true
        }
        return false
    }

    func monitorForWorkspace(_ workspaceId: WorkspaceDescriptor.ID) -> Monitor? {
        guard let monitorId = resolvedWorkspaceMonitorId(for: workspaceId) else { return nil }
        return monitor(byId: monitorId)
    }

    func monitor(for workspaceId: WorkspaceDescriptor.ID) -> Monitor? {
        monitorForWorkspace(workspaceId)
    }

    func monitorId(for workspaceId: WorkspaceDescriptor.ID) -> Monitor.ID? {
        monitorForWorkspace(workspaceId)?.id
    }

    func adjacentMonitor(from monitorId: Monitor.ID, direction: Direction, wrapAround: Bool = false) -> Monitor? {
        adjacentMonitor(from: monitorId, direction: direction, wrapAround: wrapAround, grid: monitorRoutingGrid())
    }

    func monitorRoutingGrid() -> MonitorRouting.Grid? {
        guard settings.monitors.routingMode == .custom else { return nil }
        let monitors = monitors
        return MonitorRouting.Grid(
            layout: MonitorRouting.layout(for: monitors, in: settings.monitors.arrangements),
            monitors: monitors
        )
    }

    func adjacentMonitor(
        from monitorId: Monitor.ID,
        direction: Direction,
        wrapAround: Bool = false,
        grid: MonitorRouting.Grid?
    ) -> Monitor? {
        guard let current = monitor(byId: monitorId) else { return nil }
        switch grid?.adjacent(from: monitorId, direction: direction, wrapAround: wrapAround) {
        case let .monitor(target):
            return target
        case .edge:
            return nil
        case .fallBackToMacOS,
             nil:
            return macOSAdjacentMonitor(from: current, direction: direction, wrapAround: wrapAround)
        }
    }

    func previousMonitor(from monitorId: Monitor.ID) -> Monitor? {
        guard monitors.count > 1 else { return nil }

        let sorted = sortedMonitors()
        guard let currentIndex = sorted.firstIndex(where: { $0.id == monitorId }) else { return nil }

        let previousIndex = currentIndex > 0 ? currentIndex - 1 : sorted.count - 1
        return sorted[previousIndex]
    }

    func nextMonitor(from monitorId: Monitor.ID) -> Monitor? {
        guard monitors.count > 1 else { return nil }

        let sorted = sortedMonitors()
        guard let currentIndex = sorted.firstIndex(where: { $0.id == monitorId }) else { return nil }

        return sorted[(currentIndex + 1) % sorted.count]
    }

    func runtimeOverrideReconnectAssignments(
        previousMonitors: [Monitor],
        newMonitors: [Monitor]
    ) -> [Monitor.ID: WorkspaceDescriptor.ID] {
        let previous = Monitor.sortedByPosition(previousMonitors)
        let next = Monitor.sortedByPosition(newMonitors)
        let visibleWorkspaceIds = visibleWorkspaceIds()
        var candidatesByMonitor: [Monitor.ID: [WorkspaceDescriptor.ID]] = [:]

        for workspace in sortedWorkspaces() {
            guard let runtimeOverride = workspace.runtimeMonitorOverride,
                  runtimeOverride.resolveMonitor(in: previous) == nil,
                  let targetMonitor = runtimeOverride.resolveMonitor(in: next)
            else {
                continue
            }
            candidatesByMonitor[targetMonitor.id, default: []].append(workspace.id)
        }

        var assignments: [Monitor.ID: WorkspaceDescriptor.ID] = [:]
        for (monitorId, candidates) in candidatesByMonitor {
            guard let visibleWorkspaceId = candidates.first(where: visibleWorkspaceIds.contains) else {
                continue
            }
            assignments[monitorId] = visibleWorkspaceId
        }
        return assignments
    }

    func translatedFloatingStates(
        in workspaceId: WorkspaceDescriptor.ID,
        to targetMonitor: Monitor
    ) -> [WindowToken: FloatingState] {
        let entries = entries(in: workspaceId)
        var states: [WindowToken: FloatingState] = [:]
        states.reserveCapacity(entries.count)

        for entry in entries {
            guard entry.mode == .floating,
                  entry.layoutReason == .standard,
                  let existingState = entry.floatingState,
                  let frame = resolvedFloatingFrame(for: entry.token, preferredMonitor: targetMonitor)
            else {
                continue
            }
            states[entry.token] = FloatingState(
                lastFrame: frame,
                normalizedOrigin: existingState.normalizedOrigin,
                referenceMonitorId: targetMonitor.id,
                restoreToFloating: existingState.restoreToFloating
            )
        }
        return states
    }

    private func macOSAdjacentMonitor(from current: Monitor, direction: Direction, wrapAround: Bool) -> Monitor? {
        let others = monitors.filter { $0.id != current.id }
        guard !others.isEmpty else { return nil }

        let directional = others.filter { candidate in
            let delta = monitorDelta(from: current, to: candidate)
            switch direction {
            case .left: return delta.dx < 0 && abs(delta.dx) >= abs(delta.dy)
            case .right: return delta.dx > 0 && abs(delta.dx) >= abs(delta.dy)
            case .up: return delta.dy > 0 && abs(delta.dy) >= abs(delta.dx)
            case .down: return delta.dy < 0 && abs(delta.dy) >= abs(delta.dx)
            }
        }

        if let bestDirectional = bestMonitor(in: directional, from: current, direction: direction) {
            return bestDirectional
        }

        guard wrapAround else { return nil }
        return wrappedMonitor(in: others, from: current, direction: direction)
    }

    private func monitorDelta(from source: Monitor, to target: Monitor) -> (dx: CGFloat, dy: CGFloat) {
        (
            target.frame.center.x - source.frame.center.x,
            target.frame.center.y - source.frame.center.y
        )
    }

    private func bestMonitor(in candidates: [Monitor], from current: Monitor, direction: Direction) -> Monitor? {
        candidates.min {
            isBetterMonitorCandidate($0, than: $1, from: current, direction: direction, mode: .directional)
        }
    }

    private func wrappedMonitor(in candidates: [Monitor], from current: Monitor, direction: Direction) -> Monitor? {
        candidates.min {
            isBetterMonitorCandidate($0, than: $1, from: current, direction: direction, mode: .wrapped)
        }
    }

    private func isBetterMonitorCandidate(
        _ lhs: Monitor,
        than rhs: Monitor,
        from current: Monitor,
        direction: Direction,
        mode: MonitorSelectionMode
    ) -> Bool {
        let lhsRank = monitorSelectionRank(for: lhs, from: current, direction: direction, mode: mode)
        let rhsRank = monitorSelectionRank(for: rhs, from: current, direction: direction, mode: mode)

        if lhsRank.primary != rhsRank.primary {
            return lhsRank.primary < rhsRank.primary
        }
        if lhsRank.secondary != rhsRank.secondary {
            return lhsRank.secondary < rhsRank.secondary
        }
        if let lhsDistance = lhsRank.distance,
           let rhsDistance = rhsRank.distance,
           lhsDistance != rhsDistance
        {
            return lhsDistance < rhsDistance
        }
        return MonitorRestoreOrder(monitor: lhs) < MonitorRestoreOrder(monitor: rhs)
    }

    private func monitorSelectionRank(
        for candidate: Monitor,
        from current: Monitor,
        direction: Direction,
        mode: MonitorSelectionMode
    ) -> MonitorSelectionRank {
        let delta = monitorDelta(from: current, to: candidate)

        switch mode {
        case .directional:
            switch direction {
            case .left,
                 .right:
                return MonitorSelectionRank(
                    primary: abs(delta.dx),
                    secondary: abs(delta.dy),
                    distance: monitorDistanceSquared(from: candidate, to: current)
                )
            case .up,
                 .down:
                return MonitorSelectionRank(
                    primary: abs(delta.dy),
                    secondary: abs(delta.dx),
                    distance: monitorDistanceSquared(from: candidate, to: current)
                )
            }
        case .wrapped:
            switch direction {
            case .right:
                return MonitorSelectionRank(primary: candidate.frame.center.x, secondary: abs(delta.dy), distance: nil)
            case .left:
                return MonitorSelectionRank(primary: -candidate.frame.center.x, secondary: abs(delta.dy), distance: nil)
            case .up:
                return MonitorSelectionRank(primary: candidate.frame.center.y, secondary: abs(delta.dx), distance: nil)
            case .down:
                return MonitorSelectionRank(primary: -candidate.frame.center.y, secondary: abs(delta.dx), distance: nil)
            }
        }
    }

    private func monitorDistanceSquared(from source: Monitor, to target: Monitor) -> CGFloat {
        let delta = monitorDelta(from: source, to: target)
        return delta.dx * delta.dx + delta.dy * delta.dy
    }
}

extension WorkspaceManager {
    func visibleWorkspaceId(on monitorId: Monitor.ID) -> WorkspaceDescriptor.ID? {
        visibleWorkspaceMap()[monitorId]
    }

    func previousVisibleWorkspaceId(on monitorId: Monitor.ID) -> WorkspaceDescriptor.ID? {
        monitorSessionSnapshots[monitorId]?.previousVisibleWorkspaceId
    }

    func activeVisibleWorkspaceMap() -> [Monitor.ID: WorkspaceDescriptor.ID] {
        visibleWorkspaceMap()
    }

    func activeVisibleWorkspaceMap(
        from monitorSessions: [Monitor.ID: MonitorSession]
    ) -> [Monitor.ID: WorkspaceDescriptor.ID] {
        Dictionary(uniqueKeysWithValues: monitorSessions.compactMap { monitorId, session in
            guard let visibleWorkspaceId = session.visibleWorkspaceId else { return nil }
            return (monitorId, visibleWorkspaceId)
        })
    }

    func updateMonitorSession(
        _ monitorId: Monitor.ID,
        _ mutate: (inout MonitorSession) -> Void
    ) {
        var sessions = monitorSessionSnapshots
        var monitorSession = sessions[monitorId] ?? MonitorSession()
        mutate(&monitorSession)
        if monitorSession.visibleWorkspaceId == nil, monitorSession.previousVisibleWorkspaceId == nil {
            sessions.removeValue(forKey: monitorId)
        } else {
            sessions[monitorId] = monitorSession
        }
        commitMonitorSessions(sessions)
    }

    func commitMonitorSessions(_ sessions: [Monitor.ID: MonitorSession]) {
        guard sessions != monitorSessionSnapshots else { return }
        recordReconcileEvent(.visibleWorkspacesChanged(sessions: sessions, source: .workspaceManager))
        invalidateWorkspaceProjectionCaches()
    }
}

extension WorkspaceManager {
    func applySettings() {
        invalidateSettingsProjectionCaches()
        let visibleWorkspacesBeforeClear = activeVisibleWorkspaceMap()
        let overriddenWorkspaceIds = Set(
            sortedWorkspaces().compactMap { workspace in
                workspace.runtimeMonitorOverride == nil ? nil : workspace.id
            }
        )
        let unsafeWorkspaceIds = Set(
            overriddenWorkspaceIds.filter {
                runtimeMonitorOverrideClearIsUnsafe(
                    $0,
                    visibleWorkspaces: visibleWorkspacesBeforeClear
                )
            }
        )
        pendingRuntimeMonitorOverrideClearWorkspaceIds.formUnion(unsafeWorkspaceIds)
        pendingRuntimeMonitorOverrideClearWorkspaceIds = Set(
            pendingRuntimeMonitorOverrideClearWorkspaceIds.filter {
                descriptor(for: $0)?.runtimeMonitorOverride != nil
            }
        )

        let clearableWorkspaceIds = overriddenWorkspaceIds.subtracting(unsafeWorkspaceIds)
        pendingRuntimeMonitorOverrideClearWorkspaceIds.subtract(clearableWorkspaceIds)
        let visibleMonitorByWorkspace = visibleMonitorByWorkspace(
            in: clearableWorkspaceIds,
            visibleWorkspaces: visibleWorkspacesBeforeClear
        )
        let clearedWorkspaceIds = clearRuntimeMonitorOverrides(clearableWorkspaceIds)
        invalidateWorkspaceProjectionCaches()
        synchronizeConfiguredWorkspaces()
        _ = finishRuntimeMonitorOverrideClears(
            clearedWorkspaceIds,
            visibleMonitorByWorkspace: visibleMonitorByWorkspace,
            visibleWorkspacesBeforeClear: visibleWorkspacesBeforeClear
        )
    }

    func drainPendingRuntimeMonitorOverrideClears() {
        guard !isDrainingPendingRuntimeMonitorOverrideClears else { return }
        isDrainingPendingRuntimeMonitorOverrideClears = true
        defer { isDrainingPendingRuntimeMonitorOverrideClears = false }

        pendingRuntimeMonitorOverrideClearWorkspaceIds = Set(
            pendingRuntimeMonitorOverrideClearWorkspaceIds.filter {
                descriptor(for: $0)?.runtimeMonitorOverride != nil
            }
        )
        guard !pendingRuntimeMonitorOverrideClearWorkspaceIds.isEmpty else { return }

        let visibleWorkspacesBeforeClear = activeVisibleWorkspaceMap()
        let clearableWorkspaceIds = Set(
            pendingRuntimeMonitorOverrideClearWorkspaceIds.filter {
                !runtimeMonitorOverrideClearIsUnsafe(
                    $0,
                    visibleWorkspaces: visibleWorkspacesBeforeClear
                )
            }
        )
        guard !clearableWorkspaceIds.isEmpty else { return }

        pendingRuntimeMonitorOverrideClearWorkspaceIds.subtract(clearableWorkspaceIds)
        let visibleMonitorByWorkspace = visibleMonitorByWorkspace(
            in: clearableWorkspaceIds,
            visibleWorkspaces: visibleWorkspacesBeforeClear
        )
        let clearedWorkspaceIds = clearRuntimeMonitorOverrides(clearableWorkspaceIds)
        invalidateWorkspaceProjectionCaches()
        guard let outcome = finishRuntimeMonitorOverrideClears(
            clearedWorkspaceIds,
            visibleMonitorByWorkspace: visibleMonitorByWorkspace,
            visibleWorkspacesBeforeClear: visibleWorkspacesBeforeClear
        ) else {
            return
        }
        onDeferredWorkspaceMonitorMove?(outcome)
    }

    func isWorkspaceMonitorMoveUnsafe(
        _ workspaceId: WorkspaceDescriptor.ID,
        sourceMonitorId: Monitor.ID,
        visibleWorkspaces: [Monitor.ID: WorkspaceDescriptor.ID]
    ) -> Bool {
        let managedFocusedEntry = nativeManagedFocusToken.flatMap { entry(for: $0) }
        let managedFocusedWorkspaceId = managedFocusedEntry?.workspaceId
        let transfersManagedFocus = managedFocusedWorkspaceId == workspaceId
        let pendingWorkspaceId = pendingFocusedWorkspaceId
        if transfersManagedFocus,
           let pendingWorkspaceId,
           pendingWorkspaceId != workspaceId
        {
            return true
        }
        if !transfersManagedFocus, pendingWorkspaceId == workspaceId {
            return true
        }
        if hasNativeFullscreenRecord(in: workspaceId)
            || entries(in: workspaceId).contains(where: { isAppHidden(pid: $0.pid) })
            || entries(in: workspaceId).contains(where: { $0.layoutReason != .standard })
        {
            return true
        }
        guard transfersManagedFocus, let managedFocusedEntry else { return false }
        return visibleWorkspaces[sourceMonitorId] != workspaceId
            || interactionMonitorId != sourceMonitorId
            || isAppHidden(pid: managedFocusedEntry.pid)
            || managedFocusedEntry.layoutReason != .standard
            || managedFocusedEntry.hiddenState != nil
    }

    private func runtimeMonitorOverrideClearIsUnsafe(
        _ workspaceId: WorkspaceDescriptor.ID,
        visibleWorkspaces: [Monitor.ID: WorkspaceDescriptor.ID]
    ) -> Bool {
        guard let sourceMonitorId = monitorForWorkspace(workspaceId)?.id else {
            return true
        }
        return isWorkspaceMonitorMoveUnsafe(
            workspaceId,
            sourceMonitorId: sourceMonitorId,
            visibleWorkspaces: visibleWorkspaces
        )
    }

    private func finishRuntimeMonitorOverrideClears(
        _ clearedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        visibleMonitorByWorkspace: [WorkspaceDescriptor.ID: Monitor.ID],
        visibleWorkspacesBeforeClear: [Monitor.ID: WorkspaceDescriptor.ID]
    ) -> WorkspaceMonitorMoveOutcome? {
        let retainedWorkspaceIds = Set(
            clearedWorkspaceIds.filter { descriptor(for: $0) != nil }
        )
        pendingRuntimeMonitorOverrideClearWorkspaceIds = Set(
            pendingRuntimeMonitorOverrideClearWorkspaceIds.filter {
                descriptor(for: $0)?.runtimeMonitorOverride != nil
            }
        )
        _ = restoreClearedRuntimeOverrideVisibility(
            visibleMonitorByWorkspace: visibleMonitorByWorkspace
        )
        ensureVisibleWorkspaces()
        reconcileConfiguredVisibleWorkspaces(notify: retainedWorkspaceIds.isEmpty)
        guard !retainedWorkspaceIds.isEmpty else { return nil }

        let visibleWorkspacesAfterClear = activeVisibleWorkspaceMap()
        var affectedWorkspaceIds = retainedWorkspaceIds
        let changedMonitorIds = Set(visibleWorkspacesBeforeClear.keys)
            .union(visibleWorkspacesAfterClear.keys)
        for monitorId in changedMonitorIds where
            visibleWorkspacesBeforeClear[monitorId] != visibleWorkspacesAfterClear[monitorId]
        {
            if let workspaceId = visibleWorkspacesBeforeClear[monitorId] {
                affectedWorkspaceIds.insert(workspaceId)
            }
            if let workspaceId = visibleWorkspacesAfterClear[monitorId] {
                affectedWorkspaceIds.insert(workspaceId)
            }
        }
        let floatingRelocations = commitRuntimeMonitorOverrideClears(
            retainedWorkspaceIds,
            affectedWorkspaceIds: affectedWorkspaceIds
        )
        return WorkspaceMonitorMoveOutcome(
            status: .executed,
            affectedWorkspaces: affectedWorkspaceIds,
            floatingRelocations: floatingRelocations
        )
    }

    private func visibleMonitorByWorkspace(
        in workspaceIds: Set<WorkspaceDescriptor.ID>,
        visibleWorkspaces: [Monitor.ID: WorkspaceDescriptor.ID]
    ) -> [WorkspaceDescriptor.ID: Monitor.ID] {
        Dictionary(
            uniqueKeysWithValues: visibleWorkspaces.compactMap { monitorId, workspaceId in
                workspaceIds.contains(workspaceId) ? (workspaceId, monitorId) : nil
            }
        )
    }
}

extension WorkspaceManager {
    @discardableResult
    func updateInteractionMonitor(
        _ monitorId: Monitor.ID?,
        preservePrevious: Bool,
        notify: Bool,
        drainRuntimeOverrides: Bool = true
    ) -> Bool {
        guard focusSessionSnapshot.interactionMonitorId != monitorId else { return false }
        let previousWorkspaceId = focusSessionSnapshot.interactionMonitorId
            .flatMap { activeWorkspace(on: $0)?.id }
        let nextWorkspaceId = monitorId
            .flatMap { activeWorkspace(on: $0)?.id }
        var previousMonitorId = focusSessionSnapshot.previousInteractionMonitorId
        if preservePrevious, let currentMonitorId = focusSessionSnapshot.interactionMonitorId {
            previousMonitorId = currentMonitorId
        }
        recordReconcileEvent(
            .interactionMonitorChanged(
                monitorId: monitorId,
                previousMonitorId: previousMonitorId,
                source: .workspaceManager
            )
        )
        noteFocusInvalidation(
            previousWorkspaceId: previousWorkspaceId,
            currentWorkspaceId: nextWorkspaceId
        )
        if notify {
            notifySessionStateChanged()
        }
        if drainRuntimeOverrides {
            drainPendingRuntimeMonitorOverrideClears()
        }
        return true
    }

    func reconcileInteractionMonitorState(notify: Bool = true) {
        let validMonitorIds = Set(monitors.map(\.id))
        let focusedWorkspaceMonitorId = nativeManagedFocusToken
            .flatMap { entry(for: $0)?.workspaceId }
            .flatMap { monitorId(for: $0) }
        let newInteractionMonitorId = focusSessionSnapshot.interactionMonitorId.flatMap {
            validMonitorIds.contains($0) ? $0 : nil
        } ?? focusedWorkspaceMonitorId.flatMap {
            validMonitorIds.contains($0) ? $0 : nil
        } ?? monitors.first?.id
        let newPreviousInteractionMonitorId = focusSessionSnapshot.previousInteractionMonitorId.flatMap {
            validMonitorIds.contains($0) ? $0 : nil
        }

        let changed = focusSessionSnapshot.interactionMonitorId != newInteractionMonitorId
            || focusSessionSnapshot.previousInteractionMonitorId != newPreviousInteractionMonitorId
        guard changed else { return }

        recordReconcileEvent(
            .interactionMonitorChanged(
                monitorId: newInteractionMonitorId,
                previousMonitorId: newPreviousInteractionMonitorId,
                source: .workspaceManager
            )
        )
        if notify {
            notifySessionStateChanged()
        }
    }

    func notifySessionStateChanged(surfaceScope: SessionSurfaceInvalidationScope = .full) {
        onSessionStateChanged?(surfaceScope)
    }
}
