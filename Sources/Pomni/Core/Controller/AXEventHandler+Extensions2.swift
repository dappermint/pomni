// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

@MainActor
extension AXEventHandler {
    static func nativeApplicationIsHidden(_ pid: pid_t) -> Bool {
        let application = AppAXContextRegistry.contexts[pid]?.nsApp
            ?? NSRunningApplication(processIdentifier: pid)
        return application?.isHidden == true
    }

    func handleAppDeactivated(pid: pid_t) {
        guard let controller else { return }
        let workspaceManager = controller.workspaceManager
        workspaceManager.clearExternalFocusIdentity(pid: pid)

        guard let focusedToken = workspaceManager.nativeManagedFocusToken,
              focusedToken.pid == pid,
              let entry = workspaceManager.entry(for: focusedToken),
              entry.mode == .floating
        else { return }
    }

    @discardableResult
    func handleAppHidden(pid: pid_t, source: WMEventSource = .ax) -> Bool {
        guard let controller = acceptAppVisibilityChange(hidden: true, pid: pid, source: source) else { return false }
        if controller.deferredNiriFocusWarp?.token.pid == pid {
            controller.deferredNiriFocusWarp = nil
        }
        let entries = controller.workspaceManager.entries(forPid: pid)
        let affectedWorkspaceIds = Set(entries.map(\.workspaceId))
        controller.mouseEventHandler.handleAppVisibilityChanged()
        for workspaceId in affectedWorkspaceIds {
            controller.layoutRefreshController.cancelActiveAnimations(for: workspaceId)
        }
        controller.layoutRefreshController.cancelFrameAnimations(forPID: pid)
        controller.axManager.setMacOSAppHidden(
            true,
            pid: pid,
            entries: entries.map { (pid: $0.pid, windowId: $0.windowId) }
        )
        controller.workspaceManager.setAppHidden(true, pid: pid, source: source)

        let handedOffFocus = handOffFocusAfterAppHide(pid: pid, controller: controller)

        if let activeRequest = controller.intentLedger.activeManagedRequest,
           activeRequest.token.pid == pid
        {
            _ = controller.intentLedger.cancelManagedRequest(requestId: activeRequest.requestId)
            _ = controller.workspaceManager.cancelManagedFocusRequest(
                matching: activeRequest.token,
                workspaceId: activeRequest.workspaceId,
                requestId: activeRequest.requestId
            )
            controller.intentLedger.discardPendingFocus(activeRequest.token)
        }
        if controller.workspaceManager.renderableFocusToken?.pid == pid {
            _ = controller.workspaceManager.clearNativeFocusOwner()
        }
        controller.windowActionHandler.refreshOverviewProjection(
            affectedWorkspaceIds: affectedWorkspaceIds
        )

        requestAppHideRefresh(
            pid: pid,
            source: source,
            managedWindowCount: entries.count,
            affectedWorkspaceIds: affectedWorkspaceIds,
            controller: controller
        )
        controller.surfaceReconciler.noteWorldChanged()
        return handedOffFocus
    }

    func reconcileHiddenAppBeforeActivation(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin
    ) -> Bool {
        guard origin == .external, source != .workspaceDidUnhideApplication,
              let controller,
              controller.intentLedger.activeManagedRequest == nil,
              let selected = controller.workspaceManager.selectedManagedToken,
              selected.pid != pid,
              !controller.workspaceManager.isAppHidden(selected),
              let entry = controller.workspaceManager.entry(for: selected),
              let monitorId = controller.workspaceManager.monitorId(for: entry.workspaceId),
              controller.workspaceManager.activeWorkspace(on: monitorId)?.id == entry.workspaceId,
              applicationIsHiddenProvider(selected.pid)
        else { return false }

        return handleAppHidden(pid: selected.pid, source: .service)
    }

    private func handOffFocusAfterAppHide(pid: pid_t, controller: WMController) -> Bool {
        guard controller.hasStartedServices,
              controller.focusPolicyEngine.evaluate(.managedFocusRecovery).allowsFocusChange,
              controller.workspaceManager.nativeFocusOwner != .ownedSurface,
              controller.workspaceManager.externalFocusIdentity?.windowId == nil,
              let selected = controller.workspaceManager.selectedManagedToken,
              selected.pid == pid,
              let entry = controller.workspaceManager.entry(for: selected),
              let monitorId = controller.workspaceManager.monitorId(for: entry.workspaceId),
              controller.workspaceManager.activeWorkspace(on: monitorId)?.id == entry.workspaceId,
              controller.intentLedger.activeManagedRequest.map({ $0.token.pid == pid }) ?? true
        else { return false }

        guard controller.workspaceManager.resolveWorkspaceFocusToken(in: entry.workspaceId) == nil else { return false }
        invalidateActivationObservations()
        _ = controller.resolveAndSetWorkspaceFocusToken(for: entry.workspaceId)
        let intent = controller.intentLedger.registerActivateApp(pid: getpid())
        controller.deadlineWheel.schedule(intentId: intent.id, after: IntentLedger.activationSettleDeadline)
        controller.workspaceNavigationHandler.clearManagedFocusAfterEmptyWorkspaceSwitch()
        return true
    }

    func suppressesActivationDuringAppHideHandoff(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin
    ) -> Bool {
        guard let controller else { return false }
        let ledger = controller.intentLedger
        let ownPid = getpid()
        guard let intent = ledger.lastIntent(where: { $0.kind == .activateApp(pid: ownPid) }),
              intent.phase == .pending || intent.phase == .confirmed
        else { return false }
        if intent.phase == .confirmed,
           controller.workspaceManager.externalFocusIdentity?.pid != getpid()
           || ledger.newestFocusIntentId().map({ $0 > intent.id }) == true
        {
            return false
        }
        if intent.phase == .pending {
            if pid == getpid() || frontmostApplicationPIDProvider() == getpid() {
                _ = ledger.confirm(id: intent.id, source: source)
                controller.deadlineWheel.cancel(intentId: intent.id)
            } else if source == .workspaceDidUnhideApplication
                || ledger.newestFocusIntentId().map({ $0 > intent.id }) == true
                || hasRecentMouseFocusIntent(forPID: pid)
            {
                _ = ledger.cancel(id: intent.id)
                controller.deadlineWheel.cancel(intentId: intent.id)
                return false
            } else {
                return origin == .external
            }
        }
        return origin == .external && pid != getpid()
            && controller.workspaceManager.selectedManagedToken == nil
            && ledger.activeManagedRequest == nil
            && frontmostApplicationPIDProvider() == getpid()
    }

    func handleNativeAppUnhide(pid: pid_t) {
        guard let controller else { return }
        let shouldFollowActivation = controller.workspaceManager.isAppHidden(pid: pid)
            && controller.intentLedger.openAppRevealFocusIntent(pid: pid) == nil
        handleAppUnhidden(pid: pid, source: .service)
        if shouldFollowActivation {
            handleAppActivation(pid: pid, source: .workspaceDidUnhideApplication)
        }
    }

    func handleAppUnhidden(pid: pid_t, source: WMEventSource = .ax) {
        guard let controller = acceptAppVisibilityChange(hidden: false, pid: pid, source: source) else { return }
        let entries = controller.workspaceManager.entries(forPid: pid)
        let affectedWorkspaceIds = Set(entries.map(\.workspaceId))
        let revealIntent = controller.intentLedger.openAppRevealFocusIntent(pid: pid)
        controller.workspaceManager.setAppHidden(false, pid: pid, source: source)
        controller.axManager.setMacOSAppHidden(
            false,
            pid: pid,
            entries: entries.map { (pid: $0.pid, windowId: $0.windowId) }
        )
        controller.windowActionHandler.refreshOverviewProjection(
            affectedWorkspaceIds: affectedWorkspaceIds
        )
        let completeReveal = appRevealCompletion(revealIntent, pid: pid, controller: controller)
        let activeAffectedWorkspaceIds = activeWorkspaceIds(
            in: affectedWorkspaceIds,
            controller: controller
        )
        controller.layoutRefreshController.requestVisibilityRefresh(
            reason: .appUnhidden,
            affectedWorkspaceIds: activeAffectedWorkspaceIds,
            postLayout: completeReveal,
            postLayoutInvalidated: completeReveal
        )
        if entries.contains(where: { $0.mode == .floating }) {
            requestTargetedFullRescan(for: [pid])
        }
        controller.surfaceReconciler.noteWorldChanged()
    }

    private func activeWorkspaceIds(
        in workspaceIds: Set<WorkspaceDescriptor.ID>,
        controller: WMController
    ) -> Set<WorkspaceDescriptor.ID> {
        Set(workspaceIds.filter { workspaceId in
            guard let monitorId = controller.workspaceManager.monitorId(for: workspaceId) else {
                return false
            }
            return controller.workspaceManager.activeWorkspace(on: monitorId)?.id == workspaceId
        })
    }

    private func acceptAppVisibilityChange(hidden: Bool, pid: pid_t, source: WMEventSource) -> WMController? {
        guard let controller else {
            return nil
        }
        guard controller.workspaceManager.isAppHidden(pid: pid) != hidden else {
            return nil
        }
        return controller
    }

    private func requestAppHideRefresh(
        pid: pid_t,
        source: WMEventSource,
        managedWindowCount: Int,
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        controller: WMController
    ) {
        let activeAffectedWorkspaceIds = activeWorkspaceIds(
            in: affectedWorkspaceIds,
            controller: controller
        )
        if !activeAffectedWorkspaceIds.isEmpty {
            controller.layoutRefreshController.requestVisibilityRefresh(
                reason: .appHidden,
                affectedWorkspaceIds: activeAffectedWorkspaceIds
            )
        } else {
        }
    }

    private func appRevealCompletion(
        _ revealIntent: (intent: Intent, payload: AppRevealFocusPayload)?,
        pid: pid_t,
        controller: WMController
    ) -> LayoutRefreshController.PostLayoutAction? {
        let revealReady = revealIntent.flatMap { revealIntent in
            controller.intentLedger.drainAppRevealFocus(
                intentId: revealIntent.intent.id,
                pid: pid,
                appVisibilityGeneration: controller.workspaceManager.appVisibilityGeneration(for: pid)
            )
        } == .ready
        if revealReady, let revealIntentId = revealIntent?.intent.id {
            return { [weak controller] in
                _ = controller?.windowActionHandler.completeAppRevealFocus(intentId: revealIntentId)
            }
        } else {
            return nil
        }
    }
}

extension AXEventHandler {
    func handleAppTerminated(pid: pid_t, frontmostPID: pid_t? = nil) {
        guard let controller else { return }
        let allEntries = controller.workspaceManager.allEntries()
        if !allEntries.contains(where: { $0.pid == pid }),
           let recovery = controller.intentLedger.openAppTerminationFocusRecovery()?.payload,
           recovery.departingToken.pid == pid,
           recovery.terminationHandled
        {
            return
        }
        let focusRecovery = controller.axEventHandler.beginAppTerminationFocusRecovery(
            pid: pid,
            fallbackPID: frontmostPID
        )
        controller.intentLedger.cancelAppRevealFocus(pid: pid)
        let wasHidden = controller.workspaceManager.isAppHidden(pid: pid)
        if !wasHidden {
            controller.workspaceManager.invalidateAppVisibility(for: pid, source: .service)
        }
        let dependentTargetPIDs = controller.axEventHandler.fullRescanTargetPIDsDepending(
            onTerminatedPID: pid,
            entries: allEntries
        )
        controller.axEventHandler.cleanupFocusStateForTerminatedApp(pid: pid)
        let removedEntries = allEntries.filter { $0.pid == pid }
        let affectedWorkspaces = controller.workspaceManager.removeWindowsForApp(pid: pid)
        if !removedEntries.isEmpty {
            controller.axEventHandler.noteManagedWindowSubscriptionIdentityChanged()
        }
        cleanupTerminatedAppWindows(
            pid: pid,
            removedEntries: removedEntries,
            wasHidden: wasHidden,
            controller: controller
        )
        validateFocusAfterAppTermination(
            affectedWorkspaces: affectedWorkspaces,
            focusRecovery: focusRecovery,
            controller: controller
        )
        invalidateTerminatedApplication(
            pid: pid,
            dependentTargetPIDs: dependentTargetPIDs,
            affectedWorkspaces: affectedWorkspaces,
            controller: controller
        )
    }

    private func invalidateTerminatedApplication(
        pid: pid_t,
        dependentTargetPIDs: Set<pid_t>,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID>,
        controller: WMController
    ) {
        controller.surfaceReconciler.noteRestackOccurred()
        controller.appInfoCache.evict(pid: pid)
        if !dependentTargetPIDs.isEmpty {
            controller.layoutRefreshController.requestFullRescan(
                reason: .staleFullRescan,
                scope: .targeted(appPIDs: dependentTargetPIDs, nativeSpaceIds: [])
            )
        }
        if !affectedWorkspaces.isEmpty {
            controller.layoutRefreshController.requestRelayout(
                reason: .appTerminated,
                affectedWorkspaceIds: affectedWorkspaces
            )
        }
    }

    private func cleanupTerminatedAppWindows(
        pid: pid_t,
        removedEntries: [WindowState],
        wasHidden: Bool,
        controller: WMController
    ) {
        controller.workspaceManager.persistedRestoreCatalogStore.noteProcessTerminated(pid: pid)
        if wasHidden {
            controller.axManager.setMacOSAppHidden(
                false,
                pid: pid,
                entries: removedEntries.map { (pid: $0.pid, windowId: $0.windowId) }
            )
            controller.workspaceManager.setAppHidden(false, pid: pid, source: .service)
        }
        for entry in removedEntries {
            controller.mouseEventHandler.discardNativeTitleBarDrag(for: entry.token)
            if let axRef = entry.axRef {
                controller.axManager.removeWindowState(pid: entry.pid, expectedWindow: axRef)
            }
        }
    }

    private func validateFocusAfterAppTermination(
        affectedWorkspaces: Set<WorkspaceDescriptor.ID>,
        focusRecovery: (workspaceId: WorkspaceDescriptor.ID, preferredToken: WindowToken)?,
        controller: WMController
    ) {
        var focusValidationWorkspaces = affectedWorkspaces
        if let focusRecovery {
            focusValidationWorkspaces.insert(focusRecovery.workspaceId)
        }
        for workspaceId in focusValidationWorkspaces {
            if let monitorId = controller.workspaceManager.monitorId(for: workspaceId),
               controller.workspaceManager.activeWorkspace(on: monitorId)?.id == workspaceId
            {
                controller.ensureFocusedTokenValid(
                    in: workspaceId,
                    preferredRecoveryToken: focusRecovery?.workspaceId == workspaceId
                        ? focusRecovery?.preferredToken
                        : nil
                )
            }
        }
    }

    func handleAppLaunched(pid: pid_t) {
        controller?.layoutRefreshController.requestFullRescan(
            reason: .appLaunched,
            scope: .targeted(appPIDs: [pid], nativeSpaceIds: [])
        )
    }

    func reconcileHiddenApplications() {
        guard let controller else { return }
        let hiddenPIDs = Set(
            NSWorkspace.shared.runningApplications.lazy
                .filter { !$0.isTerminated && $0.isHidden }
                .map(\.processIdentifier)
        )
        let previousPIDs = controller.workspaceManager.hiddenAppPIDs
        for pid in previousPIDs.subtracting(hiddenPIDs) {
            controller.axEventHandler.handleAppUnhidden(pid: pid, source: .service)
        }
        for pid in hiddenPIDs.subtracting(previousPIDs) {
            controller.axEventHandler.handleAppHidden(pid: pid, source: .service)
        }
    }
}

extension AXEventHandler {
    private struct LiveCreatePlacement {
        let origin: WorkspacePlacementOrigin
        let capturedContext: WindowCreatePlacementContext?
    }

    private struct ClassifiedCreateFacts {
        let identity: AXManagedWindowIdentity
        let axPid: pid_t?
        let bundleId: String?
        let windowInfo: WindowServerInfo?
        let evaluation: WMController.WindowDecisionEvaluation
    }

    func prepareCreateCandidate(
        windowId: UInt32,
        windowInfo: WindowServerInfo?,
        fallbackToken: WindowToken? = nil,
        fallbackAXRef: AXWindowRef? = nil,
        allowsTrackedIdentityReplacement: Bool = false,
        placementOrigin: WorkspacePlacementOrigin = .liveCreate,
        createPlacementContext: WindowCreatePlacementContext? = nil
    ) -> CreatePreparationOutcome {
        guard let controller else {
            return .ignored(token: fallbackToken, reason: .invalidIdentity)
        }
        let ownedWindow = controller.isOwnedWindow(windowNumber: Int(windowId))
        let windowInfoToken = windowInfo?.token(matching: windowId)
        let token = fallbackToken ?? windowInfoToken
        guard let token,
              token.windowId == Int(windowId)
        else {
            return windowInfo == nil
                ? .pending(token: fallbackToken, axRef: fallbackAXRef, reason: .windowInfoMissing)
                : .ignored(token: fallbackToken, reason: .invalidIdentity)
        }
        if ownedWindow {
            discardCreatePlacementContext(windowId: windowId)
            return .ignored(token: token, reason: .ownedWindow)
        }
        guard let axRef = fallbackAXRef?.windowId == Int(windowId)
            ? fallbackAXRef
            : resolveAXWindowRef(windowId: windowId, pid: token.pid)
        else {
            return .pending(token: token, axRef: nil, reason: .axWindowMissing)
        }
        if let existingEntry = controller.workspaceManager.entry(forWindowId: Int(windowId)) {
            return prepareExistingCreateIdentity(
                existingEntry: existingEntry, identity: .init(token: token, axRef: axRef),
                windowInfoToken: windowInfoToken, allowsTrackedIdentityReplacement: allowsTrackedIdentityReplacement
            )
        }
        return prepareUntrackedCreate(
            identity: .init(token: token, axRef: axRef), windowInfo: windowInfo,
            placement: .init(origin: placementOrigin, capturedContext: createPlacementContext), controller: controller
        )
    }

    private func prepareUntrackedCreate(
        identity: AXManagedWindowIdentity, windowInfo: WindowServerInfo?,
        placement: LiveCreatePlacement, controller: WMController
    ) -> CreatePreparationOutcome {
        let token = identity.token
        let axRef = identity.axRef
        let windowId = UInt32(token.windowId)
        let axPid = AXWindowService.processIdentifier(axRef)
        recordCreatePIDMismatch(axPid, token: token, windowId: windowId)
        if isAdmissionQuarantined(windowId: Int(windowId), axRef: axRef) {
            return .ignored(token: token, reason: .quarantined)
        }

        let bundleId = createBundleId(for: token.pid)
        let matchingWindowInfo = WMController.exactWindowServerInfo(windowInfo, for: token)
        let evaluation = controller.evaluateWindowDisposition(
            axRef: axRef,
            pid: token.pid,
            windowInfo: matchingWindowInfo,
            windowServerLookupAttempted: true
        )
        let facts = ClassifiedCreateFacts(
            identity: identity, axPid: axPid, bundleId: bundleId,
            windowInfo: matchingWindowInfo, evaluation: evaluation
        )
        traceCreateClassification(facts, controller: controller)

        guard let decidedMode = evaluation.decision.trackedMode else {
            if evaluation.decision.disposition == .undecided {
                return .pending(
                    token: token,
                    axRef: axRef,
                    reason: evaluation.decision.admissionPendingReason
                )
            }
            return .ignored(token: token, reason: evaluation.decision.admissionRejectionReason)
        }
        guard let admission = controller.resolveWindowAdmission(
            evaluation: evaluation,
            axRef: axRef,
            requestedMode: decidedMode
        ) else {
            return .pending(token: token, axRef: axRef, reason: .degenerateGeometry)
        }
        return prepareClassifiedCreate(
            facts, admission: admission,
            placement: placement, controller: controller
        )
    }

    func preparedCreateCandidate(
        from outcome: CreatePreparationOutcome,
        windowId: UInt32,
        trigger: AdmissionRetryTrigger
    ) -> PreparedCreate? {
        switch outcome {
        case let .prepared(candidate):
            return candidate
        case .alreadyTracked:
            noteManagedWindowSubscriptionIdentityChanged()
            discardCreatePlacementContext(windowId: windowId)
            finishAdmissionRetryAfterTracking(windowId: windowId)
        case .identityRebindPending:
            break
        case let .pending(token, axRef, reason):
            _ = scheduleAdmissionRetry(
                windowId: windowId,
                expectedToken: token,
                axRef: axRef,
                reason: reason,
                trigger: trigger
            )
        case let .ignored(token, reason):
            rejectPreparedCreate(windowId: windowId, token: token, reason: reason)
        }
        return nil
    }

    private func prepareExistingCreateIdentity(
        existingEntry: WindowState, identity: AXManagedWindowIdentity,
        windowInfoToken: WindowToken?, allowsTrackedIdentityReplacement: Bool
    ) -> CreatePreparationOutcome {
        let token = identity.token
        let axRef = identity.axRef
        let windowId = UInt32(token.windowId)
        guard let existingAXRef = existingEntry.axRef else {
            return .ignored(token: token, reason: .invalidIdentity)
        }
        if CFEqual(existingAXRef.element, axRef.element), existingEntry.token == token {
            return .alreadyTracked(existingEntry.token)
        }
        guard allowsTrackedIdentityReplacement,
              windowInfoToken == token
        else {
            return .ignored(token: token, reason: .invalidIdentity)
        }
        let rebindResult = rekeyManagedWindowIdentity(
            from: existingEntry.token,
            to: token,
            windowId: windowId,
            axRef: axRef
        )
        switch rebindResult {
        case let .committed(rekeyedEntry):
            return .alreadyTracked(rekeyedEntry.token)
        case .pending:
            return .identityRebindPending
        case .rejected:
            return .ignored(token: token, reason: .invalidIdentity)
        }
    }

    private func recordCreatePIDMismatch(_ axPid: pid_t?, token: WindowToken, windowId: UInt32) {
        if let axPid, axPid != token.pid {
        }
    }

    private func traceCreateClassification(_ facts: ClassifiedCreateFacts, controller: WMController) {
        _ = (facts, controller)
    }

    private func prepareClassifiedCreate(
        _ facts: ClassifiedCreateFacts, admission: WindowAdmission,
        placement: LiveCreatePlacement, controller: WMController
    ) -> CreatePreparationOutcome {
        let token = facts.identity.token
        let axRef = facts.identity.axRef
        let windowId = UInt32(token.windowId)
        let bundleId = facts.bundleId
        let evaluation = facts.evaluation
        let trackedMode = admission.mode
        let resolvedBundleId = bundleId ?? evaluation.facts.ax.bundleId
        let replacementMatch = structuralReplacementMatch(
            token: token,
            candidate: .init(bundleId: resolvedBundleId, mode: trackedMode, facts: evaluation.facts)
        )
        let resolvedPlacement = resolveClassifiedCreatePlacement(
            facts, admission: admission, placement: placement, replacementMatch: replacementMatch,
            controller: controller
        )
        let isMinimized = createMinimizedState(axRef)
        let initialPlacementContext = initialPlacementContext(
            placement, resolution: resolvedPlacement,
            ordinaryTiled: replacementMatch == nil
                && !evaluation.appFullscreen && isMinimized != true && evaluation.facts.windowServer?
                .isOrderedIn != false
        )

        let prepared = PreparedCreate(
            windowId: windowId, token: token, axRef: axRef,
            ruleEffects: evaluation.decision.ruleEffects,
            admissionHints: evaluation.decision.admissionHints,
            appFullscreen: evaluation.appFullscreen,
            isMinimized: isMinimized,
            replacementMetadata: makeManagedReplacementMetadata(
                bundleId: resolvedBundleId, workspaceId: resolvedPlacement.workspaceId,
                mode: trackedMode, facts: evaluation.facts, readOnlyAdmissionFrame: admission.readOnlyFrame
            ),
            structuralReplacementMatch: replacementMatch,
            observedFrame: admission.geometry?.frame,
            initialPlacementContext: initialPlacementContext
        )
        retainPreparedWindowSubscription(windowId)
        return .prepared(prepared)
    }

    private func initialPlacementContext(
        _ placement: borrowing LiveCreatePlacement, resolution: borrowing WorkspacePlacementResolution,
        ordinaryTiled: Bool
    ) -> InitialPlacementContext? {
        guard ordinaryTiled, placement.origin == .liveCreate, placement.capturedContext != nil else { return nil }
        return InitialPlacementContext(resolution.rung, captured: placement.capturedContext!)
    }

    private func createBundleId(for pid: pid_t) -> String? {
        let app = NSRunningApplication(processIdentifier: pid)
        let bundleId = resolveBundleId(pid) ?? app?.bundleIdentifier
        return bundleId
    }

    private func createMinimizedState(_ axRef: AXWindowRef) -> Bool? {
        let isMinimized = AXWindowService.isMinimized(axRef)
        return isMinimized
    }

    private func resolveClassifiedCreatePlacement(
        _ facts: ClassifiedCreateFacts, admission: WindowAdmission,
        placement: LiveCreatePlacement, replacementMatch: StructuralReplacementMatch?, controller: WMController
    ) -> WorkspacePlacementResolution {
        let token = facts.identity.token
        let axRef = facts.identity.axRef
        let evaluation = facts.evaluation
        let trackedMode = admission.mode
        let inheritTrackedParentWorkspace = controller.shouldInheritTrackedParentWorkspace(for: evaluation)
        let placementFrame = WindowAdmissionGeometryEvidence.usableAppKitFrame(
            fromWindowServer: evaluation.facts.windowServer?.frame ?? facts.windowInfo?.frame
        )
        let resolvedPlacement = controller.resolveWorkspaceForNewWindow(
            workspaceName: evaluation.decision.workspaceName,
            assignToWorkspaceForAllWindows: evaluation.decision.assignToWorkspaceForAllWindows,
            axRef: axRef,
            pid: token.pid,
            parentWindowId: evaluation.facts.windowServer?.parentId,
            inheritTrackedParentWorkspace: inheritTrackedParentWorkspace,
            structuralReplacementWorkspaceId: replacementMatch?.workspaceId,
            placementMode: trackedMode,
            allowsFloatingSpawnPlacement: controller.allowsFloatingSpawnPlacement(
                for: evaluation,
                mode: trackedMode
            ),
            placementOrigin: placement.origin,
            createPlacementContext: placement.capturedContext,
            appKitFrame: placementFrame,
            fallbackWorkspaceId: controller.activeWorkspace()?.id
        )
        recordCreatePlacementTrace(
            token: token,
            placement: resolvedPlacement,
            createPlacementContext: placement.capturedContext,
            appKitFrame: placementFrame,
            controller: controller
        )

        return resolvedPlacement
    }

    private func rejectPreparedCreate(
        windowId: UInt32, token: WindowToken?, reason: WindowAdmissionRejectionReason
    ) {
        cancelCreatedWindowRetry(windowId: windowId)
        discardCreatePlacementContext(windowId: windowId)
        rejectDeferredReplacement(windowId: windowId)
    }
}

@MainActor
extension AXEventHandler {
    func updateFloatingWindowGeometryAndMonitorMembership(
        entry: borrowing WindowState,
        frame: CGRect,
        sampledDisplay: ScreenCoordinateSpace.DisplayGeometry? = nil
    ) {
        guard let controller else { return }
        let token = entry.token
        guard controller.workspaceManager.hiddenState(for: token) == nil else {
            return
        }

        let center = frame.center
        guard WMController.isMeaningfulAdmissionFrame(frame),
              frame.origin.x.isFinite,
              frame.origin.y.isFinite,
              frame.width.isFinite,
              frame.height.isFinite,
              center.x.isFinite,
              center.y.isFinite,
              let targetMonitor = center.monitorApproximation(
                  in: controller.workspaceManager.monitors
              )
        else {
            return
        }

        if let sampledDisplay {
            let committedFrame = sampledDisplay.id == targetMonitor.id
                ? targetMonitor.frame
                : controller.workspaceManager.monitor(byId: sampledDisplay.id)?.frame
            guard committedFrame == sampledDisplay.frame else { return }
        }

        controller.workspaceManager.updateFloatingGeometry(
            frame: frame,
            for: token,
            referenceMonitor: targetMonitor
        )
        guard controller.workspaceManager.monitorId(for: entry.workspaceId) != targetMonitor.id,
              let targetWorkspace = controller.workspaceManager.activeWorkspaceOrFirst(
                  on: targetMonitor.id
              ),
              let handle = controller.workspaceManager.handle(for: token),
              targetWorkspace.id != entry.workspaceId
        else {
            return
        }

        controller.workspaceNavigationHandler.rebindFloatingWindow(
            handle: handle,
            toWorkspaceId: targetWorkspace.id,
            onMonitor: targetMonitor
        )
    }
}

@MainActor
extension AXEventHandler {
    func resolveFocusedModalParent() {
        guard let controller, case let .external(identity) = controller.workspaceManager.nativeFocusOwner,
              identity.parentToken == nil, let token = identity.exactToken,
              token == controller.workspaceManager.systemModalFocusToken,
              let windowId = UInt32(exactly: token.windowId),
              let parent = verifiedSelectedManagedParentToken(for: token, childWindowInfo: resolveWindowInfo(windowId))
        else { return }
        controller.workspaceManager.recordExternalFocus(
            pid: token.pid, windowId: token.windowId, modalParentToken: parent, preservePendingManagedFocus: true
        )
    }

    func verifiedSelectedManagedParentToken(
        for childToken: WindowToken,
        childWindowInfo: WindowServerInfo?
    ) -> WindowToken? {
        guard let controller,
              let childWindowInfo = WMController.exactWindowServerInfo(
                  childWindowInfo,
                  for: childToken
              ),
              childWindowInfo.parentId != 0,
              childWindowInfo.parentId != childWindowInfo.id,
              let selectedToken = controller.workspaceManager.selectedManagedToken,
              controller.workspaceManager.entry(for: selectedToken) != nil,
              let parentWindowInfo = resolveWindowInfo(childWindowInfo.parentId),
              parentWindowInfo.id == childWindowInfo.parentId
        else {
            return nil
        }
        let parentToken = WindowToken(
            pid: pid_t(parentWindowInfo.pid),
            windowId: Int(parentWindowInfo.id)
        )
        return parentToken == selectedToken ? parentToken : nil
    }

    func clearManagedFocusState(
        matching token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID?,
        preservesExternalFocusIdentity: Bool = false
    ) {
        guard let controller else { return }

        controller.intentLedger.discardPendingFocus(token)
        let canceledRequest = controller.intentLedger.cancelManagedRequest(
            matching: token,
            workspaceId: workspaceId
        )
        if let canceledRequest {
            _ = controller.workspaceManager.cancelManagedFocusRequest(
                matching: token,
                workspaceId: workspaceId,
                requestId: canceledRequest.requestId
            )
        } else {
            _ = controller.workspaceManager.cancelCurrentManagedFocusRequest(
                matching: token,
                workspaceId: workspaceId
            )
        }
        if !preservesExternalFocusIdentity {
            controller.workspaceManager.clearExternalFocusIdentity(matching: token)
        }
    }
}

struct FocusLossRescans {
    struct Held {
        var appPIDs: Set<pid_t>
        let deadline: Task<Void, Never>
    }

    var previouslyFocusedToken: WindowToken?
    var heldByWindowId: [Int: Held] = [:]
    var sleeper: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

extension AXEventHandler {
    static var focusLossRescanDeadline: Duration {
        stabilizationRetryDelay * (createdWindowRetryLimit + 1)
    }

    var previouslyFocusedManagedToken: WindowToken? {
        get { focusLossRescans.previouslyFocusedToken }
        set { focusLossRescans.previouslyFocusedToken = newValue }
    }

    func untrackedFocusWindowId(_ facts: ActivationFacts) -> Int? {
        guard let windowId = facts.focusedWindow?.axRef.windowId,
              controller?.workspaceManager.entry(forWindowId: windowId) == nil
        else { return nil }
        return windowId
    }

    func rescanAppThatLostFocus(newFocusWindowId: Int? = nil) {
        guard let controller else { return }
        let focusedToken = controller.workspaceManager.nativeManagedFocusToken
        guard focusedToken != nil || controller.workspaceManager.externalFocusToken != nil else { return }
        defer { previouslyFocusedManagedToken = focusedToken }
        guard let previousToken = previouslyFocusedManagedToken,
              previousToken != focusedToken,
              controller.workspaceManager.entry(for: previousToken) != nil
        else { return }
        if let newFocusWindowId, awaitsFirstFrame(windowId: newFocusWindowId, controller: controller) {
            holdFocusLossRescan(of: previousToken.pid, until: newFocusWindowId)
        } else {
            requestTargetedFullRescan(for: [previousToken.pid])
        }
    }

    func releaseFocusLossRescan(windowId: Int) {
        guard let held = focusLossRescans.heldByWindowId.removeValue(forKey: windowId) else { return }
        held.deadline.cancel()
        requestTargetedFullRescan(for: held.appPIDs)
    }

    func cancelFocusLossRescans() {
        for held in focusLossRescans.heldByWindowId.values { held.deadline.cancel() }
        focusLossRescans.heldByWindowId.removeAll()
    }

    private func awaitsFirstFrame(windowId: Int, controller: WMController) -> Bool {
        if let entry = controller.workspaceManager.entry(forWindowId: windowId) { return entry.mode == .tiling }
        guard let id = UInt32(exactly: windowId), let retry = admissionRetryStateByWindowId[id] else { return false }
        return !retry.exhausted
    }

    private func holdFocusLossRescan(of pid: pid_t, until windowId: Int) {
        if focusLossRescans.heldByWindowId[windowId] != nil {
            focusLossRescans.heldByWindowId[windowId]?.appPIDs.insert(pid)
            return
        }
        let sleeper = focusLossRescans.sleeper
        let deadline = Task { @MainActor [weak self] in
            do { try await sleeper(Self.focusLossRescanDeadline) } catch { return }
            self?.releaseFocusLossRescan(windowId: windowId)
        }
        focusLossRescans.heldByWindowId[windowId] = .init(appPIDs: [pid], deadline: deadline)
    }
}

extension AXEventHandler {
    func probeFocusedWindowAfterFronting(
        expectedToken: WindowToken,
        workspaceId _: WorkspaceDescriptor.ID
    ) {
        let requestId = controller?.intentLedger.activeManagedRequest(for: expectedToken)?.requestId
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let requestId,
               self.controller?.intentLedger.activeManagedRequest(requestId: requestId) == nil
            {
                return
            }
            ({
                _ = self.handleAppActivation(
                    pid: expectedToken.pid,
                    source: .focusedWindowChanged,
                    origin: .probe
                )
            })()
        }
    }

    func acceptsActivationObservation(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin
    ) -> Bool {
        guard acceptsActivationSource(pid: pid, source: source) else { return false }
        guard !suppressesActivationDuringAppHideHandoff(pid: pid, source: source, origin: origin) else {
            return false
        }
        if origin == .external, source != .focusedWindowChanged {
            latestNativeActivationPID = pid
        }
        return !suppressBackgroundFocusObservationIfNeeded(
            pid: pid,
            source: source,
            origin: origin
        ) && !reconcileHiddenAppBeforeActivation(pid: pid, source: source, origin: origin)
    }

    func acceptsActivationFacts(_ facts: ActivationFacts, observedToken: WindowToken?) -> Bool {
        guard acceptsActivationSource(pid: facts.pid, source: facts.source) else { return false }
        guard !suppressesActivationDuringAppHideHandoff(
            pid: facts.pid, source: facts.source, origin: facts.origin
        ), !reconcileHiddenAppBeforeActivation(
            pid: facts.pid, source: facts.source, origin: facts.origin
        ) else { return false }
        return !suppressBackgroundFocusObservationIfNeeded(
            pid: facts.pid,
            source: facts.source,
            origin: facts.origin,
            observedToken: observedToken,
            isSystemModalSurface: facts.focusedWindow?.isSystemModalSurface == true
        )
    }

    private func acceptsActivationSource(pid: pid_t, source: ActivationEventSource) -> Bool {
        guard pid > 0 else { return false }
        return source != .workspaceDidUnhideApplication || frontmostApplicationPIDProvider() == pid
    }

    private func suppressBackgroundFocusObservationIfNeeded(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        observedToken: WindowToken? = nil,
        isSystemModalSurface: Bool = false
    ) -> Bool {
        guard source == .focusedWindowChanged, origin == .external else { return false }
        let hasFocusAuthority = hasFocusAuthority(
            pid: pid,
            observedToken: observedToken,
            isSystemModalSurface: isSystemModalSurface
        )
        guard !hasFocusAuthority,
              let nativePID = latestNativeActivationPID,
              let frontmostPID = frontmostApplicationPIDProvider(),
              pidsRepresentSameManagedApplication(nativePID, frontmostPID),
              !focusObservation(
                  pid: pid,
                  observedToken: observedToken,
                  representsPID: frontmostPID
              )
        else {
            return false
        }
        return true
    }

    private func focusObservation(
        pid: pid_t,
        observedToken: WindowToken?,
        representsPID expectedPID: pid_t
    ) -> Bool {
        if pid == expectedPID {
            return true
        }
        if let observedToken,
           managedWindowTokenUsingCachedIdentity(observedToken, matchesObservedPid: pid),
           managedWindowTokenUsingCachedIdentity(observedToken, matchesObservedPid: expectedPID)
        {
            return true
        }
        return pidsRepresentSameManagedApplication(pid, expectedPID)
    }

    private func pidsRepresentSameManagedApplication(_ lhs: pid_t, _ rhs: pid_t) -> Bool {
        if lhs == rhs {
            return true
        }
        if let request = controller?.intentLedger.activeManagedRequest,
           managedWindowTokenUsingCachedIdentity(request.token, matchesObservedPid: lhs),
           managedWindowTokenUsingCachedIdentity(request.token, matchesObservedPid: rhs)
        {
            return true
        }
        if let focusedToken = controller?.workspaceManager.selectedManagedToken,
           managedWindowTokenUsingCachedIdentity(focusedToken, matchesObservedPid: lhs),
           managedWindowTokenUsingCachedIdentity(focusedToken, matchesObservedPid: rhs)
        {
            return true
        }
        return false
    }

    private func hasFocusAuthority(
        pid: pid_t,
        observedToken: WindowToken?,
        isSystemModalSurface: Bool
    ) -> Bool {
        if let observedToken {
            if controller?.intentLedger.activeManagedRequest?.token == observedToken
                || hasRecentMouseFocusIntent(for: observedToken)
            {
                return true
            }
            guard isSystemModalSurface else { return false }
        }
        if let request = controller?.intentLedger.activeManagedRequest,
           managedWindowTokenUsingCachedIdentity(request.token, matchesObservedPid: pid)
        {
            return true
        }
        return hasRecentMouseFocusIntent(forPID: pid)
    }

    func managedWindowTokenUsingCachedIdentity(
        _ token: WindowToken,
        matchesObservedPid pid: pid_t
    ) -> Bool {
        if token.pid == pid {
            return true
        }
        guard let entry = controller?.workspaceManager.entry(for: token) else { return false }
        if let axRef = entry.axRef, AXWindowService.processIdentifier(axRef) == pid {
            return true
        }
        return identityAliasesByWindowId[token.windowId]?.contains(pid: pid) == true
    }
}

extension AXEventHandler {
    func noteUnmanagedPointerClick() {
        recentUnmanagedPointerClickExpiresAt = Date().addingTimeInterval(Self.mouseFocusIntentDuration)
    }

    func suppressesMouseWarp(for token: WindowToken) -> Bool {
        if let expiresAt = recentUnmanagedPointerClickExpiresAt {
            if expiresAt > Date() {
                return true
            }
            recentUnmanagedPointerClickExpiresAt = nil
        }
        return hasRecentMouseFocusIntent(for: token)
    }
}
