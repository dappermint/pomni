// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension AXEventHandler {
    func makeManagedReplacementMetadata(
        bundleId: String?,
        workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        facts: WindowRuleFacts,
        readOnlyAdmissionFrame: CGRect? = nil
    ) -> ManagedReplacementMetadata {
        ManagedReplacementMetadata(
            bundleId: bundleId,
            workspaceId: workspaceId,
            mode: mode,
            role: facts.ax.role,
            subrole: facts.ax.subrole,
            title: facts.ax.title,
            windowLevel: facts.windowServer?.level,
            parentWindowId: normalizedParentWindowId(facts.windowServer?.parentId),
            frame: facts.windowServer?.frame,
            transientWindowServerEvidence: facts.windowServer?.hasTransientSurfaceEvidence ?? false,
            degradedWindowServerChildEvidence: facts.degradedWindowServerChildEvidence,
            isModal: facts.ax.isModal,
            readOnlyAdmissionFrame: readOnlyAdmissionFrame
        )
    }

    private func normalizedParentWindowId(_ parentWindowId: UInt32?) -> UInt32? {
        guard let parentWindowId, parentWindowId != 0 else { return nil }
        return parentWindowId
    }

    func cachedManagedReplacementMetadata(
        for entry: WindowState,
        fallbackBundleId: String?
    ) -> ManagedReplacementMetadata {
        var metadata = entry.managedReplacementMetadata ?? ManagedReplacementMetadata(
            bundleId: fallbackBundleId,
            workspaceId: entry.workspaceId,
            mode: entry.mode,
            role: nil,
            subrole: nil,
            title: nil,
            windowLevel: nil,
            parentWindowId: nil,
            frame: nil
        )
        metadata.bundleId = metadata.bundleId ?? fallbackBundleId
        metadata.workspaceId = entry.workspaceId
        metadata.mode = entry.mode
        if entry.mode == .floating,
           let floatingFrame = controller?.workspaceManager.floatingState(for: entry.token)?.lastFrame
        {
            metadata.frame = ScreenCoordinateSpace.toWindowServer(rect: floatingFrame)
        } else if let appliedFrame = controller?.axManager.lastAppliedFrame(for: entry.windowId) {
            metadata.frame = ScreenCoordinateSpace.toWindowServer(rect: appliedFrame)
        }
        return metadata
    }

    func overlayWindowServerInfo(
        _ windowInfo: WindowServerInfo?,
        onto metadata: ManagedReplacementMetadata
    ) -> ManagedReplacementMetadata {
        guard let windowInfo else { return metadata }
        var metadata = metadata
        metadata.title = windowInfo.title ?? metadata.title
        metadata.windowLevel = windowInfo.level
        metadata.parentWindowId = normalizedParentWindowId(windowInfo.parentId) ?? metadata.parentWindowId
        if !windowInfo.frame.isNull, !windowInfo.frame.isEmpty {
            metadata.frame = windowInfo.frame
        }
        return metadata
    }

    func managedReplacementFacts(
        for axRef: AXWindowRef,
        pid: pid_t,
        bundleId: String?,
        windowInfo: WindowServerInfo?,
        includeTitle: Bool
    ) -> WindowRuleFacts {
        let app = NSRunningApplication(processIdentifier: pid)
        return WindowRuleFacts(
            appName: app?.localizedName,
            ax: AXWindowService.collectWindowFacts(
                axRef,
                appPolicy: app?.activationPolicy,
                bundleId: bundleId,
                includeTitle: includeTitle
            ).facts,
            sizeConstraints: nil,
            windowServer: windowInfo
        )
    }

    func managedReplacementNeedsLiveAXFacts(
        _ metadata: ManagedReplacementMetadata
    ) -> Bool {
        guard metadata.role != nil, metadata.subrole != nil else {
            return true
        }
        return !managedReplacementHasStructuralAnchor(metadata)
    }

    func managedReplacementCorrelationPolicy(
        for metadata: ManagedReplacementMetadata
    ) -> ManagedReplacementCorrelationPolicy? {
        guard metadata.role != nil,
              metadata.subrole != nil,
              managedReplacementHasStructuralAnchor(metadata)
        else { return nil }
        return .structural
    }

    func managedReplacementMetadataMatches(
        oldToken: WindowToken,
        old: ManagedReplacementMetadata,
        new: ManagedReplacementMetadata,
        newFacts: WindowRuleFacts?
    ) -> Bool {
        if managedReplacementIsDirectFloatingChild(oldToken: oldToken, new: new, newFacts: newFacts) {
            return false
        }

        guard managedReplacementCorrelationPolicy(for: old) != nil,
              managedReplacementCorrelationPolicy(for: new) != nil,
              managedReplacementBundleIdsMatch(old.bundleId, new.bundleId),
              old.workspaceId == new.workspaceId,
              old.role == new.role,
              old.subrole == new.subrole,
              managedReplacementWindowLevelsMatch(old.windowLevel, new.windowLevel)
        else {
            return false
        }

        return managedReplacementStructuralAnchorsMatch(oldToken: oldToken, old: old, new: new)
    }

    private func managedReplacementIsDirectFloatingChild(
        oldToken: WindowToken,
        new: ManagedReplacementMetadata,
        newFacts: WindowRuleFacts?
    ) -> Bool {
        guard new.mode == .floating,
              let oldWindowId = UInt32(exactly: oldToken.windowId),
              new.parentWindowId == oldWindowId
        else {
            return false
        }

        if managedReplacementHasAXChildEvidence(new) {
            return true
        }

        if new.degradedWindowServerChildEvidence {
            return true
        }

        return newFacts?.degradedWindowServerChildEvidence == true
    }

    private func managedReplacementHasAXChildEvidence(_ metadata: ManagedReplacementMetadata) -> Bool {
        if metadata.role == kAXSheetRole as String {
            return true
        }

        guard let subrole = metadata.subrole else {
            return false
        }

        return subrole == kAXDialogSubrole as String
            || subrole == kAXSystemDialogSubrole as String
            || subrole != kAXStandardWindowSubrole as String
    }

    private func managedReplacementHasStructuralAnchor(
        _ metadata: ManagedReplacementMetadata
    ) -> Bool {
        metadata.parentWindowId != nil || metadata.frame != nil
    }

    private func managedReplacementBundleIdsMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs?.lowercased(), rhs?.lowercased()) {
        case let (lhs?, rhs?):
            return lhs == rhs
        default:
            return true
        }
    }

    private func managedReplacementWindowLevelsMatch(_ lhs: Int32?, _ rhs: Int32?) -> Bool {
        guard let lhs, let rhs else { return true }
        return lhs == rhs
    }

    private func managedReplacementStructuralAnchorsMatch(
        oldToken: WindowToken,
        old: ManagedReplacementMetadata,
        new: ManagedReplacementMetadata
    ) -> Bool {
        let framesClose = framesAreCloseForManagedReplacement(old.frame, new.frame)
        let hasFrameEvidence = old.frame != nil && new.frame != nil

        switch (old.parentWindowId, new.parentWindowId) {
        case let (oldParentWindowId?, newParentWindowId?) where oldParentWindowId == newParentWindowId:
            return hasFrameEvidence ? framesClose : true
        case let (_, newParentWindowId?) where UInt32(exactly: oldToken.windowId) == newParentWindowId:
            return framesClose
        case (_?, _?):
            return false
        default:
            return framesClose
        }
    }

    private func framesAreCloseForManagedReplacement(_ lhs: CGRect?, _ rhs: CGRect?) -> Bool {
        guard let lhs, let rhs else { return false }

        return abs(lhs.midX - rhs.midX) <= FrameTolerance.managedReplacementCenter
            && abs(lhs.midY - rhs.midY) <= FrameTolerance.managedReplacementCenter
            && abs(lhs.width - rhs.width) <= FrameTolerance.managedReplacementSize
            && abs(lhs.height - rhs.height) <= FrameTolerance.managedReplacementSize
    }
}

@MainActor
extension AXEventHandler {
    @discardableResult
    func rekeyManagedWindowIdentity(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        windowId: UInt32,
        axRef: AXWindowRef,
        managedReplacementMetadata: ManagedReplacementMetadata? = nil,
        admissionHints: ManagedWindowAdmissionHints? = nil,
        sizeConstraints: WindowSizeConstraints? = nil,
        minimizedAttribute: Bool? = nil,
        preparedSubscriptionRetainContribution: Int = 0,
        focusedAdmissionContinuation: FocusedAdmissionRetryContinuation? = nil
    ) -> ManagedWindowIdentityRebindResult {
        assert(preparedSubscriptionRetainContribution >= 0)
        guard let controller else { return .rejected }
        guard let oldEntry = managedIdentityRebindSource(from: oldToken, to: newToken, controller: controller),
              let oldAXRef = oldEntry.axRef
        else {
            return .rejected
        }
        let rebind = ManagedWindowIdentityRebind(
            oldWindow: .init(token: oldToken, axRef: oldAXRef),
            newWindow: .init(token: newToken, axRef: axRef),
            managedReplacementMetadata: managedReplacementMetadata,
            admissionHints: admissionHints, sizeConstraints: sizeConstraints,
            minimizedAttribute: minimizedAttribute
        )
        let changesRuntimeIdentity = oldToken != newToken
            || !CFEqual(oldAXRef.element, axRef.element)
        let requiresAcknowledgement = changesRuntimeIdentity
            && (controller.hasStartedServices || oldToken.pid != newToken.pid)
        if requiresAcknowledgement {
            let scheduled = scheduleManagedWindowIdentityRebind(
                rebind: rebind,
                preparedSubscriptionRetainContribution: preparedSubscriptionRetainContribution,
                focusedAdmissionContinuation: focusedAdmissionContinuation
            )
            return scheduled ? .pending : .rejected
        }
        guard let rekeyedEntry = commitManagedWindowIdentityRebind(
            from: oldToken,
            to: newToken,
            axRef: axRef,
            managedReplacementMetadata: managedReplacementMetadata
        ) else { return .rejected }
        if let sizeConstraints {
            controller.workspaceManager.setCachedConstraints(sizeConstraints, for: newToken)
        }

        if changesRuntimeIdentity {
            applyManagedWindowIdentityRebindRuntimeState(
                rebind: rebind,
                acknowledgement: nil, controller: controller
            )
            bindCurrentManagedWindows(afterRebinding: rebind.oldWindow, to: rebind.newWindow)
        }
        let entry = controller.workspaceManager.entry(for: newToken) ?? rekeyedEntry
        finishManagedWindowIdentityRebind(
            rebind: rebind,
            entry: entry,
            windowId: windowId,
            directPreparedSubscriptionRetainCount: preparedSubscriptionRetainContribution
        )
        return .committed(entry)
    }

    private func managedIdentityRebindSource(
        from oldToken: WindowToken, to newToken: WindowToken, controller: WMController
    ) -> WindowState? {
        guard let oldEntry = controller.workspaceManager.entry(for: oldToken),
              oldToken == newToken || controller.workspaceManager.entry(for: newToken) == nil
        else {
            return nil
        }
        if let collision = controller.workspaceManager.entry(forWindowId: newToken.windowId),
           collision.token != oldToken
        {
            return nil
        }
        return oldEntry
    }

    func bindCurrentManagedWindows(
        afterRebinding oldWindow: AXManagedWindowIdentity,
        to newWindow: AXManagedWindowIdentity
    ) {
        guard let controller else { return }
        controller.axManager.bindManagedWindows(
            controller.workspaceManager.entries(forPid: oldWindow.token.pid)
        )
        if oldWindow.token.pid != newWindow.token.pid {
            controller.axManager.bindManagedWindows(
                controller.workspaceManager.entries(forPid: newWindow.token.pid)
            )
        }
    }

    func retryManagedWindowIdentityRebind(
        rebind: ManagedWindowIdentityRebind, execution: AdmissionRetryExecution
    ) {
        let oldWindow = rebind.oldWindow
        let newWindow = rebind.newWindow
        let windowId = execution.windowId
        let retryGeneration = execution.generation
        let executionOwner = execution.executionOwner
        guard let controller else { return }
        guard var state = admissionRetryStateByWindowId[windowId],
              state.generation == retryGeneration,
              state.executionPhase == .running(executionOwner)
        else {
            return
        }
        if state.identityRebindTargetDestroyed {
            cancelCreatedWindowRetry(windowId: windowId)
            discardDeferredReplacementProtection(windowId: windowId)
            requestTargetedFullRescan(for: [oldWindow.token.pid, newWindow.token.pid])
            return
        }
        if controller.hasStartedServices,
           !isManagedWindowIdentityRebindTargetAlive(pid: newWindow.token.pid)
        {
            retireStaleManagedWindowIdentityRebind(
                windowId: windowId,
                retryGeneration: retryGeneration,
                executionOwner: executionOwner
            )
            requestTargetedFullRescan(for: [oldWindow.token.pid, newWindow.token.pid])
            return
        }
        state.task = nil
        state.executionPhase = .waiting
        admissionRetryStateByWindowId[windowId] = state
        _ = scheduleManagedWindowIdentityRebind(rebind: rebind, preparedSubscriptionRetainContribution: 0)
    }

    @discardableResult
    private func scheduleManagedWindowIdentityRebind(
        rebind: ManagedWindowIdentityRebind,
        preparedSubscriptionRetainContribution: Int,
        focusedAdmissionContinuation: FocusedAdmissionRetryContinuation? = nil
    ) -> Bool {
        let oldWindow = rebind.oldWindow
        let newWindow = rebind.newWindow
        let managedReplacementMetadata = rebind.managedReplacementMetadata
        let admissionHints = rebind.admissionHints
        let sizeConstraints = rebind.sizeConstraints
        guard let windowId = UInt32(exactly: newWindow.token.windowId) else { return false }
        let scheduled = scheduleAdmissionRetry(
            windowId: windowId,
            expectedToken: newWindow.token,
            axRef: newWindow.axRef,
            reason: .factsDeferred,
            trigger: .identityRebind(
                oldWindow: oldWindow,
                newWindow: newWindow,
                managedReplacementMetadata: managedReplacementMetadata,
                admissionHints: admissionHints,
                sizeConstraints: sizeConstraints,
                minimizedAttribute: rebind.minimizedAttribute
            ),
            preparedSubscriptionRetainContribution: preparedSubscriptionRetainContribution
        )
        if scheduled, let focusedAdmissionContinuation {
            _ = retainFocusedAdmissionContinuation(
                focusedAdmissionContinuation,
                windowId: windowId
            )
        }
        return scheduled
    }
}

extension AXEventHandler {
    @discardableResult
    func restoreManagedWindowFromNativeFullscreen(_ entry: WindowState) -> Bool {
        guard let controller else { return false }
        let hadRecord = controller.workspaceManager.nativeFullscreenRecord(for: entry.token) != nil
        guard hadRecord || controller.workspaceManager.layoutReason(for: entry.token) == .nativeFullscreen else {
            return false
        }
        let restored = controller.workspaceManager.restoreNativeFullscreenRecord(for: entry.token) || hadRecord
        if restored {
            controller.layoutRefreshController.markNativeFullscreenRestoredForFrameApply(entry.token)
        }
        return restored
    }

    @discardableResult
    func suspendManagedWindowForNativeFullscreen(_ entry: WindowState) -> Bool {
        guard let controller else { return false }
        let changed = controller.workspaceManager.markNativeFullscreenSuspended(entry.token)
        if changed {
            requestNativeFullscreenRelayout(for: entry.token, fallback: entry.workspaceId)
        }
        return changed
    }

    private func requestNativeFullscreenRelayout(
        for token: WindowToken,
        fallback workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let controller else { return }
        controller.layoutRefreshController.requestImmediateRelayout(
            reason: .appActivationTransition,
            affectedWorkspaceIds: [
                controller.workspaceManager.workspace(for: token) ?? workspaceId
            ]
        )
    }

    func handleNativeFullscreenDestroy(
        _ token: WindowToken,
        evidence: WindowDestroyEvidence
    ) -> Bool {
        guard evidence == .transientLifecycle else { return false }
        guard let controller,
              let entry = controller.workspaceManager.entry(for: token)
        else {
            return false
        }

        let record = controller.workspaceManager.nativeFullscreenRecord(for: token)
        guard record == nil ? shouldPreserveNativeFullscreenDestroy(entry) : record?.currentToken == token else {
            return false
        }
        let ownsNativeFocus = record == nil || controller.workspaceManager.externalFocusToken == token

        clearManagedFocusState(
            matching: token,
            workspaceId: entry.workspaceId,
            preservesExternalFocusIdentity: ownsNativeFocus
        )
        _ = controller.workspaceManager.markNativeFullscreenSuspended(
            entry.token, ownsNativeFocus: ownsNativeFocus
        )
        requestNativeFullscreenRelayout(for: token, fallback: entry.workspaceId)
        return true
    }

    private func shouldPreserveNativeFullscreenDestroy(_ entry: WindowState) -> Bool {
        guard let controller else { return false }
        guard entry.mode == .tiling else { return false }
        guard controller.workspaceManager.nativeManagedFocusToken == entry.token else { return false }
        if entry.observedState.isNativeFullscreen {
            return true
        }
        if controller.workspaceManager.isWindowOnObservedNativeFullscreenSpace(entry.windowId) {
            return true
        }
        guard let axRef = entry.axRef else { return false }
        return AXWindowService.isFullscreenAttributeSet(axRef)
    }
}

extension AXEventHandler {
    private func isTiledInActiveLayout(_ entry: WindowState) -> Bool {
        guard let controller, entry.mode == .tiling else { return false }
        return controller.niriEngine?.findNode(for: entry.token, in: entry.workspaceId) != nil
    }

    private func shouldDeferSameAppActivationForCloseProbe(
        entry observedEntry: WindowState,
        requestDisposition: ActivationRequestDisposition,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        observationGeneration: UInt64
    ) -> Bool {
        guard source == .focusedWindowChanged, origin == .external else { return false }
        guard case .unrelatedNoRequest = requestDisposition else { return false }
        guard let controller else { return false }
        guard !hasRecentMouseFocusIntent(for: observedEntry.token) else { return false }
        guard isTiledInActiveLayout(observedEntry) else { return false }

        guard let focusedToken = controller.workspaceManager.selectedManagedToken,
              focusedToken != observedEntry.token,
              focusedToken.pid == observedEntry.pid,
              let focusedEntry = controller.workspaceManager.entry(for: focusedToken),
              isTiledInActiveLayout(focusedEntry)
        else {
            return false
        }

        deferSameAppCloseProbe(
            focusedToken: focusedToken,
            focusedWorkspaceId: focusedEntry.workspaceId,
            observedToken: observedEntry.token,
            source: source,
            observationGeneration: observationGeneration
        )
        return true
    }

    func shouldSuppressObservedManagedActivation(
        entry observedEntry: WindowState,
        requestDisposition: ActivationRequestDisposition,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        observationGeneration: UInt64
    ) -> Bool {
        if hasRecentMouseFocusIntent(for: observedEntry.token) {
            clearManagedReplacementFocusTransaction(
                for: managedReplacementFocusKey(
                    pid: observedEntry.pid,
                    workspaceId: observedEntry.workspaceId
                ),
                reason: "mouse_focus_intent"
            )
            return false
        }

        if shouldSuppressObservedActivationDuringManagedReplacementFocusTransaction(
            entry: observedEntry,
            requestDisposition: requestDisposition,
            source: source,
            origin: origin
        ) {
            return true
        }

        if shouldDeferSameAppActivationForCloseProbe(
            entry: observedEntry,
            requestDisposition: requestDisposition,
            source: source,
            origin: origin,
            observationGeneration: observationGeneration
        ) {
            return true
        }

        if shouldSuppressObservedActivationDuringWindowCloseRecovery(
            observedToken: observedEntry.token,
            requestDisposition: requestDisposition
        ) {
            return true
        }
        return false
    }

    private func shouldSuppressObservedActivationDuringManagedReplacementFocusTransaction(
        entry observedEntry: WindowState,
        requestDisposition: ActivationRequestDisposition,
        source: ActivationEventSource,
        origin: ActivationCallOrigin
    ) -> Bool {
        let key = managedReplacementFocusKey(pid: observedEntry.pid, workspaceId: observedEntry.workspaceId)
        guard let transaction = managedReplacementFocusTransaction(
            for: observedEntry.token,
            workspaceId: observedEntry.workspaceId
        ) else { return false }

        guard case .unrelatedNoRequest = requestDisposition else {
            if !transaction.protects(observedEntry.token) {
                clearManagedReplacementFocusTransaction(for: key, reason: "managed_focus_request")
            }
            return false
        }

        guard source == .focusedWindowChanged else {
            clearManagedReplacementFocusTransaction(for: key, reason: "app_activation")
            return false
        }

        guard transaction.suppressesUnrelatedActivation(
            token: observedEntry.token,
            workspaceId: observedEntry.workspaceId
        ) else {
            return false
        }

        cancelSameAppCloseProbe(
            matchingFocusedToken: transaction.anchorToken,
            reason: "managed_replacement_focus_transaction"
        )
        return true
    }

    func finishMouseFocusIntent(_ token: WindowToken) {
        if let controller,
           let entry = controller.workspaceManager.entry(for: token)
        {
            clearManagedReplacementFocusTransaction(
                for: managedReplacementFocusKey(pid: token.pid, workspaceId: entry.workspaceId),
                reason: "mouse_focus_intent"
            )
        }
        if let open = controller?.intentLedger.openSameAppCloseProbe(),
           open.payload.observedToken == token
        {
            cancelSameAppCloseProbe(reason: "mouse_focus_intent")
        }
    }
}

@MainActor
extension AXEventHandler {
    func sameAppFocusCausality(
        pid: pid_t,
        source: ActivationEventSource,
        origin: ActivationCallOrigin,
        focusedToken: WindowToken?
    ) -> SameAppFocusCausality? {
        guard source == .focusedWindowChanged,
              origin == .external,
              let focusedToken,
              let entry = controller?.workspaceManager.entry(for: focusedToken),
              managedWindowTokenUsingCachedIdentity(focusedToken, matchesObservedPid: pid)
        else {
            return nil
        }
        return SameAppFocusCausality(
            focusedToken: focusedToken,
            workspaceId: entry.workspaceId
        )
    }

    func hasPendingManagedReplacementDestroy(_ token: WindowToken) -> Bool {
        guard let workspaceId = controller?.workspaceManager.entry(for: token)?.workspaceId else {
            return false
        }
        return hasPendingManagedReplacementDestroy(token, workspaceId: workspaceId)
    }

    func hasPendingManagedIdentityRebind(
        from token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        admissionRetryStateByWindowId.values.contains { state in
            guard !state.exhausted,
                  !state.identityRebindTargetDestroyed,
                  case let .identityRebind(oldWindow, _, metadata, _, _, _) = state.trigger
            else {
                return false
            }
            let sourceToken = if let source = state.identityRebindSource {
                controller?.workspaceManager.entry(for: source.handle)?.token
            } else {
                oldWindow.token
            }
            return sourceToken == token && metadata?.workspaceId == workspaceId
        }
    }

    func hasPendingSameAppCloseHandoff(
        _ token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        hasPendingManagedReplacementDestroy(token, workspaceId: workspaceId)
            || hasPendingManagedIdentityRebind(from: token, workspaceId: workspaceId)
    }

    func hasPendingSameAppCloseHandoff(_ token: WindowToken) -> Bool {
        guard let workspaceId = controller?.workspaceManager.entry(for: token)?.workspaceId else {
            return false
        }
        return hasPendingSameAppCloseHandoff(token, workspaceId: workspaceId)
    }

    func preservesSameAppFocusCausality(_ causality: SameAppFocusCausality) -> Bool {
        if hasPendingSameAppCloseHandoff(
            causality.focusedToken,
            workspaceId: causality.workspaceId
        ) {
            return true
        }
        guard let controller else { return false }
        if let intent = controller.intentLedger.openReplacementFocusIntent(
            pid: causality.focusedToken.pid,
            workspaceId: causality.workspaceId
        ), case let .replacementFocus(payload) = intent.kind {
            if payload.anchorToken != causality.focusedToken {
                return controller.workspaceManager.entry(for: payload.anchorToken)?.workspaceId
                    == causality.workspaceId
            }
            if !payload.isBurstOpen {
                return false
            }
        }
        return controller.workspaceManager.entry(for: causality.focusedToken)?.workspaceId
            == causality.workspaceId
    }

    func deferSameAppCloseProbe(
        focusedToken: WindowToken,
        focusedWorkspaceId: WorkspaceDescriptor.ID,
        observedToken: WindowToken,
        source: ActivationEventSource,
        observationGeneration: UInt64
    ) {
        guard let controller else { return }
        if let open = controller.intentLedger.openSameAppCloseProbe(),
           open.payload.focusedToken == focusedToken,
           open.payload.observedToken == observedToken
        {
            controller.intentLedger.updateSameAppCloseProbe(id: open.intent.id) { payload in
                payload.observationGeneration = observationGeneration
            }
            if hasPendingSameAppCloseHandoff(focusedToken, workspaceId: focusedWorkspaceId) {
                controller.deadlineWheel.cancel(intentId: open.intent.id)
            }
            return
        }

        cancelSameAppCloseProbe()
        let intent = controller.intentLedger.registerSameAppCloseProbe(
            SameAppCloseProbePayload(
                focusedToken: focusedToken,
                observedToken: observedToken,
                source: source,
                observationGeneration: observationGeneration
            )
        )
        if !hasPendingSameAppCloseHandoff(focusedToken, workspaceId: focusedWorkspaceId) {
            controller.deadlineWheel.schedule(intentId: intent.id, after: Self.sameAppCloseProbeDelay)
        }
    }

    func sameAppCloseProbePayload(
        matchingFocusedToken token: WindowToken
    ) -> SameAppCloseProbePayload? {
        guard let open = controller?.intentLedger.openSameAppCloseProbe(),
              open.payload.focusedToken == token
        else {
            return nil
        }
        return open.payload
    }

    func handleSameAppCloseProbeDeadline(
        _ payload: SameAppCloseProbePayload,
        focusedToken: WindowToken? = nil
    ) {
        guard let controller else { return }
        let focusedToken = focusedToken ?? payload.focusedToken
        guard controller.workspaceManager.selectedManagedToken == focusedToken,
              controller.workspaceManager.entry(for: focusedToken) != nil,
              controller.intentLedger.activeManagedRequest == nil
        else {
            return
        }
        handleAppActivation(
            pid: payload.observedToken.pid,
            source: payload.source,
            origin: .probe,
            causalObservationGeneration: payload.observationGeneration
        )
    }

    @discardableResult
    func cancelSameAppCloseProbe(
        matchingFocusedToken token: WindowToken? = nil,
        reason _: String = "cancel"
    ) -> SameAppCloseProbePayload? {
        guard let controller,
              let open = controller.intentLedger.openSameAppCloseProbe()
        else {
            return nil
        }
        if let token, open.payload.focusedToken != token {
            return nil
        }
        _ = controller.intentLedger.cancel(id: open.intent.id)
        controller.deadlineWheel.cancel(intentId: open.intent.id)
        return open.payload
    }

    func holdSameAppCloseProbe(matchingFocusedToken token: WindowToken) {
        guard let controller,
              let open = controller.intentLedger.openSameAppCloseProbe(),
              open.payload.focusedToken == token
        else {
            return
        }
        controller.deadlineWheel.cancel(intentId: open.intent.id)
    }
}

extension AXEventHandler {
    func structuralReplacementMatch(
        token: WindowToken, candidate: ManagedReplacementCandidateFacts,
        capturedInventory: CapturedWindowServerInventory? = nil
    ) -> StructuralReplacementMatch? {
        guard let controller,
              let fallbackWorkspaceId = controller.activeWorkspace()?.id
              ?? controller.workspaceManager.primaryWorkspace()?.id
              ?? controller.workspaceManager.workspaces.first?.id
        else { return nil }
        let baseMetadata = makeManagedReplacementMetadata(
            bundleId: candidate.bundleId, workspaceId: fallbackWorkspaceId,
            mode: candidate.mode, facts: candidate.facts
        )
        guard managedReplacementCorrelationPolicy(for: baseMetadata) != nil else { return nil }
        var search = StructuralReplacementSearch(
            handler: self, candidate: candidate, capturedInventory: capturedInventory, baseMetadata: baseMetadata
        )
        guard visitPendingReplacementDestroys(pid: token.pid, visit: { search.inspectPendingDestroy($0) }) else {
            return nil
        }
        for entry in controller.workspaceManager.entries(forPid: token.pid) where entry.token != token {
            if !search.inspectLiveEntry(entry) { return nil }
        }
        return search.match
    }
}

@MainActor
private struct StructuralReplacementSearch {
    let handler: AXEventHandler
    let candidate: ManagedReplacementCandidateFacts
    let capturedInventory: CapturedWindowServerInventory?
    let baseMetadata: ManagedReplacementMetadata
    private(set) var match: AXEventHandler.StructuralReplacementMatch?
    private var visibleWindowIds: Set<Int>?

    init(
        handler: AXEventHandler, candidate: ManagedReplacementCandidateFacts,
        capturedInventory: CapturedWindowServerInventory?, baseMetadata: ManagedReplacementMetadata
    ) {
        self.handler = handler
        self.candidate = candidate
        self.capturedInventory = capturedInventory
        self.baseMetadata = baseMetadata
    }

    mutating func inspectPendingDestroy(_ destroy: AXEventHandler.PreparedDestroy) -> Bool {
        let metadata = destroy.replacementMetadata
        if matches(metadata, oldToken: destroy.token),
           !recordMatch(token: destroy.token, workspaceId: metadata.workspaceId, source: .pendingDestroy)
        { return false }
        return true
    }

    mutating func inspectLiveEntry(_ entry: WindowState) -> Bool {
        guard capturedInventory != nil || !entry.observedState.isMinimized,
              oldLiveTokenIsInvisible(entry.token)
        else { return true }
        let cachedMetadata = handler.cachedManagedReplacementMetadata(for: entry, fallbackBundleId: candidate.bundleId)
        if matches(cachedMetadata, oldToken: entry.token),
           !recordMatch(token: entry.token, workspaceId: cachedMetadata.workspaceId, source: .liveInvisible)
        { return false }
        if match?.token == entry.token { return true }
        let liveMetadata = handler.overlayWindowServerInfo(windowServerInfo(for: entry.windowId), onto: cachedMetadata)
        if liveMetadata != cachedMetadata,
           matches(liveMetadata, oldToken: entry.token),
           !recordMatch(token: entry.token, workspaceId: liveMetadata.workspaceId, source: .liveInvisible)
        { return false }
        return true
    }

    private mutating func oldLiveTokenIsInvisible(_ token: WindowToken) -> Bool {
        if let capturedInventory {
            if let authoritativeWindowIds = capturedInventory.authoritativeWindowIds {
                return authoritativeWindowIds.contains(token.windowId)
                    && (capturedInventory.authoritativePIDs?.contains(token.pid) ?? true)
                    && capturedInventory.infoByWindowId[token.windowId] == nil
            }
            return !capturedInventory.infoByWindowId.isEmpty
                && capturedInventory.infoByWindowId[token.windowId] == nil
        }
        if visibleWindowIds == nil {
            visibleWindowIds = Set(handler.visibleWindowInfoProvider().map { Int($0.id) })
        }
        guard let visibleWindowIds, !visibleWindowIds.isEmpty else { return false }
        return !visibleWindowIds.contains(token.windowId)
    }

    private func windowServerInfo(for windowId: Int) -> WindowServerInfo? {
        if let capturedInventory { return capturedInventory.infoByWindowId[windowId] }
        return UInt32(exactly: windowId).flatMap(handler.resolveWindowInfo)
    }

    private mutating func recordMatch(
        token: WindowToken, workspaceId: WorkspaceDescriptor.ID,
        source: AXEventHandler.StructuralReplacementMatchSource
    ) -> Bool {
        if let match { return match.token == token }
        match = .init(token: token, workspaceId: workspaceId, source: source)
        return true
    }

    private func matches(_ oldMetadata: ManagedReplacementMetadata, oldToken: WindowToken) -> Bool {
        var newMetadata = baseMetadata
        newMetadata.workspaceId = oldMetadata.workspaceId
        return handler.managedReplacementMetadataMatches(
            oldToken: oldToken, old: oldMetadata, new: newMetadata, newFacts: candidate.facts
        )
    }
}

enum WindowServerIdentityResolution {
    case exact(token: WindowToken, info: WindowServerInfo)
    case mismatched
    case unavailable

    init(windowId: UInt32, info: WindowServerInfo?) {
        guard let info else {
            self = .unavailable
            return
        }
        guard info.id == windowId else {
            self = .mismatched
            return
        }
        self = .exact(token: WindowToken(pid: info.pid, windowId: Int(windowId)), info: info)
    }

    var token: WindowToken? {
        guard case let .exact(token, _) = self else { return nil }
        return token
    }
}

@MainActor
extension AXEventHandler {
    static let createPlacementContextTTL: TimeInterval = 15

    func setup() {
        CGSEventObserver.shared.start()
    }

    func requestTargetedFullRescan(for appPIDs: Set<pid_t>) {
        guard let controller, !appPIDs.isEmpty else { return }
        controller.layoutRefreshController.requestFullRescan(
            reason: .staleFullRescan,
            scope: .targeted(appPIDs: appPIDs, nativeSpaceIds: [])
        )
    }

    func isWorkspaceActive(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard let controller,
              let monitorId = controller.workspaceManager.monitorId(for: workspaceId)
        else {
            return false
        }
        return controller.workspaceManager.activeWorkspace(on: monitorId)?.id == workspaceId
    }

    static func effectivePlacementOrigin(
        _ placementOrigin: WorkspacePlacementOrigin,
        createPlacementContext: WindowCreatePlacementContext?
    ) -> WorkspacePlacementOrigin {
        createPlacementContext == nil ? placementOrigin : .liveCreate
    }

    func captureCreatePlacementContext(windowId: UInt32, spaceId: UInt64) {
        guard let controller else { return }
        guard pendingCreatePlacementContext(for: Int(windowId))?.nativeSpaceMonitorId == nil else { return }
        let nativeSpaceMonitorId = spaceId == 0
            ? nil
            : resolveNativeSpacePlacementMonitorId(spaceId: spaceId, controller: controller)
        _ = retainedCreatePlacementContext(
            windowId: windowId,
            controller: controller,
            nativeSpaceMonitorId: nativeSpaceMonitorId
        )
    }

    func retainedCreatePlacementContext(
        windowId: UInt32,
        controller: WMController,
        nativeSpaceMonitorId: Monitor.ID? = nil
    ) -> WindowCreatePlacementContext {
        if let context = pendingCreatePlacementContext(for: Int(windowId)) {
            guard context.nativeSpaceMonitorId == nil, let nativeSpaceMonitorId else {
                return context
            }
            let mergedContext = WindowCreatePlacementContext(
                nativeSpaceMonitorId: nativeSpaceMonitorId,
                pendingFocusedWorkspaceId: context.pendingFocusedWorkspaceId,
                pendingFocusedMonitorId: context.pendingFocusedMonitorId,
                focusedWorkspaceId: context.focusedWorkspaceId,
                focusedMonitorId: context.focusedMonitorId,
                interactionWorkspaceId: context.interactionWorkspaceId,
                interactionMonitorId: context.interactionMonitorId,
                createdAt: context.createdAt,
                initialPlacementAnchor: context.initialPlacementAnchor
            )
            createPlacementContextsByWindowId[windowId] = mergedContext
            return mergedContext
        }
        pruneExpiredCreatePlacementContexts()
        let context = liveCreatePlacementContext(
            controller: controller,
            nativeSpaceMonitorId: nativeSpaceMonitorId
        )
        createPlacementContextsByWindowId[windowId] = context
        return context
    }

    func liveCreatePlacementContext(
        controller: WMController,
        nativeSpaceMonitorId: Monitor.ID? = nil
    ) -> WindowCreatePlacementContext {
        var initialPlacementAnchor: InitialTabAnchor?
        let focusedWorkspaceId = resolveFocusedPlacementWorkspaceId(
            controller: controller, initialPlacementAnchor: &initialPlacementAnchor
        )
        let interactionMonitorId = controller.workspaceManager.interactionMonitorId
        let interactionWorkspaceId = interactionMonitorId.flatMap {
            controller.workspaceManager.activeWorkspaceOrFirst(on: $0)?.id
        }
        return WindowCreatePlacementContext(
            nativeSpaceMonitorId: nativeSpaceMonitorId,
            pendingFocusedWorkspaceId: controller.workspaceManager.pendingFocusedWorkspaceId,
            pendingFocusedMonitorId: resolvePendingFocusedPlacementMonitorId(controller: controller),
            focusedWorkspaceId: focusedWorkspaceId,
            focusedMonitorId: focusedWorkspaceId.flatMap {
                controller.workspaceManager.monitorId(for: $0)
            },
            interactionWorkspaceId: interactionWorkspaceId,
            interactionMonitorId: interactionMonitorId,
            createdAt: Date(),
            initialPlacementAnchor: initialPlacementAnchor
        )
    }

    private func resolvePendingFocusedPlacementMonitorId(
        controller: WMController
    ) -> Monitor.ID? {
        controller.workspaceManager.pendingFocusedMonitorId
            ?? controller.workspaceManager.pendingFocusedWorkspaceId.flatMap {
                controller.workspaceManager.monitorId(for: $0)
            }
    }

    private func resolveFocusedPlacementWorkspaceId(
        controller: WMController, initialPlacementAnchor: inout InitialTabAnchor?
    ) -> WorkspaceDescriptor.ID? {
        guard let focusedToken = controller.workspaceManager.nativeManagedFocusToken,
              let workspaceId = controller.workspaceManager.workspace(for: focusedToken)
        else {
            if let anchor = activatingTabAnchor, let external = controller.workspaceManager.externalFocusIdentity,
               external.pid == anchor.activatingPID, external.windowId == nil
            {
                initialPlacementAnchor = anchor
            }
            return nil
        }
        if controller.initialPlacementPolicies.canUseFocusedTab {
            initialPlacementAnchor = InitialTabAnchor(token: focusedToken, workspaceId: workspaceId)
        }
        return workspaceId
    }

    private func resolveNativeSpacePlacementMonitorId(
        spaceId: UInt64,
        controller: WMController
    ) -> Monitor.ID? {
        let monitors = controller.workspaceManager.monitors
        let displayId = SkyLight.shared.displayId(forSpaceId: spaceId, among: monitors)
        guard let displayId,
              let monitor = monitors.first(where: { $0.displayId == displayId })
        else {
            return nil
        }

        return monitor.id
    }

    func discardCreatePlacementContext(windowId: UInt32) {
        createPlacementContextsByWindowId.removeValue(forKey: windowId)
    }

    func resetCreatePlacementContextState() {
        createPlacementContextsByWindowId.removeAll()
    }

    func pruneExpiredCreatePlacementContexts(now: Date = Date()) {
        createPlacementContextsByWindowId = createPlacementContextsByWindowId.filter { _, context in
            now.timeIntervalSince(context.createdAt) < Self.createPlacementContextTTL
        }
    }

    func pendingCreatePlacementContext(
        for windowId: Int,
        now: Date = Date()
    ) -> WindowCreatePlacementContext? {
        guard let windowId = UInt32(exactly: windowId) else { return nil }
        guard let context = createPlacementContextsByWindowId[windowId] else { return nil }
        guard now.timeIntervalSince(context.createdAt) < Self.createPlacementContextTTL else {
            createPlacementContextsByWindowId.removeValue(forKey: windowId)
            return nil
        }
        return context
    }

    func discardCreatePlacementContext(for windowId: Int) {
        guard let windowId = UInt32(exactly: windowId) else { return }
        discardCreatePlacementContext(windowId: windowId)
    }

    func recordCreatePlacementTrace(
        token: WindowToken,
        placement: WorkspacePlacementResolution,
        createPlacementContext: WindowCreatePlacementContext?,
        appKitFrame: CGRect?,
        controller: WMController
    ) {
    }

    func resolveWindowInfo(_ windowId: UInt32) -> WindowServerInfo? {
        windowInfoProvider(windowId)
    }

    func resolveWindowInfo(_ windowIds: Set<UInt32>) async throws -> [UInt32: WindowServerInfo] {
        guard !windowIds.isEmpty else { return [:] }
        return try await windowInfoBatchProvider(windowIds) ?? [:]
    }

    func resolveWindowServerIdentity(_ windowId: UInt32) -> WindowServerIdentityResolution {
        WindowServerIdentityResolution(windowId: windowId, info: resolveWindowInfo(windowId))
    }

    func resolveTrackedTokenForDestruction(
        _ windowId: UInt32,
        pidHint: pid_t?,
        identityResolution: WindowServerIdentityResolution
    ) -> WindowToken? {
        guard let controller else { return nil }
        if let hintedToken = pidHint.map({ WindowToken(pid: $0, windowId: Int(windowId)) }),
           controller.workspaceManager.entry(for: hintedToken) != nil
        {
            return hintedToken
        }
        switch identityResolution {
        case let .exact(token, _):
            return controller.workspaceManager.entry(for: token)?.token
        case .mismatched:
            return nil
        case .unavailable:
            return controller.workspaceManager.entry(forWindowId: Int(windowId))?.token
        }
    }

    func resolveAXWindowRef(windowId: UInt32, pid: pid_t) -> AXWindowRef? {
        AXWindowService.axWindowRef(for: windowId, pid: pid)
    }

    func subscribeToWindows(_ windowIds: [UInt32]) -> Bool {
        windowSubscriptionProvider(windowIds)
    }

    func resolveBundleId(_ pid: pid_t) -> String? {
        guard let controller else { return nil }
        return controller.appInfoCache.bundleId(for: pid) ?? NSRunningApplication(processIdentifier: pid)?
            .bundleIdentifier
    }

    func isWindowDisplayable(token: WindowToken) -> Bool {
        guard let controller else { return false }
        guard let entry = controller.workspaceManager.entry(for: token) else {
            return false
        }
        return controller.isManagedWindowDisplayable(entry.token)
    }
}
