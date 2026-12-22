// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation

enum FocusedAdmissionAttempt: Equatable {
    case handled
    case admissionPending(WindowAdmissionPendingReason, verifiedManagedParentToken: WindowToken?)
    case admissionRejected(WindowAdmissionRejectionReason, verifiedManagedParentToken: WindowToken?)
    case rejected(verifiedManagedParentToken: WindowToken?)

    var verifiedManagedParentToken: WindowToken? {
        switch self {
        case .handled:
            nil
        case let .admissionPending(_, token),
             let .admissionRejected(_, token),
             let .rejected(token):
            token
        }
    }
}

private enum FocusedCreatePreparationOutcome {
    case prepared(AXEventHandler.PreparedCreate)
    case finished(FocusedAdmissionAttempt)
}

extension AXEventHandler {
    func admitFocusedWindowBeforeExternalFocusFallback(
        identity: AXManagedWindowIdentity,
        facts: ActivationFacts,
        requestDisposition: ActivationRequestDisposition,
        appFullscreen: Bool,
        verifiesSelectedParent: Bool
    )
        -> FocusedAdmissionAttempt
    {
        let token = identity.token
        let axRef = identity.axRef
        guard let controller,
              let windowId = UInt32(exactly: token.windowId)
        else {
            return .rejected(verifiedManagedParentToken: nil)
        }

        let windowInfo = resolveWindowInfo(windowId)
        let verifiedManagedParentToken = verifiesSelectedParent
            ? verifiedSelectedManagedParentToken(for: token, childWindowInfo: windowInfo)
            : nil
        let createPlacementContext = retainedCreatePlacementContext(
            windowId: windowId,
            controller: controller
        )
        let outcome = prepareCreateCandidate(
            windowId: windowId,
            windowInfo: windowInfo,
            fallbackToken: token,
            fallbackAXRef: axRef,
            createPlacementContext: createPlacementContext
        )
        let candidate: PreparedCreate
        switch focusedCreatePreparation(
            outcome, windowId: windowId, verifiedManagedParentToken: verifiedManagedParentToken,
            callbackGeneration: facts.callbackGeneration, controller: controller
        ) {
        case let .prepared(prepared): candidate = prepared
        case let .finished(result): return result
        }
        if rejectMismatchedFocusedCreate(
            candidate,
            expectedToken: token,
            windowId: windowId,
            callbackGeneration: facts.callbackGeneration
        ) {
            return .rejected(verifiedManagedParentToken: nil)
        }

        cancelCreatedWindowRetry(windowId: windowId)
        let focusedActivation = PendingFocusedManagedActivation(
            facts: facts, requestDisposition: requestDisposition, appFullscreen: appFullscreen
        )
        return admitPreparedFocusedCreate(
            candidate, activation: focusedActivation, requestDisposition: requestDisposition,
            verifiedManagedParentToken: verifiedManagedParentToken, controller: controller
        )
    }

    private func admitPreparedFocusedCreate(
        _ candidate: PreparedCreate,
        activation focusedActivation: PendingFocusedManagedActivation,
        requestDisposition: ActivationRequestDisposition,
        verifiedManagedParentToken: WindowToken?,
        controller: WMController
    ) -> FocusedAdmissionAttempt {
        if completeLiveStructuralReplacementCreate(
            candidate,
            focusedActivation: focusedActivation
        ) {
            return finishFocusedCreateAdmission(
                candidate, activation: focusedActivation, requestDisposition: requestDisposition,
                verifiedManagedParentToken: verifiedManagedParentToken, controller: controller
            )
        }
        if shouldDelayManagedReplacementCreate(candidate) {
            enqueueManagedReplacementCreate(
                candidate,
                focusedActivation: focusedActivation
            )
            return .handled
        }

        trackPreparedCreate(candidate, countsAsFocused: true)
        return finishFocusedCreateAdmission(
            candidate, activation: focusedActivation, requestDisposition: requestDisposition,
            verifiedManagedParentToken: verifiedManagedParentToken, controller: controller
        )
    }

    private func focusedCreatePreparation(
        _ outcome: CreatePreparationOutcome,
        windowId: UInt32,
        verifiedManagedParentToken: WindowToken?,
        callbackGeneration: UInt64?,
        controller: WMController
    ) -> FocusedCreatePreparationOutcome {
        switch outcome {
        case let .prepared(prepared):
            return .prepared(prepared)
        case let .alreadyTracked(trackedToken):
            noteManagedWindowSubscriptionIdentityChanged()
            discardCreatePlacementContext(windowId: windowId)
            return .finished(
                controller.workspaceManager.entry(for: trackedToken) == nil
                    ? .rejected(verifiedManagedParentToken: verifiedManagedParentToken)
                    : .handled
            )
        case .identityRebindPending:
            return .finished(.handled)
        case let .pending(_, _, reason):
            return .finished(.admissionPending(reason, verifiedManagedParentToken: verifiedManagedParentToken))
        case let .ignored(_, reason):
            discardCreatePlacementContext(windowId: windowId)
            return .finished(.admissionRejected(reason, verifiedManagedParentToken: verifiedManagedParentToken))
        }
    }

    private func rejectMismatchedFocusedCreate(
        _ candidate: PreparedCreate,
        expectedToken token: WindowToken,
        windowId: UInt32,
        callbackGeneration: UInt64?
    ) -> Bool {
        guard candidate.token != token else { return false }
        releasePreparedWindowSubscription(windowId)
        discardCreatePlacementContext(windowId: windowId)
        return true
    }

    private func finishFocusedCreateAdmission(
        _ candidate: PreparedCreate,
        activation focusedActivation: PendingFocusedManagedActivation,
        requestDisposition: ActivationRequestDisposition,
        verifiedManagedParentToken: WindowToken?,
        controller: WMController
    ) -> FocusedAdmissionAttempt {
        guard let entry = controller.workspaceManager.entry(for: candidate.token) else {
            return .handled
        }

        let targetMonitor = controller.workspaceManager.monitor(for: entry.workspaceId)
        let isWorkspaceActive = targetMonitor.map { monitor in
            controller.workspaceManager.activeWorkspace(on: monitor.id)?.id == entry.workspaceId
        } ?? false

        return completeFocusedManagedAdmission(
            entry: entry,
            isWorkspaceActive: isWorkspaceActive,
            activation: focusedActivation,
            requestDisposition: requestDisposition
        ) ? .handled : .rejected(verifiedManagedParentToken: verifiedManagedParentToken)
    }

    func scheduleFocusedAdmissionReadmit(
        continuation: FocusedAdmissionRetryContinuation,
        axRef: AXWindowRef,
        reason: WindowAdmissionPendingReason
    ) -> Bool {
        let token = continuation.token
        let source = continuation.source
        let observationGeneration = continuation.observationGeneration
        let callbackGeneration = continuation.callbackGeneration
        guard let windowId = UInt32(exactly: token.windowId) else { return false }
        return scheduleAdmissionRetry(
            windowId: windowId,
            expectedToken: token,
            axRef: axRef,
            reason: reason,
            trigger: .focused(
                token: token,
                source: source,
                observationGeneration: observationGeneration,
                callbackGeneration: callbackGeneration
            )
        )
    }

    @discardableResult
    func completeFocusedManagedAdmission(
        entry: WindowState,
        isWorkspaceActive: Bool,
        activation: PendingFocusedManagedActivation,
        requestDisposition: ActivationRequestDisposition,
        bindCurrentPidRequest: Bool = true
    ) -> Bool {
        guard let controller else { return false }
        if shouldSuppressObservedManagedActivation(
            entry: entry,
            requestDisposition: requestDisposition,
            source: activation.source,
            origin: activation.origin,
            observationGeneration: activation.observationGeneration
        ) {
            if case let .conflictsWithPendingRequest(request) = requestDisposition {
                continueManagedFocusRequest(
                    request,
                    source: activation.source,
                    origin: activation.origin,
                    reason: .pendingFocusUnmanagedToken
                )
            }
            return true
        }

        switch requestDisposition {
        case .matchesActiveRequest:
            break
        case let .conflictsWithPendingRequest(request):
            resolveConflictingFocusedAdmission(
                request,
                entry: entry,
                isWorkspaceActive: isWorkspaceActive,
                activation: activation
            )
            return true
        case .unrelatedNoRequest:
            guard acceptsUnrequestedFocusedAdmission(
                entry,
                isWorkspaceActive: isWorkspaceActive,
                activation: activation,
                controller: controller
            ) else { return true }
        }

        handleManagedAppActivation(
            entry: entry,
            isWorkspaceActive: isWorkspaceActive,
            appFullscreen: activation.appFullscreen,
            source: activation.source,
            confirmRequest: true,
            origin: activation.origin,
            activeRequestId: activation.request.requestId,
            bindCurrentPidRequest: bindCurrentPidRequest,
            callbackGeneration: activation.callbackGeneration,
            observationGeneration: activation.observationGeneration
        )
        return true
    }

    private func resolveConflictingFocusedAdmission(
        _ request: ManagedFocusRequest,
        entry: WindowState,
        isWorkspaceActive: Bool,
        activation: PendingFocusedManagedActivation
    ) {
        if shouldHonorObservedFocusOverPendingRequest(
            observedToken: entry.token,
            source: activation.source,
            origin: activation.origin
        ) {
            clearManagedFocusState(
                matching: request.token,
                workspaceId: request.workspaceId
            )
            handleManagedAppActivation(
                entry: entry,
                isWorkspaceActive: isWorkspaceActive,
                appFullscreen: activation.appFullscreen,
                source: activation.source,
                confirmRequest: true,
                origin: activation.origin,
                activeRequestId: nil,
                bindCurrentPidRequest: false,
                callbackGeneration: activation.callbackGeneration,
                observationGeneration: activation.observationGeneration
            )
            return
        }
        continueManagedFocusRequest(
            request,
            source: activation.source,
            origin: activation.origin,
            reason: .pendingFocusUnmanagedToken
        )
    }

    private func acceptsUnrequestedFocusedAdmission(
        _ entry: WindowState,
        isWorkspaceActive: Bool,
        activation: PendingFocusedManagedActivation,
        controller: WMController
    ) -> Bool {
        if activation.origin == .retry,
           controller.workspaceManager.externalFocusToken != entry.token,
           frontmostApplicationPIDProvider() != entry.pid
        {
            return false
        }
        return shouldHandleObservedManagedActivationWithoutPendingRequest(
            source: activation.source,
            origin: activation.origin,
            isWorkspaceActive: isWorkspaceActive
        )
    }
}

extension AXEventHandler {
    struct FrameObservation {
        let generation: UInt64
        let hiddenState: HiddenState?
        let task: Task<Void, Never>
        var needsRequery = false
    }

    struct FrameObservations {
        var query: @MainActor (UInt32) async throws -> WindowServerInfo? = {
            try await SkyLight.shared.queryWindowInfoDeferred(windowIds: [$0])?[$0]
        }

        var nativeDragQuery: @MainActor (UInt32) -> WindowServerInfo? = {
            SkyLight.shared.queryWindowInfoOffMainConnection($0)
        }

        var observedFrame: (@MainActor (borrowing WindowState) -> CGRect?)?
        var byWindowId: [UInt32: FrameObservation] = [:]
        var nextGeneration: UInt64 = 1
        var parkedWindowGeometryRevision: UInt64 = 0
        var watchesNiriReveal = false
    }

    func handleFrameChanged(windowId: UInt32) {
        guard let controller else { return }
        guard !ownsFrameObservationWindow(Int(windowId), controller: controller) else {
            return
        }
        controller.layoutRefreshController.workspaceSwipe.windowFrameChanged(windowId)
        let tracked = controller.workspaceManager.withEntry(forWindowId: Int(windowId)) {
            (mode: $0.mode, hiddenState: $0.hiddenState, workspaceId: $0.workspaceId)
        }
        if tracked?.hiddenState?.workspaceInactive == true {
            frameObservations.parkedWindowGeometryRevision &+= 1
        }
        if let tracked, tracked.mode == .tiling, tracked.hiddenState == nil,
           controller.niriLayoutHandler.hasScrollAnimation(for: tracked.workspaceId)
        {
            return
        }
        if controller.mouseEventHandler.tracksNativeTitleBarDrag(windowId: Int(windowId)) {
            cancelFrameObservation(windowId: windowId)
            applyFrameChange(
                windowId: windowId,
                identity: WindowServerIdentityResolution(
                    windowId: windowId,
                    info: frameObservations.nativeDragQuery(windowId)
                ),
                controller: controller
            )
        } else if frameObservations.byWindowId[windowId] != nil {
            frameObservations.byWindowId[windowId]?.needsRequery = true
        } else {
            startFrameObservation(windowId: windowId, hiddenState: tracked?.hiddenState)
        }
    }

    func cancelFrameObservation(windowId: UInt32) {
        frameObservations.byWindowId.removeValue(forKey: windowId)?.task.cancel()
    }

    func cancelFrameObservations() {
        for observation in frameObservations.byWindowId.values {
            observation.task.cancel()
        }
        frameObservations.byWindowId.removeAll()
    }

    private func ownsFrameObservationWindow(_ windowId: Int, controller: WMController) -> Bool {
        return controller.isOwnedWindow(windowNumber: windowId)
    }

    private func startFrameObservation(windowId: UInt32, hiddenState: HiddenState?) {
        let generation = frameObservations.nextGeneration
        frameObservations.nextGeneration &+= 1
        let query = frameObservations.query
        let task = Task { @MainActor [weak self] in
            let info = try? await query(windowId)
            self?.completeFrameObservation(windowId: windowId, generation: generation, info: info)
        }
        frameObservations.byWindowId[windowId] = FrameObservation(
            generation: generation,
            hiddenState: hiddenState,
            task: task
        )
    }

    private func completeFrameObservation(windowId: UInt32, generation: UInt64, info: WindowServerInfo?) {
        guard let observation = frameObservations.byWindowId[windowId],
              observation.generation == generation
        else { return }
        let hiddenState = observation.hiddenState
        let needsRequery = observation.needsRequery
        frameObservations.byWindowId[windowId] = nil
        guard let controller, !ownsFrameObservationWindow(Int(windowId), controller: controller) else { return }
        let tracked = controller.workspaceManager.withEntry(forWindowId: Int(windowId)) {
            (mode: $0.mode, hiddenState: $0.hiddenState, workspaceId: $0.workspaceId)
        }
        if let tracked, tracked.mode == .tiling, tracked.hiddenState == nil,
           controller.niriLayoutHandler.hasScrollAnimation(for: tracked.workspaceId)
        {
            return
        }
        let isCurrent = tracked?.hiddenState == hiddenState
        if isCurrent {
            applyFrameChange(
                windowId: windowId,
                identity: WindowServerIdentityResolution(windowId: windowId, info: info),
                controller: controller,
                cleanGeneration: needsRequery ? nil : generation
            )
        }
        if !isCurrent || needsRequery {
            startFrameObservation(
                windowId: windowId,
                hiddenState: controller.workspaceManager
                    .withEntry(forWindowId: Int(windowId)) { $0.hiddenState } ?? nil
            )
        }
    }

    private func applyFrameChange(
        windowId: UInt32,
        identity: WindowServerIdentityResolution,
        controller: WMController,
        cleanGeneration: UInt64? = nil
    ) {
        guard case let .exact(windowServerToken, windowInfo) = identity,
              !retryAdmissionForFrameChange(windowId: windowId, windowServerToken: windowServerToken),
              let entry = controller.workspaceManager.entry(for: windowServerToken)
        else {
            return
        }
        if entry.mode == .tiling,
           controller.mouseEventHandler.handleNativeTitleBarDragFrameChanged(for: entry)
        {
            return
        }
        if repairParkedWindowFrame(entry, windowInfo: windowInfo, controller: controller) {
            return
        }
        let focusedObservedFrame = entry.mode == .floating ? nil : observedFrameForFocusedFrameChange(
            windowId: windowId,
            windowServerToken: windowServerToken,
            resolvedToken: windowServerToken
        )

        guard isWindowDisplayable(token: windowServerToken),
              entry.mode == .floating || (!controller.isInteractiveGestureActive
                  && !controller.niriLayoutHandler.hasScrollAnimation(for: entry.workspaceId))
        else {
            return
        }

        applyObservedFrameChange(entry, focusedObservedFrame: focusedObservedFrame, controller: controller)
    }

    private func retryAdmissionForFrameChange(windowId: UInt32, windowServerToken: WindowToken) -> Bool {
        guard let retryState = admissionRetryStateByWindowId[windowId], !retryState.exhausted else { return false }
        guard retryState.expectedToken.map({ $0 == windowServerToken }) ?? true else { return true }
        return retryAdmissionAfterFrameChangeRequiresEarlyReturn(windowId: windowId)
    }

    private func repairParkedWindowFrame(
        _ entry: WindowState,
        windowInfo: WindowServerInfo,
        controller: WMController
    ) -> Bool {
        guard let hiddenState = controller.workspaceManager.hiddenState(for: entry.token) else { return false }
        let observedFrame = ScreenCoordinateSpace.toAppKit(rect: windowInfo.frame)
        if hiddenState.workspaceInactive {
            controller.layoutRefreshController.repairWorkspaceInactivePark(for: entry, observedFrame: observedFrame)
        } else if let side = hiddenState.offscreenSide {
            controller.layoutRefreshController.repairLayoutTransientPark(
                for: entry,
                side: side,
                observedFrame: observedFrame
            )
        }
        return true
    }

    private func applyObservedFrameChange(
        _ entry: WindowState,
        focusedObservedFrame: CGRect?,
        controller: WMController
    ) {
        if entry.mode == .floating {
            if let observation = observedFloatingFrame(for: entry),
               !shouldSuppressFrameChangedRelayout(for: entry, observedFrame: observation.frame)
            {
                updateFloatingWindowGeometryAndMonitorMembership(
                    entry: entry,
                    frame: observation.frame,
                    sampledDisplay: observation.display
                )
            }
            return
        }

        if shouldSuppressFrameChangedRelayout(
            for: entry,
            observedFrame: focusedObservedFrame
        ) {
            return
        }

        let suppressionObservedFrame = focusedObservedFrame
            ?? (controller.axManager.lastAppliedFrame(for: entry.windowId) == nil ? nil : observedFrame(for: entry))
        if suppressionObservedFrame != focusedObservedFrame,
           shouldSuppressFrameChangedRelayout(
               for: entry,
               observedFrame: suppressionObservedFrame
           )
        {
            return
        }

        controller.layoutRefreshController.requestRelayout(
            reason: .axWindowChanged,
            affectedWorkspaceIds: [entry.workspaceId]
        )
    }

    private func shouldSuppressFrameChangedRelayout(
        for entry: WindowState,
        observedFrame: CGRect?
    ) -> Bool {
        guard let controller else { return false }
        return controller.axManager.shouldSuppressFrameChangeRelayout(
            for: entry.windowId,
            observedFrame: observedFrame
        )
    }

    private func observedFrameForFocusedFrameChange(
        windowId: UInt32,
        windowServerToken: WindowToken?,
        resolvedToken: WindowToken?
    ) -> CGRect? {
        guard let controller else { return nil }
        guard let target = controller.workspaceManager.renderableFocusToken,
              let entry = controller.workspaceManager.entry(for: target)
        else { return nil }

        if let windowServerToken {
            guard windowServerToken == target else { return nil }
        } else {
            guard resolvedToken == target,
                  entry.mode == .floating
            else { return nil }
            if needsFocusedAXConfirmationForUnresolvedFrameChange(entry),
               focusedWindowToken(for: target.pid) != target
            {
                return nil
            }
        }

        guard controller.axManager.pendingFrameWrite(for: entry.windowId) == nil else { return nil }
        guard let frame = observedFrame(for: entry) else { return nil }
        return frame
    }

    private func needsFocusedAXConfirmationForUnresolvedFrameChange(_ entry: WindowState) -> Bool {
        guard let controller else { return true }
        return entry.layoutReason == .nativeFullscreen
            || controller.workspaceManager.nativeFullscreenRecord(for: entry.token) != nil
    }

    func observedFrame(for axRef: AXWindowRef) -> CGRect? {
        AXWindowService.framePreferFast(axRef)
            ?? (try? AXWindowService.frame(axRef))
    }

    func observedFrame(for entry: WindowState) -> CGRect? {
        if let observedFrame = frameObservations.observedFrame { return observedFrame(entry) }
        return entry.axRef.flatMap { observedFrame(for: $0) }
    }

    private func observedFloatingFrame(
        for entry: borrowing WindowState
    ) -> ScreenCoordinateSpace.FloatingFrameObservation? {
        if let observedFrame = frameObservations.observedFrame {
            guard let frame = observedFrame(entry) else { return nil }
            return .init(frame: frame, display: nil)
        }
        guard let axRef = entry.axRef else { return nil }
        return AXWindowService.floatingFrameObservation(axRef)
    }
}

@MainActor
extension AXEventHandler {
    func finishManagedWindowIdentityRebind(
        rebind: ManagedWindowIdentityRebind, entry: WindowState, windowId: UInt32,
        directPreparedSubscriptionRetainCount: Int?
    ) {
        let oldWindow = rebind.oldWindow
        let newWindow = rebind.newWindow
        let managedReplacementMetadata = rebind.managedReplacementMetadata
        let admissionHints = rebind.admissionHints
        guard let controller else { return }
        let completesPendingManagedReplacement = admissionRetryStateByWindowId[windowId].map { state in
            guard !state.exhausted,
                  case let .identityRebind(retryOld, retryNew, metadata, _, _, _) = state.trigger
            else {
                return false
            }
            return retryOld.token == oldWindow.token
                && retryNew.token == newWindow.token
                && metadata != nil
        } ?? false
        if let admissionHints {
            _ = controller.workspaceManager.updateAdmissionHints(admissionHints, for: newWindow.token)
        }
        if let workspaceId = managedReplacementMetadata?.workspaceId {
            rekeyManagedReplacementFocusTransaction(
                from: oldWindow.token,
                to: newWindow.token,
                workspaceId: workspaceId
            )
        }

        completeReboundWindowAdmission(
            windowId: windowId, directPreparedSubscriptionRetainCount: directPreparedSubscriptionRetainCount
        )
        let closeProbe = cancelSameAppCloseProbe(
            matchingFocusedToken: oldWindow.token,
            reason: "identity_rebind"
        )
        clearTerminalFrameFailure(windowId: oldWindow.token.windowId)
        admissionQuarantineByWindowId.removeValue(forKey: oldWindow.token.windowId)
        identityAliasesByWindowId.removeValue(forKey: oldWindow.token.windowId)
        AXWindowService.invalidateCachedTitles(windowIds: [UInt32(oldWindow.token.windowId), windowId])
        scheduleWindowRuleReevaluationIfNeeded(targets: [.window(entry.token)])
        traceManagedWindowIdentityRebind(rebind, entry: entry)
        controller.requestWorkspaceBarRefresh()
        controller.surfaceReconciler.noteRestackOccurred()
        if completesPendingManagedReplacement,
           let closeProbe
        {
            handleSameAppCloseProbeDeadline(closeProbe, focusedToken: newWindow.token)
        }
        if oldWindow.token.windowId != newWindow.token.windowId, entry.observedState.isNativeWithdrawn {
            enqueueLifecycleQuery(windowId: windowId, kind: .visibilityChanged(cause: .recheck))
        }
    }

    private func completeReboundWindowAdmission(
        windowId: UInt32, directPreparedSubscriptionRetainCount: Int?
    ) {
        let completedStateSubscriptionIdentityTransition = finishAdmissionRetryAfterTracking(
            windowId: windowId
        )
        discardCreatePlacementContext(windowId: windowId)
        if let directPreparedSubscriptionRetainCount {
            if directPreparedSubscriptionRetainCount > 0 {
                releasePreparedWindowSubscriptions(
                    windowId,
                    count: directPreparedSubscriptionRetainCount
                )
            } else if !completedStateSubscriptionIdentityTransition {
                noteManagedWindowSubscriptionIdentityChanged()
            }
        }
    }

    private func traceManagedWindowIdentityRebind(
        _ rebind: ManagedWindowIdentityRebind, entry: WindowState
    ) {
        _ = (rebind, entry)
    }

    func commitManagedWindowIdentityRebind(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        axRef: AXWindowRef,
        managedReplacementMetadata: ManagedReplacementMetadata?
    ) -> WindowState? {
        guard let controller else { return nil }
        if oldToken.pid != newToken.pid,
           let request = controller.intentLedger.activeManagedRequest,
           case let .awaitingSameAppActivation(sourceToken, _) = request.phase,
           request.token == oldToken || sourceToken == oldToken
        {
            controller.cancelManagedFocusRequestAndRestoreSource(request)
        }
        let rekeyedEntry: WindowState? = controller.withRuntimeFrameJobCancellationSuppressed {
            guard let entry = controller.workspaceManager.rekeyWindow(
                from: oldToken,
                to: newToken,
                newAXRef: axRef,
                managedReplacementMetadata: managedReplacementMetadata
            )
            else {
                return nil
            }

            controller.intentLedger.rekeyManagedRequest(from: oldToken, to: newToken)
            controller.layoutRefreshController.rekeyPendingRevealTransaction(
                from: oldToken,
                to: newToken,
                entry: entry
            )
            controller.layoutRefreshController.rekeyNativeFullscreenRestoredFrameApply(
                from: oldToken,
                to: newToken
            )
            return entry
        }
        if let rekeyedEntry, let frame = managedReplacementMetadata?.readOnlyAdmissionFrame {
            return applyReadOnlyReplacementAdmission(frame: frame, entry: rekeyedEntry, controller: controller)
        }
        return rekeyedEntry
    }

    private func applyReadOnlyReplacementAdmission(
        frame: CGRect, entry: WindowState, controller: WMController
    ) -> WindowState? {
        let manager = controller.workspaceManager
        guard manager.setWindowMode(.floating, for: entry.token) else { return entry }
        manager.updateFloatingGeometry(
            frame: frame,
            for: entry.token,
            referenceMonitor: manager.monitor(for: entry.workspaceId),
            restoreToFloating: true
        )
        controller.layoutRefreshController.requestRelayout(
            reason: .windowRuleReevaluation, affectedWorkspaceIds: [entry.workspaceId], suppressWindowActivation: true
        )
        return manager.entry(for: entry.token)
    }
}

@MainActor
extension AXEventHandler {
    private enum IdentityRebindPreparation {
        case acknowledged(AXManagedWindowRebindAcknowledgement?)
        case failed
    }

    func completeManagedWindowIdentityRebind(
        rebind: ManagedWindowIdentityRebind, execution: AdmissionRetryExecution
    ) async {
        guard let controller else { return }
        var requiresBindingRefresh = false
        defer {
            if requiresBindingRefresh {
                bindCurrentManagedWindows(afterRebinding: rebind.oldWindow, to: rebind.newWindow)
            }
        }
        guard controller.hasStartedServices else {
            retryManagedWindowIdentityRebind(rebind: rebind, execution: execution)
            return
        }
        guard case let .acknowledged(acknowledgement) = await prepareManagedWindowIdentityRebind(
            rebind, controller: controller
        ) else {
            retryManagedWindowIdentityRebind(rebind: rebind, execution: execution)
            return
        }
        guard let rebind = await commitAcknowledgedManagedWindowIdentity(
            rebind: rebind, execution: execution, acknowledgement: acknowledgement, controller: controller
        ) else { return }
        applyManagedWindowIdentityRebindRuntimeState(
            rebind: rebind, acknowledgement: acknowledgement, controller: controller
        )
        requiresBindingRefresh = true
        guard currentManagedWindowIdentityRebindEntry(
            rebind: rebind, execution: execution, acknowledgement: acknowledgement
        ) != nil else {
            rollbackAndRetireManagedIdentityRebind(
                rebind: rebind, execution: execution, acknowledgement: acknowledgement, controller: controller
            )
            return
        }
        if let sizeConstraints = rebind.sizeConstraints {
            controller.workspaceManager.setCachedConstraints(sizeConstraints, for: rebind.newWindow.token)
        }
        await finalizeManagedWindowIdentityRebind(
            rebind: rebind, execution: execution, acknowledgement: acknowledgement, controller: controller
        )
    }

    private func prepareManagedWindowIdentityRebind(
        _ rebind: ManagedWindowIdentityRebind, controller: WMController
    ) async -> IdentityRebindPreparation {
        if let provider = managedWindowIdentityRebindAcknowledgementProvider {
            return await provider(rebind.oldWindow, rebind.newWindow) ? .acknowledged(nil) : .failed
        }
        guard let acknowledgement = await controller.axManager.rebindWindowAsync(
            from: rebind.oldWindow, to: rebind.newWindow
        ) else { return .failed }
        return .acknowledged(acknowledgement)
    }

    private func commitAcknowledgedManagedWindowIdentity(
        rebind: ManagedWindowIdentityRebind, execution: AdmissionRetryExecution,
        acknowledgement: AXManagedWindowRebindAcknowledgement?, controller: WMController
    ) async -> ManagedWindowIdentityRebind? {
        var rebind = rebind
        if rebind.managedReplacementMetadata != nil,
           isCurrentManagedWindowIdentityRebind(rebind: rebind, execution: execution, acknowledgement: acknowledgement)
        {
            let window = rebind.newWindow.axRef
            var observation = if let provider = rebindMinimizationProvider {
                await provider(window)
            } else {
                await acknowledgement?.destinationContext.windowMinimizationAsync(window)
            }
            if let notification = admissionRetryStateByWindowId[execution.windowId]?.rebindMinimization,
               observation.map({ notification.sequence > $0.sequence }) ?? true
            {
                observation = notification
            }
            rebind.minimizedAttribute = observation?.isMinimized ?? rebind.minimizedAttribute
        }
        guard isCurrentManagedWindowIdentityRebind(
                  rebind: rebind, execution: execution, acknowledgement: acknowledgement
              ),
              commitManagedWindowIdentityRebind(
                  from: rebind.oldWindow.token, to: rebind.newWindow.token,
                  axRef: rebind.newWindow.axRef, managedReplacementMetadata: rebind.managedReplacementMetadata
              ) != nil
        else {
            rollbackAndRetireManagedIdentityRebind(
                rebind: rebind, execution: execution, acknowledgement: acknowledgement, controller: controller
            )
            return nil
        }
        return rebind
    }

    func applyManagedWindowIdentityRebindRuntimeState(
        rebind: ManagedWindowIdentityRebind,
        acknowledgement: AXManagedWindowRebindAcknowledgement?, controller: WMController
    ) {
        controller.mouseEventHandler.discardNativeTitleBarDrag(for: rebind.oldWindow.token)
        let retainedParkTarget = controller.axManager.commitFrameApplicationStateForRebind(
            from: rebind.oldWindow, to: rebind.newWindow, acknowledgement: acknowledgement
        )
        if let minimizedAttribute = rebind.minimizedAttribute {
            updateWindowMinimizedState(minimizedAttribute, token: rebind.newWindow.token)
        }
        if let retainedParkTarget {
            controller.axManager.applyParkFramesParallel([retainedParkTarget])
        }
    }

    private func rollbackAndRetireManagedIdentityRebind(
        rebind: ManagedWindowIdentityRebind, execution: AdmissionRetryExecution,
        acknowledgement: AXManagedWindowRebindAcknowledgement?, controller: WMController
    ) {
        if let acknowledgement {
            controller.axManager.rollbackWindowRebind(acknowledgement, newWindow: rebind.newWindow)
        }
        retireManagedIdentityRebindAndRescan(rebind: rebind, execution: execution)
    }

    private func retireManagedIdentityRebindAndRescan(
        rebind: ManagedWindowIdentityRebind, execution: AdmissionRetryExecution
    ) {
        retireStaleManagedWindowIdentityRebind(
            windowId: execution.windowId, retryGeneration: execution.generation,
            executionOwner: execution.executionOwner
        )
        requestTargetedFullRescan(for: [rebind.oldWindow.token.pid, rebind.newWindow.token.pid])
    }

    private func finalizeManagedWindowIdentityRebind(
        rebind: ManagedWindowIdentityRebind, execution: AdmissionRetryExecution,
        acknowledgement: AXManagedWindowRebindAcknowledgement?, controller: WMController
    ) async {
        let finalized = if let provider = managedWindowIdentityRebindFinalizationProvider {
            await provider(rebind.oldWindow, rebind.newWindow)
        } else {
            await controller.axManager.finalizeWindowRebindContextState(
                from: rebind.oldWindow, to: rebind.newWindow, acknowledgement: acknowledgement
            )
        }
        guard finalized else {
            retireManagedIdentityRebindAndRescan(rebind: rebind, execution: execution)
            return
        }
        guard let currentEntry = currentManagedWindowIdentityRebindEntry(
            rebind: rebind, execution: execution, acknowledgement: acknowledgement
        ) else {
            retireManagedIdentityRebindAndRescan(rebind: rebind, execution: execution)
            return
        }
        finishManagedWindowIdentityRebind(
            rebind: rebind, entry: currentEntry, windowId: execution.windowId,
            directPreparedSubscriptionRetainCount: nil
        )
    }
}

@MainActor
extension AXEventHandler {
    func isCurrentManagedWindowIdentityRebind(
        rebind: ManagedWindowIdentityRebind,
        execution: AdmissionRetryExecution,
        acknowledgement: AXManagedWindowRebindAcknowledgement?
    ) -> Bool {
        let oldWindow = rebind.oldWindow
        let newWindow = rebind.newWindow
        let windowId = execution.windowId
        let retryGeneration = execution.generation
        let executionOwner = execution.executionOwner
        guard let controller,
              controller.hasStartedServices,
              !Task.isCancelled,
              newWindow.token.windowId == Int(windowId),
              let state = admissionRetryStateByWindowId[windowId],
              state.generation == retryGeneration,
              state.executionPhase == .running(executionOwner),
              !state.identityRebindTargetDestroyed,
              case let .identityRebind(retryOld, retryNew, _, _, _, _) = state.trigger,
              retryOld.token == oldWindow.token,
              retryNew.token == newWindow.token,
              CFEqual(retryOld.axRef.element, oldWindow.axRef.element),
              CFEqual(retryNew.axRef.element, newWindow.axRef.element),
              let oldEntry = controller.workspaceManager.entry(for: oldWindow.token),
              let oldAXRef = oldEntry.axRef,
              CFEqual(oldAXRef.element, oldWindow.axRef.element),
              oldWindow.token == newWindow.token
              || controller.workspaceManager.entry(for: newWindow.token) == nil,
              isManagedWindowIdentityRebindTargetAlive(pid: newWindow.token.pid)
        else {
            return false
        }
        if let collision = controller.workspaceManager.entry(forWindowId: newWindow.token.windowId),
           collision.token != oldWindow.token
        {
            return false
        }
        if let acknowledgement,
           !controller.axManager.isCurrentWindowRebindAcknowledgement(
               acknowledgement,
               from: oldWindow,
               to: newWindow
           )
        {
            return false
        }
        return true
    }

    func currentManagedWindowIdentityRebindEntry(
        rebind: ManagedWindowIdentityRebind,
        execution: AdmissionRetryExecution,
        acknowledgement: AXManagedWindowRebindAcknowledgement?
    ) -> WindowState? {
        let oldWindow = rebind.oldWindow
        let newWindow = rebind.newWindow
        let windowId = execution.windowId
        let retryGeneration = execution.generation
        let executionOwner = execution.executionOwner
        guard let controller,
              controller.hasStartedServices,
              !Task.isCancelled,
              newWindow.token.windowId == Int(windowId),
              let state = admissionRetryStateByWindowId[windowId],
              state.generation == retryGeneration,
              state.executionPhase == .running(executionOwner),
              !state.identityRebindTargetDestroyed,
              case let .identityRebind(retryOld, retryNew, _, _, _, _) = state.trigger,
              retryOld.token == oldWindow.token,
              retryNew.token == newWindow.token,
              CFEqual(retryOld.axRef.element, oldWindow.axRef.element),
              CFEqual(retryNew.axRef.element, newWindow.axRef.element),
              let entry = controller.workspaceManager.entry(for: newWindow.token),
              let entryAXRef = entry.axRef,
              CFEqual(entryAXRef.element, newWindow.axRef.element),
              controller.workspaceManager.entry(forWindowId: newWindow.token.windowId)?.token == newWindow.token,
              isManagedWindowIdentityRebindTargetAlive(pid: newWindow.token.pid)
        else {
            return nil
        }
        if let acknowledgement,
           !controller.axManager.isCurrentWindowRebindAcknowledgement(
               acknowledgement,
               from: oldWindow,
               to: newWindow
           )
        {
            return nil
        }
        return entry
    }

    func isManagedWindowIdentityRebindTargetAlive(pid: pid_t) -> Bool {
        if let provider = managedWindowIdentityRebindTargetIsAliveProvider {
            return provider(pid)
        }
        return NSRunningApplication(processIdentifier: pid)?.isTerminated == false
    }

    func retireStaleManagedWindowIdentityRebind(
        windowId: UInt32,
        retryGeneration: UInt64,
        executionOwner: UInt64
    ) {
        guard let state = admissionRetryStateByWindowId[windowId],
              state.generation == retryGeneration,
              state.executionPhase == .running(executionOwner)
        else {
            return
        }
        cancelCreatedWindowRetry(windowId: windowId)
        discardDeferredReplacementProtection(windowId: windowId)
    }
}

@MainActor
extension AXEventHandler {
    func handleIntentExpired(
        _ intentId: IntentID,
        deadlineGeneration: UInt64? = nil
    ) {
        guard let controller else { return }
        if let deadlineGeneration,
           !controller.deadlineWheel.consumeExpiration(
               intentId: intentId,
               generation: deadlineGeneration
           )
        {
            return
        }
        guard let intent = controller.intentLedger.openIntent(id: intentId) else { return }

        switch intent.kind {
        case .activateApp,
             .appRevealFocus,
             .replacementFocus:
            _ = controller.intentLedger.markExpired(id: intentId)

        case let .appTerminationFocusRecovery(payload):
            handleAppTerminationFocusRecoveryDeadline(
                intentId: intentId,
                payload: payload
            )

        case let .focusPolicyLease(owner):
            _ = controller.intentLedger.markExpired(id: intentId)
            controller.focusPolicyEngine.handleLeaseDeadlineExpired(owner: owner, intentId: intentId)

        case let .sameAppCloseProbe(payload):
            if hasPendingLifecycleDestruction(payload.focusedToken) {
                lifecycleQueries.deferredCloseProbeExpiration = intentId
                return
            }
            if hasPendingSameAppCloseHandoff(payload.focusedToken) {
                return
            }
            _ = controller.intentLedger.markExpired(id: intentId)
            handleSameAppCloseProbeDeadline(payload)

        case .focusWindow:
            expireManagedFocusIntent(intentId)
        }
    }

    private func expireManagedFocusIntent(_ intentId: IntentID) {
        guard let controller else { return }
        guard let liveRequest = controller.intentLedger.activeManagedRequest(requestId: intentId) else {
            _ = controller.intentLedger.markExpired(id: intentId)
            return
        }
        switch liveRequest.phase {
        case .awaitingSameAppActivation:
            controller.completeSameAppFocusHandoff(liveRequest)
        case .awaitingConfirmation:
            if controller.retryManagedFocusFronting(liveRequest) { return }
            guard controller.intentLedger.activeManagedRequest(
                requestId: liveRequest.requestId
            )?.phase == .awaitingConfirmation else {
                return
            }
            handleAppActivation(
                pid: liveRequest.token.pid,
                source: liveRequest.lastActivationSource ?? .focusedWindowChanged,
                origin: .retry
            )
        }
    }
}

extension AXEventHandler.LifecycleQueries {
    mutating func activate(at index: Int) -> AXEventHandler.LifecycleQuery {
        let request = index == pending.startIndex ? pending.removeFirst() : pending.remove(at: index)
        active = request
        return request
    }

    mutating func nextReadyIndex() -> Int? {
        guard !pending.isEmpty else { return nil }

        waitingWindows.removeAll(keepingCapacity: true)
        for index in pending.indices {
            let query = pending[index]
            guard destructionProbes[query.windowId] == nil, !waitingWindows.contains(query.windowId) else { continue }
            if case .spaceDestroyed = query.kind, let pid = query.destructionIdentity?.token?.pid,
               destructionProbes.values.contains(where: { $0.request.destructionIdentity?.token?.pid == pid })
            {
                waitingWindows.insert(query.windowId)
                continue
            }
            return index
        }
        return nil
    }

    @MainActor
    static func probeAXElement(
        _ axRef: AXWindowRef,
        on worker: Thread?,
        setTimeout: @escaping @Sendable (AXWindowRef, Float) -> AXError = {
            AXUIElementSetMessagingTimeout($0.element, $1)
        },
        readRole: @escaping @Sendable (AXWindowRef) -> AXError = { axRef in
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(axRef.element, kAXRoleAttribute as CFString, &role)
        }
    ) async -> Bool {
        guard let worker else { return false }
        return (try? await worker.runInLoop(timeout: .seconds(AXManager.perAppTimeout)) { job in
            let timeoutResult = setTimeout(axRef, Float(AXManager.perAppTimeout))
            guard timeoutResult == .success else { return timeoutResult == .invalidUIElement }
            defer { _ = setTimeout(axRef, 0) }
            try job.checkCancellation()
            return readRole(axRef) == .invalidUIElement
        }) ?? false
    }
}

extension AXEventHandler {
    func startOrResumeLifecycleDrain() {
        guard lifecycleQueries.task == nil else {
            lifecycleQueries.resumeDrain()
            return
        }
        lifecycleQueries.task = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self {
                let index: Int
                if self.lifecycleQueries.destructionProbes.isEmpty {
                    guard !self.lifecycleQueries.pending.isEmpty else { break }
                    index = self.lifecycleQueries.pending.startIndex
                } else if let ready = self.lifecycleQueries.nextReadyIndex() {
                    index = ready
                } else {
                    await self.waitForLifecycleWork()
                    continue
                }
                let request = self.lifecycleQueries.activate(at: index)
                await self.performLifecycleQuery(request)
            }
            guard !Task.isCancelled else { return }
            self?.lifecycleQueries.task = nil
        }
    }

    private func waitForLifecycleWork() async {
        await withCheckedContinuation { lifecycleQueries.waitingForWork = $0 }
    }

    func deferDestructionForAXProbe(
        _ request: LifecycleQuery, identity: LifecycleIdentity, windowInfo: WindowServerInfo?, observedAtSeq: UInt64
    ) -> Bool {
        guard let axRef = identity.axRef, let token = identity.token else { return false }
        var pending = request
        pending.destructionIdentity = identity
        let sequence = request.sequence

        let windowId = request.windowId
        let probe = lifecycleQueries.probe
        let worker = AppAXContextRegistry.contexts[token.pid]?.axThread
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let invalid = await probe(axRef, worker)
            guard !Task.isCancelled, let self,
                  let current = self.lifecycleQueries.destructionProbes[windowId]?.request,
                  current.sequence == sequence, let identity = current.destructionIdentity
            else { return }
            lifecycleQueries.destructionProbes[windowId] = nil
            applyLifecycleObservation(
                current, identity: identity, observedAtSeq: observedAtSeq, windowInfo: windowInfo,
                closedButRetained: invalid && CFEqual(identity.axRef?.element, axRef.element)
            )
            finishLifecycleQuery(current)
            lifecycleQueries.resumeDrain()
        }
        lifecycleQueries.destructionProbes[windowId] = (pending, task)
        return true
    }
}
