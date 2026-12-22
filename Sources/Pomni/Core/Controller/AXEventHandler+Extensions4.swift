// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation

extension AXEventHandler {
    enum LifecycleQueryError: Error {
        case unavailable
    }

    enum LifecycleQueryKind {
        case created(LifecycleCreateRequest)
        case spaceDestroyed
        case closed
        case orderChanged
        case visibilityChanged(cause: VisibilityQueryCause)
        case activation(ActivationFacts)
    }

    enum VisibilityQueryCause {
        case orderedIn(UInt64?)
        case orderedOut
        case recheck
    }

    struct FocusLossOrderOut {
        let admission: UInt64
        var needsFocusLossRecheck = true
    }

    struct LifecycleCreateRequest {
        var placementContext: WindowCreatePlacementContext?
        var fallbackToken: WindowToken?
        var fallbackAXRef: AXWindowRef?
        var placementOrigin: WorkspacePlacementOrigin = .liveCreate
        var retryTrigger: AdmissionRetryTrigger = .create
        var retryExecution: AdmissionRetryExecution?
        var deferredSpaceQuery: ((UInt32) -> [UInt64])?
    }

    struct LifecycleQuery {
        let sequence: UInt64
        let windowId: UInt32
        var kind: LifecycleQueryKind
        var destructionIdentity: LifecycleIdentity?
    }

    struct LifecycleIdentity {
        let handle: WindowHandle?
        let token: WindowToken?
        let axRef: AXWindowRef?
        var retryGeneration: UInt64?
        let hiddenState: HiddenState?
    }

    struct LifecycleQueries {
        var query: @MainActor (UInt32) async throws -> WindowServerInfo? = {
            guard let result = try await SkyLight.shared.queryWindowInfoDeferred(
                windowIds: [$0], includeOrderedIn: true
            ) else {
                throw LifecycleQueryError.unavailable
            }
            return result[$0]
        }

        var probe: @MainActor (AXWindowRef, Thread?) async -> Bool = {
            await LifecycleQueries.probeAXElement($0, on: $1)
        }

        var pending: [LifecycleQuery] = []
        var active: LifecycleQuery?
        var nextSequence: UInt64 = 1
        var task: Task<Void, Never>?
        var destructionProbes: [UInt32: (request: LifecycleQuery, task: Task<Void, Never>)] = [:]
        var waitingWindows: Set<UInt32> = []
        var waitingForWork: CheckedContinuation<Void, Never>?
        var deferredCloseProbeExpiration: IntentID?
        var focusLossOrderOuts: [WindowToken: FocusLossOrderOut] = [:]
        var exhaustedRetryRecheck: Task<Void, Never>?
        var exhaustedRetryRecheckIsStale = false
        var exhaustedRetrySweep: Task<Void, Never>?
        var exhaustedRetryRecheckSleeper: @MainActor (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }

        mutating func resumeDrain() {
            waitingForWork?.resume()
            waitingForWork = nil
        }
    }

    func enqueueLifecycleQuery(windowId: UInt32, kind: LifecycleQueryKind) {
        guard let controller, !controller.isOwnedWindow(windowNumber: Int(windowId)) else { return }
        guard !coalescePendingLifecycleQuery(windowId: windowId, kind: kind) else { return }
        if case let .created(create) = kind,
           let previous = lifecycleQueries.pending.last(where: { $0.windowId == windowId })
           ?? lifecycleQueries.active.flatMap({ $0.windowId == windowId ? $0 : nil }),
           case let .created(previousCreate) = previous.kind,
           create.retryExecution == previousCreate.retryExecution,
           create.fallbackToken == previousCreate.fallbackToken,
           create.fallbackAXRef == nil && previousCreate.fallbackAXRef == nil
           || create.fallbackAXRef != nil && previousCreate.fallbackAXRef != nil
           && CFEqual(create.fallbackAXRef?.element, previousCreate.fallbackAXRef?.element),
           create.placementOrigin == previousCreate.placementOrigin,
           (create.deferredSpaceQuery == nil) == (previousCreate.deferredSpaceQuery == nil)
        {
            return
        }
        let destructionIdentity: LifecycleIdentity? = switch kind {
        case .closed,
             .spaceDestroyed: lifecycleIdentity(windowId: windowId)
        case .created,
             .orderChanged,
             .visibilityChanged,
             .activation: nil
        }
        let query = LifecycleQuery(
            sequence: lifecycleQueries.nextSequence, windowId: windowId,
            kind: kind, destructionIdentity: destructionIdentity
        )
        lifecycleQueries.nextSequence &+= 1
        lifecycleQueries.pending.append(query)
        startOrResumeLifecycleDrain()
    }

    private func coalescePendingLifecycleQuery(windowId: UInt32, kind: LifecycleQueryKind) -> Bool {
        switch kind {
        case .activation:
            lifecycleQueries.pending.removeAll {
                guard $0.windowId == windowId else { return false }
                if case .activation = $0.kind { return true }
                return false
            }
        case .orderChanged,
             .visibilityChanged:
            guard let index = lifecycleQueries.pending.firstIndex(where: {
                guard $0.windowId == windowId else { return false }
                switch ($0.kind, kind) {
                case (.orderChanged, .orderChanged),
                     (.visibilityChanged, .visibilityChanged): return true
                default: return false
                }
            }) else { return false }
            if case .visibilityChanged(cause: .recheck) = kind { return true }
            lifecycleQueries.pending[index].kind = kind
            return true
        default:
            break
        }
        return false
    }

    func hasQueuedCreateOrDestroy(windowId: UInt32) -> Bool {
        func matches(_ query: LifecycleQuery) -> Bool {
            guard query.windowId == windowId else { return false }
            switch query.kind {
            case .created,
                 .spaceDestroyed,
                 .closed: return true
            case .orderChanged,
                 .visibilityChanged,
                 .activation: return false
            }
        }
        return lifecycleQueries.destructionProbes[windowId] != nil
            || lifecycleQueries.active.map(matches) == true || lifecycleQueries.pending.contains(where: matches)
    }

    func cancelQueuedWindowCreation(windowId: UInt32) {
        lifecycleQueries.pending.removeAll {
            guard $0.windowId == windowId else { return false }
            if case .created = $0.kind { return true }
            return false
        }
        if let active = lifecycleQueries.active, active.windowId == windowId,
           case .created = active.kind
        {
            lifecycleQueries.active = nil
        }
    }

    func cancelLifecycleQueries() {
        lifecycleQueries.task?.cancel()
        lifecycleQueries.task = nil
        for probe in lifecycleQueries.destructionProbes.values { probe.task.cancel() }
        lifecycleQueries.destructionProbes.removeAll()
        lifecycleQueries.resumeDrain()
        lifecycleQueries.active = nil
        lifecycleQueries.pending.removeAll()
        lifecycleQueries.deferredCloseProbeExpiration = nil
        lifecycleQueries.focusLossOrderOuts.removeAll()
        lifecycleQueries.exhaustedRetryRecheck?.cancel()
        lifecycleQueries.exhaustedRetryRecheck = nil
        lifecycleQueries.exhaustedRetryRecheckIsStale = false
        lifecycleQueries.exhaustedRetrySweep?.cancel()
        lifecycleQueries.exhaustedRetrySweep = nil
    }

    func recheckVisibilityAfterFocusLoss() {
        guard let controller, !lifecycleQueries.focusLossOrderOuts.isEmpty else { return }
        let focusedToken = controller.workspaceManager.nativeManagedFocusToken
        for (token, pending) in lifecycleQueries.focusLossOrderOuts where token != focusedToken {
            guard controller.workspaceManager.withEntry(token, { $0.admission }) == pending.admission,
                  let windowId = UInt32(exactly: token.windowId)
            else {
                lifecycleQueries.focusLossOrderOuts.removeValue(forKey: token)
                continue
            }
            guard pending.needsFocusLossRecheck, !hasVisibilityQuery(windowId: windowId) else { continue }
            lifecycleQueries.focusLossOrderOuts[token]?.needsFocusLossRecheck = false
            enqueueLifecycleQuery(windowId: windowId, kind: .visibilityChanged(cause: .recheck))
        }
    }

    func performLifecycleQuery(_ request: LifecycleQuery) async {
        defer {
            if lifecycleQueries.destructionProbes[request.windowId] == nil { finishLifecycleQuery(request) }
        }
        guard let controller, isCurrentLifecycleCreate(request) else { return }
        let identity = request.destructionIdentity ?? lifecycleIdentity(windowId: request.windowId)
        let observedAtSeq = controller.workspaceManager.worldSeq
        let info: WindowServerInfo?
        do {
            info = try await lifecycleQueries.query(request.windowId)
        } catch {
            guard !Task.isCancelled, lifecycleQueries.active?.sequence == request.sequence else { return }
            switch request.kind {
            case .created,
                 .visibilityChanged(cause: .orderedIn(.some)):
                info = nil
            default:
                return
            }
        }
        guard !Task.isCancelled, lifecycleQueries.active?.sequence == request.sequence,
              isCurrentLifecycleCreate(request) else { return }
        let appliedIdentity = lifecycleQueries.active?.destructionIdentity ?? identity
        lifecycleQueries.active = nil
        if case .spaceDestroyed = request.kind, info?.isOrderedIn == false,
           deferDestructionForAXProbe(
               request,
               identity: appliedIdentity,
               windowInfo: info,
               observedAtSeq: observedAtSeq
           )
        {
            return
        }
        applyLifecycleObservation(
            request, identity: appliedIdentity, observedAtSeq: observedAtSeq, windowInfo: info
        )
    }

    func applyLifecycleObservation(
        _ request: LifecycleQuery, identity: LifecycleIdentity, observedAtSeq: UInt64,
        windowInfo: WindowServerInfo?, closedButRetained: Bool = false
    ) {
        guard let controller, !controller.isOwnedWindow(windowNumber: Int(request.windowId)) else { return }
        let current = controller.workspaceManager.entry(forWindowId: Int(request.windowId))
        guard current == nil || current?.axRef != nil else { return }
        guard current?.token == identity.token,
              current.flatMap({ controller.workspaceManager.handle(for: $0.token) }) === identity.handle,
              current.flatMap(\.axRef).map({ CFEqual($0.element, identity.axRef?.element) }) ?? (identity.axRef == nil)
        else { return }

        let retryGeneration = admissionRetryStateByWindowId[request.windowId]?.generation
        defer { advanceLifecycleRetryGeneration(windowId: request.windowId, from: retryGeneration) }

        switch request.kind {
        case .created:
            guard retryGeneration == identity.retryGeneration else { return }
            applyLifecycleCreate(request, windowInfo: windowInfo)
        case .spaceDestroyed,
             .closed:
            guard admissionRetryStateByWindowId[request.windowId]?.generation == identity.retryGeneration
            else { return }
            if case .spaceDestroyed = request.kind {
                guard current?.hiddenState == identity.hiddenState else { return }
                guard windowInfo == nil || closedButRetained else {
                    recheckExhaustedRetryLater(windowId: request.windowId)
                    return
                }
                cancelFrameObservation(windowId: request.windowId)
                guard current?.hiddenState == nil else { return }
            }
            if case .closed = request.kind {
                handleWindowDestroyed(
                    windowId: request.windowId, pidHint: nil, evidence: .windowClosed, windowInfo: windowInfo
                )
            } else {
                completeCGSWindowDestroyed(
                    windowId: request.windowId, evidence: .transientLifecycle, windowInfo: windowInfo
                )
            }
        case .orderChanged,
             .visibilityChanged:
            applyLifecycleOrdering(request, current: current, observedAtSeq: observedAtSeq, windowInfo: windowInfo)
        case let .activation(facts):
            applyLifecycleActivation(facts, current: current, observedAtSeq: observedAtSeq, windowInfo: windowInfo)
        }
    }

    private func applyLifecycleOrdering(
        _ request: LifecycleQuery, current: WindowState?, observedAtSeq: UInt64, windowInfo: WindowServerInfo?
    ) {
        guard let controller else { return }
        let isCurrent = current.map {
            controller.workspaceManager.isSeqCurrent(observedAtSeq, for: $0.workspaceId, domains: .layoutCommit)
        } ?? false
        if case .visibilityChanged = request.kind {
            guard let current else { return }
            let hasNewerVisibilityQuery = hasVisibilityQuery(windowId: request.windowId)
            guard isCurrent, !hasPendingLifecycleDestruction(current.token) else {
                if !hasNewerVisibilityQuery {
                    enqueueLifecycleQuery(windowId: request.windowId, kind: request.kind)
                }
                return
            }
            applyWindowVisibilityChanged(windowId: request.windowId, windowInfo: windowInfo)
        } else if isCurrent {
            applyWindowOrderChanged(windowId: request.windowId, windowInfo: windowInfo)
        } else {
            controller.surfaceReconciler.noteRestackOccurred()
        }
    }

    private func applyLifecycleActivation(
        _ facts: ActivationFacts,
        current: WindowState?,
        observedAtSeq: UInt64,
        windowInfo: WindowServerInfo?
    ) {
        guard let controller else { return }
        guard isCurrentActivationFacts(facts, controller: controller),
              let current,
              controller.workspaceManager.isSeqCurrent(
                  observedAtSeq, for: current.workspaceId, domains: .layoutCommit
              ),
              let focusedWindow = facts.focusedWindow,
              let currentAXRef = current.axRef,
              CFEqual(currentAXRef.element, focusedWindow.axRef.element)
              || isKnownAXIdentityAlias(windowId: current.windowId, axRef: focusedWindow.axRef)
        else { return }
        applyObservedWindowOrdering(
            windowInfo, token: current.token, appFullscreen: focusedWindow.isFullscreen
        )
        if windowInfo?.isOrderedIn == true,
           controller.workspaceManager.entry(for: current.token)?.observedState.isNativeWithdrawn == false
        {
            handleActivationFactsResolved(facts)
        }
    }

    private func isCurrentLifecycleCreate(_ request: LifecycleQuery) -> Bool {
        guard case let .created(create) = request.kind else { return true }
        let state = admissionRetryStateByWindowId[request.windowId]
        if let execution = create.retryExecution {
            return state?.generation == execution.generation
                && state?.executionPhase == .running(execution.executionOwner)
        }
        if case .running = state?.executionPhase { return false }
        return true
    }

    func advanceLifecycleRetryGeneration(windowId: UInt32, from previous: UInt64?) {
        let generation = admissionRetryStateByWindowId[windowId]?.generation
        guard generation != previous else { return }
        if lifecycleQueries.active?.windowId == windowId,
           lifecycleQueries.active?.destructionIdentity?.retryGeneration == previous
        {
            lifecycleQueries.active?.destructionIdentity?.retryGeneration = generation
        }
        if lifecycleQueries.destructionProbes[windowId]?.request.destructionIdentity?.retryGeneration == previous {
            lifecycleQueries.destructionProbes[windowId]?.request.destructionIdentity?.retryGeneration = generation
        }
        for index in lifecycleQueries.pending.indices
            where lifecycleQueries.pending[index].windowId == windowId
            && lifecycleQueries.pending[index].destructionIdentity?.retryGeneration == previous
        {
            lifecycleQueries.pending[index].destructionIdentity?.retryGeneration = generation
        }
    }

    private func applyLifecycleCreate(_ request: LifecycleQuery, windowInfo: WindowServerInfo?) {
        guard case let .created(create) = request.kind else { return }
        if let context = create.placementContext { createPlacementContextsByWindowId[request.windowId] = context }
        if create.deferredSpaceQuery != nil { removeDeferredCreatedWindow(request.windowId) }
        guard canProcessCreatedWindow(windowId: request.windowId, retryExecution: create.retryExecution) else { return }
        if let spaceQuery = create.deferredSpaceQuery, let controller {
            applyDeferredCreatedWindow(
                request.windowId, controller: controller, windowInfo: windowInfo, spaceIdsForWindow: spaceQuery
            )
        } else {
            processCreatedWindowObservation(
                windowId: request.windowId, windowInfo: windowInfo,
                fallbackToken: create.fallbackToken, fallbackAXRef: create.fallbackAXRef,
                placementOrigin: create.placementOrigin, retryTrigger: create.retryTrigger,
                retryExecution: create.retryExecution
            )
        }
    }

    private func lifecycleIdentity(windowId: UInt32) -> LifecycleIdentity {
        let entry = controller?.workspaceManager.entry(forWindowId: Int(windowId))
        return LifecycleIdentity(
            handle: entry.flatMap { controller?.workspaceManager.handle(for: $0.token) },
            token: entry?.token,
            axRef: entry?.axRef,
            retryGeneration: admissionRetryStateByWindowId[windowId]?.generation,
            hiddenState: entry?.hiddenState
        )
    }

    func hasVisibilityQuery(windowId: UInt32) -> Bool {
        func matches(_ request: LifecycleQuery) -> Bool {
            guard request.windowId == windowId, case .visibilityChanged = request.kind else { return false }
            return true
        }
        return lifecycleQueries.active.map(matches) == true || lifecycleQueries.pending.contains(where: matches)
    }

    func hasPendingLifecycleDestruction(_ token: WindowToken) -> Bool {
        guard let windowId = UInt32(exactly: token.windowId), let controller,
              let entry = controller.workspaceManager.entry(for: token), let entryAXRef = entry.axRef
        else { return false }
        let handle = controller.workspaceManager.handle(for: token)
        func matches(_ request: LifecycleQuery) -> Bool {
            guard let identity = request.destructionIdentity else { return false }
            return identity.token == token && identity.handle === handle
                && CFEqual(identity.axRef?.element, entryAXRef.element)
        }
        return lifecycleQueries.destructionProbes[windowId].map { matches($0.request) } == true
            || lifecycleQueries.active.map(matches) == true || lifecycleQueries.pending.contains(where: matches)
    }

    func finishLifecycleQuery(_ request: LifecycleQuery) {
        guard !Task.isCancelled else { return }
        if case let .created(create) = request.kind, let execution = create.retryExecution {
            suspendCreatedWindowLookupExecution(execution)
        }
        if lifecycleQueries.active?.sequence == request.sequence { lifecycleQueries.active = nil }
        if case .visibilityChanged = request.kind {
            recheckVisibilityAfterFocusLoss()
        }
        guard let intentId = lifecycleQueries.deferredCloseProbeExpiration,
              let open = controller?.intentLedger.openSameAppCloseProbe(), open.intent.id == intentId
        else {
            lifecycleQueries.deferredCloseProbeExpiration = nil
            return
        }
        guard !hasPendingLifecycleDestruction(open.payload.focusedToken) else { return }
        lifecycleQueries.deferredCloseProbeExpiration = nil
        handleIntentExpired(intentId)
    }
}

extension AXEventHandler {
    private struct ManagedActivationRequest {
        let source: ActivationEventSource
        let confirmRequest: Bool?
        let origin: ActivationCallOrigin
        let activeRequestId: UInt64?
        let bindCurrentPidRequest: Bool
        let callbackGeneration: UInt64?
    }

    private struct ManagedActivationObservation {
        let entry: WindowState
        let isWorkspaceActive: Bool
        let monitorId: Monitor.ID?
        let shouldActivateWorkspace: Bool
        let isRetriedAuthoritativeSystemModalFocus: Bool
        let activeRequest: ManagedFocusRequest?
        let shouldConfirmRequest: Bool
        let source: ActivationEventSource
        let focusObservation: EchoClassification
    }

    func handleManagedAppActivation(
        entry: WindowState,
        isWorkspaceActive: Bool,
        appFullscreen: Bool,
        source: ActivationEventSource = .focusedWindowChanged,
        confirmRequest: Bool? = nil,
        origin: ActivationCallOrigin = .external,
        activeRequestId: UInt64? = nil,
        bindCurrentPidRequest: Bool = true,
        callbackGeneration: UInt64? = nil,
        observationGeneration: UInt64? = nil
    ) {
        guard let controller else { return }
        let request = ManagedActivationRequest(
            source: source,
            confirmRequest: confirmRequest,
            origin: origin,
            activeRequestId: activeRequestId,
            bindCurrentPidRequest: bindCurrentPidRequest,
            callbackGeneration: callbackGeneration
        )
        guard let observation = prepareManagedActivation(
            entry: entry,
            isWorkspaceActive: isWorkspaceActive,
            appFullscreen: appFullscreen,
            request: request,
            controller: controller
        ) else { return }
        var confirmedManagedRequest: ManagedFocusRequest?
        guard applyManagedActivationFocus(
            observation,
            controller: controller,
            confirmedRequest: &confirmedManagedRequest
        ) else { return }

        applyManagedActivationOrdering(observation, controller: controller)
        let preferredMouseFrame = activateManagedLayoutTarget(observation, controller: controller)
        finishManagedActivation(
            observation,
            controller: controller,
            preferredMouseFrame: preferredMouseFrame,
            confirmedRequest: confirmedManagedRequest
        )
    }

    private func prepareManagedActivation(
        entry: WindowState,
        isWorkspaceActive: Bool,
        appFullscreen: Bool,
        request: ManagedActivationRequest,
        controller: WMController
    ) -> ManagedActivationObservation? {
        if appFullscreen {
            suspendManagedWindowForNativeFullscreen(entry)
            return nil
        }

        _ = restoreManagedWindowFromNativeFullscreen(entry)
        return observeManagedActivation(
            entry: controller.workspaceManager.entry(for: entry.token) ?? entry,
            isWorkspaceActive: isWorkspaceActive,
            request: request,
            controller: controller
        )
    }

    private func observeManagedActivation(
        entry: WindowState,
        isWorkspaceActive: Bool,
        request: ManagedActivationRequest,
        controller: WMController
    ) -> ManagedActivationObservation {
        let monitorId = controller.workspaceManager.monitorId(for: entry.workspaceId)
        let shouldActivateWorkspace = !isWorkspaceActive && !controller.isTransferringWindow
        let isRetriedAuthoritativeSystemModalFocus = request.source.isAuthoritative
            && request.origin == .retry
            && controller.workspaceManager.systemModalFocusToken == entry.token
        let activeRequest: ManagedFocusRequest?
        if let activeRequestId = request.activeRequestId {
            activeRequest = controller.intentLedger.activeManagedRequest(requestId: activeRequestId)
        } else if request.bindCurrentPidRequest {
            activeRequest = controller.intentLedger.activeManagedRequest(for: entry.pid)
        } else {
            activeRequest = nil
        }
        let shouldConfirmRequest = request.confirmRequest ?? true
        let focusObservation = controller.intentLedger.classifyFocusObservation(token: entry.token)
        return ManagedActivationObservation(
            entry: entry,
            isWorkspaceActive: isWorkspaceActive,
            monitorId: monitorId,
            shouldActivateWorkspace: shouldActivateWorkspace,
            isRetriedAuthoritativeSystemModalFocus: isRetriedAuthoritativeSystemModalFocus,
            activeRequest: activeRequest,
            shouldConfirmRequest: shouldConfirmRequest,
            source: request.source,
            focusObservation: focusObservation
        )
    }

    private func applyManagedActivationFocus(
        _ observation: ManagedActivationObservation,
        controller: WMController,
        confirmedRequest: inout ManagedFocusRequest?
    ) -> Bool {
        let entry = observation.entry
        guard observation.shouldConfirmRequest else {
            _ = controller.workspaceManager.setManagedFocus(
                entry.token,
                in: entry.workspaceId,
                onMonitor: observation.monitorId
            )
            return true
        }
        if let request = observation.activeRequest,
           !controller.workspaceManager.pendingManagedFocusMatches(
               token: entry.token,
               workspaceId: entry.workspaceId,
               requestId: request.requestId
           )
        {
            _ = controller.cancelManagedFocusRequest(request)
            return false
        }
        let confirmationRequestId = observation.activeRequest?.requestId
        guard controller.workspaceManager.canConfirmManagedFocus(
            entry.token,
            in: entry.workspaceId,
            requestId: confirmationRequestId
        ) else { return false }
        _ = controller.workspaceManager.confirmManagedFocus(
            entry.token,
            in: entry.workspaceId,
            onMonitor: observation.monitorId,
            activateWorkspaceOnMonitor: observation.shouldActivateWorkspace,
            requestId: confirmationRequestId
        )
        confirmedRequest = confirmManagedActivationRequest(observation, controller: controller)
        completeAppTerminationFocusRecoveryIfNeeded(entry.token)
        return true
    }

    private func confirmManagedActivationRequest(
        _ observation: ManagedActivationObservation,
        controller: WMController
    ) -> ManagedFocusRequest? {
        guard let activeRequest = observation.activeRequest else { return nil }
        if activeRequest.token == observation.entry.token {
            return controller.intentLedger.confirmManagedRequest(
                token: observation.entry.token,
                source: observation.source
            )
        }
        _ = controller.cancelManagedFocusRequest(activeRequest)
        return nil
    }

    private func applyManagedActivationOrdering(
        _ observation: ManagedActivationObservation,
        controller: WMController
    ) {
        guard observation.isRetriedAuthoritativeSystemModalFocus,
              frontmostApplicationPIDProvider() == observation.entry.pid,
              controller.workspaceManager.nativeManagedFocusToken == observation.entry.token
        else { return }
        switch observation.focusObservation {
        case let .echoOf(intent),
             let .lateEcho(intent):
            guard controller.shouldRaiseManagedFocus(intent.origin, entry: observation.entry) else { return }
        case .external:
            break
        }
        controller.performWindowOrdering(windowId: observation.entry.windowId)
    }

    private func activateManagedLayoutTarget(
        _ observation: ManagedActivationObservation,
        controller: WMController
    ) -> CGRect? {
        activateManagedNiriTarget(observation, controller: controller)
    }

    private func activateManagedNiriTarget(
        _ observation: ManagedActivationObservation,
        controller: WMController
    ) -> CGRect? {
        let entry = observation.entry
        let wsId = entry.workspaceId
        guard let engine = controller.niriEngine,
              let node = engine.findNode(for: entry.token, in: wsId),
              let monitor = controller.workspaceManager.monitor(for: wsId)
        else { return nil }
        let preferredFrame = node.renderedFrame ?? node.frame
        var state = controller.workspaceManager.niriViewportState(for: wsId)
        let preservesEchoViewport = switch observation.focusObservation {
        case let .echoOf(intent),
             let .lateEcho(intent):
            intent.origin.preservesViewportOnActivation
                || (state.hasExplicitAlignment && state.selectedNodeId == node.id)
        case .external: false
        }
        let animationDriver = controller.workspaceManager.animationDriver
        let preserveViewport = animationDriver.hasUserMotion(in: wsId)
            || preservesEchoViewport
            || preservesAppTerminationRecoveryViewport(for: entry.token, frame: preferredFrame, in: monitor.frame)
        let clickFocusWithoutScrolling = controller.settings.focus.clickFocusWithoutScrolling
            && hasRecentMouseFocusIntent(for: entry.token)
            && engine.effectiveSettings(in: wsId).centerFocusedColumn != .always
        let preserveReplacementViewport = isProtectedManagedReplacementFocus(
            token: entry.token,
            workspaceId: wsId
        )
        let defersClickScroll = !clickFocusWithoutScrolling
            && controller.mouseEventHandler.deferClickScrollIfPressed(on: entry.token)
        controller.niriLayoutHandler.activateNode(
            node, in: wsId, state: &state,
            options: managedActivationOptions(
                isWorkspaceActive: observation.isWorkspaceActive,
                preserveViewport: preserveViewport,
                preserveReplacementViewport: preserveReplacementViewport || defersClickScroll,
                clickFocusWithoutScrolling: clickFocusWithoutScrolling
            )
        )
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: wsId,
                viewportState: state,
                rememberedFocusToken: nil,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
        if preserveReplacementViewport {
            completeManagedReplacementFocusTransactionIfNeeded(token: entry.token, workspaceId: wsId)
        }
        return preferredFrame
    }

    private func managedActivationOptions(
        isWorkspaceActive: Bool,
        preserveViewport: Bool,
        preserveReplacementViewport: Bool,
        clickFocusWithoutScrolling: Bool
    ) -> NodeActivationOptions {
        if preserveReplacementViewport {
            return .init(
                ensureVisible: false,
                preserveViewportAnchor: true,
                layoutRefresh: isWorkspaceActive,
                axFocus: false,
                startAnimation: false
            )
        }
        if preserveViewport {
            return .init(
                ensureVisible: false,
                preserveViewportAnchor: true,
                layoutRefresh: false,
                axFocus: false,
                startAnimation: false
            )
        }
        if clickFocusWithoutScrolling {
            return .init(
                ensureVisible: false,
                layoutRefresh: false,
                axFocus: false,
                startAnimation: false,
                clickFocusWithoutScrolling: true
            )
        }
        return .init(layoutRefresh: isWorkspaceActive, axFocus: false)
    }

    private func finishManagedActivation(
        _ observation: ManagedActivationObservation,
        controller: WMController,
        preferredMouseFrame: CGRect?,
        confirmedRequest: ManagedFocusRequest?
    ) {
        let entry = observation.entry
        controller.surfaceReconciler.noteRestackOccurred()
        if observation.shouldActivateWorkspace, observation.shouldConfirmRequest {
            controller.syncMonitorsToNiriEngine()
            controller.layoutRefreshController.commitWorkspaceTransition(reason: .appActivationTransition)
        }
        if observation.shouldConfirmRequest,
           controller.moveMouseToFocusedWindowEnabled,
           !suppressesMouseWarp(for: entry.token),
           controller.intentLedger.allowsMouseToFocusedWarp(for: entry.token),
           controller.workspaceManager.nativeManagedFocusToken == entry.token
        {
            if entry.mode == .tiling, controller.niriLayoutHandler.hasScrollAnimation(for: entry.workspaceId) {
                controller.deferredNiriFocusWarp = (entry.token, entry.workspaceId)
            } else {
                controller.moveMouseToWindow(entry.token, preferredFrame: preferredMouseFrame)
            }
        }
    }
}

extension AXEventHandler {
    @discardableResult
    func rekeyStructuralManagedReplacement(
        match: StructuralReplacementMatch,
        identity: AXManagedWindowIdentity,
        windowId: UInt32,
        candidate: ManagedReplacementCandidateFacts,
        readOnlyAdmissionFrame: CGRect? = nil,
        admissionHints: ManagedWindowAdmissionHints? = nil,
        sizeConstraints: WindowSizeConstraints? = nil
    ) -> Bool {
        let token = identity.token
        let axRef = identity.axRef
        let bundleId = candidate.bundleId
        let mode = candidate.mode
        let facts = candidate.facts
        let metadata = makeManagedReplacementMetadata(
            bundleId: bundleId,
            workspaceId: match.workspaceId,
            mode: mode,
            facts: facts,
            readOnlyAdmissionFrame: readOnlyAdmissionFrame
        )
        let rebindResult = rekeyManagedWindowIdentity(
            from: match.token,
            to: token,
            windowId: windowId,
            axRef: axRef,
            managedReplacementMetadata: metadata,
            admissionHints: admissionHints,
            sizeConstraints: sizeConstraints
        )
        guard rebindResult.isHandled else {
            return false
        }
        return true
    }

    func managedReplacementCurrentUptime() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    func managedReplacementPolicyName(_ policy: ManagedReplacementCorrelationPolicy) -> String {
        switch policy {
        case .structural:
            "structural"
        }
    }

    func completeLiveStructuralReplacementCreate(
        _ candidate: PreparedCreate,
        focusedActivation: PendingFocusedManagedActivation? = nil
    ) -> Bool {
        guard let match = candidate.structuralReplacementMatch,
              match.source == .liveInvisible
        else {
            return false
        }

        return rekeyManagedReplacement(
            from: match.token,
            to: candidate,
            focusedAdmissionContinuation: focusedActivation.map {
                focusedAdmissionContinuation(for: candidate.token, activation: $0)
            }
        ).isHandled
    }

    func matchedManagedReplacementPair(
        in burst: PendingManagedReplacementBurst
    ) -> MatchedManagedReplacementPair? {
        var matchedPair: MatchedManagedReplacementPair?

        for destroy in burst.destroys {
            for create in burst.creates {
                guard destroy.candidate.token != create.candidate.token,
                      managedReplacementMetadataMatches(
                          oldToken: destroy.candidate.token,
                          old: destroy.candidate.replacementMetadata,
                          new: create.candidate.replacementMetadata,
                          newFacts: nil
                      )
                else {
                    continue
                }

                if matchedPair != nil {
                    return nil
                }
                matchedPair = MatchedManagedReplacementPair(destroy: destroy, create: create)
            }
        }

        return matchedPair
    }

    private func completeManagedReplacement(
        destroy: PendingManagedDestroy,
        create: PendingManagedCreate
    ) -> ManagedWindowIdentityRebindResult {
        let result = rekeyManagedReplacement(
            from: destroy.candidate.token,
            to: create.candidate,
            focusedAdmissionContinuation: create.focusedActivation.map {
                focusedAdmissionContinuation(for: create.candidate.token, activation: $0)
            }
        )
        guard result.isHandled else {
            return result
        }
        if case .pending = result,
           destroy.candidate.evidence == .windowClosed,
           let state = admissionRetryStateByWindowId[create.candidate.windowId],
           case let .identityRebind(oldWindow, newWindow, _, _, _, _) = state.trigger,
           oldWindow.token == destroy.candidate.token,
           newWindow.token == create.candidate.token
        {
            admissionRetryStateByWindowId[create.candidate.windowId]?.identityRebindSource?.closedToken =
                destroy.candidate.token
        }
        completeDelayedFocusedManagedAdmission(create)
        return result
    }

    private func focusedAdmissionContinuation(
        for token: WindowToken,
        activation: PendingFocusedManagedActivation
    ) -> FocusedAdmissionRetryContinuation {
        FocusedAdmissionRetryContinuation(
            token: token,
            source: activation.source,
            observationGeneration: activation.observationGeneration,
            callbackGeneration: activation.callbackGeneration
        )
    }

    private func completeDelayedFocusedManagedAdmission(_ create: PendingManagedCreate) {
        guard let activation = create.focusedActivation,
              let controller,
              let entry = controller.workspaceManager.entry(for: create.candidate.token)
        else {
            return
        }

        let targetMonitor = controller.workspaceManager.monitor(for: entry.workspaceId)
        let isWorkspaceActive = targetMonitor.map { monitor in
            controller.workspaceManager.activeWorkspace(on: monitor.id)?.id == entry.workspaceId
        } ?? false
        let requestDisposition: ActivationRequestDisposition
        let shouldBindCurrentPidRequest: Bool
        switch activation.request {
        case let .matchesActiveRequest(requestId):
            if let request = controller.intentLedger.activeManagedRequest(requestId: requestId) {
                requestDisposition = .matchesActiveRequest(request)
                shouldBindCurrentPidRequest = true
            } else {
                requestDisposition = .unrelatedNoRequest
                shouldBindCurrentPidRequest = false
            }
        case let .conflictsWithPendingRequest(requestId):
            if let request = controller.intentLedger.activeManagedRequest(requestId: requestId) {
                requestDisposition = .conflictsWithPendingRequest(request)
                shouldBindCurrentPidRequest = true
            } else {
                requestDisposition = .unrelatedNoRequest
                shouldBindCurrentPidRequest = false
            }
        case .unrelatedNoRequest:
            requestDisposition = .unrelatedNoRequest
            shouldBindCurrentPidRequest = false
        }
        completeFocusedManagedAdmission(
            entry: entry,
            isWorkspaceActive: isWorkspaceActive,
            activation: activation,
            requestDisposition: requestDisposition,
            bindCurrentPidRequest: shouldBindCurrentPidRequest
        )
    }

    private func replayManagedReplacementEvents(_ events: [PendingManagedReplacementEvent]) {
        for event in events.sorted(by: { $0.sequence < $1.sequence }) {
            switch event {
            case let .create(create):
                trackPreparedCreate(create.candidate)
                completeDelayedFocusedManagedAdmission(create)
            case let .destroy(destroy):
                processPreparedDestroy(destroy.candidate)
            }
        }
    }

    private func rekeyManagedReplacement(
        from oldToken: WindowToken,
        to create: PreparedCreate,
        focusedAdmissionContinuation: FocusedAdmissionRetryContinuation? = nil
    ) -> ManagedWindowIdentityRebindResult {
        rekeyManagedWindowIdentity(
            from: oldToken,
            to: create.token,
            windowId: create.windowId,
            axRef: create.axRef,
            managedReplacementMetadata: create.replacementMetadata,
            admissionHints: create.admissionHints,
            minimizedAttribute: create.isMinimized,
            preparedSubscriptionRetainContribution: 1,
            focusedAdmissionContinuation: focusedAdmissionContinuation
        )
    }

    private func completeMatchedReplacementBurst(
        _ burst: PendingManagedReplacementBurst, pair: MatchedManagedReplacementPair,
        key: ManagedReplacementKey, elapsedMillis: Int
    ) {
        let closeProbe = sameAppCloseProbePayload(
            matchingFocusedToken: pair.destroy.candidate.token
        )
        let result = completeManagedReplacement(destroy: pair.destroy, create: pair.create)
        switch result {
        case .committed:
            cancelSameAppCloseProbe(matchingDestroyIn: burst)
        case .pending:
            cancelSameAppCloseProbe(
                matchingDestroyIn: burst,
                excludingFocusedToken: pair.destroy.candidate.token
            )
        case .rejected:
            cancelSameAppCloseProbe(matchingDestroyIn: burst)
            replayManagedReplacementEvents(burst.orderedEvents)
            return
        }
        replayManagedReplacementEvents(
            burst.orderedEvents(excludingSequences: pair.excludedSequences)
        )
        if case .committed = result,
           let closeProbe
        {
            let focusedToken = controller?.workspaceManager.entry(for: pair.create.candidate.token) != nil
                ? pair.create.candidate.token
                : pair.destroy.candidate.token
            handleSameAppCloseProbeDeadline(closeProbe, focusedToken: focusedToken)
        }
    }

    func flushManagedReplacementBurst(for key: ManagedReplacementKey) {
        guard let burst = takeManagedReplacementBurst(for: key) else { return }
        markManagedReplacementFocusBurstClosed(for: key)
        let elapsedMillis = max(
            0,
            Int(((managedReplacementCurrentUptime() - burst.firstEventUptime) * 1000).rounded())
        )

        if let pair = matchedManagedReplacementPair(in: burst) {
            completeMatchedReplacementBurst(burst, pair: pair, key: key, elapsedMillis: elapsedMillis)
            return
        }

        cancelSameAppCloseProbe(matchingDestroyIn: burst)
        replayManagedReplacementEvents(burst.orderedEvents)
    }

    private func cancelSameAppCloseProbe(
        matchingDestroyIn burst: PendingManagedReplacementBurst,
        excludingFocusedToken excludedToken: WindowToken? = nil
    ) {
        guard let open = controller?.intentLedger.openSameAppCloseProbe(),
              open.payload.focusedToken != excludedToken,
              burst.destroys.contains(where: {
                  $0.candidate.token == open.payload.focusedToken
              })
        else {
            return
        }
        cancelSameAppCloseProbe(
            matchingFocusedToken: open.payload.focusedToken,
            reason: "managed_replacement_destroy_replayed"
        )
    }

    func recordDeferredManagedReplacementCreate(_ candidate: PreparedCreate) {
    }

    func finishManagedReplacementEnqueue(
        _ burst: PendingManagedReplacementBurst, key: ManagedReplacementKey, resetExistingDeadline: Bool
    ) {
        let policy = burst.policy
        if flushManagedReplacementBurstIfUnambiguouslyMatched(for: key) {
            return
        }
        scheduleManagedReplacementFlush(
            for: key,
            policy: policy,
            resetExistingDeadline: resetExistingDeadline
        )
    }
}

extension AXEventHandler {
    func managedReplacementFocusKey(
        pid: pid_t,
        workspaceId: WorkspaceDescriptor.ID
    ) -> ManagedReplacementFocusKey {
        ManagedReplacementFocusKey(pid: pid, workspaceId: workspaceId)
    }

    func managedReplacementFocusKey(_ key: ManagedReplacementKey) -> ManagedReplacementFocusKey {
        ManagedReplacementFocusKey(pid: key.pid, workspaceId: key.workspaceId)
    }

    private func selectedNiriWindowToken(
        in workspaceId: WorkspaceDescriptor.ID
    ) -> WindowToken? {
        guard let controller else { return nil }
        let state = controller.workspaceManager.niriViewportState(for: workspaceId)
        guard let selectedNodeId = state.selectedNodeId else { return nil }
        return controller.workspaceManager.layoutTopology(for: workspaceId).token(for: selectedNodeId)
    }

    private func niriManagedFocusAnchor(
        for key: ManagedReplacementFocusKey
    ) -> WindowToken? {
        guard let controller else { return nil }
        let topology = controller.workspaceManager.layoutTopology(for: key.workspaceId)

        func eligible(_ token: WindowToken?) -> Bool {
            guard let token,
                  token.pid == key.pid,
                  let entry = controller.workspaceManager.entry(for: token),
                  entry.workspaceId == key.workspaceId,
                  entry.mode == .tiling,
                  topology.containsNiriWindow(token)
            else {
                return false
            }
            return true
        }

        if let selected = selectedNiriWindowToken(in: key.workspaceId),
           eligible(selected)
        {
            return selected
        }

        if let focusedToken = controller.workspaceManager.selectedManagedToken,
           eligible(focusedToken)
        {
            return focusedToken
        }

        return nil
    }

    func armManagedReplacementFocusTransaction(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let controller else { return }
        if let open = controller.intentLedger.openReplacementFocusIntent(pid: token.pid, workspaceId: workspaceId) {
            controller.intentLedger.updateReplacementFocus(id: open.id) { payload in
                payload.isBurstOpen = true
                payload.protectedTokens.insert(token)
            }
            return
        }

        let key = managedReplacementFocusKey(pid: token.pid, workspaceId: workspaceId)
        guard let anchor = niriManagedFocusAnchor(for: key) else { return }
        _ = controller.intentLedger.registerReplacementFocus(
            ReplacementFocusPayload(
                pid: token.pid,
                workspaceId: workspaceId,
                anchorToken: anchor,
                protectedTokens: [anchor, token],
                isBurstOpen: true
            )
        )
    }

    func markManagedReplacementFocusBurstClosed(for key: ManagedReplacementKey) {
        guard let controller,
              let open = controller.intentLedger.openReplacementFocusIntent(pid: key.pid, workspaceId: key.workspaceId)
        else {
            return
        }
        controller.intentLedger.updateReplacementFocus(id: open.id) { payload in
            payload.isBurstOpen = false
        }
    }

    func rekeyManagedReplacementFocusTransaction(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let controller,
              let open = controller.intentLedger.openReplacementFocusIntent(pid: oldToken.pid, workspaceId: workspaceId)
        else {
            return
        }
        controller.intentLedger.updateReplacementFocus(id: open.id) { payload in
            payload.rekey(from: oldToken, to: newToken)
            payload.protectedTokens.insert(newToken)
            payload.pid = newToken.pid
        }
    }

    func clearManagedReplacementFocusTransaction(
        containing token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        reason: String
    ) {
        guard let transaction = managedReplacementFocusTransaction(for: token, workspaceId: workspaceId),
              transaction.protects(token)
        else {
            return
        }
        clearManagedReplacementFocusTransaction(
            for: managedReplacementFocusKey(pid: token.pid, workspaceId: workspaceId),
            reason: reason
        )
    }

    func clearManagedReplacementFocusTransaction(
        for key: ManagedReplacementFocusKey,
        reason _: String
    ) {
        guard let controller,
              let open = controller.intentLedger.openReplacementFocusIntent(pid: key.pid, workspaceId: key.workspaceId)
        else {
            return
        }
        _ = controller.intentLedger.cancel(id: open.id)
    }

    func clearManagedReplacementFocusTransactions(
        pid: pid_t,
        reason _: String
    ) {
        guard let controller else { return }
        for intent in controller.intentLedger.openReplacementFocusIntents(pid: pid) {
            _ = controller.intentLedger.cancel(id: intent.id)
        }
    }

    func managedReplacementFocusTransaction(
        for token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) -> ReplacementFocusPayload? {
        guard let controller,
              let open = controller.intentLedger.openReplacementFocusIntent(pid: token.pid, workspaceId: workspaceId),
              case let .replacementFocus(payload) = open.kind
        else {
            return nil
        }
        return payload
    }

    func isProtectedManagedReplacementFocus(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        managedReplacementFocusTransaction(for: token, workspaceId: workspaceId)?.protects(token) == true
    }

    func completeManagedReplacementFocusTransactionIfNeeded(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) {
        guard let controller,
              let open = controller.intentLedger.openReplacementFocusIntent(pid: token.pid, workspaceId: workspaceId),
              case let .replacementFocus(payload) = open.kind,
              payload.protects(token),
              !payload.isBurstOpen
        else {
            return
        }
        _ = controller.intentLedger.confirm(id: open.id)
    }
}
