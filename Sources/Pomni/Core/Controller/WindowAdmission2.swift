// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension AXEventHandler {
    var activeAdmissionRetryWindowIds: Set<Int> {
        Set(admissionRetryStateByWindowId.keys.map(Int.init))
    }

    func isOwnProcessPid(_ pid: pid_t) -> Bool {
        pid == getpid()
    }

    func scheduleGeometryAdmissionRetry(
        token: WindowToken,
        axRef: AXWindowRef,
        existingEntry: WindowState?,
        placementOrigin: WorkspacePlacementOrigin,
        ruleAuthority: WindowRuleRetryAuthority = .automatic
    ) {
        if let existingEntry {
            scheduleTrackedTilingPromotionRetry(
                token: existingEntry.token,
                axRef: axRef,
                reason: .degenerateGeometry,
                authority: ruleAuthority
            )
        } else if let windowId = UInt32(exactly: token.windowId) {
            scheduleCandidateAdmissionRetry(
                windowId: windowId,
                pid: token.pid,
                axRef: axRef,
                reason: .degenerateGeometry,
                placementOrigin: placementOrigin
            )
        }
    }

    @discardableResult
    func scheduleCandidateAdmissionRetry(
        windowId: UInt32,
        pid: pid_t,
        axRef: AXWindowRef,
        reason: WindowAdmissionPendingReason,
        placementOrigin: WorkspacePlacementOrigin = .liveCreate
    ) -> Bool {
        let token = WindowToken(pid: pid, windowId: Int(windowId))
        return scheduleAdmissionRetry(
            windowId: windowId,
            expectedToken: token,
            axRef: axRef,
            reason: reason,
            trigger: .candidate(
                token: token,
                axRef: axRef,
                placementOrigin: placementOrigin
            )
        )
    }

    @discardableResult
    func scheduleTrackedTilingPromotionRetry(
        token: WindowToken,
        axRef: AXWindowRef,
        reason: WindowAdmissionPendingReason,
        authority: WindowRuleRetryAuthority = .automatic
    ) -> Bool {
        guard let windowId = UInt32(exactly: token.windowId) else { return false }
        return scheduleAdmissionRetry(
            windowId: windowId,
            expectedToken: token,
            axRef: axRef,
            reason: reason,
            trigger: .ruleReevaluation(
                token: token,
                axRef: axRef,
                authority: authority
            )
        )
    }

    func downgradeExplicitRuleApplyRetry(windowId: Int) {
        guard let windowId = UInt32(exactly: windowId),
              var state = admissionRetryStateByWindowId[windowId],
              case let .ruleReevaluation(token, axRef, authority) = state.trigger,
              authority != .automatic
        else {
            return
        }
        state.trigger = .ruleReevaluation(token: token, axRef: axRef)
        admissionRetryStateByWindowId[windowId] = state
    }

    func scheduleAdmissionRetry(
        windowId: UInt32,
        expectedToken: WindowToken?,
        axRef: AXWindowRef? = nil,
        reason: WindowAdmissionPendingReason,
        trigger: AdmissionRetryTrigger,
        preparedSubscriptionRetainContribution: Int = 0
    ) -> Bool {
        assert(preparedSubscriptionRetainContribution >= 0)
        let state = normalizedAdmissionRetryState(windowId: windowId, observedAXRef: axRef)
        if var retainedState = state,
           !retainedState.exhausted,
           retainedState.trigger.priority > trigger.priority
        {
            retainedState.focusedAdmissionContinuation = latestFocusedAdmissionRetryContinuation(
                retainedState.focusedAdmissionContinuation
                    ?? retainedState.trigger.focusedAdmissionContinuation,
                trigger.focusedAdmissionContinuation
            )
            retainedState.preparedSubscriptionRetainCount += preparedSubscriptionRetainContribution
            admissionRetryStateByWindowId[windowId] = retainedState
            return true
        }
        guard isAdmissionRetryEligible(
            windowId: windowId,
            expectedToken: expectedToken,
            trigger: trigger
        ) else {
            cancelCreatedWindowRetry(windowId: windowId)
            discardCreatePlacementContext(windowId: windowId)
            rejectDeferredReplacement(windowId: windowId)
            return false
        }
        let schedule = resolvedAdmissionRetrySchedule(
            state: state,
            proposal: .init(
                expectedToken: expectedToken,
                axRef: axRef,
                reason: reason,
                trigger: trigger,
                preparedSubscriptionRetainContribution: preparedSubscriptionRetainContribution
            )
        )
        if let existingResult = updateExistingAdmissionRetry(
            state,
            schedule: schedule,
            windowId: windowId
        ) {
            return existingResult
        }
        return startNextAdmissionRetry(state: state, schedule: schedule, windowId: windowId)
    }

    @discardableResult
    func retainFocusedAdmissionContinuation(
        _ continuation: FocusedAdmissionRetryContinuation,
        windowId: UInt32
    ) -> Bool {
        guard var state = admissionRetryStateByWindowId[windowId],
              !state.exhausted,
              state.expectedToken.map({ $0 == continuation.token }) ?? true
        else {
            return false
        }
        state.focusedAdmissionContinuation = latestFocusedAdmissionRetryContinuation(
            state.focusedAdmissionContinuation ?? state.trigger.focusedAdmissionContinuation,
            continuation
        )
        admissionRetryStateByWindowId[windowId] = state
        return true
    }

    private func latestFocusedAdmissionRetryContinuation(
        _ current: FocusedAdmissionRetryContinuation?,
        _ incoming: FocusedAdmissionRetryContinuation?
    ) -> FocusedAdmissionRetryContinuation? {
        guard let current else { return incoming }
        guard let incoming else { return current }
        return incoming.observationGeneration >= current.observationGeneration ? incoming : current
    }

    private func isAdmissionRetryEligible(
        windowId: UInt32,
        expectedToken: WindowToken?,
        trigger: AdmissionRetryTrigger
    ) -> Bool {
        guard let controller else { return false }
        let existingEntry = controller.workspaceManager.entry(forWindowId: Int(windowId))
        let permitsTrackedEntry = switch trigger {
        case .ruleReevaluation:
            existingEntry?.token == expectedToken && existingEntry?.mode == .floating
        case let .identityRebind(oldWindow, _, _, _, _, _):
            existingEntry?.token == oldWindow.token
        case .create,
             .candidate,
             .focused:
            false
        }
        return (existingEntry == nil || permitsTrackedEntry)
            && !controller.isOwnedWindow(windowNumber: Int(windowId))
            && (expectedToken.map { !isOwnProcessPid($0.pid) } ?? true)
    }

    private func normalizedAdmissionRetryState(
        windowId: UInt32,
        observedAXRef: AXWindowRef?
    ) -> AdmissionRetryState? {
        guard let state = admissionRetryStateByWindowId[windowId] else { return nil }
        let relation = admissionIncarnationRelation(
            state.axRef,
            observedAXRef,
            windowId: Int(windowId)
        )
        guard relation != .replacement,
              relation != .bindsIdentity || !state.exhausted
        else {
            cancelCreatedWindowRetry(windowId: windowId)
            return nil
        }
        return state
    }

    private func resolvedAdmissionRetrySchedule(
        state: AdmissionRetryState?,
        proposal: AdmissionRetryProposal
    ) -> AdmissionRetrySchedule {
        let expectedToken = proposal.expectedToken
        let axRef = proposal.axRef
        let reason = proposal.reason
        let trigger = proposal.trigger
        let preparedSubscriptionRetainContribution = proposal.preparedSubscriptionRetainContribution
        let preservesPriorTrigger = state.map { $0.trigger.priority > trigger.priority } ?? false
        let retainedFocusedContinuation = state.flatMap {
            $0.focusedAdmissionContinuation ?? $0.trigger.focusedAdmissionContinuation
        }
        let effectiveTrigger = effectiveAdmissionRetryTrigger(
            trigger, previous: state?.trigger, retainsPrevious: preservesPriorTrigger
        )
        let identityRebindSource: ManagedWindowIdentityRebindSource?
        if case let .identityRebind(oldWindow, _, _, _, _, _) = effectiveTrigger {
            identityRebindSource = state?.identityRebindSource
                ?? controller?.workspaceManager.handle(for: oldWindow.token).map {
                    let source = ManagedWindowIdentityRebindSource(
                        handle: $0,
                        requestOrder: nextAdmissionRetryGeneration
                    )
                    nextAdmissionRetryGeneration &+= 1
                    return source
                }
        } else {
            identityRebindSource = nil
        }
        return AdmissionRetrySchedule(
            expectedToken: preservesPriorTrigger
                ? state?.expectedToken ?? expectedToken
                : expectedToken ?? state?.expectedToken,
            axRef: preservesPriorTrigger ? state?.axRef ?? axRef : axRef ?? state?.axRef,
            reason: preservesPriorTrigger ? state?.reason ?? reason : reason,
            trigger: effectiveTrigger,
            identityRebindSource: identityRebindSource,
            focusedAdmissionContinuation: latestFocusedAdmissionRetryContinuation(
                retainedFocusedContinuation,
                trigger.focusedAdmissionContinuation
            ),
            preparedSubscriptionRetainCount: (state?.preparedSubscriptionRetainCount ?? 0)
                + preparedSubscriptionRetainContribution
        )
    }

    private func effectiveAdmissionRetryTrigger(
        _ trigger: AdmissionRetryTrigger, previous: AdmissionRetryTrigger?, retainsPrevious: Bool
    ) -> AdmissionRetryTrigger {
        if retainsPrevious, let previous { return previous }
        guard case let .ruleReevaluation(token, axRef, incoming) = trigger else { return trigger }
        let prior: WindowRuleRetryAuthority = if case let .ruleReevaluation(previousToken, _, authority)? = previous,
                                                 previousToken == token
        {
            authority
        } else {
            .automatic
        }
        let authority: WindowRuleRetryAuthority = incoming == .explicitRuleApply || prior == .explicitRuleApply
            ? .explicitRuleApply : .automatic
        return .ruleReevaluation(token: token, axRef: axRef, authority: authority)
    }

    private func updateExistingAdmissionRetry(
        _ state: AdmissionRetryState?,
        schedule: AdmissionRetrySchedule,
        windowId: UInt32
    ) -> Bool? {
        guard var state else { return nil }
        if state.exhausted {
            // A fresh create lookup uses this record to validate its reply.
            if case .running = state.executionPhase { return false }
            releasePreparedWindowSubscriptions(
                windowId,
                count: state.preparedSubscriptionRetainCount
            )
            state.expectedToken = schedule.expectedToken
            state.axRef = schedule.axRef
            state.reason = schedule.reason
            state.trigger = schedule.trigger
            state.identityRebindSource = schedule.identityRebindSource
            state.focusedAdmissionContinuation = schedule.focusedAdmissionContinuation
            state.preparedSubscriptionRetainCount = 0
            admissionRetryStateByWindowId[windowId] = state
            rejectDeferredReplacement(windowId: windowId)
            return false
        }
        switch state.executionPhase {
        case .waiting:
            guard state.task != nil else { return nil }
        case .queued:
            break
        case .running:
            guard schedule.trigger.priority >= state.trigger.priority else { return true }
            state.task?.cancel()
            let attempt = schedule.trigger.priority == state.trigger.priority
                ? state.attempt + 1
                : state.attempt
            guard attempt <= Self.createdWindowRetryLimit else {
                exhaustAdmissionRetry(state: state, schedule: schedule, windowId: windowId)
                return false
            }
            scheduleAdmissionRetryTask(
                schedule: schedule,
                windowId: windowId,
                attempt: attempt
            )
            return true
        }
        state.expectedToken = schedule.expectedToken
        state.axRef = schedule.axRef
        state.reason = schedule.reason
        state.trigger = schedule.trigger
        state.identityRebindSource = schedule.identityRebindSource
        state.focusedAdmissionContinuation = schedule.focusedAdmissionContinuation
        state.preparedSubscriptionRetainCount = schedule.preparedSubscriptionRetainCount
        admissionRetryStateByWindowId[windowId] = state
        return !state.exhausted
    }

    private func startNextAdmissionRetry(
        state: AdmissionRetryState?,
        schedule: AdmissionRetrySchedule,
        windowId: UInt32
    ) -> Bool {
        let attempt = (state?.attempt ?? 0) + 1
        guard attempt <= Self.createdWindowRetryLimit else {
            exhaustAdmissionRetry(state: state, schedule: schedule, windowId: windowId)
            return false
        }
        scheduleAdmissionRetryTask(
            schedule: schedule,
            windowId: windowId,
            attempt: attempt
        )
        return true
    }

    private func exhaustAdmissionRetry(
        state: AdmissionRetryState?,
        schedule: AdmissionRetrySchedule,
        windowId: UInt32
    ) {
        state?.task?.cancel()
        if let state {
            completeAdmissionRetrySubscriptionOwnership(windowId: windowId, state: state)
        }
        cancelSameAppCloseProbe(
            for: schedule.trigger,
            reason: "identity_rebind_retry_exhausted"
        )
        let generation = state?.generation ?? nextAdmissionRetryGeneration
        admissionRetryStateByWindowId[windowId] = AdmissionRetryState(
            expectedToken: schedule.expectedToken,
            axRef: schedule.axRef,
            reason: schedule.reason,
            attempt: Self.createdWindowRetryLimit,
            generation: generation,
            trigger: schedule.trigger,
            identityRebindSource: schedule.identityRebindSource,
            focusedAdmissionContinuation: schedule.focusedAdmissionContinuation,
            exhausted: true,
            executionPhase: .waiting,
            preparedSubscriptionRetainCount: 0,
            task: nil
        )
        discardCreatePlacementContext(windowId: windowId)
        rejectDeferredReplacement(windowId: windowId)
        if let source = schedule.identityRebindSource {
            resumeQueuedIdentityRebind(for: source.handle)
        }
        recheckExhaustedRetryLater(windowId: windowId)
    }

    private func scheduleAdmissionRetryTask(
        schedule: AdmissionRetrySchedule,
        windowId: UInt32,
        attempt: Int
    ) {
        let generation = nextAdmissionRetryGeneration
        nextAdmissionRetryGeneration &+= 1
        var state = AdmissionRetryState(
            expectedToken: schedule.expectedToken,
            axRef: schedule.axRef,
            reason: schedule.reason,
            attempt: attempt,
            generation: generation,
            trigger: schedule.trigger,
            identityRebindSource: schedule.identityRebindSource,
            focusedAdmissionContinuation: schedule.focusedAdmissionContinuation,
            exhausted: false,
            executionPhase: .waiting,
            preparedSubscriptionRetainCount: schedule.preparedSubscriptionRetainCount,
            task: nil
        )
        state.task = makeAdmissionRetryTask(windowId: windowId, generation: generation)
        admissionRetryStateByWindowId[windowId] = state
        recordAdmissionRetryScheduled(
            schedule,
            windowId: windowId,
            attempt: attempt,
            generation: generation
        )
    }

    private func makeAdmissionRetryTask(
        windowId: UInt32,
        generation: UInt64
    ) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.stabilizationRetryDelay)
            guard !Task.isCancelled,
                  let self,
                  let state = self.admissionRetryStateByWindowId[windowId],
                  state.generation == generation
            else { return }
            self.dispatchAdmissionRetry(windowId: windowId)
        }
    }

    private func recordAdmissionRetryScheduled(
        _ schedule: AdmissionRetrySchedule,
        windowId: UInt32,
        attempt: Int,
        generation: UInt64
    ) {
    }
}

extension AXEventHandler {
    @discardableResult
    func finishAdmissionRetryAfterTracking(windowId: UInt32) -> Bool {
        finishAdmissionRetry(windowId: windowId)
    }

    func finishRuleReevaluationAfterTracking(
        windowId: UInt32,
        wasNewlyManaged: Bool
    ) {
        let completedSubscriptionIdentityTransition = finishAdmissionRetryAfterTracking(
            windowId: windowId
        )
        if wasNewlyManaged, !completedSubscriptionIdentityTransition {
            noteManagedWindowSubscriptionIdentityChanged()
        }
    }

    func finishAdmissionRetryAfterCollision(
        windowId: UInt32,
        token: WindowToken,
        axRef: AXWindowRef
    ) {
        guard let state = admissionRetryStateByWindowId[windowId],
              state.expectedToken.map({ $0 == token }) ?? true,
              state.axRef.map({ CFEqual($0.element, axRef.element) }) ?? true
        else {
            return
        }
        if case .identityRebind = state.trigger { return }
        _ = finishAdmissionRetry(windowId: windowId)
    }

    func ownsFocusedAdmissionRetryExecution(_ execution: AdmissionRetryExecution) -> Bool {
        guard let state = admissionRetryStateByWindowId[execution.windowId],
              state.generation == execution.generation,
              state.executionPhase == .running(execution.executionOwner),
              case let .focused(token, _, _, _) = state.trigger,
              token.windowId == Int(execution.windowId)
        else {
            return false
        }
        return true
    }

    func ownsFocusedAdmissionRetryExecution(
        _ execution: AdmissionRetryExecution,
        matching facts: ActivationFacts
    ) -> Bool {
        guard ownsFocusedAdmissionRetryExecution(execution),
              let state = admissionRetryStateByWindowId[execution.windowId],
              case let .focused(token, source, observationGeneration, callbackGeneration) = state.trigger
        else {
            return false
        }
        return facts.origin == .retry
            && facts.pid == token.pid
            && facts.source == source
            && facts.observationGeneration == observationGeneration
            && facts.callbackGeneration == callbackGeneration
    }

    @discardableResult
    func finishFocusedAdmissionRetryExecution(_ execution: AdmissionRetryExecution) -> Bool {
        guard ownsFocusedAdmissionRetryExecution(execution),
              let state = admissionRetryStateByWindowId.removeValue(forKey: execution.windowId)
        else {
            return false
        }
        state.task?.cancel()
        completeAdmissionRetrySubscriptionOwnership(
            windowId: execution.windowId,
            state: state
        )
        finishDeferredReplacementAfterTracking(windowId: execution.windowId)
        return true
    }

    private func finishAdmissionRetry(windowId: UInt32) -> Bool {
        guard var state = admissionRetryStateByWindowId[windowId] else {
            finishDeferredReplacementAfterTracking(windowId: windowId)
            return false
        }
        if let executionOwner = state.focusedAdmissionReplayExecutionOwner,
           state.executionPhase == .running(executionOwner)
        {
            return false
        }
        state.task?.cancel()
        let completedSubscriptionIdentityTransition = completeAdmissionRetrySubscriptionOwnership(
            windowId: windowId,
            state: state
        )
        state.preparedSubscriptionRetainCount = 0
        finishDeferredReplacementAfterTracking(windowId: windowId)
        guard !state.exhausted,
              let continuation = state.focusedAdmissionContinuation ?? state.trigger.focusedAdmissionContinuation
        else {
            admissionRetryStateByWindowId.removeValue(forKey: windowId)
            return completedSubscriptionIdentityTransition
        }
        let executionOwner = nextAdmissionRetryExecutionOwner
        nextAdmissionRetryExecutionOwner &+= 1
        state.task = nil
        state.trigger = .focused(
            token: continuation.token,
            source: continuation.source,
            observationGeneration: continuation.observationGeneration,
            callbackGeneration: continuation.callbackGeneration
        )
        state.identityRebindSource = nil
        state.focusedAdmissionContinuation = continuation
        state.executionPhase = .running(executionOwner)
        state.focusedAdmissionReplayExecutionOwner = executionOwner
        admissionRetryStateByWindowId[windowId] = state
        let execution = AdmissionRetryExecution(
            windowId: windowId,
            generation: state.generation,
            executionOwner: executionOwner
        )
        requestFocusedAdmissionFacts(continuation: continuation, execution: execution)
        return completedSubscriptionIdentityTransition
    }

    func hasLiveFocusedAdmissionContinuation(for token: WindowToken) -> Bool {
        guard let windowId = UInt32(exactly: token.windowId),
              let state = admissionRetryStateByWindowId[windowId],
              !state.exhausted,
              let continuation = state.focusedAdmissionContinuation
              ?? state.trigger.focusedAdmissionContinuation,
              continuation.token == token,
              isCurrentFocusedAdmissionContinuation(continuation)
        else {
            return false
        }
        switch state.executionPhase {
        case .waiting:
            return state.task != nil
        case .queued:
            return true
        case .running:
            return true
        }
    }

    func cancelTrackedTilingPromotionRetry(windowId: Int) {
        guard let windowId = UInt32(exactly: windowId),
              let state = admissionRetryStateByWindowId[windowId],
              case .ruleReevaluation = state.trigger
        else {
            return
        }
        cancelCreatedWindowRetry(windowId: windowId)
        finishDeferredReplacementAfterTracking(windowId: windowId)
    }

    func retireStaleFocusedAdmissionRetry(pid: pid_t, observationGeneration: UInt64) {
        for windowId in Array(admissionRetryStateByWindowId.keys) {
            guard var state = admissionRetryStateByWindowId[windowId],
                  let continuation = state.focusedAdmissionContinuation
                  ?? state.trigger.focusedAdmissionContinuation,
                  continuation.token.pid == pid,
                  continuation.observationGeneration == observationGeneration
            else {
                continue
            }
            if case .focused = state.trigger {
                cancelCreatedWindowRetry(windowId: windowId)
                finishDeferredReplacementAfterTracking(windowId: windowId)
            } else {
                state.focusedAdmissionContinuation = nil
                admissionRetryStateByWindowId[windowId] = state
            }
        }
    }

    func cleanupAdmissionStateForTerminatedApp(pid: pid_t) {
        let retryWindowIds = admissionRetryStateByWindowId.compactMap { windowId, state -> UInt32? in
            guard state.expectedToken?.pid == pid
                || state.trigger.protectionPIDs.contains(pid)
                || state.axRef.flatMap(AXWindowService.processIdentifier) == pid
                || identityAliasesByWindowId[Int(windowId)]?.contains(pid: pid) == true
                || resolveWindowInfo(windowId).map({ pid_t($0.pid) == pid }) == true
            else {
                return nil
            }
            return windowId
        }
        for windowId in retryWindowIds {
            cleanupAdmissionRetryForTerminatedApp(windowId: windowId, pid: pid)
        }
        pruneDeferredReplacementProtections(forTerminatedPID: pid)

        for windowId in Array(identityAliasesByWindowId.keys) {
            guard var history = identityAliasesByWindowId[windowId] else { continue }
            history.remove(pid: pid)
            if history.isEmpty {
                identityAliasesByWindowId.removeValue(forKey: windowId)
            } else {
                identityAliasesByWindowId[windowId] = history
            }
        }
    }

    private func cleanupAdmissionRetryForTerminatedApp(windowId: UInt32, pid: pid_t) {
        cancelCreatedWindowRetry(windowId: windowId)
        discardCreatePlacementContext(windowId: windowId)
        removeDeferredCreatedWindow(windowId)
        discardDeferredReplacementProtection(windowId: windowId)
    }

    @discardableResult
    func cancelCreatedWindowRetry(windowId: UInt32) -> Int {
        guard let state = admissionRetryStateByWindowId.removeValue(forKey: windowId) else { return 0 }
        state.task?.cancel()
        completeAdmissionRetrySubscriptionOwnership(windowId: windowId, state: state)
        cancelSameAppCloseProbe(for: state.trigger, reason: "identity_rebind_retry_cancelled")
        if let source = state.identityRebindSource {
            resumeQueuedIdentityRebind(for: source.handle)
        }
        return state.preparedSubscriptionRetainCount
    }

    func cancelCreatedWindowRetry(windowId: Int) {
        guard let windowId = UInt32(exactly: windowId) else { return }
        cancelCreatedWindowRetry(windowId: windowId)
    }

    func forgetExhaustedRetriesForVanishedWindows() {
        guard let controller else { return }
        var generations: [UInt32: UInt64] = [:]
        for (windowId, state) in admissionRetryStateByWindowId
            where state.exhausted && state.executionPhase == .waiting
            && controller.workspaceManager.entry(forWindowId: Int(windowId)) == nil
        {
            generations[windowId] = state.generation
        }
        guard !generations.isEmpty else { return }
        let describeWindows = windowInfoBatchProvider
        lifecycleQueries.exhaustedRetrySweep?.cancel()
        lifecycleQueries.exhaustedRetrySweep = Task { @MainActor [weak self] in
            guard let described = try? await describeWindows(Set(generations.keys)), !Task.isCancelled, let self
            else { return }
            for (windowId, generation) in generations where described[windowId] == nil {
                guard let state = admissionRetryStateByWindowId[windowId],
                      state.exhausted, state.generation == generation, state.executionPhase == .waiting,
                      !hasQueuedCreateOrDestroy(windowId: windowId), !deferredCreatedWindowIds.contains(windowId)
                else { continue }
                cancelCGSWindowAdmission(windowId: windowId)
            }
        }
    }

    static let exhaustedRetryRecheckDelay: Duration = .seconds(1)

    func recheckExhaustedRetryLater(windowId: UInt32) {
        guard admissionRetryStateByWindowId[windowId]?.exhausted == true else { return }
        guard lifecycleQueries.exhaustedRetryRecheck == nil else {
            lifecycleQueries.exhaustedRetryRecheckIsStale = true
            return
        }
        scheduleExhaustedRetryRecheck()
    }

    private func scheduleExhaustedRetryRecheck() {
        let sleep = lifecycleQueries.exhaustedRetryRecheckSleeper
        lifecycleQueries.exhaustedRetryRecheck = Task { @MainActor [weak self] in
            try? await sleep(Self.exhaustedRetryRecheckDelay)
            guard !Task.isCancelled, let self else { return }
            lifecycleQueries.exhaustedRetryRecheck = nil
            forgetExhaustedRetriesForVanishedWindows()
            guard lifecycleQueries.exhaustedRetryRecheckIsStale else { return }
            lifecycleQueries.exhaustedRetryRecheckIsStale = false
            scheduleExhaustedRetryRecheck()
        }
    }

    func resetCreatedWindowRetryState() {
        for (windowId, state) in admissionRetryStateByWindowId {
            state.task?.cancel()
            completeAdmissionRetrySubscriptionOwnership(windowId: windowId, state: state)
            cancelSameAppCloseProbe(for: state.trigger, reason: "identity_rebind_retry_reset")
        }
        admissionRetryStateByWindowId.removeAll()
        deferredReplacementProtectionsByWindowId.removeAll()
        cancelFocusLossRescans()
    }

    func cancelSameAppCloseProbe(
        for trigger: AdmissionRetryTrigger,
        reason: String
    ) {
        guard case let .identityRebind(oldWindow, _, _, _, _, _) = trigger else { return }
        cancelSameAppCloseProbe(
            matchingFocusedToken: oldWindow.token,
            reason: reason
        )
    }

    @discardableResult
    func completeAdmissionRetrySubscriptionOwnership(
        windowId: UInt32,
        state: AdmissionRetryState
    ) -> Bool {
        if releasePreparedWindowSubscriptions(
            windowId,
            count: state.preparedSubscriptionRetainCount
        ) {
            return true
        }
        guard case .identityRebind = state.trigger else { return false }
        noteManagedWindowSubscriptionIdentityChanged()
        return true
    }

    func admissionIncarnationRelation(
        _ current: AXWindowRef?,
        _ observed: AXWindowRef?,
        windowId: Int
    ) -> AdmissionIncarnationRelation {
        switch (current, observed) {
        case (nil, nil),
             (_?, nil):
            .same
        case (nil, _?):
            .bindsIdentity
        case let (current?, observed?):
            if CFEqual(current.element, observed.element) {
                .same
            } else if identityAliasesByWindowId[windowId]?.contains(current, and: observed) == true {
                .same
            } else {
                .replacement
            }
        }
    }
}

extension AXEventHandler {
    func retryAdmissionAfterFrameChange(windowId: UInt32) -> Bool {
        dispatchAdmissionRetry(windowId: windowId)
    }

    @discardableResult
    func dispatchAdmissionRetry(windowId: UInt32) -> Bool {
        guard var state = admissionRetryStateByWindowId[windowId], !state.exhausted else { return false }
        switch state.trigger {
        case .create,
             .candidate:
            if case .running = state.executionPhase { return true }
        default: break
        }
        if case .identityRebind = state.trigger {
            if case .running = state.executionPhase { return true }
            guard !state.identityRebindTargetDestroyed,
                  let source = state.identityRebindSource
            else { return false }
            state.task?.cancel()
            state.task = nil
            state.executionPhase = .queued
            admissionRetryStateByWindowId[windowId] = state
            guard activeIdentityRebindsByHandle[source.handle] == nil,
                  oldestIdentityRebind(for: source.handle)?.key == windowId
            else { return true }
            guard let entry = controller?.workspaceManager.entry(for: source.handle),
                  let entryAXRef = entry.axRef,
                  case let .identityRebind(_, newWindow, metadata, hints, constraints, minimizedAttribute) = state
                      .trigger
            else {
                cancelCreatedWindowRetry(windowId: windowId)
                rejectDeferredReplacement(windowId: windowId)
                requestTargetedFullRescan(for: state.trigger.protectionPIDs)
                return true
            }
            state.trigger = .identityRebind(
                oldWindow: AXManagedWindowIdentity(token: entry.token, axRef: entryAXRef),
                newWindow: newWindow,
                managedReplacementMetadata: metadata,
                admissionHints: hints,
                sizeConstraints: constraints,
                minimizedAttribute: minimizedAttribute
            )
        }
        state.task?.cancel()
        let executionOwner = nextAdmissionRetryExecutionOwner
        nextAdmissionRetryExecutionOwner &+= 1
        if let source = state.identityRebindSource {
            activeIdentityRebindsByHandle[source.handle] = executionOwner
        }
        state.executionPhase = .running(executionOwner)
        state.rebindMinimization = nil
        state.task = nil
        admissionRetryStateByWindowId[windowId] = state
        resumeAdmissionRetry(windowId: windowId, state: state, executionOwner: executionOwner)
        return true
    }

    private func oldestIdentityRebind(for handle: WindowHandle) -> (key: UInt32, value: AdmissionRetryState)? {
        var oldest: (key: UInt32, value: AdmissionRetryState)?
        var oldestOrder = UInt64.max
        for (windowId, state) in admissionRetryStateByWindowId {
            guard !state.exhausted, !state.identityRebindTargetDestroyed,
                  let source = state.identityRebindSource, source.handle === handle,
                  source.requestOrder < oldestOrder
            else { continue }
            oldest = (windowId, state)
            oldestOrder = source.requestOrder
        }
        return oldest
    }

    func resumeQueuedIdentityRebind(for handle: WindowHandle) {
        guard activeIdentityRebindsByHandle[handle] == nil,
              let next = oldestIdentityRebind(for: handle),
              next.value.executionPhase == .queued
        else { return }
        dispatchAdmissionRetry(windowId: next.key)
    }

    private func finishIdentityRebindExecution(for handle: WindowHandle, executionOwner: UInt64) {
        guard activeIdentityRebindsByHandle[handle] == executionOwner else { return }
        activeIdentityRebindsByHandle.removeValue(forKey: handle)
        resumeQueuedIdentityRebind(for: handle)
    }

    func retryAdmissionAfterFrameChangeRequiresEarlyReturn(windowId: UInt32) -> Bool {
        guard admissionRetryStateByWindowId[windowId] != nil else { return false }
        let wasTrackedBeforeRetry = controller?.workspaceManager.entry(forWindowId: Int(windowId)) != nil
        return retryAdmissionAfterFrameChange(windowId: windowId) && !wasTrackedBeforeRetry
    }

    private func resumeAdmissionRetry(
        windowId: UInt32,
        state: AdmissionRetryState,
        executionOwner: UInt64
    ) {
        switch state.trigger {
        case .create:
            processCreatedWindow(
                windowId: windowId,
                retryExecution: .init(
                    windowId: windowId, generation: state.generation, executionOwner: executionOwner
                )
            )
        case let .candidate(token, axRef, placementOrigin):
            processCreatedWindow(
                windowId: windowId,
                fallbackToken: token,
                fallbackAXRef: axRef,
                placementOrigin: placementOrigin,
                retryTrigger: state.trigger,
                retryExecution: .init(
                    windowId: windowId, generation: state.generation, executionOwner: executionOwner
                )
            )
        case let .focused(token, source, observationGeneration, callbackGeneration):
            let execution = AdmissionRetryExecution(
                windowId: windowId, generation: state.generation, executionOwner: executionOwner
            )
            requestFocusedAdmissionFacts(
                continuation: .init(
                    token: token,
                    source: source,
                    observationGeneration: observationGeneration,
                    callbackGeneration: callbackGeneration
                ),
                execution: execution
            )
        case .identityRebind:
            resumeIdentityRebindRetry(state: state, executionOwner: executionOwner)
        case .ruleReevaluation:
            resumeRuleReevaluationRetry(windowId: windowId, state: state, executionOwner: executionOwner)
        }
    }

    private func resumeRuleReevaluationRetry(windowId: UInt32, state: AdmissionRetryState, executionOwner: UInt64) {
        guard case let .ruleReevaluation(token, axRef, authority) = state.trigger else { return }
        let execution = AdmissionRetryExecution(
            windowId: windowId,
            generation: state.generation,
            executionOwner: executionOwner
        )
        let task = Task { @MainActor [weak self] in
            guard let self, let controller = self.controller else { return }
            let wantsExplicitApply = self.retryStillWantsExplicitRuleApply(execution, authority: authority)
            let outcome = await controller.reevaluateWindowRules(
                for: [.window(token)],
                context: wantsExplicitApply ? .explicitRuleApply : .automatic,
                stillWantsExplicitApply: {
                    self.retryStillWantsExplicitRuleApply(execution, authority: authority)
                }
            )
            self.finishRuleReevaluationRetry(
                execution: execution,
                identity: .init(token: token, axRef: axRef),
                reason: state.reason,
                stale: outcome.stale
            )
        }
        var activeState = state
        activeState.task = task
        admissionRetryStateByWindowId[windowId] = activeState
    }

    private func resumeIdentityRebindRetry(state: AdmissionRetryState, executionOwner: UInt64) {
        guard case let .identityRebind(
            oldWindow,
            newWindow,
            managedReplacementMetadata,
            admissionHints,
            sizeConstraints,
            minimizedAttribute
        ) = state.trigger else { return }
        guard let windowId = UInt32(exactly: newWindow.token.windowId) else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if let source = state.identityRebindSource {
                    self.finishIdentityRebindExecution(for: source.handle, executionOwner: executionOwner)
                }
            }
            await self.completeManagedWindowIdentityRebind(
                rebind: .init(
                    oldWindow: oldWindow,
                    newWindow: newWindow,
                    managedReplacementMetadata: managedReplacementMetadata,
                    admissionHints: admissionHints,
                    sizeConstraints: sizeConstraints,
                    minimizedAttribute: minimizedAttribute
                ),
                execution: .init(windowId: windowId, generation: state.generation, executionOwner: executionOwner)
            )
        }
        var activeState = state
        activeState.task = task
        admissionRetryStateByWindowId[windowId] = activeState
    }

    func finishRuleReevaluationRetry(
        execution: AdmissionRetryExecution,
        identity: AXManagedWindowIdentity,
        reason: WindowAdmissionPendingReason,
        stale: Bool
    ) {
        let windowId = execution.windowId
        let generation = execution.generation
        let executionOwner = execution.executionOwner
        let token = identity.token
        let axRef = identity.axRef
        guard var state = admissionRetryStateByWindowId[windowId],
              state.generation == generation,
              state.executionPhase == .running(executionOwner),
              case let .ruleReevaluation(retryToken, retryAXRef, authority) = state.trigger,
              retryToken == token,
              CFEqual(retryAXRef.element, axRef.element)
        else {
            return
        }
        state.task = nil
        state.executionPhase = .waiting
        if stale {
            admissionRetryStateByWindowId[windowId] = state
            _ = scheduleTrackedTilingPromotionRetry(token: token, axRef: axRef, reason: reason, authority: authority)
        } else {
            admissionRetryStateByWindowId[windowId] = state
            cancelCreatedWindowRetry(windowId: windowId)
            finishDeferredReplacementAfterTracking(windowId: windowId)
        }
    }

    private func retryStillWantsExplicitRuleApply(
        _ execution: AdmissionRetryExecution, authority: WindowRuleRetryAuthority
    ) -> Bool {
        guard let state = admissionRetryStateByWindowId[execution.windowId],
              state.generation == execution.generation,
              state.executionPhase == .running(execution.executionOwner),
              case let .ruleReevaluation(_, _, current) = state.trigger, current == authority
        else { return false }
        guard authority == .explicitRuleApply else {
            downgradeExplicitRuleApplyRetry(windowId: Int(execution.windowId))
            return false
        }
        return true
    }

    func requestFocusedAdmissionFacts(
        continuation: FocusedAdmissionRetryContinuation,
        execution: AdmissionRetryExecution
    ) {
        let factRequestIssued = handleAppActivation(
            pid: continuation.token.pid,
            source: continuation.source,
            origin: .retry,
            causalObservationGeneration: continuation.observationGeneration,
            callbackGeneration: continuation.callbackGeneration,
            focusedAdmissionRetryExecution: execution
        )
        if !factRequestIssued {
            finishFocusedAdmissionRetryExecution(execution)
        }
    }
}

extension AXEventHandler {
    private struct InitialPlacementAdmission {
        var decision: InitialWindowPlacement?
        var monitorId: Monitor.ID?
    }

    func trackPreparedCreate(_ candidate: PreparedCreate, countsAsFocused: Bool = false) {
        defer { releasePreparedWindowSubscription(candidate.windowId) }
        guard let controller else { return }
        discardCreatePlacementContext(windowId: candidate.windowId)
        let axPid = AXWindowService.processIdentifier(candidate.axRef)
        var placement = InitialPlacementAdmission()
        if let context = candidate.initialPlacementContext {
            placement.decision = controller.initialPlacement(
                for: candidate.token, metadata: candidate.replacementMetadata,
                context: context, resolvedMonitorId: &placement.monitorId
            )
        }

        guard let trackedEntry = admitPreparedCreate(
            candidate, mode: candidate.mode, axPid: axPid,
            placement: placement, controller: controller
        ) else { return }
        let floatingTargetFrame = floatingCreateTarget(candidate, entry: trackedEntry, controller: controller)
        bindPreparedCreate(trackedEntry, floatingTargetFrame: floatingTargetFrame, controller: controller)
        controller.layoutRefreshController.requestRelayout(
            reason: .axWindowCreated,
            affectedWorkspaceIds: [trackedEntry.workspaceId],
            suppressWindowActivation: false
        )
        scheduleWindowRuleReevaluationIfNeeded(targets: [.pid(trackedEntry.pid)])
        finishAdmissionRetryAfterTracking(windowId: candidate.windowId)
    }

    private func shouldApplyFloatingCreateFrameImmediately(
        for workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let controller,
              let monitor = controller.workspaceManager.monitor(for: workspaceId)
        else {
            return false
        }
        return controller.workspaceManager.activeWorkspace(on: monitor.id)?.id == workspaceId
    }

    private func scheduleAXContextWarmup(for pid: pid_t) {
        Task { @MainActor [weak self] in
            await self?.warmAXContextIfNeeded(for: pid)
        }
    }

    private func warmAXContextIfNeeded(for pid: pid_t) async {
        guard let controller,
              controller.hasStartedServices,
              let app = NSRunningApplication(processIdentifier: pid)
        else {
            return
        }
        guard await controller.axManager.ensureContext(for: app, pid: pid),
              controller.hasStartedServices,
              !Task.isCancelled
        else { return }
        controller.axManager.bindManagedWindows(controller.workspaceManager.entries(forPid: pid))
    }

    private func scheduleFloatingCreateFrameApplication(
        _ targetFrame: CGRect,
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let controller else { return }
        let canApplySynchronously = controller.axManager.hasContext(for: token.pid)
        let plannedSeq = controller.workspaceManager.worldSeq

        if canApplySynchronously {
            applyFloatingCreateFrame(
                targetFrame,
                token: token,
                workspaceId: workspaceId,
                plannedSeq: plannedSeq
            )
            if controller.axManager.recentFrameWriteFailure(for: token.windowId) == .contextUnavailable {
                Task { @MainActor [weak self] in
                    guard let self, self.controller?.hasStartedServices == true else { return }
                    await self.warmAXContextIfNeeded(for: token.pid)
                    guard self.controller?.hasStartedServices == true else { return }
                    self.applyFloatingCreateFrame(
                        targetFrame,
                        token: token,
                        workspaceId: workspaceId,
                        plannedSeq: plannedSeq
                    )
                }
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self, self.controller?.hasStartedServices == true else { return }
            await self.warmAXContextIfNeeded(for: token.pid)
            guard self.controller?.hasStartedServices == true else { return }
            self.applyFloatingCreateFrame(
                targetFrame,
                token: token,
                workspaceId: workspaceId,
                plannedSeq: plannedSeq
            )
            if self.controller?.axManager.recentFrameWriteFailure(for: token.windowId) == .contextUnavailable {
                await self.warmAXContextIfNeeded(for: token.pid)
                guard self.controller?.hasStartedServices == true else { return }
                self.applyFloatingCreateFrame(
                    targetFrame,
                    token: token,
                    workspaceId: workspaceId,
                    plannedSeq: plannedSeq
                )
            }
        }
    }

    private func applyFloatingCreateFrame(
        _ targetFrame: CGRect,
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        plannedSeq: UInt64
    ) {
        guard let controller,
              let entry = controller.workspaceManager.entry(for: token),
              let entryAXRef = entry.axRef,
              entry.workspaceId == workspaceId,
              controller.workspaceManager.isSeqCurrent(
                  plannedSeq,
                  for: workspaceId,
                  domains: .layoutCommit
              ),
              shouldApplyFloatingCreateFrameImmediately(for: workspaceId)
        else {
            return
        }

        controller.axManager.forceApplyNextFrame(for: token.windowId)
        controller.axManager.applyFramesParallel([
            .init(pid: token.pid, window: entryAXRef, frame: targetFrame)
        ])
    }

    func consumeActivatingTabAnchor(for token: WindowToken, placement: borrowing NiriInitialPlacement) {
        guard let anchor = activatingTabAnchor, anchor.activatingPID == token.pid,
              anchor.token == placement.anchor, anchor.workspaceId == placement.workspaceId
        else { return }
        activatingTabAnchor = nil
    }

    private func admitPreparedCreate(
        _ candidate: PreparedCreate,
        mode: TrackedWindowMode,
        axPid: pid_t?,
        placement: borrowing InitialPlacementAdmission,
        controller: WMController
    ) -> WindowState? {
        let isMinimized = controller.workspaceManager.entry(for: candidate.token)?.observedState.isMinimized
            ?? candidate.isMinimized
            ?? false
        if isMinimized {
            controller.axManager.setWindowNativeSuppressed(true, token: candidate.token)
        }
        let trackedToken = controller.workspaceManager.addWindow(
            candidate.axRef,
            pid: candidate.token.pid,
            windowId: candidate.token.windowId,
            to: candidate.workspaceId,
            mode: mode,
            ruleEffects: candidate.ruleEffects,
            admissionHints: candidate.admissionHints,
            lifetimeAuthority: .directLifecycle,
            allowsNativeFocusAdoption: !candidate.appFullscreen && !isMinimized,
            isMinimized: isMinimized,
            managedReplacementMetadata: candidate.replacementMetadata,
            initialPlacement: placement.decision, resolvedMonitorId: placement.monitorId
        )
        guard let trackedEntry = controller.workspaceManager.entry(for: trackedToken) else {
            handleDisappearedCreate(candidate, axPid: axPid)
            return nil
        }
        guard trackedToken == candidate.token else {
            handleCollidingCreate(candidate, trackedEntry: trackedEntry, axPid: axPid)
            return nil
        }
        if let niri = placement.decision?.niri {
            consumeActivatingTabAnchor(for: trackedToken, placement: niri)
        }

        return trackedEntry
    }

    private func floatingCreateTarget(
        _ candidate: PreparedCreate,
        entry: WindowState,
        controller: WMController
    ) -> CGRect? {
        var floatingTargetFrame: CGRect?
        if entry.mode == .floating, !entry.observedState.isNativeSuppressed {
            let observedFrame = candidate.observedFrame
                ?? AXWindowService.framePreferFast(candidate.axRef)
                ?? (try? AXWindowService.frame(candidate.axRef))
            let preferredMonitor = controller.workspaceManager.monitor(for: entry.workspaceId)

            if let observedFrame {
                if controller.workspaceManager.floatingState(for: entry.token) == nil {
                    controller.workspaceManager.updateFloatingGeometry(
                        frame: observedFrame,
                        for: entry.token,
                        referenceMonitor: preferredMonitor
                    )
                }
            }

            floatingTargetFrame = controller.workspaceManager.resolvedFloatingFrame(
                for: entry.token,
                preferredMonitor: preferredMonitor
            )
        }

        return floatingTargetFrame
    }

    private func bindPreparedCreate(
        _ trackedEntry: WindowState,
        floatingTargetFrame: CGRect?,
        controller: WMController
    ) {
        let liveTrackedEntry = controller.workspaceManager.entry(for: trackedEntry.token) ?? trackedEntry
        controller.axManager.bindManagedWindows(
            controller.workspaceManager.entries(forPid: liveTrackedEntry.pid)
        )
        if let floatingTargetFrame,
           shouldApplyFloatingCreateFrameImmediately(for: liveTrackedEntry.workspaceId)
        {
            scheduleFloatingCreateFrameApplication(
                floatingTargetFrame,
                token: trackedEntry.token,
                workspaceId: liveTrackedEntry.workspaceId
            )
        } else {
            scheduleAXContextWarmup(for: liveTrackedEntry.pid)
        }
    }

    private func handleDisappearedCreate(_ candidate: PreparedCreate, axPid: pid_t?) {
        scheduleAXContextWarmup(for: candidate.token.pid)
        rejectDeferredReplacement(windowId: candidate.windowId)
    }

    private func handleCollidingCreate(_ candidate: PreparedCreate, trackedEntry: WindowState, axPid: pid_t?) {
        finishAdmissionRetryAfterCollision(
            windowId: candidate.windowId,
            token: candidate.token,
            axRef: candidate.axRef
        )
    }
}
