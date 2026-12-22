// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

private struct ResolvedFocusedActivation {
    let facts: ActivationFacts
    let focusedWindow: FocusedWindowFact
    let token: WindowToken
}

extension AXEventHandler {
    func handleActivationFactsResolved(_ facts: ActivationFacts) {
        if let execution = facts.focusedAdmissionRetryExecution,
           !ownsFocusedAdmissionRetryExecution(execution, matching: facts)
        {
            return
        }
        defer {
            if let execution = facts.focusedAdmissionRetryExecution {
                finishFocusedAdmissionRetryExecution(execution)
            }
        }
        let newFocusWindowId = untrackedFocusWindowId(facts)
        defer { rescanAppThatLostFocus(newFocusWindowId: newFocusWindowId) }
        applyResolvedActivationFacts(facts)
    }

    private func applyResolvedActivationFacts(_ facts: ActivationFacts) {
        guard let controller, controller.hasStartedServices else { return }
        guard isCurrentActivationFacts(facts, controller: controller) else { return }

        let pid = facts.pid
        defer {
            if activatingTabAnchor?.activatingPID == pid,
               facts.focusedWindow != nil || controller.workspaceManager.nativeFocusOwner != .external(
                   pid: pid,
                   windowId: nil
               )
            {
                activatingTabAnchor = nil
            }
        }
        let axRef = facts.focusedWindow?.axRef
        let observedToken = axRef.map { canonicalObservedWindowToken(pid: pid, axRef: $0) }
        guard acceptsActivationFacts(facts, observedToken: observedToken) else { return }
        let activeRequest = controller.intentLedger.activeManagedRequest
        let requestDisposition = activationRequestDisposition(
            for: pid,
            token: observedToken,
            activeRequest: activeRequest
        )

        if let activeRequest,
           case let .awaitingSameAppActivation(sourceToken, _) = activeRequest.phase,
           facts.pid == activeRequest.token.pid,
           observedToken == nil || observedToken == sourceToken
        {
            return
        }

        guard let axRef, let focusedWindow = facts.focusedWindow else {
            handleAbsentActivationWindow(facts, requestDisposition: requestDisposition, controller: controller)
            return
        }
        let token = canonicalObservedWindowToken(pid: pid, axRef: axRef)
        let observation = ResolvedFocusedActivation(facts: facts, focusedWindow: focusedWindow, token: token)
        guard acceptsResolvedFocusedActivation(observation, controller: controller) else { return }
        controller.workspaceManager.setSystemModalFocus(focusedWindow.isSystemModalSurface ? token : nil)

        if let entry = controller.workspaceManager.entry(for: token) {
            handleTrackedActivationFacts(
                entry,
                observation: observation,
                requestDisposition: requestDisposition,
                controller: controller
            )
            return
        }

        handleUnmanagedActivationFacts(observation, requestDisposition: requestDisposition, controller: controller)
    }

    private func handleAbsentActivationWindow(
        _ facts: ActivationFacts,
        requestDisposition: ActivationRequestDisposition,
        controller: WMController
    ) {
        controller.workspaceManager.setSystemModalFocus(nil)
        handleMissingFocusedWindow(
            pid: facts.pid,
            source: facts.source,
            origin: facts.origin,
            requestDisposition: requestDisposition
        )
    }

    private func handleTrackedActivationFacts(
        _ entry: WindowState,
        observation: ResolvedFocusedActivation,
        requestDisposition: ActivationRequestDisposition,
        controller: WMController
    ) {
        let facts = observation.facts
        guard !entry.observedState.isMinimized else { return }
        if entry.observedState.isNativeWithdrawn {
            if let windowId = UInt32(exactly: entry.windowId) {
                enqueueLifecycleQuery(windowId: windowId, kind: .activation(facts))
            }
            return
        }
        let source = facts.source
        let origin = facts.origin
        let appFullscreen = observation.focusedWindow.isFullscreen
        if source == .focusedWindowChanged, origin == .external, !appFullscreen,
           controller.deferredNativeFullscreenFocus != nil,
           !observation.focusedWindow.isSystemModalSurface,
           !hasRecentMouseFocusIntent(for: entry.token),
           controller.deferFullscreenDepartureEcho(entry.token)
        {
            return
        }
        guard let entry = restoredEntryForActivation(entry, observation: observation, controller: controller)
        else { return }
        let wsId = entry.workspaceId

        let targetMonitor = controller.workspaceManager.monitor(for: wsId)
        let isWorkspaceActive = targetMonitor.map { monitor in
            controller.workspaceManager.activeWorkspace(on: monitor.id)?.id == wsId
        } ?? false

        if suppressTrackedActivation(entry, observation: observation, requestDisposition: requestDisposition) { return }

        guard acceptsTrackedActivationRequest(
            observation,
            requestDisposition: requestDisposition,
            isWorkspaceActive: isWorkspaceActive
        ) else { return }

        endWindowCloseFocusRecovery(matching: wsId, reason: "accepted_managed_activation")
        handleManagedAppActivation(
            entry: entry,
            isWorkspaceActive: isWorkspaceActive,
            appFullscreen: appFullscreen,
            source: source,
            confirmRequest: true,
            origin: origin,
            callbackGeneration: facts.callbackGeneration,
            observationGeneration: facts.observationGeneration
        )
    }

    private func handleUnmanagedActivationFacts(
        _ observation: ResolvedFocusedActivation,
        requestDisposition: ActivationRequestDisposition,
        controller: WMController
    ) {
        let facts = observation.facts
        let token = observation.token
        let pid = facts.pid
        let axRef = observation.focusedWindow.axRef
        let focusedWindow = observation.focusedWindow
        let appFullscreen = focusedWindow.isFullscreen
        let admissionAttempt = admitFocusedWindowBeforeExternalFocusFallback(
            identity: .init(token: token, axRef: axRef),
            facts: facts,
            requestDisposition: requestDisposition,
            appFullscreen: appFullscreen,
            verifiesSelectedParent: !focusedWindow.isSystemModalSurface
        )
        if admissionAttempt == .handled {
            return
        }

        if deferExternalFocusForCloseRecovery(observation, requestDisposition: requestDisposition) { return }

        guard acceptsExternalActivationFallback(observation, requestDisposition: requestDisposition) else { return }

        if case let .admissionPending(reason, verifiedManagedParentToken) = admissionAttempt {
            handlePendingFocusedActivation(
                observation,
                reason: reason,
                verifiedManagedParentToken: verifiedManagedParentToken,
                controller: controller
            )
            return
        }

        let parent = admissionAttempt.verifiedManagedParentToken
        let modal = focusedWindow.isSystemModalSurface
        _ = controller.workspaceManager.recordExternalFocus(
            pid: pid,
            windowId: token.windowId,
            verifiedManagedParentToken: modal ? nil : parent,
            modalParentToken: modal ? parent : nil
        )
        controller.surfaceReconciler.noteRestackOccurred()
    }

    private func acceptsResolvedFocusedActivation(
        _ observation: ResolvedFocusedActivation,
        controller: WMController
    ) -> Bool {
        let facts = observation.facts
        let source = facts.source
        let origin = facts.origin
        let token = observation.token
        let pid = facts.pid
        let focusedWindow = observation.focusedWindow
        if source.isAuthoritative,
           origin == .retry,
           focusedWindow.isSystemModalSurface,
           frontmostApplicationPIDProvider() != pid
        {
            return false
        }
        if let causality = facts.sameAppFocusCausality,
           controller.workspaceManager.entry(for: token) != nil,
           !hasRecentMouseFocusIntent(for: token),
           !preservesSameAppFocusCausality(causality)
        {
            return false
        }
        return true
    }

    private func restoredEntryForActivation(
        _ entry: WindowState,
        observation: ResolvedFocusedActivation,
        controller: WMController
    ) -> WindowState? {
        let token = observation.token
        let appFullscreen = observation.focusedWindow.isFullscreen
        discardCreatePlacementContext(for: token.windowId)
        if appFullscreen {
            suspendManagedWindowForNativeFullscreen(entry)
            return nil
        }
        _ = restoreManagedWindowFromNativeFullscreen(entry)
        return controller.workspaceManager.entry(for: token) ?? entry
    }

    private func suppressTrackedActivation(
        _ entry: WindowState,
        observation: ResolvedFocusedActivation,
        requestDisposition: ActivationRequestDisposition
    ) -> Bool {
        let facts = observation.facts
        let source = facts.source
        let origin = facts.origin
        if shouldSuppressObservedManagedActivation(
            entry: entry,
            requestDisposition: requestDisposition,
            source: source,
            origin: origin,
            observationGeneration: facts.observationGeneration
        ) {
            if case let .conflictsWithPendingRequest(request) = requestDisposition {
                continueManagedFocusRequest(
                    request,
                    source: source,
                    origin: origin,
                    reason: .pendingFocusMismatch
                )
            }
            return true
        }

        return false
    }

    private func acceptsTrackedActivationRequest(
        _ observation: ResolvedFocusedActivation,
        requestDisposition: ActivationRequestDisposition,
        isWorkspaceActive: Bool
    ) -> Bool {
        let facts = observation.facts
        let source = facts.source
        let origin = facts.origin
        let token = observation.token
        switch requestDisposition {
        case .matchesActiveRequest:
            break
        case let .conflictsWithPendingRequest(request):
            if shouldHonorObservedFocusOverPendingRequest(
                observedToken: token,
                source: source,
                origin: origin
            ) {
                clearManagedFocusState(
                    matching: request.token,
                    workspaceId: request.workspaceId
                )
                break
            }
            continueManagedFocusRequest(
                request,
                source: source,
                origin: origin,
                reason: .pendingFocusMismatch
            )
            return false
        case .unrelatedNoRequest:
            guard shouldHandleObservedManagedActivationWithoutPendingRequest(
                source: source,
                origin: origin,
                isWorkspaceActive: isWorkspaceActive
            ) else { return false }
        }

        return true
    }

    private func deferExternalFocusForCloseRecovery(
        _ observation: ResolvedFocusedActivation,
        requestDisposition: ActivationRequestDisposition
    ) -> Bool {
        let facts = observation.facts
        let source = facts.source
        let origin = facts.origin
        let token = observation.token
        if shouldSuppressExternalFocusFallbackDuringWindowCloseRecovery(
            observedToken: token,
            requestDisposition: requestDisposition,
            source: source,
            origin: origin
        ) {
            if case let .conflictsWithPendingRequest(request) = requestDisposition {
                continueManagedFocusRequest(
                    request,
                    source: source,
                    origin: origin,
                    reason: .pendingFocusUnmanagedToken
                )
            }
            return true
        }

        return false
    }

    private func acceptsExternalActivationFallback(
        _ observation: ResolvedFocusedActivation,
        requestDisposition: ActivationRequestDisposition
    ) -> Bool {
        let facts = observation.facts
        let source = facts.source
        let origin = facts.origin
        let token = observation.token
        switch requestDisposition {
        case let .matchesActiveRequest(request),
             let .conflictsWithPendingRequest(request):
            if shouldHonorObservedFocusOverPendingRequest(
                observedToken: token,
                source: source,
                origin: origin
            ) {
                clearManagedFocusState(
                    matching: request.token,
                    workspaceId: request.workspaceId
                )
                break
            }
            continueManagedFocusRequest(
                request,
                source: source,
                origin: origin,
                reason: .pendingFocusUnmanagedToken
            )
            return false
        case .unrelatedNoRequest:
            break
        }

        return true
    }

    private func handlePendingFocusedActivation(
        _ observation: ResolvedFocusedActivation,
        reason: WindowAdmissionPendingReason,
        verifiedManagedParentToken: WindowToken?,
        controller: WMController
    ) {
        let facts = observation.facts
        let source = facts.source
        let origin = facts.origin
        let token = observation.token
        let pid = facts.pid
        let axRef = observation.focusedWindow.axRef
        let ownsProvisionalFocus = origin == .external
            || controller.workspaceManager.externalFocusToken == token
            || frontmostApplicationPIDProvider() == token.pid
        if ownsProvisionalFocus {
            let provisionalTarget: WindowToken? = reason.hasVerifiedExternalWindowIdentity ? token : nil
            let parent = provisionalTarget == nil ? nil : verifiedManagedParentToken
            let modal = observation.focusedWindow.isSystemModalSurface
            _ = controller.workspaceManager.recordExternalFocus(
                pid: pid,
                windowId: provisionalTarget?.windowId,
                verifiedManagedParentToken: modal ? nil : parent,
                modalParentToken: modal ? parent : nil
            )
            controller.surfaceReconciler.noteRestackOccurred()
        }
        _ = scheduleFocusedAdmissionReadmit(
            continuation: .init(
                token: token,
                source: source,
                observationGeneration: facts.observationGeneration,
                callbackGeneration: facts.callbackGeneration
            ),
            axRef: axRef,
            reason: reason
        )
    }

    func areActivationFactsApplicable(_ facts: ActivationFacts, controller: WMController) -> Bool {
        guard facts.appVisibilityGeneration
            == controller.workspaceManager.appVisibilityGeneration(for: facts.pid)
        else { return false }
        guard !controller.workspaceManager.isAppHidden(pid: facts.pid) else { return false }
        if let callbackGeneration = facts.callbackGeneration {
            guard AppAXContextRegistry.contexts[facts.pid]?.callbackGeneration == callbackGeneration
            else { return false }
        }
        if let issuedAtSeq = controller.intentLedger.newestFocusIntentIssuedAtSeq(),
           issuedAtSeq > facts.requestedAtSeq
        {
            return false
        }

        return true
    }
}

extension AXEventHandler {
    @discardableResult
    func handleAppActivation(
        pid: pid_t,
        source: ActivationEventSource = .workspaceDidActivateApplication,
        origin: ActivationCallOrigin = .external,
        causalObservationGeneration: UInt64? = nil,
        callbackGeneration: UInt64? = nil,
        focusedAdmissionRetryExecution: AdmissionRetryExecution? = nil
    ) -> Bool {
        guard let controller else { return false }
        guard controller.hasStartedServices else { return false }
        guard !controller.workspaceManager.isAppHidden(pid: pid) else { return false }
        guard acceptsActivationObservation(
            pid: pid,
            source: source,
            origin: origin
        ) else { return false }
        if handleAppTerminationFocusActivation(
            pid: pid,
            source: source,
            origin: origin,
            callbackGeneration: callbackGeneration
        ) {
            return false
        }
        if retireStaleActivationObservation(pid: pid, causalObservationGeneration: causalObservationGeneration) {
            return false
        }
        guard controller.focusPolicyEngine.evaluate(
            .managedAppActivation(source: source)
        ).allowsFocusChange else {
            return false
        }
        let observationGeneration = beginActivationObservation(
            pid: pid, source: source, causalGeneration: causalObservationGeneration, controller: controller
        )

        guard prepareNativeAppSwitch(pid: pid, source: source, controller: controller) else { return false }

        let focusedToken = recordProvisionalAppActivation(
            pid: pid,
            source: source,
            origin: origin,
            controller: controller
        )

        let focusCausality = sameAppFocusCausality(
            pid: pid,
            source: source,
            origin: origin,
            focusedToken: focusedToken
        )
        return controller.factResolver.resolveActivationFacts(
            pid: pid,
            source: source,
            origin: origin,
            observationGeneration: observationGeneration,
            sameAppFocusCausality: focusCausality,
            callbackGeneration: callbackGeneration,
            appVisibilityGeneration: controller.workspaceManager.appVisibilityGeneration(for: pid),
            focusedAdmissionRetryExecution: focusedAdmissionRetryExecution
        )
    }

    private func prepareNativeAppSwitch(pid: pid_t, source: ActivationEventSource, controller: WMController) -> Bool {
        if source != .focusedWindowChanged {
            controller.focusPolicyEngine.beginLease(
                owner: .nativeAppSwitch,
                reason: source.rawValue,
                duration: 0.4
            )
        }

        if pid == getpid(),
           controller.hostedWindowManager.isManagedOwnedFocusTarget(
               activeRequest: controller.intentLedger.activeManagedRequest
           )
        {
            return false
        }

        if pid == getpid(), controller.hasFrontmostOwnedWindow || controller.hasVisibleOwnedWindow {
            if let activeRequest = controller.intentLedger.activeManagedRequest, activeRequest.token.pid == pid {
                _ = controller.cancelManagedFocusRequest(activeRequest)
            }
            _ = controller.workspaceManager.recordOwnedSurfaceFocus()
            return false
        }

        return true
    }

    private func recordProvisionalAppActivation(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        controller: WMController
    ) -> WindowToken? {
        let activeRequest = controller.intentLedger.activeManagedRequest
        let focusedToken = controller.workspaceManager.selectedManagedToken
        if origin == .external,
           source != .focusedWindowChanged,
           activeRequest.map({ !managedWindowToken($0.token, matchesObservedPid: pid) }) ?? true,
           activeRequest != nil || focusedToken.map({ !managedWindowToken($0, matchesObservedPid: pid) }) ?? true
        {
            if let activeRequest {
                clearManagedFocusState(
                    matching: activeRequest.token,
                    workspaceId: activeRequest.workspaceId
                )
            }
            let manager = controller.workspaceManager
            if controller.initialPlacementPolicies.canUseFocusedTab,
               let token = manager.nativeManagedFocusToken, let workspaceId = manager.workspace(for: token)
            {
                activatingTabAnchor = InitialTabAnchor(token: token, workspaceId: workspaceId, activatingPID: pid)
            }
            _ = manager.recordExternalFocus(pid: pid, windowId: nil)
            controller.surfaceReconciler.noteRestackOccurred()
        }

        return focusedToken
    }

    func handleMissingFocusedWindow(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        requestDisposition: ActivationRequestDisposition
    ) {
        guard let controller else { return }
        if let activeRequest = controller.intentLedger.activeManagedRequest,
           managedWindowToken(activeRequest.token, matchesObservedPid: pid)
        {
            guard origin == .retry else { return }
            continueManagedFocusRequest(
                activeRequest,
                source: source,
                origin: origin,
                reason: .missingFocusedWindow
            )
            return
        }
        if let focusedToken = controller.workspaceManager.selectedManagedToken,
           managedWindowToken(focusedToken, matchesObservedPid: pid)
        {
            requestTargetedFullRescan(for: [focusedToken.pid])
            if focusedToken.pid == pid {
                _ = controller.workspaceManager.recordExternalFocus(pid: pid, windowId: nil)
                controller.surfaceReconciler.noteRestackOccurred()
            }
            return
        }

        guard shouldEnterMissingWindowFallback(requestDisposition, source: source, origin: origin) else { return }

        _ = controller.workspaceManager.recordExternalFocus(pid: pid, windowId: nil)
    }

    private func shouldEnterMissingWindowFallback(
        _ requestDisposition: ActivationRequestDisposition, source: ActivationEventSource, origin: ActivationCallOrigin
    ) -> Bool {
        switch requestDisposition {
        case let .matchesActiveRequest(request),
             let .conflictsWithPendingRequest(request):
            if shouldHonorObservedFocusOverPendingRequest(
                observedToken: nil,
                source: source,
                origin: origin
            ) {
                clearManagedFocusState(
                    matching: request.token,
                    workspaceId: request.workspaceId
                )
                return true
            }
            guard origin == .retry else { return false }
            continueManagedFocusRequest(
                request,
                source: source,
                origin: origin,
                reason: .missingFocusedWindow
            )
            return false
        case .unrelatedNoRequest:
            return true
        }
    }

    func activationRequestDisposition(
        for pid: pid_t,
        token: WindowToken?,
        activeRequest: ManagedFocusRequest?
    ) -> ActivationRequestDisposition {
        guard let activeRequest else { return .unrelatedNoRequest }
        if let token {
            return activeRequest.token == token
                ? .matchesActiveRequest(activeRequest)
                : .conflictsWithPendingRequest(activeRequest)
        }
        return managedWindowToken(activeRequest.token, matchesObservedPid: pid)
            ? .matchesActiveRequest(activeRequest)
            : .conflictsWithPendingRequest(activeRequest)
    }

    func shouldHandleObservedManagedActivationWithoutPendingRequest(
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        isWorkspaceActive: Bool
    ) -> Bool {
        guard !isWorkspaceActive else { return true }

        switch source {
        case .focusedWindowChanged:
            return true
        case .workspaceDidActivateApplication,
             .workspaceDidUnhideApplication,
             .cgsFrontAppChanged:
            return origin == .external || origin == .appTerminationProbe
        }
    }

    func shouldHonorObservedFocusOverPendingRequest(
        observedToken: WindowToken?,
        source: ActivationEventSource,
        origin: ActivationCallOrigin
    ) -> Bool {
        guard source.isAuthoritative, origin == .external else { return false }
        guard let controller, let observedToken else { return true }
        switch controller.intentLedger.classifyFocusObservation(token: observedToken) {
        case .echoOf,
             .lateEcho:
            return false
        case .external:
            return true
        }
    }

    func continueManagedFocusRequest(
        _ request: ManagedFocusRequest,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        reason: ActivationRetryReason
    ) {
        guard let controller else { return }
        guard controller.intentLedger.activeManagedRequest(
            requestId: request.requestId
        )?.phase == .awaitingConfirmation else {
            return
        }
        if controller.intentLedger.recordRetry(
            requestId: request.requestId,
            source: source,
            retryLimit: Self.activationRetryLimit
        ) != nil {
            return
        }
        guard origin != .probe else {
            return
        }
        handleActivationRetryExhausted(
            request: request,
            source: source,
            origin: origin
        )
    }

    private func handleActivationRetryExhausted(
        request: ManagedFocusRequest,
        source: ActivationEventSource,
        origin: ActivationCallOrigin
    ) {
        guard let controller else { return }

        requestTargetedFullRescan(for: [request.token.pid])

        _ = controller.intentLedger.cancelManagedRequest(requestId: request.requestId)
        _ = controller.workspaceManager.cancelManagedFocusRequest(
            matching: request.token,
            workspaceId: request.workspaceId,
            requestId: request.requestId
        )

        if controller.workspaceManager.renderableFocusToken != nil {
            controller.surfaceReconciler.noteRestackOccurred()
        }
    }

    func probeUnresolvedNativeFocus(after token: WindowToken) {
        guard let controller, controller.hasStartedServices,
              !controller.workspaceManager.isWindowSuppressedByMacOS(token),
              let identity = controller.workspaceManager.externalFocusIdentity,
              let pid = identity.pid,
              identity.windowId == nil,
              controller.intentLedger.activeManagedRequest == nil,
              controller.workspaceManager.pendingFocusedToken == nil,
              managedWindowTokenUsingCachedIdentity(token, matchesObservedPid: pid),
              let frontmostPID = frontmostApplicationPIDProvider(),
              managedWindowTokenUsingCachedIdentity(token, matchesObservedPid: frontmostPID)
        else { return }

        continueNativeFocusProbe(pid: pid)
    }
}

@MainActor
extension AXEventHandler {
    func cleanupFocusStateForTerminatedApp(pid: pid_t) {
        guard let controller else { return }

        cleanupAdmissionStateForTerminatedApp(pid: pid)
        admissionQuarantineByWindowId = admissionQuarantineByWindowId.filter { $0.value.token.pid != pid }
        terminalFrameFailureStateByWindowId = terminalFrameFailureStateByWindowId.filter { windowId, _ in
            controller.workspaceManager.entry(forWindowId: windowId)?.pid != pid
        }
        clearManagedReplacementFocusTransactions(pid: pid, reason: "app_terminated")
        let entries = controller.workspaceManager.entries(forPid: pid)
        for entry in entries {
            clearManagedFocusState(
                matching: entry.token,
                workspaceId: controller.workspaceManager.workspace(for: entry.token) ?? entry.workspaceId
            )
        }

        if let activeRequest = controller.intentLedger.activeManagedRequest,
           activeRequest.token.pid == pid
        {
            clearManagedFocusState(
                matching: activeRequest.token,
                workspaceId: activeRequest.workspaceId
            )
        }

        controller.workspaceManager.clearExternalFocusIdentity(pid: pid)
    }

    func handleAppTerminationFocusActivation(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        callbackGeneration: UInt64?
    ) -> Bool {
        guard origin == .external, let controller else { return false }

        if let open = controller.intentLedger.openAppTerminationFocusRecovery() {
            return handleExistingAppTerminationFocusActivation(pid: pid, open: open, controller: controller)
        }

        let manager = controller.workspaceManager
        guard let departingToken = manager.nativeManagedFocusToken ?? manager.activeNativeFullscreenFocusOwnerToken,
              departingToken.pid != pid,
              let departingEntry = manager.entry(for: departingToken),
              let monitorId = manager.monitorId(for: departingEntry.workspaceId),
              manager.activeWorkspace(on: monitorId)?.id == departingEntry.workspaceId,
              let preferredTiledToken = appTerminationFocusTarget(for: departingEntry, manager: manager),
              preferredTiledToken.pid != pid,
              controller.intentLedger.activeManagedRequest == nil,
              !hasRecentMouseFocusIntent(forPID: pid)
        else {
            return false
        }

        let intent = controller.intentLedger.registerAppTerminationFocusRecovery(
            AppTerminationFocusRecoveryPayload(
                departingToken: departingToken,
                workspaceId: departingEntry.workspaceId,
                preferredTiledToken: preferredTiledToken,
                departedFromFloating: departingEntry.mode == .floating,
                phase: .verifying(
                    candidatePID: pid,
                    source: source,
                    callbackGeneration: callbackGeneration
                )
            )
        )
        controller.deadlineWheel.schedule(intentId: intent.id, after: .zero)
        return true
    }

    func beginAppTerminationFocusRecovery(
        pid: pid_t,
        fallbackPID: pid_t?
    ) -> (workspaceId: WorkspaceDescriptor.ID, preferredToken: WindowToken)? {
        guard let controller else { return nil }

        if let open = controller.intentLedger.openAppTerminationFocusRecovery(),
           open.payload.departingToken.pid == pid
        {
            return resumeAppTerminationFocusRecovery(open.payload, fallbackPID: fallbackPID, controller: controller)
        }

        let manager = controller.workspaceManager
        guard let departingToken = manager.nativeManagedFocusToken ?? manager.activeNativeFullscreenFocusOwnerToken,
              departingToken.pid == pid,
              let departingEntry = manager.entry(for: departingToken),
              let preferredTiledToken = appTerminationFocusTarget(for: departingEntry, manager: manager)
        else {
            return nil
        }

        let payload = AppTerminationFocusRecoveryPayload(
            departingToken: departingToken,
            workspaceId: departingEntry.workspaceId,
            preferredTiledToken: preferredTiledToken,
            departedFromFloating: departingEntry.mode == .floating,
            phase: .recovering(
                fallbackPID: appTerminationFallbackPID(
                    fallbackPID,
                    departingToken: departingToken,
                    preferredTiledToken: preferredTiledToken
                )
            ),
            terminationHandled: true
        )
        let intent = controller.intentLedger.registerAppTerminationFocusRecovery(payload)
        controller.deadlineWheel.schedule(
            intentId: intent.id,
            after: Self.appTerminationFocusRecoveryTimeout
        )
        return (payload.workspaceId, payload.preferredTiledToken)
    }

    func handleAppTerminationFocusRecoveryDeadline(
        intentId: IntentID,
        payload: AppTerminationFocusRecoveryPayload
    ) {
        guard let controller,
              controller.intentLedger.openAppTerminationFocusRecovery()?.intent.id == intentId
        else {
            return
        }

        switch payload.phase {
        case .verifying:
            verifyAppTerminationRecovery(intentId: intentId, payload: payload, controller: controller)

        case let .recovering(fallbackPID):
            _ = controller.intentLedger.markExpired(id: intentId)
            guard let fallbackPID,
                  frontmostApplicationPIDProvider() == fallbackPID
            else {
                return
            }
            if let activeRequest = controller.intentLedger.activeManagedRequest,
               activeRequest.token != payload.preferredTiledToken,
               activeRequest.token.pid != fallbackPID
            {
                return
            }
            handleAppActivation(
                pid: fallbackPID,
                source: .workspaceDidActivateApplication,
                origin: .external
            )

        case .retiring:
            _ = controller.intentLedger.markExpired(id: intentId)
        }
    }

    func completeAppTerminationFocusRecoveryIfNeeded(_ token: WindowToken) {
        guard let controller,
              let open = controller.intentLedger.openAppTerminationFocusRecovery(),
              open.payload.preferredTiledToken == token
        else {
            return
        }
        let fallbackPID = open.payload.phase.fallbackPID
        controller.intentLedger.updateAppTerminationFocusRecovery(id: open.intent.id) {
            $0.phase = .retiring(fallbackPID: fallbackPID)
        }
        controller.deadlineWheel.schedule(intentId: open.intent.id, after: .zero)
    }

    func preservesAppTerminationRecoveryViewport(
        for token: WindowToken,
        frame preferredFrame: CGRect?,
        in monitorFrame: CGRect
    ) -> Bool {
        guard let payload = controller?.intentLedger.openAppTerminationFocusRecovery()?.payload,
              payload.preferredTiledToken == token
        else { return false }
        return payload.departedFromFloating || preferredFrame.map { monitorFrame.contains($0) } == true
    }

    private func appTerminationFocusTarget(
        for departing: WindowState,
        manager: WorkspaceManager
    ) -> WindowToken? {
        if departing.mode == .floating {
            guard let target = manager.preferredFocusToken(in: departing.workspaceId),
                  target.pid != departing.pid
            else { return nil }
            return target
        }
        guard manager.nativeFullscreenRecord(for: departing.token)?.transition == .suspended else { return nil }
        return manager.focusSessionSnapshot.tiledFocusHistory.first { token in
            token.pid != departing.pid
                && manager.eligibleFocusCandidate(token, in: departing.workspaceId, mode: .tiling) != nil
                && !manager.isNativeFullscreenSuspended(token)
        }
    }

    private func hasExplicitFocusIntent(forPID pid: pid_t) -> Bool {
        hasRecentMouseFocusIntent(forPID: pid)
            || controller?.intentLedger.activeManagedRequest?.token.pid == pid
    }

    private func appTerminationFallbackPID(
        _ pid: pid_t?,
        payload: AppTerminationFocusRecoveryPayload
    ) -> pid_t? {
        appTerminationFallbackPID(
            pid,
            departingToken: payload.departingToken,
            preferredTiledToken: payload.preferredTiledToken
        )
    }

    private func appTerminationFallbackPID(
        _ pid: pid_t?,
        departingToken: WindowToken,
        preferredTiledToken: WindowToken
    ) -> pid_t? {
        guard let pid,
              pid != departingToken.pid,
              pid != preferredTiledToken.pid
        else {
            return nil
        }
        return pid
    }

    private func cancelAppTerminationFocusRecovery(_ intentId: IntentID) {
        guard let controller else { return }
        _ = controller.intentLedger.cancel(id: intentId)
        controller.deadlineWheel.cancel(intentId: intentId)
    }
}

extension AppTerminationFocusRecoveryPhase {
    fileprivate var candidatePID: pid_t? {
        guard case let .verifying(candidatePID, _, _) = self else { return nil }
        return candidatePID
    }

    fileprivate var fallbackPID: pid_t? {
        switch self {
        case .verifying:
            nil
        case let .recovering(fallbackPID),
             let .retiring(fallbackPID):
            fallbackPID
        }
    }
}

extension AXEventHandler {
    private func handleExistingAppTerminationFocusActivation(
        pid: pid_t,
        open: (intent: Intent, payload: AppTerminationFocusRecoveryPayload),
        controller: WMController
    ) -> Bool {
        if pid == open.payload.preferredTiledToken.pid {
            return false
        }
        if hasExplicitFocusIntent(forPID: pid) {
            cancelAppTerminationFocusRecovery(open.intent.id)
            return false
        }
        if pid == open.payload.departingToken.pid {
            return true
        }

        switch open.payload.phase {
        case let .verifying(candidatePID, _, _):
            guard pid == candidatePID else {
                cancelAppTerminationFocusRecovery(open.intent.id)
                return false
            }
            return true

        case let .recovering(fallbackPID):
            guard let fallbackPID else {
                controller.intentLedger.updateAppTerminationFocusRecovery(id: open.intent.id) {
                    $0.phase = .recovering(fallbackPID: pid)
                }
                return true
            }
            guard pid == fallbackPID else {
                cancelAppTerminationFocusRecovery(open.intent.id)
                return false
            }
            return true

        case let .retiring(fallbackPID):
            guard fallbackPID == nil || pid == fallbackPID else {
                cancelAppTerminationFocusRecovery(open.intent.id)
                return false
            }
            return true
        }
    }

    private func resumeAppTerminationFocusRecovery(
        _ pending: AppTerminationFocusRecoveryPayload,
        fallbackPID: pid_t?,
        controller: WMController
    ) -> (workspaceId: WorkspaceDescriptor.ID, preferredToken: WindowToken)? {
        guard !pending.terminationHandled else { return nil }
        let resolvedFallbackPID = appTerminationFallbackPID(
            fallbackPID,
            payload: pending
        ) ?? appTerminationFallbackPID(
            pending.phase.candidatePID,
            payload: pending
        )
        var payload = pending
        payload.phase = .recovering(fallbackPID: resolvedFallbackPID)
        payload.terminationHandled = true
        let intent = controller.intentLedger.registerAppTerminationFocusRecovery(payload)
        controller.deadlineWheel.schedule(
            intentId: intent.id,
            after: Self.appTerminationFocusRecoveryTimeout
        )
        return (payload.workspaceId, payload.preferredTiledToken)
    }

    private func verifyAppTerminationRecovery(
        intentId: IntentID,
        payload: AppTerminationFocusRecoveryPayload,
        controller: WMController
    ) {
        guard case let .verifying(candidatePID, source, callbackGeneration) = payload.phase else { return }
        if hasExplicitFocusIntent(forPID: candidatePID) {
            _ = controller.intentLedger.markExpired(id: intentId)
            handleAppActivation(
                pid: candidatePID,
                source: source,
                origin: .appTerminationProbe,
                callbackGeneration: callbackGeneration
            )
            return
        }
        if applicationIsTerminatedProvider(payload.departingToken.pid) {
            var recoveryPayload = payload
            recoveryPayload.phase = .recovering(fallbackPID: candidatePID)
            let recoveryIntent = controller.intentLedger.registerAppTerminationFocusRecovery(
                recoveryPayload
            )
            controller.deadlineWheel.schedule(
                intentId: recoveryIntent.id,
                after: Self.appTerminationFocusRecoveryTimeout
            )
            if !EventIntake.post(
                .application(.terminated(
                    pid: payload.departingToken.pid,
                    frontmostPID: candidatePID
                ))
            ) {
                cancelAppTerminationFocusRecovery(recoveryIntent.id)
            }
            return
        }

        _ = controller.intentLedger.markExpired(id: intentId)
        handleAppActivation(
            pid: candidatePID,
            source: source,
            origin: .appTerminationProbe,
            callbackGeneration: callbackGeneration
        )
    }
}
