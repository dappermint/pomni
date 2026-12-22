// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct RestorePlanner {
    private enum RestoreRefresh: String {
        case topology
        case activeSpace = "active_space"
        case systemWake = "system_wake"
        case systemSleep = "system_sleep"

        var refreshesIntents: Bool {
            self != .systemSleep
        }
    }

    struct EventInput {
        let event: WMEvent
        let snapshot: ReconcileSnapshot
        let monitors: [Monitor]
    }

    struct EventPlan: Equatable {
        var refreshRestoreIntents: Bool = false
        var interactionMonitorId: Monitor.ID?
        var previousInteractionMonitorId: Monitor.ID?
        var notes: [String] = []
    }

    struct FloatingRescueCandidate: Equatable {
        let token: WindowToken
        let pid: pid_t
        let windowId: Int
        let workspaceId: WorkspaceDescriptor.ID
        let targetMonitor: Monitor
        let currentFrame: CGRect?
        let targetFrame: CGRect
        let isWorkspaceInactiveHidden: Bool
    }

    struct FloatingRescueOperation: Equatable {
        let token: WindowToken
        let pid: pid_t
        let windowId: Int
        let workspaceId: WorkspaceDescriptor.ID
        let targetMonitor: Monitor
        let targetFrame: CGRect
    }

    struct FloatingRescuePlan: Equatable {
        var operations: [FloatingRescueOperation] = []

        var rescuedCount: Int {
            operations.count
        }
    }

    func planEvent(_ input: EventInput) -> EventPlan {
        var plan = EventPlan()

        if let refresh = restoreRefresh(for: input.event) {
            plan.refreshRestoreIntents = refresh.refreshesIntents
            plan.notes.append("restore_refresh=\(refresh.rawValue)")
        }

        let reconciled = reconcileInteractionMonitors(
            interactionMonitorId: input.snapshot.interactionMonitorId,
            previousInteractionMonitorId: input.snapshot.previousInteractionMonitorId,
            nativeManagedFocusToken: input.snapshot.nativeManagedFocusToken,
            windows: input.snapshot.windows,
            monitors: input.monitors
        )
        plan.interactionMonitorId = reconciled.interactionMonitorId
        plan.previousInteractionMonitorId = reconciled.previousInteractionMonitorId

        return plan
    }

    func planFloatingRescue(_ candidates: [FloatingRescueCandidate]) -> FloatingRescuePlan {
        var plan = FloatingRescuePlan()

        for candidate in candidates {
            let needsRescue = candidate.currentFrame.map {
                candidate.isWorkspaceInactiveHidden || !$0.approximatelyEqual(
                    to: candidate.targetFrame,
                    tolerance: FrameTolerance.frameWrite
                )
            } ?? true
            guard needsRescue else { continue }

            plan.operations.append(
                FloatingRescueOperation(
                    token: candidate.token,
                    pid: candidate.pid,
                    windowId: candidate.windowId,
                    workspaceId: candidate.workspaceId,
                    targetMonitor: candidate.targetMonitor,
                    targetFrame: candidate.targetFrame
                )
            )
        }

        return plan
    }

    private func reconcileInteractionMonitors(
        interactionMonitorId: Monitor.ID?,
        previousInteractionMonitorId: Monitor.ID?,
        nativeManagedFocusToken: WindowToken?,
        windows: [ReconcileWindowSnapshot],
        monitors: [Monitor],
        visibleAssignments: [Monitor.ID: WorkspaceDescriptor.ID] = [:]
    ) -> (interactionMonitorId: Monitor.ID?, previousInteractionMonitorId: Monitor.ID?) {
        let validMonitorIds = Set(monitors.map(\.id))
        let focusedWorkspaceId = nativeManagedFocusToken.flatMap { token in
            windows.first(where: { $0.token == token })?.workspaceId
        }
        let focusedWorkspaceMonitorId = focusedWorkspaceId.flatMap { workspaceId in
            visibleAssignments.first(where: { $0.value == workspaceId })?.key
                ?? Monitor.sortedByPosition(monitors).first?.id
        }

        let resolvedInteractionMonitorId = interactionMonitorId.flatMap {
            validMonitorIds.contains($0) ? $0 : nil
        } ?? focusedWorkspaceMonitorId.flatMap {
            validMonitorIds.contains($0) ? $0 : nil
        } ?? monitors.first(where: \.isMain)?.id
            ?? Monitor.sortedByPosition(monitors).first?.id

        let resolvedPreviousInteractionMonitorId = previousInteractionMonitorId.flatMap {
            validMonitorIds.contains($0) ? $0 : nil
        }

        return (resolvedInteractionMonitorId, resolvedPreviousInteractionMonitorId)
    }

    private func restoreRefresh(for event: WMEvent) -> RestoreRefresh? {
        switch event {
        case .topologyChanged: .topology
        case .activeSpaceChanged: .activeSpace
        case .systemWake: .systemWake
        case .systemSleep: .systemSleep
        case .floatingGeometryUpdated,
             .hostedWindowGeometryObserved,
             .appVisibilityInvalidated,
             .floatingStateChanged,
             .focusFallbackRemembered,
             .focusForgotten,
             .focusLeaseChanged,
             .focusRemembered,
             .hiddenApplicationsChanged,
             .windowMinimizedChanged,
             .windowNativeWithdrawalChanged,
             .hiddenStateChanged,
             .interactionMonitorChanged,
             .layoutOperationPerformed,
             .managedFocusCancelled,
             .managedFocusConfirmed,
             .managedFocusRequested,
             .managedReplacementMetadataChanged,
             .manualLayoutOverrideChanged,
             .nativeFocusOwnerChanged,
             .nativeFullscreenPlaceholderSelected,
             .nativeFullscreenTransition,
             .niriPlacementsResolved,
             .selectionChanged,
             .spaceTopologyChanged,
             .suppressedFocusChanged,
             .systemModalFocusChanged,
             .topLevelInventoryObserved,
             .userCommand,
             .viewportChanged,
             .viewportCommitted,
             .viewportForgotten,
             .visibleWorkspacesChanged,
             .windowAdmitted,
             .windowAdmissionHintsChanged,
             .windowModeChanged,
             .windowRekeyed,
             .windowRemoved,
             .workspaceAssigned,
             .workspaceFocusCleared:
            nil
        }
    }
}

enum PersistedRestorePlanner {
    struct Input {
        let token: WindowToken
        let metadata: ManagedReplacementMetadata
        let catalog: PersistedWindowRestoreCatalog
        let consumedEntries: Set<PersistedWindowRestoreConsumptionKey>
        let monitors: [Monitor]
        let workspaceIdForName: (String) -> WorkspaceDescriptor.ID?
        var titleReservedEntries: Set<PersistedWindowRestoreConsumptionKey> = []
        var supersededEntries: Set<PersistedWindowRestoreConsumptionKey> = []
    }

    struct Plan: Equatable {
        let persistedEntry: PersistedWindowRestoreEntry
        let workspaceId: WorkspaceDescriptor.ID
        let preferredMonitorId: Monitor.ID?
        let targetMode: TrackedWindowMode
        let floatingFrame: CGRect?
        let niriPlacement: PersistedNiriPlacement?
        let detachedNiriContainerSizingState: NiriContainerSizingState?
        let consumedKey: PersistedWindowRestoreKey
        let consumedEntry: PersistedWindowRestoreConsumptionKey
        let claimSource: PersistedRestoreClaimSource
        let reservesEntryForItsTitle: Bool
        let isTitleClaim: Bool
    }

    static func plan(
        _ input: borrowing Input,
        isFirstSighting: Bool = false,
        claimableDepartures: () -> [PersistedWindowRestoreEntry] = { [] },
        hasBlockingSibling: (PersistedWindowRestoreBaseKey, _ blocksSameProcess: Bool) -> Bool = { _, _ in false },
        savedNiriColumnIsFree: (WorkspaceDescriptor.ID, Int) -> Bool = { _, _ in true }
    ) -> Plan? {
        guard let baseKey = PersistedWindowRestoreBaseKey(metadata: input.metadata) else { return nil }
        let title = PersistedWindowRestoreKey.normalizeTitle(input.metadata.title)
        let titledMatch = soleHydrationMatch(input, baseKey: baseKey, title: title)
        let match: (PersistedWindowRestoreEntry, PersistedRestoreClaimSource)?
        if let titledMatch {
            match = (input.catalog.entries[titledMatch.index], .boot(index: titledMatch.index))
        } else {
            guard isFirstSighting else { return nil }
            match = firstSightingMatch(
                input, baseKey: baseKey, title: title, departures: claimableDepartures(),
                hasBlockingSibling: hasBlockingSibling
            )
        }
        guard let (persistedEntry, claimSource) = match,
              let workspaceId = input.workspaceIdForName(persistedEntry.restoreIntent.workspaceName)
        else { return nil }

        let preferredMonitor = resolvePersistedPreferredMonitor(
            persistedEntry.restoreIntent.preferredMonitor,
            fallbackWorkspaceId: workspaceId,
            monitors: input.monitors
        )

        let targetMode: TrackedWindowMode = persistedEntry.restoreIntent.restoreToFloating ? .floating : input.metadata
            .mode
        let floatingFrame = persistedEntry.restoreIntent.rescueEligible
            ? resolvedPersistedFloatingFrame(
                for: persistedEntry.restoreIntent,
                preferredMonitor: preferredMonitor
            )
            : nil
        let isIdentityMatch = titledMatch?.isIdentityMatch == true
        let niriPlacement = persistedEntry.restoreIntent.niriPlacement
        let keepsNiriSlot = isIdentityMatch || titledMatch != nil && niriPlacement.map {
            savedNiriColumnIsFree(workspaceId, $0.columnIndex)
        } == true

        return Plan(
            persistedEntry: persistedEntry,
            workspaceId: workspaceId,
            preferredMonitorId: preferredMonitor?.id,
            targetMode: targetMode,
            floatingFrame: floatingFrame,
            niriPlacement: keepsNiriSlot ? niriPlacement : niriPlacement?.withoutColumnPosition,
            detachedNiriContainerSizingState: persistedEntry.restoreIntent.detachedNiriContainerSizingState,
            consumedKey: persistedEntry.key,
            consumedEntry: PersistedWindowRestoreConsumptionKey(entry: persistedEntry),
            claimSource: claimSource,
            reservesEntryForItsTitle: titledMatch == nil && persistedEntry.key.title != nil
                && persistedEntry.key.title != title,
            isTitleClaim: titledMatch != nil && !isIdentityMatch
        )
    }

    private static func soleHydrationMatch(
        _ input: borrowing Input,
        baseKey: borrowing PersistedWindowRestoreBaseKey,
        title: borrowing String?
    ) -> (index: Int, isIdentityMatch: Bool)? {
        let token = input.token
        let span = input.catalog.entries.span
        var hasHardMatch = false
        var match: Int?
        var matchCount = 0
        for index in span.indices
            where span[index].identity?.pid == token.pid
            && span[index].identity?.windowId == token.windowId
            && span[index].identity?.bundleId == baseKey.bundleId
        {
            hasHardMatch = true
            guard !input.consumedEntries.contains(PersistedWindowRestoreConsumptionKey(entry: span[index])) else {
                continue
            }
            match = index
            matchCount += 1
        }
        if !hasHardMatch {
            for index in span.indices
                where span[index].key.baseKey == baseKey
                && (span[index].key.title == nil || span[index].key.title == title)
            {
                let key = PersistedWindowRestoreConsumptionKey(entry: span[index])
                guard !input.consumedEntries.contains(key), !input.supersededEntries.contains(key) else { continue }
                match = index
                matchCount += 1
            }
        }
        guard matchCount == 1, let match else { return nil }
        return (match, hasHardMatch)
    }

    private static func firstSightingMatch(
        _ input: borrowing Input,
        baseKey: borrowing PersistedWindowRestoreBaseKey,
        title: borrowing String?,
        departures: borrowing [PersistedWindowRestoreEntry],
        hasBlockingSibling: (PersistedWindowRestoreBaseKey, Bool) -> Bool
    ) -> (PersistedWindowRestoreEntry, PersistedRestoreClaimSource)? {
        let bootEntries = input.catalog.entries.span
        let bootCount = bootEntries.count
        var titleMatch: Int?
        var titleMatchCount = 0
        var unreservedMatch: Int?
        var unreservedCount = 0

        func consider(_ entry: borrowing PersistedWindowRestoreEntry, at index: Int) {
            guard entry.key.baseKey == baseKey, entry.identity?.pid != input.token.pid else { return }
            let key = PersistedWindowRestoreConsumptionKey(entry: entry)
            if index < bootCount {
                guard !input.consumedEntries.contains(key), !input.supersededEntries.contains(key) else { return }
            }
            if entry.key.title != nil, entry.key.title == title {
                titleMatch = index
                titleMatchCount += 1
            }
            if !input.titleReservedEntries.contains(key) {
                unreservedMatch = index
                unreservedCount += 1
            }
        }

        for index in bootEntries.indices {
            consider(bootEntries[index], at: index)
        }
        let departedEntries = departures.span
        for index in departedEntries.indices {
            consider(departedEntries[index], at: bootCount + index)
        }
        let uniqueTitle = titleMatchCount == 1 ? titleMatch : nil
        guard let index = uniqueTitle ?? (unreservedCount == 1 ? unreservedMatch : nil),
              !hasBlockingSibling(baseKey, uniqueTitle == nil)
        else { return nil }
        return index < bootCount
            ? (input.catalog.entries[index], .boot(index: index))
            : (departures[index - bootCount], .departure)
    }

    private static func resolvePersistedPreferredMonitor(
        _ preferredMonitor: DisplayFingerprint?,
        fallbackWorkspaceId _: WorkspaceDescriptor.ID,
        monitors: [Monitor]
    ) -> Monitor? {
        guard let preferredMonitor else {
            return monitors.first
        }

        if let displayUUID = preferredMonitor.displayUUID {
            var match: Monitor?
            for monitor in monitors where monitor.displayUUID == displayUUID {
                guard match == nil else {
                    match = nil
                    break
                }
                match = monitor
            }
            if let match {
                return match
            }
        } else if let exactRuntimeMonitor = monitors.first(where: {
            $0.displayUUID == nil &&
                $0.displayId == preferredMonitor.displayId &&
                Monitor.namesMatch($0.name, preferredMonitor.name)
        }) {
            return exactRuntimeMonitor
        }

        let bestFallback = monitors.min { lhs, rhs in
            let lhsScore = persistedMonitorMatchScore(
                fingerprint: preferredMonitor,
                monitor: lhs
            )
            let rhsScore = persistedMonitorMatchScore(
                fingerprint: preferredMonitor,
                monitor: rhs
            )
            if lhsScore.namePenalty != rhsScore.namePenalty {
                return lhsScore.namePenalty < rhsScore.namePenalty
            }
            if lhsScore.geometryDelta != rhsScore.geometryDelta {
                return lhsScore.geometryDelta < rhsScore.geometryDelta
            }
            return MonitorRestoreOrder(monitor: lhs) < MonitorRestoreOrder(monitor: rhs)
        }

        return bestFallback ?? monitors.first
    }

    private static func persistedMonitorMatchScore(
        fingerprint: DisplayFingerprint,
        monitor: Monitor
    ) -> (namePenalty: Int, geometryDelta: CGFloat) {
        let namePenalty = fingerprint.name.localizedCaseInsensitiveCompare(monitor.name) == .orderedSame ? 0 : 1
        let anchorDistance = fingerprint.anchorPoint.distanceSquared(to: monitor.workspaceAnchorPoint)
        let widthDelta = abs(fingerprint.frameSize.width - monitor.frame.width)
        let heightDelta = abs(fingerprint.frameSize.height - monitor.frame.height)
        return (namePenalty, anchorDistance + widthDelta + heightDelta)
    }

    private static func resolvedPersistedFloatingFrame(
        for intent: PersistedRestoreIntent,
        preferredMonitor: Monitor?
    ) -> CGRect? {
        guard let floatingFrame = intent.floatingFrame else { return nil }
        guard let preferredMonitor else { return floatingFrame }

        let currentFingerprint = DisplayFingerprint(monitor: preferredMonitor)
        let shouldUseNormalizedOrigin = intent.normalizedFloatingOrigin != nil
            && intent.preferredMonitor != currentFingerprint

        if shouldUseNormalizedOrigin,
           let normalizedFloatingOrigin = intent.normalizedFloatingOrigin
        {
            let origin = FloatingFrameGeometry.origin(
                from: normalizedFloatingOrigin,
                windowSize: floatingFrame.size,
                in: preferredMonitor.visibleFrame
            )
            return FloatingFrameGeometry.clamped(
                CGRect(origin: origin, size: floatingFrame.size),
                in: preferredMonitor.visibleFrame
            )
        }

        return FloatingFrameGeometry.clamped(floatingFrame, in: preferredMonitor.visibleFrame)
    }
}

struct MonitorTopologyRestoreInput {
    let snapshot: ReconcileSnapshot
    let previousMonitors: [Monitor]
    let newMonitors: [Monitor]
    let visibleWorkspaceMap: [Monitor.ID: WorkspaceDescriptor.ID]
    let disconnectedVisibleWorkspaceCache: [MonitorRestoreKey: WorkspaceDescriptor.ID]
    let runtimeOverrideReconnectPreferences: [Monitor.ID: WorkspaceDescriptor.ID]
    let interactionMonitorId: Monitor.ID?
    let previousInteractionMonitorId: Monitor.ID?
    let workspaceExists: (WorkspaceDescriptor.ID) -> Bool
    let homeMonitorId: (WorkspaceDescriptor.ID, [Monitor]) -> Monitor.ID?
    let effectiveMonitorId: (WorkspaceDescriptor.ID, [Monitor]) -> Monitor.ID?
}

struct MonitorTopologyRestorePlan: Equatable {
    var previousMonitors: [Monitor] = []
    var newMonitors: [Monitor] = []
    var visibleAssignments: [Monitor.ID: WorkspaceDescriptor.ID] = [:]
    var disconnectedVisibleWorkspaceCache: [MonitorRestoreKey: WorkspaceDescriptor.ID] = [:]
    var interactionMonitorId: Monitor.ID?
    var previousInteractionMonitorId: Monitor.ID?
    var refreshRestoreIntents: Bool = false
    var notes: [String] = []
}

enum MonitorTopologyRestorePlanner {
    static func plan(_ input: MonitorTopologyRestoreInput) -> MonitorTopologyRestorePlan {
        let previousMonitorIds = Set(input.previousMonitors.map(\.id))
        let newMonitorIds = Set(input.newMonitors.map(\.id))
        let hasNewMonitor = !newMonitorIds.subtracting(previousMonitorIds).isEmpty
        var plan = MonitorTopologyRestorePlan()
        plan.previousMonitors = input.previousMonitors
        plan.newMonitors = input.newMonitors
        plan.refreshRestoreIntents = true
        plan.visibleAssignments = restoredVisibleAssignments(input)
        var disconnectedCache = input.disconnectedVisibleWorkspaceCache
        let migrations = disconnectedMigrations(input, cache: &disconnectedCache)
        if hasNewMonitor, !disconnectedCache.isEmpty {
            restoreReconnectedWorkspaces(input, cache: disconnectedCache, assignments: &plan.visibleAssignments)
        }
        assignFallbackMigrations(migrations, input: input, assignments: &plan.visibleAssignments)
        let prioritized = prioritizedAssignments(input, fallbackAssignments: plan.visibleAssignments)
        plan.visibleAssignments = prioritized.assignments
        disconnectedCache = disconnectedCache.filter { _, workspaceId in
            guard input.workspaceExists(workspaceId) else {
                return false
            }
            guard let homeMonitorId = input.homeMonitorId(workspaceId, input.newMonitors) else {
                return true
            }
            return plan.visibleAssignments[homeMonitorId] != workspaceId
        }
        plan.disconnectedVisibleWorkspaceCache = disconnectedCache

        let reconciled = reconcileInteractionMonitors(
            input: input,
            focus: prioritized.focus,
            visibleAssignments: plan.visibleAssignments
        )
        plan.interactionMonitorId = reconciled.interactionMonitorId
        plan.previousInteractionMonitorId = reconciled.previousInteractionMonitorId
        plan.notes = [
            "visible_assignments=\(plan.visibleAssignments.count)",
            "disconnected_cache=\(plan.disconnectedVisibleWorkspaceCache.count)"
        ]
        return plan
    }

    private static func restoredVisibleAssignments(
        _ input: MonitorTopologyRestoreInput
    ) -> [Monitor.ID: WorkspaceDescriptor.ID] {
        let visibleSnapshots = input.visibleWorkspaceMap
            .compactMap { monitorId, workspaceId -> WorkspaceRestoreSnapshot? in
                guard let monitor = input.previousMonitors.first(where: { $0.id == monitorId }) else {
                    return nil
                }
                return WorkspaceRestoreSnapshot(
                    monitor: MonitorRestoreKey(monitor: monitor),
                    workspaceId: workspaceId
                )
            }

        let restoredAssignments = resolveWorkspaceRestoreAssignments(
            snapshots: visibleSnapshots,
            monitors: input.newMonitors,
            workspaceExists: input.workspaceExists
        )

        var assignments: [Monitor.ID: WorkspaceDescriptor.ID] = [:]
        for monitor in Monitor.sortedByPosition(input.newMonitors) {
            guard let workspaceId = restoredAssignments[monitor.id] else { continue }
            guard input.effectiveMonitorId(workspaceId, input.newMonitors) == monitor.id else { continue }
            assignments[monitor.id] = workspaceId
        }

        return assignments
    }

    private static func disconnectedMigrations(
        _ input: MonitorTopologyRestoreInput,
        cache disconnectedCache: inout [MonitorRestoreKey: WorkspaceDescriptor.ID]
    ) -> [(removedMonitor: Monitor, workspaceId: WorkspaceDescriptor.ID)] {
        let survivingIds = Set(input.newMonitors.map(\.id))
        var migrations: [(removedMonitor: Monitor, workspaceId: WorkspaceDescriptor.ID)] = []

        for monitor in input.previousMonitors where !survivingIds.contains(monitor.id) {
            guard let workspaceId = input.visibleWorkspaceMap[monitor.id],
                  input.workspaceExists(workspaceId)
            else {
                continue
            }
            disconnectedCache[MonitorRestoreKey(monitor: monitor)] = workspaceId
            migrations.append((monitor, workspaceId))
        }

        migrations.sort { lhs, rhs in
            MonitorRestoreOrder(monitor: lhs.removedMonitor) < MonitorRestoreOrder(monitor: rhs.removedMonitor)
        }

        return migrations
    }

    private static func restoreReconnectedWorkspaces(
        _ input: MonitorTopologyRestoreInput,
        cache disconnectedCache: [MonitorRestoreKey: WorkspaceDescriptor.ID],
        assignments: inout [Monitor.ID: WorkspaceDescriptor.ID]
    ) {
        let sortedCacheEntries = disconnectedCache.sorted { lhs, rhs in
            MonitorRestoreOrder(restoreKey: lhs.key) < MonitorRestoreOrder(restoreKey: rhs.key)
        }

        for (_, workspaceId) in sortedCacheEntries {
            guard input.workspaceExists(workspaceId),
                  let homeMonitorId = input.homeMonitorId(workspaceId, input.newMonitors),
                  assignments[homeMonitorId] == nil
            else {
                continue
            }
            assignments[homeMonitorId] = workspaceId
        }
    }

    private static func assignFallbackMigrations(
        _ migrations: [(removedMonitor: Monitor, workspaceId: WorkspaceDescriptor.ID)],
        input: MonitorTopologyRestoreInput,
        assignments: inout [Monitor.ID: WorkspaceDescriptor.ID]
    ) {
        var winnerByFallbackMonitorId: [Monitor.ID: WorkspaceDescriptor.ID] = [:]
        for migration in migrations {
            guard input.workspaceExists(migration.workspaceId),
                  let fallbackMonitorId = input.effectiveMonitorId(migration.workspaceId, input.newMonitors),
                  winnerByFallbackMonitorId[fallbackMonitorId] == nil
            else {
                continue
            }
            winnerByFallbackMonitorId[fallbackMonitorId] = migration.workspaceId
        }

        for monitor in Monitor.sortedByPosition(input.newMonitors) {
            guard let workspaceId = winnerByFallbackMonitorId[monitor.id] else { continue }
            assignments[monitor.id] = workspaceId
        }
    }

    private static func prioritizedAssignments(
        _ input: MonitorTopologyRestoreInput,
        fallbackAssignments: [Monitor.ID: WorkspaceDescriptor.ID]
    ) -> (assignments: [Monitor.ID: WorkspaceDescriptor.ID], focus: MonitorRestoreFocusPriority) {
        let sortedNewMonitors = Monitor.sortedByPosition(input.newMonitors)
        let validMonitorIds = Set(sortedNewMonitors.map(\.id))
        let focus = MonitorRestoreFocusPriority(snapshot: input.snapshot)
        var reservations = MonitorWorkspaceReservations(validMonitorIds: validMonitorIds)
        reservations.reserve(
            focus.confirmedFocusWorkspaceId,
            on: focus.confirmedFocusWorkspaceId.flatMap {
                input.effectiveMonitorId($0, input.newMonitors)
            },
            workspaceExists: input.workspaceExists
        )
        reservations.reserve(
            focus.pendingFocusWorkspaceId,
            on: focus.pendingFocusWorkspaceId.flatMap {
                input.effectiveMonitorId($0, input.newMonitors)
            },
            workspaceExists: input.workspaceExists
        )
        for monitor in sortedNewMonitors {
            reservations.reserve(
                input.runtimeOverrideReconnectPreferences[monitor.id],
                on: monitor.id,
                workspaceExists: input.workspaceExists
            )
        }
        reservations.assignFallbacks(fallbackAssignments, input: input, monitors: sortedNewMonitors)
        return (reservations.assignments, focus)
    }

    private static func reconcileInteractionMonitors(
        input: MonitorTopologyRestoreInput,
        focus: MonitorRestoreFocusPriority,
        visibleAssignments: [Monitor.ID: WorkspaceDescriptor.ID]
    ) -> (interactionMonitorId: Monitor.ID?, previousInteractionMonitorId: Monitor.ID?) {
        let sortedMonitors = Monitor.sortedByPosition(input.newMonitors)
        let validMonitorIds = Set(sortedMonitors.map(\.id))
        let confirmedFocusMonitorId = focus.confirmedFocusWorkspaceId.flatMap { workspaceId in
            sortedMonitors.first(where: { visibleAssignments[$0.id] == workspaceId })?.id
        }
        let pendingFocusMonitorId = focus.pendingFocusWorkspaceId.flatMap { workspaceId in
            sortedMonitors.first(where: { visibleAssignments[$0.id] == workspaceId })?.id
        }
        let connectedInteractionMonitorId = input.interactionMonitorId.flatMap {
            validMonitorIds.contains($0) ? $0 : nil
        }
        let firstAssignedMonitorId = sortedMonitors.first(where: {
            visibleAssignments[$0.id] != nil
        })?.id
        let resolvedInteractionMonitorId = focus.prioritizesInteractionMonitor
            ? connectedInteractionMonitorId
            ?? pendingFocusMonitorId
            ?? firstAssignedMonitorId
            ?? sortedMonitors.first?.id
            : confirmedFocusMonitorId
            ?? pendingFocusMonitorId
            ?? connectedInteractionMonitorId
            ?? firstAssignedMonitorId
            ?? sortedMonitors.first?.id

        let resolvedPreviousInteractionMonitorId: Monitor.ID?
        if let connectedInteractionMonitorId,
           connectedInteractionMonitorId != resolvedInteractionMonitorId
        {
            resolvedPreviousInteractionMonitorId = connectedInteractionMonitorId
        } else {
            resolvedPreviousInteractionMonitorId = input.previousInteractionMonitorId.flatMap {
                validMonitorIds.contains($0) && $0 != resolvedInteractionMonitorId ? $0 : nil
            }
        }

        return (resolvedInteractionMonitorId, resolvedPreviousInteractionMonitorId)
    }
}

private struct MonitorRestoreFocusPriority {
    let confirmedFocusWorkspaceId: WorkspaceDescriptor.ID?
    let prioritizesInteractionMonitor: Bool
    let pendingFocusWorkspaceId: WorkspaceDescriptor.ID?

    init(snapshot: borrowing ReconcileSnapshot) {
        switch snapshot.focusSession.nativeFocusOwner {
        case let .managed(token):
            confirmedFocusWorkspaceId = snapshot.windows.first(where: { $0.token == token })?.workspaceId
        case .external,
             .ownedSurface,
             .none:
            confirmedFocusWorkspaceId = nil
        }
        switch snapshot.focusSession.nativeFocusOwner {
        case .external,
             .ownedSurface:
            prioritizesInteractionMonitor = true
        case .managed,
             .none:
            prioritizesInteractionMonitor = false
        }
        pendingFocusWorkspaceId = snapshot.focusSession.pendingManagedFocus.workspaceId
    }
}

private struct MonitorWorkspaceReservations {
    let validMonitorIds: Set<Monitor.ID>
    private(set) var assignments: [Monitor.ID: WorkspaceDescriptor.ID] = [:]
    private var workspaceIds: Set<WorkspaceDescriptor.ID> = []

    init(validMonitorIds: Set<Monitor.ID>) {
        self.validMonitorIds = validMonitorIds
    }

    mutating func reserve(
        _ workspaceId: WorkspaceDescriptor.ID?,
        on monitorId: Monitor.ID?,
        workspaceExists: (WorkspaceDescriptor.ID) -> Bool
    ) {
        guard let workspaceId,
              let monitorId,
              workspaceExists(workspaceId),
              validMonitorIds.contains(monitorId),
              workspaceIds.insert(workspaceId).inserted
        else {
            return
        }
        guard assignments[monitorId] == nil else { return }
        assignments[monitorId] = workspaceId
    }

    mutating func assignFallbacks(
        _ fallbackAssignments: [Monitor.ID: WorkspaceDescriptor.ID],
        input: MonitorTopologyRestoreInput,
        monitors: [Monitor]
    ) {
        for monitor in monitors {
            guard assignments[monitor.id] == nil,
                  let workspaceId = fallbackAssignments[monitor.id],
                  input.workspaceExists(workspaceId),
                  input.effectiveMonitorId(workspaceId, input.newMonitors) == monitor.id,
                  workspaceIds.insert(workspaceId).inserted
            else {
                continue
            }
            assignments[monitor.id] = workspaceId
        }
    }
}
