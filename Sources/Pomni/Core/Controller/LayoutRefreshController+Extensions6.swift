// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension LayoutRefreshController {
    struct ScheduledWorkspaceMonitorRelocation: Equatable {
        let relocation: WorkspaceFloatingRelocation
        let allowsTerminalRecovery: Bool

        var workspaceId: WorkspaceDescriptor.ID {
            relocation.workspaceId
        }

        var token: WindowToken {
            relocation.token
        }

        var frame: CGRect {
            relocation.frame
        }
    }

    func applyRefreshMetadata(
        _ refresh: ScheduledRefresh,
        includePostLayoutActions: Bool = true,
        to plan: inout EffectPlan
    ) {
        applyWorkspaceMonitorRelocations(
            refresh.workspaceMonitorRelocations,
            reconcileDurableState: refresh.reconcilesWorkspaceMonitorState,
            to: &plan
        )
        if includePostLayoutActions, !refresh.postLayoutActions.isEmpty {
            plan.postLayoutActions.append(contentsOf: refresh.postLayoutActions)
        }
        if refresh.suppressesWindowActivation {
            plan.effects.suppressWindowActivation = true
            plan.effects.focusValidationWorkspaceIds.removeAll(keepingCapacity: true)
            plan.effects.focusValidationPreferredTokens.removeAll(keepingCapacity: true)
        }
    }

    func commitWorkspaceMonitorTransition(_ outcome: WorkspaceMonitorMoveOutcome) {
        guard outcome.status == .executed, !outcome.affectedWorkspaces.isEmpty else { return }
        enqueueRefresh(
            .init(
                kind: .immediateRelayout,
                reason: .workspaceTransition,
                affectedWorkspaceIds: outcome.affectedWorkspaces,
                workspaceMonitorRelocations: outcome.floatingRelocations.map {
                    ScheduledWorkspaceMonitorRelocation(
                        relocation: $0,
                        allowsTerminalRecovery: true
                    )
                },
                suppressesWindowActivation: true
            )
        )
    }

    func applyWorkspaceMonitorRelocations(
        _ relocations: [WindowToken: ScheduledWorkspaceMonitorRelocation],
        reconcileDurableState: Bool = false,
        to plan: inout EffectPlan
    ) {
        guard let controller, reconcileDurableState || !relocations.isEmpty else { return }
        let relocationsByWorkspace = Dictionary(grouping: relocations.values, by: \.workspaceId)

        for index in plan.workspacePlans.indices {
            guard plan.workspacePlans[index].isActiveWorkspace else { continue }
            let workspaceId = plan.workspacePlans[index].workspaceId
            var frameChangesByToken: [WindowToken: LayoutFrameChange] = [:]

            if reconcileDurableState {
                collectDurableFloatingFrameChanges(
                    for: plan.workspacePlans[index], controller: controller, into: &frameChangesByToken
                )
            }
            collectScheduledFloatingFrameChanges(
                relocationsByWorkspace[workspaceId] ?? [],
                for: plan.workspacePlans[index], controller: controller, into: &frameChangesByToken
            )

            guard !frameChangesByToken.isEmpty else { continue }
            plan.workspacePlans[index].diff.frameChanges.removeAll {
                frameChangesByToken[$0.token] != nil
            }
            plan.workspacePlans[index].diff.frameChanges.append(
                contentsOf: frameChangesByToken.values
                    .sorted {
                        if $0.token.pid != $1.token.pid {
                            return $0.token.pid < $1.token.pid
                        }
                        return $0.token.windowId < $1.token.windowId
                    }
            )
        }
    }

    func mergedWorkspaceMonitorRelocations(
        _ existing: [WindowToken: ScheduledWorkspaceMonitorRelocation],
        _ incoming: [WindowToken: ScheduledWorkspaceMonitorRelocation]
    ) -> [WindowToken: ScheduledWorkspaceMonitorRelocation] {
        existing.merging(incoming) { _, incoming in incoming }
    }

    func handleWorkspaceMonitorRelocationTerminalResult(
        _ result: AXFrameApplyResult,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID
    ) {
        guard result.confirmedFrame == nil,
              let failureReason = result.writeResult.failureReason
        else {
            return
        }

        switch failureReason {
        case .cancelled,
             .suppressed:
            return
        default:
            break
        }

        guard let relocation = currentWorkspaceMonitorRelocation(
            matching: result,
            workspaceId: workspaceId,
            monitorId: monitorId
        ) else {
            return
        }
        enqueueRefresh(
            .init(
                kind: .immediateRelayout,
                reason: .workspaceTransition,
                affectedWorkspaceIds: [relocation.workspaceId],
                workspaceMonitorRelocations: [
                    ScheduledWorkspaceMonitorRelocation(
                        relocation: relocation,
                        allowsTerminalRecovery: false
                    )
                ],
                suppressesWindowActivation: true
            )
        )
    }

    private func currentWorkspaceMonitorRelocation(
        matching result: AXFrameApplyResult,
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID
    ) -> WorkspaceFloatingRelocation? {
        guard let controller else { return nil }
        let workspaceManager = controller.workspaceManager
        let token = WindowToken(pid: result.pid, windowId: result.windowId)
        guard let entry = workspaceManager.entry(for: token),
              entry.pid == result.pid,
              entry.windowId == result.windowId,
              let axRef = entry.axRef,
              sameAXWindowIdentity(axRef, result.expectedWindow),
              entry.workspaceId == workspaceId,
              entry.mode == .floating,
              entry.layoutReason == .standard,
              entry.hiddenState == nil,
              !workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(entry.windowId),
              let floatingState = entry.floatingState,
              let monitor = workspaceManager.monitorForWorkspace(workspaceId),
              monitor.id == monitorId,
              workspaceManager.activeWorkspace(on: monitorId)?.id == workspaceId,
              entry.desiredState.workspaceId == workspaceId,
              entry.desiredState.monitorId == monitorId,
              entry.desiredState.floatingFrame == result.targetFrame,
              floatingState.referenceMonitorId == monitorId,
              floatingState.lastFrame == result.targetFrame,
              let resolvedFrame = workspaceManager.resolvedFloatingFrame(
                  for: entry.token,
                  preferredMonitor: monitor
              ),
              resolvedFrame == result.targetFrame
        else {
            return nil
        }

        if let observedFrame = entry.observedState.frame,
           observedFrame.approximatelyEqual(
               to: resolvedFrame,
               tolerance: FrameTolerance.frameWrite
           )
        {
            return nil
        }

        return WorkspaceFloatingRelocation(
            workspaceId: entry.workspaceId,
            token: entry.token,
            frame: resolvedFrame
        )
    }

    func applyWorkspaceMonitorRelocationFrameUpdates(
        _ frameUpdates: [AXFrameApplicationTarget],
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID,
        controller: WMController
    ) {
        guard !frameUpdates.isEmpty else { return }
        let axManager = controller.axManager
        for update in frameUpdates where axManager.skyLightLivePosition(for: update.windowId) != nil {
            axManager.forceApplyNextFrame(for: update.windowId)
        }
        axManager.applyFramesParallel(
            frameUpdates,
            terminalObserver: { [weak self] result in
                self?.handleWorkspaceMonitorRelocationTerminalResult(
                    result,
                    workspaceId: workspaceId,
                    monitorId: monitorId
                )
            },
            verify: true
        )
    }

    func mergeFollowUp(
        into refresh: inout ScheduledRefresh,
        kind: ScheduledRefreshKind,
        reason: RefreshReason,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = [],
        additionalAffectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = [],
        workspaceMonitorRelocations: [WindowToken: ScheduledWorkspaceMonitorRelocation] = [:],
        reconcilesWorkspaceMonitorState: Bool = false,
        suppressesWindowActivation: Bool = false
    ) {
        refresh.followUpRefresh = mergeFollowUpRefresh(
            refresh.followUpRefresh,
            with: .init(
                kind: kind,
                reason: reason,
                affectedWorkspaceIds: affectedWorkspaceIds,
                additionalAffectedWorkspaceIds: additionalAffectedWorkspaceIds,
                workspaceMonitorRelocations: workspaceMonitorRelocations,
                reconcilesWorkspaceMonitorState: reconcilesWorkspaceMonitorState,
                suppressesWindowActivation: suppressesWindowActivation || reason == .overviewMutation
            )
        )
    }

    func mergeDeferredLayout(
        into windowRemoval: inout ScheduledRefresh,
        from layout: ScheduledRefresh
    ) {
        let newerFollowUp = windowRemoval.followUpRefresh
        windowRemoval.followUpRefresh = layout.followUpRefresh
        mergeFollowUp(
            into: &windowRemoval,
            kind: layout.kind,
            reason: layout.reason,
            affectedWorkspaceIds: layout.affectedWorkspaceIds,
            additionalAffectedWorkspaceIds: layout.additionalAffectedWorkspaceIds,
            workspaceMonitorRelocations: layout.workspaceMonitorRelocations,
            reconcilesWorkspaceMonitorState: layout.reconcilesWorkspaceMonitorState,
            suppressesWindowActivation: layout.suppressesWindowActivation
        )
        windowRemoval.followUpRefresh = mergeFollowUpRefresh(
            windowRemoval.followUpRefresh,
            with: newerFollowUp
        )
    }

    func mergeFollowUpRefresh(
        _ existing: FollowUpRefresh?,
        with incoming: FollowUpRefresh?
    ) -> FollowUpRefresh? {
        switch (existing, incoming) {
        case (nil, nil):
            return nil
        case let (value?, nil),
             let (nil, value?):
            return value
        case let (existing?, incoming?):
            let suppressesWindowActivation = existing.suppressesWindowActivation
                || incoming.suppressesWindowActivation
            let mergedScope = mergedWorkspaceRefreshScope(
                WorkspaceRefreshScope(
                    affectedWorkspaceIds: existing.affectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: existing.additionalAffectedWorkspaceIds
                ),
                WorkspaceRefreshScope(
                    affectedWorkspaceIds: incoming.affectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: incoming.additionalAffectedWorkspaceIds
                )
            )
            var merged = incoming
            merged.suppressesWindowActivation = suppressesWindowActivation
            merged.affectedWorkspaceIds = mergedScope.affectedWorkspaceIds
            merged.additionalAffectedWorkspaceIds =
                mergedScope.additionalAffectedWorkspaceIds
            merged.workspaceMonitorRelocations = mergedWorkspaceMonitorRelocations(
                existing.workspaceMonitorRelocations,
                incoming.workspaceMonitorRelocations
            )
            merged.reconcilesWorkspaceMonitorState = existing.reconcilesWorkspaceMonitorState
                || incoming.reconcilesWorkspaceMonitorState
            if existing.kind == .immediateRelayout || incoming.kind == .immediateRelayout {
                if incoming.kind == .immediateRelayout {
                    return merged
                }
                var kept = existing
                kept.suppressesWindowActivation = suppressesWindowActivation
                kept.affectedWorkspaceIds = merged.affectedWorkspaceIds
                kept.additionalAffectedWorkspaceIds =
                    merged.additionalAffectedWorkspaceIds
                kept.workspaceMonitorRelocations = merged.workspaceMonitorRelocations
                kept.reconcilesWorkspaceMonitorState = merged.reconcilesWorkspaceMonitorState
                return kept
            }
            return merged
        }
    }

    func mergeWindowRemovalPayloads(
        _ existingPayloads: [WindowRemovalPayload],
        with incomingPayloads: [WindowRemovalPayload]
    ) -> [WindowRemovalPayload] {
        existingPayloads + incomingPayloads
    }

    func mergeAbsorbedVisibility(
        into refresh: inout ScheduledRefresh,
        from incoming: ScheduledRefresh
    ) {
        switch incoming.kind {
        case .visibilityRefresh:
            refresh.needsVisibilityReconciliation = true
            refresh.visibilityReason = incoming.reason
        case .fullRescan,
             .windowRemoval,
             .immediateRelayout,
             .relayout:
            guard incoming.needsVisibilityReconciliation else { return }
            refresh.needsVisibilityReconciliation = true
            refresh.visibilityReason = incoming.visibilityReason ?? refresh.visibilityReason
        }
    }

    func mergedWorkspaceRefreshScope(
        _ existing: WorkspaceRefreshScope,
        _ incoming: WorkspaceRefreshScope
    ) -> WorkspaceRefreshScope {
        let includesActiveWorkspaces =
            existing.affectedWorkspaceIds.isEmpty
                || incoming.affectedWorkspaceIds.isEmpty
        let explicitWorkspaceIds = existing.additionalAffectedWorkspaceIds
            .union(incoming.additionalAffectedWorkspaceIds)
            .union(existing.affectedWorkspaceIds)
            .union(incoming.affectedWorkspaceIds)
        return WorkspaceRefreshScope(
            affectedWorkspaceIds: includesActiveWorkspaces
                ? []
                : explicitWorkspaceIds,
            additionalAffectedWorkspaceIds: includesActiveWorkspaces
                ? explicitWorkspaceIds
                : []
        )
    }

    private func collectDurableFloatingFrameChanges(
        for plan: WorkspaceLayoutPlan,
        controller: WMController,
        into frameChangesByToken: inout [WindowToken: LayoutFrameChange]
    ) {
        let workspaceId = plan.workspaceId
        let monitorId = plan.monitor.monitorId
        if let monitor = controller.workspaceManager.monitor(byId: monitorId) {
            for entry in controller.workspaceManager.floatingEntries(in: workspaceId) {
                let isInactiveNativeSpace = controller.workspaceManager.spaceTopology
                    .isWindowOnKnownInactiveSpace(entry.windowId)
                guard entry.layoutReason == .standard,
                      entry.hiddenState == nil,
                      entry.desiredState.monitorId == monitorId,
                      !isInactiveNativeSpace,
                      let frame = controller.workspaceManager.resolvedFloatingFrame(
                          for: entry.token,
                          preferredMonitor: monitor
                      ),
                      entry.observedState.frame != frame
                else {
                    continue
                }
                frameChangesByToken[entry.token] = LayoutFrameChange(
                    token: entry.token,
                    frame: frame,
                    forceApply: false
                )
            }
        }
    }

    private func collectScheduledFloatingFrameChanges(
        _ relocations: [ScheduledWorkspaceMonitorRelocation],
        for plan: WorkspaceLayoutPlan,
        controller: WMController,
        into frameChangesByToken: inout [WindowToken: LayoutFrameChange]
    ) {
        let workspaceId = plan.workspaceId
        let monitorId = plan.monitor.monitorId
        for relocation in relocations {
            guard let entry = controller.workspaceManager.entry(for: relocation.token),
                  let floatingState = entry.floatingState
            else {
                continue
            }
            guard entry.workspaceId == workspaceId,
                  entry.mode == .floating,
                  entry.layoutReason == .standard,
                  entry.hiddenState == nil,
                  floatingState.lastFrame == relocation.frame,
                  floatingState.referenceMonitorId == monitorId
            else {
                continue
            }
            frameChangesByToken[relocation.token] = LayoutFrameChange(
                token: relocation.token,
                frame: relocation.frame,
                forceApply: true,
                allowsTerminalRecovery: relocation.allowsTerminalRecovery
            )
        }
    }
}

extension LayoutRefreshController {
    func hideInactiveWorkspacesSync() {
        guard let controller else { return }
        var activeWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        for monitor in controller.workspaceManager.monitors {
            if let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id) {
                activeWorkspaceIds.insert(workspace.id)
            }
        }
        hideInactiveWorkspaces(activeWorkspaceIds: activeWorkspaceIds)
    }

    private func workspaceEntriesSnapshot(
        on controller: WMController
    ) -> [(workspace: WorkspaceDescriptor, entries: [WindowState])] {
        controller.workspaceManager.workspaces.map { workspace in
            (workspace, controller.workspaceManager.entries(in: workspace.id))
        }
    }

    func rebuildInactiveWorkspaceWindowSet(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) {
        guard let controller else { return }
        var allEntries: [(workspaceId: WorkspaceDescriptor.ID, windowId: Int)] = []
        for workspace in controller.workspaceManager.workspaces {
            controller.workspaceManager.windowQueries.forEachToken(in: workspace.id) { token in
                guard controller.workspaceManager.entry(for: token)?.axRef != nil else { return }
                allEntries.append((workspace.id, token.windowId))
            }
        }
        controller.axManager.updateInactiveWorkspaceWindows(
            allEntries: allEntries,
            activeWorkspaceIds: activeWorkspaceIds,
            nativeInactiveWindowIds: nativeInactiveWindowIds()
        )
    }

    private func nativeInactiveWindowIds() -> Set<Int> {
        guard let controller else { return [] }
        let topology = controller.workspaceManager.spaceTopology
        guard topology.isPopulated else { return [] }
        var result: Set<Int> = []
        controller.workspaceManager.windowQueries.forEachToken { token in
            if topology.isWindowOnKnownInactiveSpace(token.windowId) {
                result.insert(token.windowId)
            }
        }
        return result
    }

    private func isWindowOnKnownInactiveNativeSpace(_ windowId: Int) -> Bool {
        controller?.workspaceManager.spaceTopology.isWindowOnKnownInactiveSpace(windowId) ?? false
    }

    @discardableResult
    func restoreWorkspaceInactiveFloatingWindows(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) -> Int {
        guard let controller else { return 0 }
        var frameUpdates: [AXFrameApplicationTarget] = []
        var restoredCount = 0
        var visibleJobs: [(pid: pid_t, windowId: Int)] = []

        for workspaceId in activeWorkspaceIds {
            guard let monitor = controller.workspaceManager.monitor(for: workspaceId) else { continue }
            for entry in controller.workspaceManager.floatingEntries(in: workspaceId) {
                guard let frame = workspaceInactiveFloatingRestoreFrame(for: entry, monitor: monitor) else { continue }
                controller.workspaceManager.setHiddenState(nil, for: entry.token)
                restoredCount += 1
                guard let axRef = entry.axRef else {
                    controller.hostedWindowManager.setFrame(frame, for: entry.token)
                    controller.hostedWindowManager.setHidden(false, for: entry.token)
                    continue
                }
                visibleJobs.append((entry.pid, entry.windowId))
                controller.axManager.markWindowActive(entry.windowId)
                controller.axManager.forceApplyNextFrame(for: entry.windowId)
                frameUpdates.append(.init(pid: entry.pid, window: axRef, frame: frame))
            }
        }

        if !visibleJobs.isEmpty {
            controller.axManager.unsuppressFrameWrites(visibleJobs)
        }
        controller.axManager.applyFramesParallel(frameUpdates)
        return restoredCount
    }

    private func workspaceInactiveFloatingRestoreFrame(
        for entry: WindowState,
        monitor: Monitor
    ) -> CGRect? {
        guard let controller else { return nil }
        guard !isWindowOnKnownInactiveNativeSpace(entry.windowId) else { return nil }
        guard entry.mode == .floating,
              entry.layoutReason == .standard,
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token),
              controller.workspaceManager.hiddenState(for: entry.token)?.workspaceInactive == true
        else {
            return nil
        }
        return controller.workspaceManager.resolvedFloatingFrame(for: entry.token, preferredMonitor: monitor)
    }

    func hideInactiveWorkspaces(activeWorkspaceIds: Set<WorkspaceDescriptor.ID>) {
        guard let controller else { return }
        let workspaceEntries = workspaceEntriesSnapshot(on: controller)

        var allEntries: [(workspaceId: WorkspaceDescriptor.ID, windowId: Int)] = []
        allEntries.reserveCapacity(workspaceEntries.reduce(into: 0) { $0 += $1.entries.count })
        for snapshot in workspaceEntries {
            for entry in snapshot.entries where entry.axRef != nil {
                allEntries.append((snapshot.workspace.id, entry.windowId))
            }
        }
        controller.axManager.updateInactiveWorkspaceWindows(
            allEntries: allEntries,
            activeWorkspaceIds: activeWorkspaceIds,
            nativeInactiveWindowIds: nativeInactiveWindowIds()
        )

        var inactiveWindowJobs: [(pid: pid_t, windowId: Int)] = []
        let hiddenPlacementMonitors = controller.workspaceManager.monitors.map(HiddenPlacementMonitorContext.init)
        for snapshot in workspaceEntries where !activeWorkspaceIds.contains(snapshot.workspace.id) {
            for entry in snapshot.entries where entry.axRef != nil {
                inactiveWindowJobs.append((entry.pid, entry.windowId))
            }
        }
        if !inactiveWindowJobs.isEmpty {
            controller.axManager.cancelPendingFrameJobs(inactiveWindowJobs, reason: "inactive-workspace-hide")
        }

        let preferredSides = preferredHideSides(for: controller.workspaceManager.monitors)
        var targets: [HideTarget] = []
        targets.reserveCapacity(inactiveWindowJobs.count)
        for snapshot in workspaceEntries where !activeWorkspaceIds.contains(snapshot.workspace.id) {
            guard let monitor = controller.workspaceManager.monitor(for: snapshot.workspace.id) else { continue }
            targets += hideTargets(snapshot.entries, monitor: monitor, side: preferredSides[monitor.id] ?? .right)
        }
        let activeWindowIds = workspaceEntries.filter { activeWorkspaceIds.contains($0.workspace.id) }
            .flatMap { $0.entries.map(\.windowId) }
        applyHides(
            targets,
            reason: .workspaceInactive,
            hiddenPlacementMonitors: hiddenPlacementMonitors,
            afterFrameWritesOf: Set(activeWindowIds)
        )
    }

    private func hideTargets(_ entries: [WindowState], monitor: Monitor, side: HideSide) -> [HideTarget] {
        guard let controller else { return [] }
        return entries.compactMap { entry in
            guard controller.workspaceManager.layoutReason(for: entry.token) != .nativeFullscreen
            else {
                return nil
            }
            if entry.axRef != nil { controller.axManager.markWindowInactive(entry.windowId) }
            if isWindowOnKnownInactiveNativeSpace(entry.windowId) {
                return nil
            }
            return HideTarget(entry: entry, monitor: monitor, side: side)
        }
    }
}
