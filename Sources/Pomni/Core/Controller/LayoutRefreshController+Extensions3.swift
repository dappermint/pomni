// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension LayoutRefreshController {
    func prepareFullRescanCandidateIdentity(
        _ candidate: FullRescanWindowCandidate,
        context: FullRescanMutationContext,
        progress: inout FullRescanProgress
    ) -> FullRescanCandidateIdentity? {
        let controller = context.controller
        let enumerationSnapshot = context.enumerationSnapshot
        let ax = candidate.axRef
        let pid = candidate.pid
        let winId = candidate.windowId
        let token = WindowToken(pid: pid, windowId: winId)
        progress.observedTopLevelInventoryTokens.insert(token)
        var existingEntry: WindowState?
        switch controller.axEventHandler.resolveFullRescanIdentity(
            axRef: ax,
            pid: pid,
            windowId: winId,
            observedAliases: enumerationSnapshot.identityAliasesByWindowId[winId],
            failedPIDs: enumerationSnapshot.failedPIDs,
            sizeConstraints: candidate.enumeratedWindow.decisionEvidence.sizeConstraints
        ) {
        case let .process(entry):
            existingEntry = entry
        case let .preserve(token):
            progress.seenKeys.insert(token)
            if let entry = controller.workspaceManager.entry(for: token) {
                progress.affectedWorkspaceIds.insert(entry.workspaceId)
            }
            return nil
        }
        existingEntry = updateFullRescanNativeVisibility(candidate, entry: existingEntry, context: context)
        if let existingEntry {
            progress.affectedWorkspaceIds.insert(existingEntry.workspaceId)
        }
        let bundleId = controller.appInfoCache.bundleId(for: pid)
            ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        guard isEligibleFullRescanCandidate(
            candidate,
            existingEntry: existingEntry,
            bundleId: bundleId,
            controller: controller
        ) else { return nil }
        return FullRescanCandidateIdentity(token: token, existingEntry: existingEntry, bundleId: bundleId)
    }

    private func updateFullRescanNativeVisibility(
        _ candidate: FullRescanWindowCandidate,
        entry: WindowState?,
        context: FullRescanMutationContext
    ) -> WindowState? {
        let controller = context.controller
        var existingEntry = entry
        if let entry = existingEntry, let minimized = candidate.minimizedAttribute {
            controller.axEventHandler.updateWindowMinimizedState(
                minimized,
                token: entry.token,
                requestRefresh: false
            )
            existingEntry = controller.workspaceManager.entry(for: entry.token)
        }
        if let entry = existingEntry {
            controller.axEventHandler.applyObservedWindowOrdering(
                candidate.windowServerInfo,
                token: entry.token,
                appFullscreen: candidate.isFullscreen(screenFrames: context.screenFrames),
                requestRefresh: false
            )
            existingEntry = controller.workspaceManager.entry(for: entry.token)
        }
        return existingEntry
    }

    private func isEligibleFullRescanCandidate(
        _ candidate: FullRescanWindowCandidate,
        existingEntry: WindowState?,
        bundleId: String?,
        controller: WMController
    ) -> Bool {
        let winId = candidate.windowId
        let ax = candidate.axRef
        if let bundleId {
            if bundleId == LockScreenObserver.lockScreenAppBundleId {
                return false
            }
        }

        if existingEntry == nil,
           controller.axEventHandler.isAdmissionQuarantined(windowId: winId, axRef: ax)
        {
            controller.axEventHandler.discardCreatePlacementContext(for: winId)
            return false
        }
        return true
    }

    func prepareFullRescanWindowDecision(
        _ candidate: FullRescanWindowCandidate,
        identity: FullRescanCandidateIdentity,
        context: FullRescanMutationContext
    ) -> FullRescanWindowDecision {
        let controller = context.controller
        let screenFrames = context.screenFrames
        let token = identity.token
        let existingEntry = identity.existingEntry
        let winId = candidate.windowId
        let appFullscreen = candidate.isFullscreen(screenFrames: screenFrames)
        let evaluation = controller.evaluateWindowDisposition(
            token: token,
            evidence: candidate.enumeratedWindow.decisionEvidence,
            appFullscreen: appFullscreen,
            windowInfo: candidate.windowServerInfo,
            admissionGeometry: candidate.enumeratedWindow.admissionGeometry
        )
        let decision = evaluation.decision
        let deferredTrackedEntry = decision.disposition == .undecided
            ? existingEntry
            : nil
        let createPlacementContext = identity.isTracked
            ? nil
            : controller.axEventHandler.pendingCreatePlacementContext(for: winId)
        let placementOrigin: WorkspacePlacementOrigin = createPlacementContext == nil
            ? .discovery
            : .liveCreate
        let shouldPreservePreFullscreenState = preservesPreFullscreenState(
            existingEntry,
            appFullscreen: appFullscreen,
            controller: controller
        )
        let effectiveTrackedMode: TrackedWindowMode?
        if shouldPreservePreFullscreenState {
            effectiveTrackedMode = existingEntry?.mode
        } else {
            effectiveTrackedMode = controller.trackedModePreservingAutomaticFallbackState(
                decision: decision,
                existingEntry: existingEntry,
                context: .automatic
            )
        }

        return FullRescanWindowDecision(
            appFullscreen: appFullscreen,
            evaluation: evaluation,
            deferredTrackedEntry: deferredTrackedEntry,
            createPlacementContext: createPlacementContext,
            placementOrigin: placementOrigin,
            shouldPreservePreFullscreenState: shouldPreservePreFullscreenState,
            effectiveTrackedMode: effectiveTrackedMode
        )
    }

    private func preservesPreFullscreenState(
        _ existingEntry: WindowState?,
        appFullscreen: Bool,
        controller: WMController
    ) -> Bool {
        return existingEntry.map { existingEntry in
            !appFullscreen
                && (
                    controller.workspaceManager.nativeFullscreenRecord(for: existingEntry.token) != nil
                        || existingEntry.layoutReason == .nativeFullscreen
                )
        } ?? false
    }
}

extension LayoutRefreshController {
    func reconcileFullRescanCandidate(
        _ candidate: FullRescanWindowCandidate,
        context: FullRescanMutationContext,
        progress: inout FullRescanProgress
    ) {
        guard let identity = prepareFullRescanCandidateIdentity(candidate, context: context, progress: &progress)
        else { return }
        let decision = prepareFullRescanWindowDecision(candidate, identity: identity, context: context)
        let window = FullRescanEvaluatedWindow(candidate: candidate, identity: identity, decision: decision)
        let requestedMode = decision.effectiveTrackedMode
        let admitted = requestedMode.flatMap { mode in
            if decision.shouldPreservePreFullscreenState { return WindowAdmission(mode: mode) }
            return context.controller.resolveWindowAdmission(
                evaluation: decision.evaluation,
                axRef: candidate.axRef,
                requestedMode: mode,
                existingMode: identity.existingEntry?.mode
            )
        }
        if shouldYieldFullRescanWindow(
            window, trackedMode: admitted?.mode ?? requestedMode, context: context, progress: &progress
        ) { return }
        if let admitted {
            reconcileTrackedFullRescanWindow(
                window,
                admitted: admitted,
                context: context,
                progress: &progress
            )
        } else if requestedMode == nil {
            rejectFullRescanWindow(window, context: context, progress: &progress)
        } else {
            context.controller.axEventHandler.scheduleGeometryAdmissionRetry(
                token: identity.token, axRef: candidate.axRef,
                existingEntry: identity.existingEntry, placementOrigin: decision.placementOrigin
            )
            if let existingEntry = identity.existingEntry {
                progress.seenKeys.insert(existingEntry.token)
            }
        }
    }

    private func reconcileTrackedFullRescanWindow(
        _ window: FullRescanEvaluatedWindow,
        admitted: WindowAdmission,
        context: FullRescanMutationContext,
        progress: inout FullRescanProgress
    ) {
        let trackedMode = admitted.mode
        let structuralMatch = fullRescanStructuralMatch(
            window,
            trackedMode: admitted.mode,
            context: context
        )
        if rekeyFullRescanReplacement(
            window, admitted: admitted, match: structuralMatch, context: context, progress: &progress
        ) { return }
        let resolved = resolveFullRescanPlacement(
            window,
            trackedMode: trackedMode,
            structuralMatch: structuralMatch,
            context: context
        )
        let assignment = fullRescanAdmissionAssignment(window, defaultWorkspace: resolved.workspaceId, context: context)
        let admission = prepareFullRescanAdmission(
            window,
            trackedMode: trackedMode,
            assignment: assignment,
            initialPlacement: structuralMatch == nil ? resolved : nil,
            context: context
        )
        progress.affectedWorkspaceIds
            .insert(admission.initialPlacement?.workspaceId ?? admission.assignment.workspaceId)
        let admittedToken = admitFullRescanWindow(window, admission: admission, context: context)
        guard completeFullRescanTracking(
            window,
            admission: admission,
            admittedToken: admittedToken,
            context: context,
            progress: &progress
        ) else { return }
        applyFullRescanGeometry(
            window,
            trackedMode: trackedMode,
            admission: admission,
            admittedToken: admittedToken,
            context: context
        )
        progress.seenKeys.insert(admittedToken)
    }

    private func shouldYieldFullRescanWindow(
        _ window: FullRescanEvaluatedWindow,
        trackedMode: TrackedWindowMode?,
        context: FullRescanMutationContext,
        progress: inout FullRescanProgress
    ) -> Bool {
        guard !window.identity.isTracked else { return false }
        let enumerationSnapshot = context.enumerationSnapshot
        let scope = context.scope
        let token = window.identity.token
        let existingEntry = window.identity.existingEntry
        let bundleId = window.identity.bundleId
        let evaluation = window.decision.evaluation
        let decision = evaluation.decision
        return yieldToDeferredCreate(
            .init(
                token: token,
                bundleId: bundleId ?? evaluation.facts.ax.bundleId,
                mode: trackedMode,
                factsAreDeferred: decision.disposition == .undecided,
                facts: evaluation.facts,
                entry: existingEntry
            ),
            scope: scope,
            capturedInventory: .init(
                infoByWindowId: enumerationSnapshot.windowServerInfoByWindowId,
                authoritativeWindowIds: enumerationSnapshot.exactWindowIds,
                authoritativePIDs: enumerationSnapshot.authoritativeTargetPIDs
            ),
            seenKeys: &progress.seenKeys
        )
    }

    private func rejectFullRescanWindow(
        _ window: FullRescanEvaluatedWindow,
        context: FullRescanMutationContext,
        progress: inout FullRescanProgress
    ) {
        let controller = context.controller
        let ax = window.candidate.axRef
        let pid = window.identity.token.pid
        let winId = window.identity.token.windowId
        let token = window.identity.token
        let existingEntry = window.identity.existingEntry
        let decision = window.decision.evaluation.decision
        let placementOrigin = window.decision.placementOrigin
        if existingEntry != nil {
            controller.axEventHandler.cancelTrackedTilingPromotionRetry(windowId: winId)
            progress.decisionBasedRemovals.append(existingEntry?.token ?? token)
        } else {
            if decision.disposition == .undecided,
               let windowId = UInt32(exactly: winId)
            {
                let reason: WindowAdmissionPendingReason = decision.deferredReason
                    == .windowServerEvidenceMissing ? .windowServerEvidenceMissing : .factsDeferred
                _ = controller.axEventHandler.scheduleCandidateAdmissionRetry(
                    windowId: windowId,
                    pid: pid,
                    axRef: ax,
                    reason: reason,
                    placementOrigin: placementOrigin
                )
            } else {
                controller.axEventHandler.discardCreatePlacementContext(for: winId)
            }
        }
    }
}

extension LayoutRefreshController {
    func buildFullRescanLayoutPlan(
        _ request: FullRescanLayoutRequest,
        context: FullRescanMutationContext,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> EffectPlan {
        let removalPayloads = request.removalPayloads
        let postLayoutActions = request.postLayoutActions
        let niriRemovalSeeds = makeNiriRemovalSeeds(from: removalPayloads)
        let layoutWorkspaceIds = fullRescanLayoutWorkspaceIds(
            request,
            context: context,
            affectedWorkspaceIds: affectedWorkspaceIds
        )
        let workspacePlans = buildWorkspacePlansInBatch {
            guard !layoutWorkspaceIds.isEmpty else { return [] }
            return self.niriHandler.layoutWithNiriEngine(
                activeWorkspaces: layoutWorkspaceIds,
                useScrollAnimationPath: false,
                removalSeeds: niriRemovalSeeds
            )
        }

        let effects = fullRescanCompletionEffects(context: context)

        if postLayoutActions.isEmpty {
            return EffectPlan(workspacePlans: workspacePlans, effects: effects)
        }
        let forwardedPostLayoutActions = forwardedFullRescanActions(
            request,
            layoutWorkspaceIds: layoutWorkspaceIds,
            context: context
        )
        return EffectPlan(
            workspacePlans: workspacePlans,
            effects: effects,
            postLayoutActions: forwardedPostLayoutActions
        )
    }

    private func fullRescanLayoutWorkspaceIds(
        _ request: FullRescanLayoutRequest,
        context: FullRescanMutationContext,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> Set<WorkspaceDescriptor.ID> {
        let controller = context.controller
        let scope = context.scope
        let removalPayloads = request.removalPayloads
        let relayoutWorkspaceIds = request.relayoutWorkspaceIds
        let activeWorkspaceIds = currentActiveWorkspaceIds()
        let scanLayoutWorkspaceIds = switch scope {
        case .all:
            activeWorkspaceIds.union(removalPayloads.map(\.workspaceId))
        case .targeted:
            activeWorkspaceIds.intersection(affectedWorkspaceIds)
                .union(removalPayloads.map(\.workspaceId))
        }
        let explicitRelayoutWorkspaceIds = if let relayoutWorkspaceIds {
            relayoutWorkspaceIds.isEmpty
                ? activeWorkspaceIds
                : liveLayoutWorkspaceIds(relayoutWorkspaceIds, controller: controller)
        } else {
            Set<WorkspaceDescriptor.ID>()
        }
        var layoutWorkspaceIds = scanLayoutWorkspaceIds.union(explicitRelayoutWorkspaceIds)
        if case .all = scope, !layoutState.hasCompletedInitialRefresh {
            let occupiedWorkspaceIds = Set(
                controller.workspaceManager.allEntries().lazy
                    .filter { $0.mode == .tiling }
                    .map(\.workspaceId)
            )
            layoutWorkspaceIds.formUnion(liveLayoutWorkspaceIds(occupiedWorkspaceIds, controller: controller))
        }
        return layoutWorkspaceIds
    }

    private func fullRescanCompletionEffects(
        context: FullRescanMutationContext
    ) -> EffectPlanEffects {
        let controller = context.controller
        let focusValidationWorkspaceId = context.focusedWorkspaceId
        var effects = EffectPlanEffects()
        effects.visibility = .init()

        if let focusValidationWorkspaceId,
           !controller.workspaceManager.hasPendingNativeFullscreenTransition(in: focusValidationWorkspaceId),
           !controller.shouldSuppressManagedFocusRecovery
        {
            effects.focusValidationWorkspaceIds = [focusValidationWorkspaceId]
        }
        effects.suppressWindowActivation = false
        effects.markInitialRefreshComplete = true
        effects.drainDeferredCreatedWindows = true
        effects.subscribeManagedWindows = true

        return effects
    }

    private func forwardedFullRescanActions(
        _ request: FullRescanLayoutRequest,
        layoutWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        context: FullRescanMutationContext
    ) -> [RefreshPostLayoutAction] {
        let controller = context.controller
        let postLayoutActions = request.postLayoutActions
        let postLayoutActionWorkspacesCurrentAtMutation = request.postLayoutActionWorkspacesCurrentAtMutation
        let acceptedSeqs = Dictionary(
            uniqueKeysWithValues: layoutWorkspaceIds.map {
                (
                    $0,
                    AcceptedSeq(
                        after: controller.workspaceManager.worldSeq,
                        domains: .layoutCommit.union(.focusCommit)
                    )
                )
            }
        )
        let forwardedPostLayoutActions = zip(
            postLayoutActions,
            postLayoutActionWorkspacesCurrentAtMutation
        ).map { action, currentAtMutation in
            action.forwarded(
                by: acceptedSeqs,
                currentAtEntry: currentAtMutation
            )
        }
        return forwardedPostLayoutActions
    }
}

extension LayoutRefreshController {
    func resolveNativeSpaceRescanEvidence(
        scope: RescanScope
    ) throws -> NativeSpaceRescanEvidence {
        guard case let .targeted(_, nativeSpaceIds, _, _) = scope,
              !nativeSpaceIds.isEmpty
        else {
            return .init()
        }

        let inventory: [UInt64: [WindowServerInfo]]
        switch nativeSpaceWindowInventoryProvider(nativeSpaceIds) {
        case let .authoritative(authoritativeInventory):
            inventory = authoritativeInventory
        case .queryFailed,
             .unavailable:
            requestFullRescan(reason: .staleFullRescan, scope: .all)
            throw CancellationError()
        }

        var evidence = NativeSpaceRescanEvidence()
        for info in inventory.values.joined() {
            let windowId = Int(info.id)
            evidence.windowIds.insert(windowId)
            evidence.windowServerInfoByWindowId[windowId] = info
            if SkyLight.isSuitableNativeSpaceWindow(info) {
                evidence.resolvedPIDs.insert(info.pid)
            }
        }
        return evidence
    }

    func buildFullEffectPlan(
        removalPayloads: [WindowRemovalPayload],
        scope: RescanScope,
        permitsMissingRetirement: Bool,
        relayoutWorkspaceIds: Set<WorkspaceDescriptor.ID>?,
        postLayoutActions: [RefreshPostLayoutAction]
    ) async throws -> EffectPlan {
        guard let controller else { return .init() }

        let start = FullRescanStartState(controller: controller)
        var progress = initialFullRescanProgress(
            removalPayloads: removalPayloads,
            scope: scope,
            entriesAtStart: start.entries
        )
        let nativeSpaceEvidence = try resolveNativeSpaceRescanEvidence(scope: scope)
        let enumerationSnapshot = try await enumerateFullRescan(
            scope: scope,
            nativeSpaceEvidence: nativeSpaceEvidence,
            preservingPIDsByWindowId: start.preservingPIDsByWindowId,
            entriesAtStart: start.entries,
            controller: controller
        )
        try validateFullRescanMutation(start.seq, controller: controller)
        let postLayoutActionWorkspacesCurrentAtMutation = postLayoutActions.map {
            $0.currentWorkspaces(using: controller.workspaceManager)
        }
        let mutationContext = FullRescanMutationContext(
            controller: controller,
            enumerationSnapshot: enumerationSnapshot,
            scope: scope,
            focusedWorkspaceId: controller.activeWorkspace()?.id,
            screenFrames: NSScreen.screens.map(\.frame)
        )
        reconcileFullRescanCandidates(context: mutationContext, progress: &progress)

        retireFullRescanWindows(
            context: mutationContext,
            hadNativeFullscreenLifecycleContextAtStart: start.hadNativeFullscreenLifecycleContext,
            permitsMissingRetirement: permitsMissingRetirement,
            progress: &progress
        )

        reconcileFullRescanBindings(context: mutationContext)

        try Task.checkCancellation()

        return buildFullRescanLayoutPlan(
            FullRescanLayoutRequest(
                removalPayloads: removalPayloads,
                relayoutWorkspaceIds: relayoutWorkspaceIds,
                postLayoutActions: postLayoutActions,
                postLayoutActionWorkspacesCurrentAtMutation: postLayoutActionWorkspacesCurrentAtMutation
            ),
            context: mutationContext,
            affectedWorkspaceIds: progress.affectedWorkspaceIds
        )
    }

    private func reconcileFullRescanCandidates(
        context: FullRescanMutationContext,
        progress: inout FullRescanProgress
    ) {
        let snapshot = context.enumerationSnapshot
        progress.observedTopLevelInventoryTokens.reserveCapacity(snapshot.windows.count)
        for candidate in snapshot.windows {
            reconcileFullRescanCandidate(candidate, context: context, progress: &progress)
        }
    }

    private func enumerateFullRescan(
        scope: RescanScope,
        nativeSpaceEvidence: NativeSpaceRescanEvidence,
        preservingPIDsByWindowId: [Int: pid_t],
        entriesAtStart: [WindowState],
        controller: WMController
    ) async throws -> AXManager.FullRescanEnumerationSnapshot {
        if let snapshot = fullRescanEnumerationSnapshotForTests {
            return snapshot
        } else {
            return try await controller.axManager.fullRescanEnumerationSnapshot(
                scope: scope,
                resolvedTargetPIDs: nativeSpaceEvidence.resolvedPIDs.union(
                    scope.nativeSpaceWindowIdsByPID.keys
                ),
                resolvedTargetWindowIds: nativeSpaceEvidence.windowIds.union(
                    scope.nativeSpaceWindowIds
                ),
                supplementalWindowServerInfoByWindowId: nativeSpaceEvidence.windowServerInfoByWindowId,
                preservingPIDsByWindowId: preservingPIDsByWindowId,
                identityDependencyPIDsByWindowId: controller.axEventHandler
                    .fullRescanIdentityDependencyPIDsByWindowId(entries: entriesAtStart),
                requiresTitleForApp: {
                    controller.windowRuleEngine.requiresTitle(for: $0, appName: $1)
                }
            )
        }
    }

    private func initialFullRescanProgress(
        removalPayloads: [WindowRemovalPayload],
        scope: RescanScope,
        entriesAtStart: [WindowState]
    ) -> FullRescanProgress {
        var progress = FullRescanProgress(affectedWorkspaceIds: Set(removalPayloads.map(\.workspaceId)))
        if case let .targeted(appPIDs, _, nativeSpaceWindowIdsByPID, _) = scope {
            for entry in entriesAtStart
                where appPIDs.contains(entry.pid)
                || nativeSpaceWindowIdsByPID[entry.pid]?.contains(entry.windowId) == true
            {
                progress.affectedWorkspaceIds.insert(entry.workspaceId)
            }
        }
        return progress
    }

    private func validateFullRescanMutation(_ seq: UInt64, controller: WMController) throws {
        try Task.checkCancellation()
        guard controller.workspaceManager.isSeqEpochCurrent(seq, domains: .layoutCommit) else {
            throw CancellationError()
        }
    }
}

extension LayoutRefreshController {
    func fullRescanStructuralMatch(
        _ window: FullRescanEvaluatedWindow,
        trackedMode: TrackedWindowMode,
        context: FullRescanMutationContext
    ) -> AXEventHandler.StructuralReplacementMatch? {
        let controller = context.controller
        let enumerationSnapshot = context.enumerationSnapshot
        let token = window.identity.token
        let bundleId = window.identity.bundleId
        let evaluation = window.decision.evaluation
        return !window.identity.isTracked
            ? controller.axEventHandler.structuralReplacementMatch(
                token: token,
                candidate: .init(
                    bundleId: bundleId ?? evaluation.facts.ax
                        .bundleId,
                    mode: trackedMode,
                    facts: evaluation.facts
                ),
                capturedInventory: .init(
                    infoByWindowId: enumerationSnapshot
                        .windowServerInfoByWindowId,
                    authoritativeWindowIds: enumerationSnapshot
                        .exactWindowIds,
                    authoritativePIDs: enumerationSnapshot
                        .authoritativeTargetPIDs
                )
            )
            : nil
    }

    func rekeyFullRescanReplacement(
        _ window: FullRescanEvaluatedWindow,
        admitted: WindowAdmission,
        match structuralMatch: AXEventHandler.StructuralReplacementMatch?,
        context: FullRescanMutationContext,
        progress: inout FullRescanProgress
    ) -> Bool {
        let controller = context.controller
        let candidate = window.candidate
        let ax = window.candidate.axRef
        let winId = window.identity.token.windowId
        let token = window.identity.token
        let bundleId = window.identity.bundleId
        let appFullscreen = window.decision.appFullscreen
        let evaluation = window.decision.evaluation
        if !window.identity.isTracked,
           let windowId = UInt32(exactly: winId),
           let structuralMatch,
           controller.axEventHandler.rekeyStructuralManagedReplacement(
               match: structuralMatch,
               identity: .init(token: token, axRef: ax),
               windowId: windowId,
               candidate: .init(
                   bundleId: bundleId ?? evaluation.facts.ax
                       .bundleId,
                   mode: admitted.mode,
                   facts: evaluation.facts
               ),
               readOnlyAdmissionFrame: admitted.readOnlyFrame,
               admissionHints: evaluation.decision
                   .admissionHints,
               sizeConstraints: candidate.enumeratedWindow
                   .decisionEvidence.sizeConstraints
           )
        {
            if let minimized = candidate.minimizedAttribute {
                controller.axEventHandler.updateWindowMinimizedState(
                    minimized,
                    token: token,
                    requestRefresh: false
                )
            }
            restoreNativeFullscreenAfterStructuralReplacement(
                from: structuralMatch.token,
                to: token,
                appFullscreen: appFullscreen
            )
            progress.seenKeys.insert(token)
            progress.seenKeys.insert(structuralMatch.token)
            progress.affectedWorkspaceIds.insert(structuralMatch.workspaceId)
            return true
        }

        return false
    }

    func resolveFullRescanPlacement(
        _ window: FullRescanEvaluatedWindow,
        trackedMode: TrackedWindowMode,
        structuralMatch: AXEventHandler.StructuralReplacementMatch?,
        context: FullRescanMutationContext
    ) -> WorkspacePlacementResolution {
        context.controller.resolvedWorkspacePlacement(
            for: window.decision.evaluation,
            axRef: nil,
            existingEntry: window.identity.existingEntry,
            structuralReplacementWorkspaceId: structuralMatch?.workspaceId,
            placementMode: trackedMode,
            placementContext: WorkspacePlacementContext(
                origin: window.decision.placementOrigin,
                createPlacementContext: window.decision.createPlacementContext,
                fallbackWorkspaceId: context.focusedWorkspaceId,
                reevaluation: .automatic
            ),
            appKitFrame: window.candidate.capturedAppKitFrame
        )
    }
}

extension LayoutRefreshController {
    func retireFullRescanWindows(
        context: FullRescanMutationContext,
        hadNativeFullscreenLifecycleContextAtStart: Bool,
        permitsMissingRetirement: Bool,
        progress: inout FullRescanProgress
    ) {
        let controller = context.controller
        let enumerationSnapshot = context.enumerationSnapshot
        let scope = context.scope
        let focusedWorkspaceId = context.focusedWorkspaceId
        controller.axEventHandler.updateIdentityAliases(
            enumerationSnapshot.identityAliasesByWindowId
        )

        for token in progress.decisionBasedRemovals {
            guard let entry = controller.workspaceManager.entry(for: token) else { continue }
            controller.axEventHandler.retireManagedWindowAfterDecisionRejection(entry)
        }

        controller.workspaceManager.promoteLifetimeAuthorityForObservedTopLevelWindows(
            progress.observedTopLevelInventoryTokens
        )

        let shouldPreserveMissingWindows = hadNativeFullscreenLifecycleContextAtStart
            || controller.workspaceManager.hasNativeFullscreenLifecycleContext
        let trackedEntries = controller.workspaceManager.allEntries()
        let nativeFullscreenRetirementKeys = exactNativeFullscreenRetirementKeys(
            scope: scope,
            trackedEntries: trackedEntries
        )
        let retirement = FullRescanRetirementContext(
            shouldPreserveMissingWindows: shouldPreserveMissingWindows,
            nativeFullscreenRetirementKeys: nativeFullscreenRetirementKeys,
            permitsMissingRetirement: permitsMissingRetirement
        )
        preserveFullRescanWindows(
            trackedEntries, context: context,
            retirement: retirement, progress: &progress
        )
        let eligibleKeys = fullRescanRetirementEligibility(trackedEntries, context: context)
        let retiredMissingWindows = retireMissingFullRescanWindows(
            trackedEntries, context: context, retirement: retirement,
            eligibleKeys: eligibleKeys, progress: &progress
        )
        if !shouldPreserveMissingWindows,
           scope == .all || !progress.decisionBasedRemovals.isEmpty || retiredMissingWindows
        {
            controller.workspaceManager.garbageCollectUnusedWorkspaces(focusedWorkspaceId: focusedWorkspaceId)
        }
    }

    private func preserveFullRescanWindows(
        _ trackedEntries: [WindowState],
        context: FullRescanMutationContext,
        retirement: FullRescanRetirementContext,
        progress: inout FullRescanProgress
    ) {
        let controller = context.controller
        let enumerationSnapshot = context.enumerationSnapshot
        let shouldPreserveMissingWindows = retirement.shouldPreserveMissingWindows
        let nativeFullscreenRetirementKeys = retirement.nativeFullscreenRetirementKeys
        if shouldPreserveMissingWindows {
            for entry in trackedEntries where !nativeFullscreenRetirementKeys.contains(entry.token) {
                progress.seenKeys.insert(.init(pid: entry.pid, windowId: entry.windowId))
            }
        } else {
            for entry in trackedEntries
                where controller.workspaceManager.isAppHidden(pid: entry.pid)
                || (
                    controller.workspaceManager.layoutReason(for: entry.token) == .nativeFullscreen
                        && !nativeFullscreenRetirementKeys.contains(entry.token)
                )
            {
                progress.seenKeys.insert(.init(pid: entry.pid, windowId: entry.windowId))
            }

            for entry in trackedEntries
                where enumerationSnapshot.failedPIDs.contains(entry.pid)
            {
                progress.seenKeys.insert(.init(pid: entry.pid, windowId: entry.windowId))
            }
        }
    }

    private func fullRescanRetirementEligibility(
        _ trackedEntries: [WindowState],
        context: FullRescanMutationContext
    ) -> Set<WindowToken>? {
        let scope = context.scope
        let enumerationSnapshot = context.enumerationSnapshot
        let eligibleKeys: Set<WindowToken>? = switch scope {
        case .all:
            nil
        case let .targeted(appPIDs, _, nativeSpaceWindowIdsByPID, _):
            Set(
                trackedEntries.lazy
                    .filter {
                        enumerationSnapshot.authoritativeTargetPIDs.contains($0.pid)
                            && (
                                appPIDs.contains($0.pid)
                                    || nativeSpaceWindowIdsByPID[$0.pid]?.contains($0.windowId) == true
                            )
                    }
                    .map(\.token)
            )
        }
        return eligibleKeys
    }

    private func retireMissingFullRescanWindows(
        _ trackedEntries: [WindowState],
        context: FullRescanMutationContext,
        retirement: FullRescanRetirementContext,
        eligibleKeys: Set<WindowToken>?,
        progress: inout FullRescanProgress
    ) -> Bool {
        let controller = context.controller
        let scope = context.scope
        let enumerationSnapshot = context.enumerationSnapshot
        let nativeFullscreenRetirementKeys = retirement.nativeFullscreenRetirementKeys
        let permitsMissingRetirement = retirement.permitsMissingRetirement
        if let eligibleKeys {
            preserveHiddenWindowsDuringTargetedFullRescan(
                trackedEntries,
                eligibleKeys: eligibleKeys,
                windowServerInfoByWindowId: enumerationSnapshot.windowServerInfoByWindowId,
                seenKeys: &progress.seenKeys
            )
        }
        let missingCandidateKeys = eligibleKeys ?? Set(trackedEntries.map(\.token))
        let admissionProtectedMissingKeys = permitsMissingRetirement
            ? controller.axEventHandler.protectMissingEntriesDuringUnsettledAdmission(
                candidates: missingCandidateKeys.subtracting(progress.seenKeys),
                scope: scope
            )
            : []
        let missingDetectionEligibleKeys = missingCandidateKeys
            .subtracting(admissionProtectedMissingKeys)
        let missingCandidates = missingFullRescanCandidates(
            missingDetectionEligibleKeys, context: context, retirement: retirement, seenKeys: progress.seenKeys
        )
        let missingEntries = confirmedMissingEntriesDuringFullRescan(
            seenKeys: progress.seenKeys,
            eligibleKeys: missingDetectionEligibleKeys,
            nativeFullscreenRetirementKeys: nativeFullscreenRetirementKeys,
            permitsMissingRetirement: permitsMissingRetirement
        )
        for entry in missingEntries {
            controller.axEventHandler.retireManagedWindowFromAuthoritativeRescan(entry)
        }
        let unresolvedMissingCandidates = missingCandidates
            .subtracting(missingEntries.map(\.token))
        if permitsMissingRetirement, !unresolvedMissingCandidates.isEmpty {
            scheduleMissingConfirmation(scope: scope)
        }
        return !missingEntries.isEmpty
    }

    private func missingFullRescanCandidates(
        _ missingDetectionEligibleKeys: Set<WindowToken>,
        context: FullRescanMutationContext,
        retirement: FullRescanRetirementContext,
        seenKeys: Set<WindowToken>
    ) -> Set<WindowToken> {
        let controller = context.controller
        let nativeFullscreenRetirementKeys = retirement.nativeFullscreenRetirementKeys
        let permitsMissingRetirement = retirement.permitsMissingRetirement
        return if permitsMissingRetirement {
            Set(missingDetectionEligibleKeys.filter { token in
                guard !seenKeys.contains(token),
                      let entry = controller.workspaceManager.entry(for: token)
                else { return false }
                return (
                    entry.lifetimeAuthority == .axTopLevelInventory && entry.layoutReason != .nativeFullscreen
                        || nativeFullscreenRetirementKeys.contains(token)
                )
                    && !controller.workspaceManager.spaceTopology
                    .isWindowOnKnownInactiveSpace(entry.windowId)
            })
        } else {
            Set<WindowToken>()
        }
    }
}

extension LayoutRefreshController {
    func handleRefresh(
        _ refresh: ScheduledRefresh,
        whileActive activeRefresh: ScheduledRefresh
    ) {
        switch (activeRefresh.kind, refresh.kind) {
        case (.fullRescan, .fullRescan):
            mergePendingRefresh(refresh)
        case (.fullRescan, .visibilityRefresh):
            mergePendingRefresh(refresh)
        case (.fullRescan, .windowRemoval),
             (.fullRescan, .immediateRelayout),
             (.fullRescan, .relayout):
            mergePendingRefresh(refresh)
        case (.visibilityRefresh, .visibilityRefresh):
            mergePendingRefresh(refresh)
        case (.visibilityRefresh, .fullRescan),
             (.visibilityRefresh, .windowRemoval),
             (.visibilityRefresh, .immediateRelayout),
             (.visibilityRefresh, .relayout):
            mergePendingRefresh(refresh)
            layoutState.activeRefreshTask?.cancel()
        case (.windowRemoval, .fullRescan):
            mergePendingRefresh(refresh)
        case (.windowRemoval, _):
            mergePendingRefresh(refresh)
        case (.immediateRelayout, .fullRescan):
            mergePendingRefresh(refresh)
            layoutState.activeRefreshTask?.cancel()
        case (.immediateRelayout, .immediateRelayout):
            mergePendingRefresh(refresh)
        case (.immediateRelayout, .relayout):
            mergePendingRefresh(refresh)
        case (.immediateRelayout, .visibilityRefresh):
            mergePendingRefresh(refresh)
        case (.immediateRelayout, .windowRemoval):
            mergePendingRefresh(refresh)
            layoutState.activeRefreshTask?.cancel()
        case (.relayout, .fullRescan),
             (.relayout, .immediateRelayout),
             (.relayout, .windowRemoval):
            mergePendingRefresh(refresh)
            layoutState.activeRefreshTask?.cancel()
        case (.relayout, .relayout):
            mergePendingRefresh(refresh)
        case (.relayout, .visibilityRefresh):
            mergePendingRefresh(refresh)
        }
    }

    func mergeFullRescanFollowUp(
        into fullRescan: inout ScheduledRefresh,
        from absorbed: ScheduledRefresh,
        absorbedPrecedesExistingFollowUp: Bool = false
    ) {
        guard fullRescan.kind == .fullRescan else { return }
        fullRescan.followUpRefresh = absorbedPrecedesExistingFollowUp
            ? mergeFollowUpRefresh(absorbed.followUpRefresh, with: fullRescan.followUpRefresh)
            : mergeFollowUpRefresh(fullRescan.followUpRefresh, with: absorbed.followUpRefresh)
        guard let followUpRefresh = fullRescan.followUpRefresh else { return }
        fullRescan.suppressesWindowActivation =
            fullRescan.suppressesWindowActivation
                || followUpRefresh.suppressesWindowActivation
        absorbPostLayoutActionWorkspaceIds(into: &fullRescan)
    }

    func mergeRelayoutIntoFullRescan(
        _ relayout: ScheduledRefresh,
        fullRescan: inout ScheduledRefresh
    ) -> Bool {
        guard fullRescan.kind == .fullRescan,
              relayout.kind == .immediateRelayout || relayout.kind == .relayout
        else {
            return false
        }
        guard fullRescan.followUpRefresh != nil else {
            mergeFullRescanFollowUp(into: &fullRescan, from: relayout)
            return false
        }
        let routesMetadataToFollowUp = relayout.postLayoutActions.isEmpty
        if !routesMetadataToFollowUp {
            for token in relayout.workspaceMonitorRelocations.keys {
                fullRescan.followUpRefresh?
                    .workspaceMonitorRelocations
                    .removeValue(forKey: token)
            }
        }
        fullRescan.followUpRefresh = mergeFollowUpRefresh(
            fullRescan.followUpRefresh,
            with: FollowUpRefresh(
                kind: relayout.kind,
                reason: relayout.reason,
                affectedWorkspaceIds: relayout.affectedWorkspaceIds,
                additionalAffectedWorkspaceIds: relayout.additionalAffectedWorkspaceIds,
                workspaceMonitorRelocations: routesMetadataToFollowUp
                    ? relayout.workspaceMonitorRelocations
                    : [:],
                reconcilesWorkspaceMonitorState: routesMetadataToFollowUp
                    && relayout.reconcilesWorkspaceMonitorState,
                suppressesWindowActivation: relayout.suppressesWindowActivation
            )
        )
        fullRescan.followUpRefresh = mergeFollowUpRefresh(
            fullRescan.followUpRefresh,
            with: relayout.followUpRefresh
        )
        fullRescan.suppressesWindowActivation =
            fullRescan.suppressesWindowActivation
                || (fullRescan.followUpRefresh?.suppressesWindowActivation ?? false)
        absorbPostLayoutActionWorkspaceIds(into: &fullRescan)
        return routesMetadataToFollowUp
    }

    func absorbPostLayoutActionWorkspaceIds(
        into fullRescan: inout ScheduledRefresh
    ) {
        guard fullRescan.kind == .fullRescan else { return }
        let workspaceIds = Set(
            fullRescan.postLayoutActions.flatMap(\.workspaceSeqs.keys)
        )
        guard !workspaceIds.isEmpty else { return }
        absorbRelayoutWorkspaceIds(workspaceIds, into: &fullRescan)
    }

    func resolvedScheduledWorkspaceIds(
        _ refresh: ScheduledRefresh
    ) -> Set<WorkspaceDescriptor.ID> {
        resolvedWorkspaceIds(
            affectedWorkspaceIds: refresh.affectedWorkspaceIds,
            additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds
        )
    }

    func resolvedFollowUpWorkspaceIds(
        _ followUpRefresh: FollowUpRefresh
    ) -> Set<WorkspaceDescriptor.ID> {
        resolvedWorkspaceIds(
            affectedWorkspaceIds: followUpRefresh.affectedWorkspaceIds,
            additionalAffectedWorkspaceIds: followUpRefresh.additionalAffectedWorkspaceIds
        )
    }

    func resolvedWorkspaceIds(
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        additionalAffectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> Set<WorkspaceDescriptor.ID> {
        guard affectedWorkspaceIds.isEmpty else {
            return affectedWorkspaceIds.union(additionalAffectedWorkspaceIds)
        }
        return currentActiveWorkspaceIds().union(additionalAffectedWorkspaceIds)
    }

    func removeSupersededCancelledRelayoutMetadata(
        _ cancelledRelayout: ScheduledRefresh,
        newerFullRescan: ScheduledRefresh,
        from mergedFullRescan: inout ScheduledRefresh
    ) {
        guard cancelledRelayout.postLayoutActions.isEmpty,
              let newerFollowUp = newerFullRescan.followUpRefresh
        else {
            return
        }
        for token in cancelledRelayout.workspaceMonitorRelocations.keys
            where newerFollowUp.workspaceMonitorRelocations[token] != nil
        {
            if let primaryRelocation =
                newerFullRescan.workspaceMonitorRelocations[token]
            {
                mergedFullRescan.workspaceMonitorRelocations[token] =
                    primaryRelocation
            } else {
                mergedFullRescan.workspaceMonitorRelocations.removeValue(
                    forKey: token
                )
            }
        }
    }

    func scheduledRelayoutWorkspaceScope(
        _ refresh: ScheduledRefresh
    ) -> WorkspaceRefreshScope? {
        switch refresh.kind {
        case .immediateRelayout,
             .relayout:
            WorkspaceRefreshScope(
                affectedWorkspaceIds: refresh.affectedWorkspaceIds,
                additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds
            )
        case .fullRescan:
            refresh.subsumesRelayout
                ? WorkspaceRefreshScope(
                    affectedWorkspaceIds: refresh.affectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: refresh.additionalAffectedWorkspaceIds
                )
                : nil
        case .visibilityRefresh,
             .windowRemoval:
            nil
        }
    }

    func mergedRelayoutWorkspaceScope(
        _ existing: WorkspaceRefreshScope?,
        _ incoming: WorkspaceRefreshScope?
    ) -> WorkspaceRefreshScope? {
        switch (existing, incoming) {
        case (nil, nil):
            nil
        case let (scope?, nil),
             let (nil, scope?):
            scope
        case let (existing?, incoming?):
            mergedWorkspaceRefreshScope(existing, incoming)
        }
    }

    func absorbRelayoutWorkspaceIds(
        _ workspaceIds: Set<WorkspaceDescriptor.ID>,
        into fullRescan: inout ScheduledRefresh
    ) {
        guard fullRescan.kind == .fullRescan else { return }
        if fullRescan.subsumesRelayout {
            let mergedScope = mergedWorkspaceRefreshScope(
                WorkspaceRefreshScope(
                    affectedWorkspaceIds: fullRescan.affectedWorkspaceIds,
                    additionalAffectedWorkspaceIds: fullRescan.additionalAffectedWorkspaceIds
                ),
                WorkspaceRefreshScope(
                    affectedWorkspaceIds: workspaceIds,
                    additionalAffectedWorkspaceIds: []
                )
            )
            fullRescan.affectedWorkspaceIds = mergedScope.affectedWorkspaceIds
            fullRescan.additionalAffectedWorkspaceIds =
                mergedScope.additionalAffectedWorkspaceIds
        } else {
            fullRescan.affectedWorkspaceIds = workspaceIds
            fullRescan.additionalAffectedWorkspaceIds = []
            fullRescan.subsumesRelayout = true
        }
    }
}

extension LayoutRefreshController {
    func completeFullRescanTracking(
        _ window: FullRescanEvaluatedWindow,
        admission: FullRescanAdmission,
        admittedToken: WindowToken,
        context: FullRescanMutationContext,
        progress: inout FullRescanProgress
    ) -> Bool {
        let controller = context.controller
        let candidate = window.candidate
        let winId = window.identity.token.windowId
        let token = window.identity.token
        let shouldPreservePreFullscreenState = window.decision.shouldPreservePreFullscreenState
        let admissionHints = admission.assignment.admissionHints
        guard admittedToken == token else {
            progress.seenKeys.insert(admittedToken)
            if let admittedEntry = controller.workspaceManager.entry(for: admittedToken) {
                progress.affectedWorkspaceIds.insert(admittedEntry.workspaceId)
            }
            if let windowId = UInt32(exactly: winId) {
                controller.axEventHandler.finishAdmissionRetryAfterTracking(
                    windowId: windowId
                )
            }
            return false
        }
        controller.workspaceManager.setCachedConstraints(
            candidate.enumeratedWindow.decisionEvidence.sizeConstraints,
            for: admittedToken
        )
        let handler = controller.axEventHandler
        if window.identity.isTracked {
            _ = controller.workspaceManager.updateAdmissionHints(admissionHints, for: admittedToken)
        } else {
            if let niri = admission.initialPlacement?.niri {
                handler.consumeActivatingTabAnchor(for: admittedToken, placement: niri)
            }
            handler.discardCreatePlacementContext(for: winId)
        }
        if let windowId = UInt32(exactly: winId) {
            handler.finishAdmissionRetryAfterTracking(windowId: windowId)
        }

        handler.applyObservedWindowOrdering(
            candidate.windowServerInfo,
            token: admittedToken,
            appFullscreen: window.decision.appFullscreen,
            requestRefresh: false
        )

        if shouldPreservePreFullscreenState {
            progress.seenKeys.insert(admittedToken)
            return false
        }

        return true
    }

    func applyFullRescanGeometry(
        _ window: FullRescanEvaluatedWindow,
        trackedMode: TrackedWindowMode,
        admission: FullRescanAdmission,
        admittedToken: WindowToken,
        context: FullRescanMutationContext
    ) {
        let controller = context.controller
        guard controller.workspaceManager.withEntry(admittedToken, { $0.observedState.isNativeSuppressed }) != true
        else {
            return
        }
        let candidate = window.candidate
        let oldMode = admission.refreshedEntry?.mode
        let wsForWindow = admission.assignment.workspaceId
        if let oldMode, oldMode != trackedMode {
            _ = controller.transitionWindowMode(
                for: admittedToken,
                to: trackedMode,
                preferredMonitor: controller.workspaceManager.monitor(for: wsForWindow),
                applyFloatingFrame: false,
                observedFrame: candidate.capturedAppKitFrame,
                allowLiveFrameFallback: false
            )
        } else if trackedMode == .floating {
            controller.seedFloatingGeometryIfNeeded(
                for: admittedToken,
                preferredMonitor: controller.workspaceManager.monitor(for: wsForWindow),
                observedFrame: candidate.capturedAppKitFrame,
                allowLiveFrameFallback: false
            )
        }
    }
}
