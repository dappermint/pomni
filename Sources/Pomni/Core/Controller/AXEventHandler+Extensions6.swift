// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation

extension AXEventHandler {
    func hasPendingWindowClose(_ token: WindowToken, workspaceId: WorkspaceDescriptor.ID) -> Bool {
        if hasPendingManagedReplacementDestroy(token, workspaceId: workspaceId, evidence: .windowClosed) {
            return true
        }
        return admissionRetryStateByWindowId.values.contains { state in
            guard let source = state.identityRebindSource,
                  source.closedToken == token
            else { return false }
            return controller?.workspaceManager.handle(for: token) === source.handle
        }
    }

    private func prepareDestroyCandidate(
        windowInfo: WindowServerInfo?,
        token: WindowToken?,
        evidence: WindowDestroyEvidence,
        destroyedAXWindow: AXWindowRef?
    ) -> PreparedDestroy? {
        guard let controller else { return nil }
        guard let token,
              let entry = controller.workspaceManager.entry(for: token),
              let entryAXRef = entry.axRef
        else {
            return nil
        }

        let bundleId = resolveBundleId(token.pid) ?? entry.managedReplacementMetadata?.bundleId
        let windowInfo = WMController.exactWindowServerInfo(windowInfo, for: token)
        let cachedMetadata = overlayWindowServerInfo(
            windowInfo,
            onto: cachedManagedReplacementMetadata(
                for: entry,
                fallbackBundleId: bundleId
            )
        )
        let replacementMetadata: ManagedReplacementMetadata
        if managedReplacementNeedsLiveAXFacts(cachedMetadata) {
            let facts = managedReplacementFacts(
                for: entryAXRef,
                pid: token.pid,
                bundleId: cachedMetadata.bundleId,
                windowInfo: windowInfo,
                includeTitle: false
            )
            let liveMetadata = makeManagedReplacementMetadata(
                bundleId: cachedMetadata.bundleId,
                workspaceId: entry.workspaceId,
                mode: entry.mode,
                facts: facts
            )
            replacementMetadata = cachedMetadata.mergingNonNilValues(from: liveMetadata)
        } else {
            replacementMetadata = cachedMetadata
        }

        return PreparedDestroy(
            token: token,
            replacementMetadata: replacementMetadata,
            evidence: evidence, destroyedAXWindow: destroyedAXWindow
        )
    }

    func handleWindowDestroyed(
        windowId: UInt32,
        pidHint: pid_t?,
        expectedWindow: AXWindowRef? = nil,
        callbackGeneration: UInt64? = nil,
        evidence: WindowDestroyEvidence
    ) {
        handleWindowDestroyed(
            windowId: windowId, pidHint: pidHint, expectedWindow: expectedWindow,
            callbackGeneration: callbackGeneration, evidence: evidence, windowInfo: resolveWindowInfo(windowId)
        )
    }

    func handleWindowDestroyed(
        windowId: UInt32,
        pidHint: pid_t?,
        expectedWindow: AXWindowRef? = nil,
        callbackGeneration: UInt64? = nil,
        evidence: WindowDestroyEvidence,
        windowInfo: WindowServerInfo?
    ) {
        let identityResolution = WindowServerIdentityResolution(windowId: windowId, info: windowInfo)
        let trackedToken = resolveTrackedTokenForDestruction(
            windowId,
            pidHint: pidHint,
            identityResolution: identityResolution
        )
        let resolvedToken = trackedToken
            ?? identityResolution.token
            ?? pidHint.map { WindowToken(pid: $0, windowId: Int(windowId)) }

        guard let candidate = prepareDestroyCandidate(
            windowInfo: windowInfo,
            token: trackedToken,
            evidence: evidence, destroyedAXWindow: trackedToken?.pid == pidHint ? expectedWindow : nil
        ) else {
            retireUnmanagedWindowDestruction(
                .init(
                    windowId: windowId,
                    pidHint: pidHint,
                    expectedWindow: expectedWindow,
                    callbackGeneration: callbackGeneration,
                    resolvedToken: resolvedToken,
                    identityResolution: identityResolution
                )
            )
            return
        }

        let shouldDelayDestroy = shouldDelayManagedReplacementDestroy(candidate)
        if shouldDelayDestroy,
           handleNativeFullscreenDestroy(candidate.token, evidence: candidate.evidence)
        {
            return
        }
        if shouldDelayDestroy {
            enqueueManagedReplacementDestroy(candidate)
            return
        }

        processPreparedDestroy(candidate)
    }

    private struct UnmanagedWindowDestruction {
        let windowId: UInt32
        let pidHint: pid_t?
        let expectedWindow: AXWindowRef?
        let callbackGeneration: UInt64?
        let resolvedToken: WindowToken?
        let identityResolution: WindowServerIdentityResolution
    }

    private func retireUnmanagedWindowDestruction(_ destruction: UnmanagedWindowDestruction) {
        let windowId = destruction.windowId
        let pidHint = destruction.pidHint
        let expectedWindow = destruction.expectedWindow
        let resolvedToken = destruction.resolvedToken
        let identityResolution = destruction.identityResolution
        discardUnmanagedDestroyedWindowState(windowId: windowId, resolvedToken: resolvedToken)
        clearFocusedTargetForDestroyedWindow(
            windowId: windowId,
            resolvedToken: resolvedToken,
            pidHint: pidHint,
            identityResolution: identityResolution
        )
        if let controller,
           controller.workspaceManager.entry(forWindowId: Int(windowId)) == nil
        {
            if let expectedWindow,
               let pid = pidHint ?? resolvedToken?.pid
            {
                controller.axManager.removeWindowState(pid: pid, expectedWindow: expectedWindow)
            } else if let resolvedToken {
                controller.axManager.removeWindowLedgerState(
                    pid: resolvedToken.pid,
                    windowId: resolvedToken.windowId
                )
                controller.axManager.bindManagedWindows(
                    controller.workspaceManager.entries(forPid: resolvedToken.pid)
                )
            }
        }
        if let resolvedToken {
            scheduleWindowRuleReevaluationIfNeeded(targets: [.pid(resolvedToken.pid)])
        } else if let pid = pidHint {
            scheduleWindowRuleReevaluationIfNeeded(targets: [.pid(pid_t(pid))])
        }
    }

    private func discardUnmanagedDestroyedWindowState(
        windowId: UInt32,
        resolvedToken: WindowToken?
    ) {
        identityAliasesByWindowId.removeValue(forKey: Int(windowId))
        admissionQuarantineByWindowId.removeValue(forKey: Int(windowId))
        clearTerminalFrameFailure(windowId: Int(windowId))
        guard let resolvedToken else { return }
        cancelCreatedWindowRetry(windowId: windowId)
        controller?.clearManualWindowOverride(for: resolvedToken)
        cancelSameAppCloseProbe(matchingFocusedToken: resolvedToken, reason: "destroy_resolved")
    }

    private func clearFocusedTargetForDestroyedWindow(
        windowId: UInt32,
        resolvedToken: WindowToken?,
        pidHint: pid_t?,
        identityResolution: WindowServerIdentityResolution
    ) {
        guard let controller,
              let target = controller.workspaceManager.externalFocusToken
        else { return }

        let matchesResolvedToken = resolvedToken.map { $0 == target } ?? false
        let matchesPidHint = pidHint.map { $0 == target.pid && target.windowId == Int(windowId) } ?? false
        let matchesWindowId = if case .unavailable = identityResolution {
            target.windowId == Int(windowId)
        } else {
            false
        }
        guard matchesResolvedToken || matchesPidHint || matchesWindowId else { return }

        controller.workspaceManager.clearExternalFocusIdentity(matching: target)
    }

    func processPreparedDestroy(_ candidate: PreparedDestroy) {
        handleRemoved(
            token: candidate.token, evidence: candidate.evidence, destroyedAXWindow: candidate.destroyedAXWindow
        )
        clearManagedReplacementFocusTransaction(
            containing: candidate.token,
            workspaceId: candidate.workspaceId,
            reason: "destroy_processed"
        )
    }

    func shouldDelayManagedReplacementDestroy(_ candidate: PreparedDestroy) -> Bool {
        managedReplacementCorrelationPolicy(for: candidate.replacementMetadata) != nil
    }
}

extension AXEventHandler {
    func handleCGSEvent(_ event: CGSWindowEvent, sequence: UInt64 = 0) {
        guard let controller else { return }

        switch event {
        case let .created(windowId, spaceId):
            CGSEventObserver.shared.windowEventObserver?(event, sequence)
            beginWindowSubscriptionIdentityTransition()
            handleCGSWindowCreated(windowId: windowId, spaceId: spaceId)
            controller.spaceTracker.noteWindowSpace(windowId: Int(windowId), spaceId: spaceId)
            refreshWindowSubscriptions()

        case let .destroyed(windowId, _):
            CGSEventObserver.shared.windowEventObserver?(event, sequence)
            beginWindowSubscriptionIdentityTransition()
            enqueueLifecycleQuery(windowId: windowId, kind: .spaceDestroyed)
            refreshWindowSubscriptions()

        case let .closed(windowId):
            CGSEventObserver.shared.windowEventObserver?(event, sequence)
            handleCGSWindowClosed(windowId: windowId)

        case let .frameChanged(windowId):
            handleFrameChanged(windowId: windowId)

        case let .frontAppChanged(pid):
            handleAppActivation(pid: pid, source: .cgsFrontAppChanged)

        case let .orderChanged(windowId):
            noteHostedWindowRestack(windowId: windowId)
            enqueueLifecycleQuery(windowId: windowId, kind: .orderChanged)

        case let .visibilityChanged(windowId, orderedIn):
            CGSEventObserver.shared.windowEventObserver?(event, sequence)
            handleWindowVisibilityChanged(windowId: windowId, orderedIn: orderedIn)

        case let .titleChanged(windowId):
            handleWindowTitleChanged(windowId: windowId)
        }
    }

    private func handleCGSWindowClosed(windowId: UInt32) {
        beginWindowSubscriptionIdentityTransition()
        cancelQueuedWindowCreation(windowId: windowId)
        cancelCGSWindowAdmission(windowId: windowId)
        enqueueLifecycleQuery(windowId: windowId, kind: .closed)
        refreshWindowSubscriptions()
    }

    private func handleWindowVisibilityChanged(windowId: UInt32, orderedIn: Bool) {
        guard let controller else { return }
        if orderedIn { noteHostedWindowRestack(windowId: windowId) }
        let entry = controller.workspaceManager.entry(forWindowId: Int(windowId))
        if entry?.hiddenState?.workspaceInactive == true {
            frameObservations.parkedWindowGeometryRevision &+= 1
        }
        let cause: VisibilityQueryCause
        if orderedIn {
            let previouslyOrderedOut = entry?.observedState.isNativeWithdrawn ?? false
            guard previouslyOrderedOut || hasVisibilityQuery(windowId: windowId) else { return }
            cause = .orderedIn(entry?.admission)
        } else {
            if let entry, entry.axRef != nil,
               controller.workspaceManager.nativeManagedFocusToken == entry.token,
               canApplyNativeOrderOut(to: entry.token, controller: controller)
            {
                lifecycleQueries.focusLossOrderOuts[entry.token] = .init(admission: entry.admission)
            }
            cause = .orderedOut
        }
        enqueueLifecycleQuery(windowId: windowId, kind: .visibilityChanged(cause: cause))
    }

    private func noteHostedWindowRestack(windowId: UInt32) {
        guard let controller,
              controller.workspaceManager.entry(forWindowId: Int(windowId))?.target.hostedMetadata != nil
        else { return }
        controller.surfaceReconciler.noteRestackOccurred()
    }

    func applyWindowOrderChanged(windowId: UInt32, windowInfo: WindowServerInfo?) {
        guard let controller,
              case let .exact(token, _) = WindowServerIdentityResolution(windowId: windowId, info: windowInfo),
              controller.workspaceManager.entry(for: token) != nil
        else { return }
        applyObservedWindowOrdering(windowInfo, token: token)
        controller.surfaceReconciler.noteRestackOccurred()
    }

    func applyWindowVisibilityChanged(windowId: UInt32, windowInfo: WindowServerInfo?) {
        guard case let .exact(token, info) = WindowServerIdentityResolution(windowId: windowId, info: windowInfo)
        else { return }
        if info.isOrderedIn == false, let controller,
           let admission = controller.workspaceManager.withEntry(token, { $0.admission }),
           canApplyNativeOrderOut(to: token, controller: controller),
           controller.workspaceManager.nativeManagedFocusToken == token
        {
            lifecycleQueries.focusLossOrderOuts[token] = .init(admission: admission)
            return
        }
        applyObservedWindowOrdering(info, token: token)
    }

    func applyObservedWindowOrdering(
        _ windowInfo: WindowServerInfo?,
        token: WindowToken,
        appFullscreen: Bool = false,
        requestRefresh: Bool = true
    ) {
        guard let controller,
              let windowInfo,
              windowInfo.id == UInt32(exactly: token.windowId),
              managedWindowTokenUsingCachedIdentity(token, matchesObservedPid: windowInfo.pid),
              let isOrderedIn = windowInfo.isOrderedIn
        else { return }
        lifecycleQueries.focusLossOrderOuts.removeValue(forKey: token)
        guard isOrderedIn || canApplyNativeOrderOut(to: token, appFullscreen: appFullscreen, controller: controller)
        else { return }
        updateWindowNativeWithdrawalState(!isOrderedIn, token: token, requestRefresh: requestRefresh)
    }

    private func canApplyNativeOrderOut(
        to token: WindowToken,
        appFullscreen: Bool = false,
        controller: WMController
    ) -> Bool {
        guard !appFullscreen else { return false }
        let topology = controller.workspaceManager.spaceTopology
        return !topology.isWindowOnFullscreenSpace(token.windowId)
            && !topology.isWindowOnKnownInactiveSpace(token.windowId)
    }

    private func handleCGSWindowCreated(windowId: UInt32, spaceId: UInt64) {
        captureCreatePlacementContext(windowId: windowId, spaceId: spaceId)
        if shouldDeferCreateForInactiveNativeSpace(spaceId) {
            deferCreatedWindow(windowId)
            return
        }
        if retryWaitingFocusedAdmission(windowId: windowId) { return }
        processCreatedWindow(windowId: windowId)
    }

    private func retryWaitingFocusedAdmission(windowId: UInt32) -> Bool {
        guard let state = admissionRetryStateByWindowId[windowId], case .focused = state.trigger,
              state.executionPhase == .waiting
        else { return false }
        return dispatchAdmissionRetry(windowId: windowId)
    }

    func shouldDeferCreateForInactiveNativeSpace(_ spaceId: UInt64) -> Bool {
        guard spaceId != 0, let controller else { return false }
        let topology = controller.workspaceManager.spaceTopology
        return topology.isKnownSpace(spaceId) && !topology.isCurrentSpace(spaceId)
    }

    func processCreatedWindow(
        windowId: UInt32,
        fallbackToken: WindowToken? = nil,
        fallbackAXRef: AXWindowRef? = nil,
        placementOrigin: WorkspacePlacementOrigin = .liveCreate,
        retryTrigger: AdmissionRetryTrigger = .create,
        retryExecution: AdmissionRetryExecution? = nil
    ) {
        guard canProcessCreatedWindow(windowId: windowId, retryExecution: retryExecution) else { return }
        enqueueLifecycleQuery(
            windowId: windowId,
            kind: .created(.init(
                placementContext: pendingCreatePlacementContext(for: Int(windowId)),
                fallbackToken: fallbackToken, fallbackAXRef: fallbackAXRef,
                placementOrigin: placementOrigin, retryTrigger: retryTrigger, retryExecution: retryExecution
            ))
        )
    }

    func canProcessCreatedWindow(windowId: UInt32, retryExecution: AdmissionRetryExecution?) -> Bool {
        guard let controller else { return false }
        if controller.isDiscoveryInProgress {
            if let retryExecution {
                suspendCreatedWindowLookupExecution(retryExecution)
            }
            deferCreateDuringDiscovery(windowId)
            return false
        }
        if controller.isOwnedWindow(windowNumber: Int(windowId)) {
            rejectOwnedCreate(windowId)
            return false
        }
        return true
    }

    func processCreatedWindowObservation(
        windowId: UInt32,
        windowInfo: WindowServerInfo?,
        fallbackToken: WindowToken? = nil,
        fallbackAXRef: AXWindowRef? = nil,
        placementOrigin: WorkspacePlacementOrigin = .liveCreate,
        retryTrigger: AdmissionRetryTrigger = .create,
        retryExecution: AdmissionRetryExecution? = nil
    ) {
        if let windowInfo, isOwnProcessPid(pid_t(windowInfo.pid)) {
            rejectOwnedCreate(windowId)
            return
        }
        prepareAndTrackCreatedWindow(
            windowId: windowId, windowInfo: windowInfo,
            fallbackToken: fallbackToken, fallbackAXRef: fallbackAXRef,
            placementOrigin: placementOrigin, retryTrigger: retryTrigger, retryExecution: retryExecution
        )
    }

    func prepareAndTrackCreatedWindow(
        windowId: UInt32,
        windowInfo: WindowServerInfo?,
        fallbackToken: WindowToken? = nil,
        fallbackAXRef: AXWindowRef? = nil,
        placementOrigin: WorkspacePlacementOrigin = .liveCreate,
        retryTrigger: AdmissionRetryTrigger = .create,
        retryExecution: AdmissionRetryExecution? = nil
    ) {
        let token = fallbackToken ?? windowInfo?.token(matching: windowId)
        let axRef = fallbackAXRef?.windowId == Int(windowId) ? fallbackAXRef : token.flatMap {
            AXWindowService.pinnedAXWindowRef(for: windowId, pid: $0.pid)
        }
        if let token, axRef == nil {
            requestCreatedWindowIdentity(token: token, execution: retryExecution)
            return
        }
        let createPlacementContext = pendingCreatePlacementContext(for: Int(windowId))
        let effectivePlacementOrigin = Self.effectivePlacementOrigin(
            placementOrigin,
            createPlacementContext: createPlacementContext
        )
        let outcome = prepareCreateCandidate(
            windowId: windowId,
            windowInfo: windowInfo,
            fallbackToken: fallbackToken,
            fallbackAXRef: axRef,
            allowsTrackedIdentityReplacement: retryTrigger.allowsTrackedIdentityReplacement,
            placementOrigin: effectivePlacementOrigin,
            createPlacementContext: createPlacementContext
        )
        guard let candidate = preparedCreateCandidate(
            from: outcome,
            windowId: windowId,
            trigger: retryTrigger
        ) else {
            return
        }

        if completeLiveStructuralReplacementCreate(candidate) {
            return
        }
        if shouldDelayManagedReplacementCreate(candidate) {
            enqueueManagedReplacementCreate(candidate)
            return
        }

        if effectivePlacementOrigin == .liveCreate, controller?.settings.niri.readsObservedWindowWidths == true {
            controller?.niriEngine?.noteOpeningWindow(candidate.token)
        }
        trackPreparedCreate(candidate)
    }

    func deferCreateDuringDiscovery(_ windowId: UInt32) {
        deferCreatedWindow(windowId)
    }

    private func rejectOwnedCreate(_ windowId: UInt32) {
        cancelCreatedWindowRetry(windowId: windowId)
        discardCreatePlacementContext(windowId: windowId)
        removeDeferredCreatedWindow(windowId)
        rejectDeferredReplacement(windowId: windowId)
    }

    func subscribeToManagedWindows() {
        refreshWindowSubscriptions()
    }

    func liveCreateSpace(
        for windowId: UInt32,
        spaceIdsForWindow: (UInt32) -> [UInt64] = { SkyLight.shared.spacesForWindow($0) }
    ) -> UInt64 {
        guard let controller else { return 0 }
        return controller.workspaceManager.spaceTopology
            .selectWindowSpace(from: spaceIdsForWindow(windowId)) ?? 0
    }

    func completeCGSWindowDestroyed(
        windowId: UInt32,
        evidence: WindowDestroyEvidence,
        windowInfo: WindowServerInfo?
    ) {
        cancelCGSWindowAdmission(windowId: windowId)
        handleWindowDestroyed(windowId: windowId, pidHint: nil, evidence: evidence, windowInfo: windowInfo)
    }

    func cancelCGSWindowAdmission(windowId: UInt32) {
        AXWindowService.invalidateCachedTitle(windowId: windowId)
        let retryRetainCount = cancelCreatedWindowRetry(windowId: windowId)
        if retryRetainCount == 0 {
            releasePreparedWindowSubscription(windowId)
        }
        discardCreatePlacementContext(windowId: windowId)
        removeDeferredCreatedWindow(windowId)
        rejectDeferredReplacement(windowId: windowId)
        cancelFrameObservation(windowId: windowId)
    }

    func processDeferredCreatedWindow(
        _ windowId: UInt32, controller: WMController, spaceIdsForWindow: @escaping (UInt32) -> [UInt64]
    ) {
        if case .identityRebind = admissionRetryStateByWindowId[windowId]?.trigger {
            removeDeferredCreatedWindow(windowId)
            return
        }
        guard !controller.isOwnedWindow(windowNumber: Int(windowId)) else {
            rejectOwnedCreate(windowId)
            return
        }
        enqueueLifecycleQuery(
            windowId: windowId,
            kind: .created(.init(
                placementContext: pendingCreatePlacementContext(for: Int(windowId)),
                deferredSpaceQuery: spaceIdsForWindow
            ))
        )
    }

    func applyDeferredCreatedWindow(
        _ windowId: UInt32, controller: WMController, windowInfo: WindowServerInfo?,
        spaceIdsForWindow: (UInt32) -> [UInt64]
    ) {
        let retryState = admissionRetryStateByWindowId[windowId]
        let retryTrigger = retryState?.trigger ?? .create
        if case .identityRebind = retryTrigger {
            return
        }
        if controller.isOwnedWindow(windowNumber: Int(windowId)) {
            cancelCreatedWindowRetry(windowId: windowId)
            discardCreatePlacementContext(windowId: windowId)
            rejectDeferredReplacement(windowId: windowId)
            return
        }
        guard let windowInfo else {
            _ = scheduleAdmissionRetry(
                windowId: windowId,
                expectedToken: retryState?.expectedToken,
                axRef: retryState?.axRef,
                reason: .windowInfoMissing,
                trigger: retryTrigger
            )
            return
        }
        if isOwnProcessPid(pid_t(windowInfo.pid)) {
            cancelCreatedWindowRetry(windowId: windowId)
            discardCreatePlacementContext(windowId: windowId)
            rejectDeferredReplacement(windowId: windowId)
            return
        }
        if shouldDeferCreateForInactiveNativeSpace(
            liveCreateSpace(for: windowId, spaceIdsForWindow: spaceIdsForWindow)
        ) {
            deferCreatedWindow(windowId)
            return
        }
        admitDeferredCreatedWindow(windowId, windowInfo: windowInfo, retryState: retryState, trigger: retryTrigger)
    }

    private func admitDeferredCreatedWindow(
        _ windowId: UInt32, windowInfo: WindowServerInfo?, retryState: AdmissionRetryState?,
        trigger retryTrigger: AdmissionRetryTrigger
    ) {
        prepareAndTrackCreatedWindow(
            windowId: windowId,
            windowInfo: windowInfo,
            fallbackToken: retryState?.expectedToken,
            fallbackAXRef: retryState?.axRef,
            placementOrigin: retryTrigger.placementOrigin,
            retryTrigger: retryTrigger
        )
    }
}

extension AXEventHandler {
    func handleWindowMinimized(pid: pid_t, axRef: AXWindowRef, minimized: Bool, sequence: UInt64 = 0) {
        guard let controller else { return }
        let token = canonicalObservedWindowToken(pid: pid, axRef: axRef)
        let entry = controller.workspaceManager.entry(for: token)
        guard let entry, let entryAXRef = entry.axRef, CFEqual(entryAXRef.element, axRef.element) else {
            recordPendingRebindMinimization(axRef: axRef, isMinimized: minimized, sequence: sequence)
            guard entry == nil else { return }
            if minimized {
                controller.workspaceManager.clearExternalFocusIdentity(matching: token)
            }
            if controller.layoutRefreshController.layoutState.activeFullEnumerationCount > 0 {
                controller.workspaceManager.noteInvalidation(workspaceId: nil, domains: .layout)
                requestTargetedFullRescan(for: [pid])
            }
            return
        }
        updateWindowMinimizedState(minimized, token: token)
        if !minimized, entry.mode == .floating {
            requestTargetedFullRescan(for: [pid])
        }
        if !minimized, frontmostApplicationPIDProvider() == pid {
            handleAppActivation(pid: pid, source: .focusedWindowChanged)
        }
    }

    private func recordPendingRebindMinimization(axRef: AXWindowRef, isMinimized: Bool, sequence: UInt64) {
        guard let windowId = UInt32(exactly: axRef.windowId),
              var state = admissionRetryStateByWindowId[windowId],
              case .running = state.executionPhase,
              !state.identityRebindTargetDestroyed,
              case let .identityRebind(_, target, .some, _, _, _) = state.trigger,
              sameAXWindowIdentity(target.axRef, axRef)
        else { return }
        state.rebindMinimization = WindowMinimizationObservation(isMinimized: isMinimized, sequence: sequence)
        admissionRetryStateByWindowId[windowId] = state
    }

    @discardableResult
    func updateWindowMinimizedState(
        _ minimized: Bool,
        token: WindowToken,
        source: WMEventSource = .ax,
        requestRefresh: Bool = true
    ) -> Bool {
        guard let controller,
              controller.workspaceManager.setWindowMinimized(minimized, token: token, source: source)
        else { return false }
        refreshWindowNativeSuppression(
            token: token,
            reason: minimized ? .windowMinimized : .windowDeminiaturized,
            requestRefresh: requestRefresh
        )
        return true
    }

    @discardableResult
    func updateWindowNativeWithdrawalState(
        _ withdrawn: Bool,
        token: WindowToken,
        source: WMEventSource = .ax,
        requestRefresh: Bool = true
    ) -> Bool {
        guard let controller,
              let observed = controller.workspaceManager.withEntry(token, {
                  (isMinimized: $0.observedState.isMinimized, isNativeFullscreen: $0.observedState.isNativeFullscreen)
              }),
              !withdrawn || (!controller.workspaceManager.isAppHidden(token)
                  && !observed.isMinimized && !observed.isNativeFullscreen),
              controller.workspaceManager.setWindowNativeWithdrawn(withdrawn, token: token, source: source)
        else { return false }
        if withdrawn, controller.workspaceManager.hiddenState(for: token) != nil,
           !focusLossRescans.heldByWindowId.values.contains(where: { $0.appPIDs.contains(token.pid) })
        {
            requestTargetedFullRescan(for: [token.pid])
        }
        refreshWindowNativeSuppression(
            token: token,
            reason: withdrawn ? .windowWithdrawn : .windowReopened,
            requestRefresh: requestRefresh
        )
        if !withdrawn, let intent = controller.intentLedger.lastIntent(where: { intent in
            guard intent.phase == .pending, case let .appRevealFocus(payload) = intent.kind else { return false }
            return payload.token == token && payload.pendingAppPIDs.isEmpty
        }) {
            controller.windowActionHandler.completeAppRevealFocus(intentId: intent.id)
        }
        return true
    }

    private func refreshWindowNativeSuppression(
        token: WindowToken,
        reason: RefreshReason,
        requestRefresh: Bool
    ) {
        guard let controller, let entry = controller.workspaceManager.entry(for: token) else { return }
        let suppressed = entry.observedState.isNativeSuppressed
        if suppressed {
            if let request = controller.intentLedger.activeManagedRequest, request.token == token {
                _ = controller.cancelManagedFocusRequest(request)
            }
            controller.intentLedger.discardPendingFocus(token)
            let slideAlreadyPlanned = controller.isNiriStrip(entry.workspaceId)
                && controller.niriLayoutHandler.laidOutExclusions[entry.workspaceId]?.contains(token) == true
            if !slideAlreadyPlanned {
                controller.layoutRefreshController.cancelActiveAnimations(for: entry.workspaceId)
            }
        }
        if entry.axRef != nil { controller.axManager.setWindowNativeSuppressed(suppressed, token: token) }
        controller.mouseEventHandler.handleAppVisibilityChanged()
        controller.windowActionHandler.refreshOverviewProjection(affectedWorkspaceIds: [entry.workspaceId])
        if requestRefresh {
            controller.layoutRefreshController.requestVisibilityRefresh(
                reason: reason,
                affectedWorkspaceIds: [entry.workspaceId]
            )
        }
        controller.surfaceReconciler.noteWorldChanged()
    }
}

extension AXEventHandler {
    func handleRemoved(
        pid: pid_t,
        winId: Int,
        axRef: AXWindowRef? = nil,
        callbackGeneration: UInt64? = nil
    ) {
        guard let windowId = UInt32(exactly: winId) else { return }
        if let axRef,
           !acceptsManagedDestroyCallback(
               .init(token: .init(pid: pid, windowId: winId), axRef: axRef),
               callbackGeneration: callbackGeneration
           ) { return }
        AXWindowService.invalidateCachedTitle(windowId: windowId)
        rejectDeferredReplacement(windowId: windowId)
        removeDeferredCreatedWindow(windowId)
        handleWindowDestroyed(
            windowId: windowId,
            pidHint: pid,
            expectedWindow: axRef,
            callbackGeneration: callbackGeneration,
            evidence: .transientLifecycle
        )
    }

    private func acceptsManagedDestroyCallback(
        _ identity: AXManagedWindowIdentity, callbackGeneration: UInt64?
    ) -> Bool {
        let token = identity.token
        let axRef = identity.axRef
        let windowId = UInt32(token.windowId)
        switch managedWindowDestroyDisposition(windowId: token.windowId, axRef: axRef) {
        case .current:
            return true
        case .stale:
            recordStaleDestroyCallback(identity, callbackGeneration: callbackGeneration)
            return false
        case let .waitingIdentityRebindTarget(
            retryGeneration,
            oldWindow,
            newWindow
        ):
            guard cancelDestroyedWaitingManagedWindowIdentityRebind(
                windowId: windowId,
                retryGeneration: retryGeneration,
                oldWindow: oldWindow,
                newWindow: newWindow,
                axRef: axRef
            ) else {
                requestTargetedFullRescan(for: [oldWindow.token.pid, newWindow.token.pid])
                return false
            }
            discardDestroyedIdentityRebindTarget(identity, callbackGeneration: callbackGeneration)
            requestTargetedFullRescan(for: [oldWindow.token.pid, newWindow.token.pid])
            return false
        case let .pendingIdentityRebindTarget(
            retryGeneration,
            executionOwner,
            oldWindow,
            newWindow
        ):
            if deferDestroyedPendingManagedWindowIdentityRebind(
                execution: .init(
                    windowId: windowId,
                    generation: retryGeneration,
                    executionOwner: executionOwner
                ),
                oldWindow: oldWindow,
                newWindow: newWindow,
                axRef: axRef
            ) {
                discardDestroyedIdentityRebindTarget(identity, callbackGeneration: callbackGeneration)
                requestTargetedFullRescan(for: [oldWindow.token.pid, newWindow.token.pid])
                return false
            }
            requestTargetedFullRescan(for: [oldWindow.token.pid, newWindow.token.pid])
            return false
        }
    }

    private func recordStaleDestroyCallback(
        _ identity: AXManagedWindowIdentity, callbackGeneration: UInt64?
    ) {
        _ = (identity, callbackGeneration)
    }

    private func discardDestroyedIdentityRebindTarget(
        _ identity: AXManagedWindowIdentity, callbackGeneration: UInt64?
    ) {
        _ = callbackGeneration
        let token = identity.token
        let windowId = UInt32(token.windowId)
        AXWindowService.invalidateCachedTitle(windowId: windowId)
        discardCreatePlacementContext(windowId: windowId)
    }

    func handleRemoved(token: WindowToken) {
        handleRemoved(token: token, evidence: .transientLifecycle)
    }

    func handleRemoved(
        token: WindowToken, evidence: WindowDestroyEvidence, destroyedAXWindow: AXWindowRef? = nil
    ) {
        guard let controller else { return }
        guard let entry = controller.workspaceManager.entry(for: token) else {
            discardRemovedWindowRuntimeState(token)
            scheduleWindowRuleReevaluationIfNeeded(targets: [.pid(token.pid)])
            return
        }

        if handleNativeFullscreenDestroy(token, evidence: evidence) {
            discardRemovedWindowRuntimeState(token)
            return
        }

        let recovery = prepareManagedWindowRemoval(entry, destroyedAXWindow: destroyedAXWindow)
        retireManagedWindow(
            entry,
            reason: .destroyed(
                shouldRecoverFocus: recovery.shouldRecoverFocus,
                allowsPreferredRecoveryToken: recovery.prefersLayoutFocus
            )
        )
        scheduleWindowRuleReevaluationIfNeeded(targets: [.pid(token.pid)])
    }

    private func discardRemovedWindowRuntimeState(_ token: WindowToken) {
        clearTerminalFrameFailure(windowId: token.windowId)
        if let windowId = UInt32(exactly: token.windowId) {
            cancelCreatedWindowRetry(windowId: windowId)
        }
        guard let controller else { return }
        if controller.workspaceManager.entry(forWindowId: token.windowId) == nil {
            controller.axManager.removeWindowLedgerState(pid: token.pid, windowId: token.windowId)
            controller.axManager.bindManagedWindows(
                controller.workspaceManager.entries(forPid: token.pid)
            )
        }
        requestTargetedFullRescan(for: [token.pid])
    }

    private func prepareManagedWindowRemoval(
        _ entry: WindowState, destroyedAXWindow: AXWindowRef?
    ) -> (shouldRecoverFocus: Bool, prefersLayoutFocus: Bool) {
        guard let controller else { return (false, false) }
        let manager = controller.workspaceManager
        let shouldRecoverFocus = manager.nativeManagedFocusToken == entry.token
        let closeRecoveryArmed: Bool
        if shouldRecoverFocus {
            closeRecoveryArmed = beginWindowCloseFocusRecovery(
                in: entry.workspaceId,
                closedToken: entry.token
            )
        } else {
            _ = activeWindowCloseFocusRecoveryWorkspaceId()
            closeRecoveryArmed = false
        }
        guard let monitor = manager.monitor(for: entry.workspaceId),
              manager.activeWorkspace(on: monitor.id)?.id == entry.workspaceId
        else {
            return (shouldRecoverFocus, closeRecoveryArmed)
        }
        if let current = entry.axRef,
           destroyedAXWindow.map({ sameAXWindowIdentity(current, $0) }) != true,
           controller.niriEngine?.findNode(for: entry.token, in: entry.workspaceId)?.isHiddenInTabbedMode != true
        {
            controller.layoutRefreshController.startWindowCloseAnimation(entry: entry, monitor: monitor)
        }
        if closeRecoveryArmed, entry.mode == .tiling,
           let previous = manager.focusSession.windowFocusHistory.first(where: { $0 != entry.token }),
           let floating = manager.entry(for: previous),
           floating.workspaceId == entry.workspaceId, floating.mode == .floating,
           controller.isManagedWindowDisplayable(floating)
        {
            manager.rememberFocus(previous, in: entry.workspaceId)
            return (shouldRecoverFocus, false)
        }
        return (shouldRecoverFocus, closeRecoveryArmed)
    }
}

@MainActor
extension AXEventHandler {
    func retainPreparedWindowSubscription(_ windowId: UInt32) {
        preparedWindowSubscriptionRetainCounts[windowId, default: 0] += 1
        noteWindowSubscriptionIdentityChanged()
    }

    func retainPreparedWindowSubscriptions(_ windowIds: [UInt32]) -> Bool {
        guard !windowIds.isEmpty else { return true }
        for windowId in windowIds {
            preparedWindowSubscriptionRetainCounts[windowId, default: 0] += 1
        }
        noteWindowSubscriptionIdentityChanged()
        return windowIds.allSatisfy(hasSuccessfulWindowSubscription)
    }

    @discardableResult
    func releasePreparedWindowSubscription(_ windowId: UInt32) -> Bool {
        guard let count = preparedWindowSubscriptionRetainCounts[windowId] else { return false }
        if count == 1 {
            preparedWindowSubscriptionRetainCounts.removeValue(forKey: windowId)
        } else {
            preparedWindowSubscriptionRetainCounts[windowId] = count - 1
        }
        noteWindowSubscriptionIdentityChanged()
        return true
    }

    @discardableResult
    func releasePreparedWindowSubscriptions(
        _ windowId: UInt32,
        count: Int
    ) -> Bool {
        guard count > 0 else { return false }
        let retainedCount = preparedWindowSubscriptionRetainCounts[windowId] ?? 0
        assert(retainedCount >= count)
        if retainedCount <= count {
            preparedWindowSubscriptionRetainCounts.removeValue(forKey: windowId)
        } else {
            preparedWindowSubscriptionRetainCounts[windowId] = retainedCount - count
        }
        noteWindowSubscriptionIdentityChanged()
        return true
    }

    func releasePreparedWindowSubscriptions(_ windowIds: [UInt32]) {
        guard !windowIds.isEmpty else { return }
        var changed = false
        for windowId in windowIds {
            guard let count = preparedWindowSubscriptionRetainCounts[windowId] else { continue }
            changed = true
            if count == 1 {
                preparedWindowSubscriptionRetainCounts.removeValue(forKey: windowId)
            } else {
                preparedWindowSubscriptionRetainCounts[windowId] = count - 1
            }
        }
        guard changed else { return }
        noteWindowSubscriptionIdentityChanged()
    }

    func noteManagedWindowSubscriptionIdentityChanged() {
        noteWindowSubscriptionIdentityChanged()
    }

    func beginWindowSubscriptionIdentityTransition() {
        windowSubscriptionIdentityRevision &+= 1
    }

    func desiredWindowSubscriptionIds() -> [UInt32] {
        guard let controller else { return [] }
        let windows = controller.workspaceManager.windowQueries
        var ids = Set<UInt32>()
        ids.reserveCapacity(preparedWindowSubscriptionRetainCounts.count + windows.count)
        ids.formUnion(preparedWindowSubscriptionRetainCounts.keys)
        windows.forEachToken { token in
            if let windowId = UInt32(exactly: token.windowId) {
                ids.insert(windowId)
            }
        }
        return ids.sorted()
    }

    var currentWindowSubscriptionRevision: UInt64? {
        lastSuccessfulWindowSubscriptionRevision == windowSubscriptionIdentityRevision
            ? windowSubscriptionIdentityRevision : nil
    }

    func hasSuccessfulWindowSubscription(_ windowId: UInt32) -> Bool {
        let ids = lastSuccessfulWindowSubscriptionIds.span
        for index in ids.indices where ids[index] == windowId {
            return true
        }
        return false
    }

    func refreshWindowSubscriptions() {
        let desiredIds = desiredWindowSubscriptionIds()
        guard !desiredIds.isEmpty else { return }
        guard desiredIds != lastSuccessfulWindowSubscriptionIds
            || lastSuccessfulWindowSubscriptionRevision != windowSubscriptionIdentityRevision
        else {
            return
        }
        guard lastWindowSubscriptionFailureRevision != windowSubscriptionIdentityRevision else { return }

        if lastSuccessfulWindowSubscriptionRevision == windowSubscriptionIdentityRevision {
            beginWindowSubscriptionIdentityTransition()
        }
        guard subscribeToWindows(desiredIds) else {
            lastWindowSubscriptionFailureRevision = windowSubscriptionIdentityRevision
            return
        }

        lastSuccessfulWindowSubscriptionIds = desiredIds
        lastSuccessfulWindowSubscriptionRevision = windowSubscriptionIdentityRevision
        lastWindowSubscriptionFailureRevision = nil
    }

    private func noteWindowSubscriptionIdentityChanged() {
        beginWindowSubscriptionIdentityTransition()
        refreshWindowSubscriptions()
    }
}

extension AXEventHandler {
    func handleWindowTitleChanged(windowId: UInt32, pid: pid_t? = nil) {
        guard let controller else { return }
        let token: WindowToken
        let windowServerTitle: String?
        let surfaceScope: SessionSurfaceInvalidationScope
        if let axToken = pid.map({ WindowToken(pid: $0, windowId: Int(windowId)) }),
           let scope = Self.titleSurfaceScope(for: axToken, controller: controller)
        {
            token = axToken
            windowServerTitle = nil
            surfaceScope = scope
        } else {
            guard case let .exact(resolvedToken, windowInfo) = resolveWindowServerIdentity(windowId),
                  let scope = Self.titleSurfaceScope(for: resolvedToken, controller: controller)
            else {
                return
            }
            token = resolvedToken
            windowServerTitle = windowInfo.title
            surfaceScope = scope
        }
        AXWindowService.invalidateCachedTitle(windowId: windowId)
        controller.surfaceReconciler.noteInvalidation(surfaceScope)
        if let title = windowServerTitle ?? windowTitleProvider(windowId) {
            _ = controller.workspaceManager.updateManagedReplacementTitle(
                title, for: token, barsOnly: surfaceScope == .bars
            )
        }
        let appInfo = controller.appInfoCache.hasCachedInfo(for: token.pid)
            ? controller.appInfoCache.info(for: token.pid) : nil
        let bundleId = appInfo?.bundleId
            ?? controller.workspaceManager.managedReplacementMetadata(for: token)?.bundleId
        if controller.windowRuleEngine.needsTitleReevaluation(for: bundleId, appName: appInfo?.name) {
            scheduleWindowRuleReevaluationIfNeeded(targets: [.window(token)])
        }
    }

    private static func titleSurfaceScope(
        for token: WindowToken, controller: borrowing WMController
    ) -> SessionSurfaceInvalidationScope? {
        let manager = controller.workspaceManager
        guard let parkedWorkspace = manager.withEntry(token, { entry -> WorkspaceDescriptor.ID? in
            guard entry.hiddenState?.workspaceInactive == true, entry.layoutReason == .standard,
                  entry.lifecyclePhase != .replacing, !entry.observedState.isNativeSuppressed,
                  case .external = entry.target
            else { return nil }
            return entry.workspaceId
        }) else { return nil }
        guard let parkedWorkspace,
              manager.isWorkspaceOutsideVisibleSessions(parkedWorkspace),
              !manager.animationDriver.hasMotion(in: parkedWorkspace),
              manager.nativeFullscreenOriginalToken(forCurrentToken: token) == nil,
              !controller.axManager.hasLedgerFrameWrite(for: token.windowId)
        else { return .full }
        let refresh = controller.layoutRefreshController
        guard !refresh.isRefreshQueued, !refresh.workspaceSwipe.hasPresentation,
              !refresh.hasPendingRevealTransaction(for: token.windowId)
        else { return .full }
        return .bars
    }
}
