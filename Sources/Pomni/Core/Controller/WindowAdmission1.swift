// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum ManagedWindowDestroyDisposition {
    case current
    case stale
    case waitingIdentityRebindTarget(
        retryGeneration: UInt64,
        oldWindow: AXManagedWindowIdentity,
        newWindow: AXManagedWindowIdentity
    )
    case pendingIdentityRebindTarget(
        retryGeneration: UInt64,
        executionOwner: UInt64,
        oldWindow: AXManagedWindowIdentity,
        newWindow: AXManagedWindowIdentity
    )
}

extension AXEventHandler {
    func isCreatedWindowDeferred(_ windowId: UInt32) -> Bool {
        deferredCreatedWindowIds.contains(windowId)
    }

    func isAdmissionQuarantined(windowId: Int, axRef: AXWindowRef) -> Bool {
        guard let quarantine = admissionQuarantineByWindowId[windowId] else { return false }
        guard CFEqual(quarantine.axRef.element, axRef.element)
            || isKnownAXIdentityAlias(windowId: windowId, axRef: axRef)
        else {
            admissionQuarantineByWindowId.removeValue(forKey: windowId)
            identityAliasesByWindowId.removeValue(forKey: windowId)
            return false
        }
        return true
    }

    func resolveFullRescanIdentity(
        axRef: AXWindowRef,
        pid: pid_t,
        windowId: Int,
        observedAliases: FullRescanWindowIdentityAliases?,
        failedPIDs: Set<pid_t> = [],
        sizeConstraints: WindowSizeConstraints? = nil
    ) -> FullRescanIdentityResolution {
        guard let controller else {
            return .process(nil)
        }
        let token = WindowToken(pid: pid, windowId: windowId)
        guard let existingEntry = controller.workspaceManager.entry(forWindowId: windowId) else {
            guard let sourceToken = pendingFullRescanIdentityRebindSource(
                for: token,
                axRef: axRef,
                controller: controller
            ) else {
                return .process(nil)
            }
            return .preserve(sourceToken)
        }
        guard let existingAXRef = existingEntry.axRef else { return .preserve(existingEntry.token) }
        let isSameElement = CFEqual(existingAXRef.element, axRef.element)
        let isKnownAlias = isKnownAXIdentityAlias(windowId: windowId, axRef: axRef)
            || observedAliases?.axRefs.contains(where: {
                CFEqual($0.element, existingAXRef.element)
            }) == true
        if !isSameElement,
           !isKnownAlias,
           failedPIDs.contains(existingEntry.pid)
        {
            return .preserve(existingEntry.token)
        }
        if existingEntry.token == token, isSameElement {
            return .process(existingEntry)
        }
        guard let windowId = UInt32(exactly: windowId) else {
            return .preserve(existingEntry.token)
        }
        let result = rekeyManagedWindowIdentity(
            from: existingEntry.token,
            to: token,
            windowId: windowId,
            axRef: axRef,
            sizeConstraints: sizeConstraints
        )
        guard let rekeyedEntry = result.committedEntry else {
            return .preserve(existingEntry.token)
        }
        return .process(rekeyedEntry)
    }

    private func pendingFullRescanIdentityRebindSource(
        for targetToken: WindowToken,
        axRef: AXWindowRef,
        controller: WMController
    ) -> WindowToken? {
        guard let windowId = UInt32(exactly: targetToken.windowId),
              let state = admissionRetryStateByWindowId[windowId],
              !state.exhausted,
              !state.identityRebindTargetDestroyed,
              case let .identityRebind(oldWindow, newWindow, _, _, _, _) = state.trigger,
              newWindow.token == targetToken,
              sameAXWindowIdentity(newWindow.axRef, axRef)
        else {
            return nil
        }
        if let source = state.identityRebindSource {
            return controller.workspaceManager.entry(for: source.handle)?.token
        }
        guard let sourceEntry = controller.workspaceManager.entry(for: oldWindow.token),
              let sourceAXRef = sourceEntry.axRef,
              sameAXWindowIdentity(sourceAXRef, oldWindow.axRef)
        else { return nil }
        return oldWindow.token
    }

    func updateIdentityAliases(
        _ aliasesByWindowId: [Int: FullRescanWindowIdentityAliases]
    ) {
        for (windowId, observedAliases) in aliasesByWindowId {
            var history = identityAliasesByWindowId[windowId] ?? .init()
            history.commit(observedAliases)
            identityAliasesByWindowId[windowId] = history
        }
    }

    func pruneIdentityAliases(retainingWindowIds: Set<Int>) {
        identityAliasesByWindowId = identityAliasesByWindowId.filter {
            retainingWindowIds.contains($0.key)
        }
    }

    func fullRescanIdentityDependencyPIDsByWindowId(
        entries: [WindowState]
    ) -> [Int: Set<pid_t>] {
        var result = identityAliasesByWindowId.reduce(into: [Int: Set<pid_t>]()) { result, element in
            if !element.value.pids.isEmpty {
                result[element.key] = element.value.pids
            }
        }
        for entry in entries {
            if let axRef = entry.axRef, let pid = AXWindowService.processIdentifier(axRef) {
                result[entry.windowId, default: []].insert(pid)
            }
        }
        return result
    }

    func fullRescanTargetPIDsDepending(
        onTerminatedPID terminatedPID: pid_t,
        entries: [WindowState]
    ) -> Set<pid_t> {
        let dependencyPIDsByWindowId = fullRescanIdentityDependencyPIDsByWindowId(entries: entries)
        return Set(entries.compactMap { entry in
            guard entry.pid != terminatedPID,
                  dependencyPIDsByWindowId[entry.windowId]?.contains(terminatedPID) == true
            else {
                return nil
            }
            return entry.pid
        })
    }

    func managedWindowToken(_ token: WindowToken, matchesObservedPid pid: pid_t) -> Bool {
        if token.pid == pid { return true }
        guard let entry = controller?.workspaceManager.entry(for: token) else { return false }
        if let axRef = entry.axRef, AXWindowService.processIdentifier(axRef) == pid { return true }
        if identityAliasesByWindowId[token.windowId]?.contains(pid: pid) == true { return true }
        guard let windowId = UInt32(exactly: token.windowId) else { return false }
        return windowInfoProvider(windowId)?.pid == pid
    }

    func isKnownAXIdentityAlias(windowId: Int, axRef: AXWindowRef) -> Bool {
        identityAliasesByWindowId[windowId]?.contains(axRef) == true
    }

    func canonicalObservedWindowToken(pid: pid_t, axRef: AXWindowRef) -> WindowToken {
        if let existingEntry = controller?.workspaceManager.entry(forWindowId: axRef.windowId),
           let existingAXRef = existingEntry.axRef
        {
            let matchesElement = CFEqual(existingAXRef.element, axRef.element)
            if matchesElement || isKnownAXIdentityAlias(windowId: axRef.windowId, axRef: axRef) {
                return existingEntry.token
            }
        }
        return WindowToken(pid: pid, windowId: axRef.windowId)
    }

    func focusedWindowToken(for pid: pid_t) -> WindowToken? {
        guard let axRef = resolveFocusedAXWindowRef(pid: pid) else { return nil }
        return canonicalObservedWindowToken(pid: pid, axRef: axRef)
    }

    func managedWindowDestroyDisposition(
        windowId: Int,
        axRef: AXWindowRef
    ) -> ManagedWindowDestroyDisposition {
        if let entry = controller?.workspaceManager.entry(forWindowId: windowId),
           let entryAXRef = entry.axRef,
           CFEqual(entryAXRef.element, axRef.element)
        {
            return .current
        }
        if let admissionWindowId = UInt32(exactly: windowId),
           let state = admissionRetryStateByWindowId[admissionWindowId],
           !state.exhausted,
           case let .identityRebind(oldWindow, newWindow, _, _, _, _) = state.trigger,
           newWindow.token.windowId == windowId,
           !CFEqual(oldWindow.axRef.element, newWindow.axRef.element),
           CFEqual(newWindow.axRef.element, axRef.element)
        {
            switch state.executionPhase {
            case .waiting,
                 .queued:
                return .waitingIdentityRebindTarget(
                    retryGeneration: state.generation,
                    oldWindow: oldWindow,
                    newWindow: newWindow
                )
            case let .running(executionOwner):
                return .pendingIdentityRebindTarget(
                    retryGeneration: state.generation,
                    executionOwner: executionOwner,
                    oldWindow: oldWindow,
                    newWindow: newWindow
                )
            }
        }
        return isCurrentAXIncarnation(windowId: windowId, axRef: axRef) ? .current : .stale
    }

    func cancelDestroyedWaitingManagedWindowIdentityRebind(
        windowId: UInt32,
        retryGeneration: UInt64,
        oldWindow: AXManagedWindowIdentity,
        newWindow: AXManagedWindowIdentity,
        axRef: AXWindowRef
    ) -> Bool {
        guard let state = admissionRetryStateByWindowId[windowId],
              !state.exhausted,
              state.generation == retryGeneration,
              state.executionPhase == .waiting || state.executionPhase == .queued,
              case let .identityRebind(retryOld, retryNew, _, _, _, _) = state.trigger,
              retryOld.token == oldWindow.token,
              retryNew.token == newWindow.token,
              CFEqual(retryOld.axRef.element, oldWindow.axRef.element),
              CFEqual(retryNew.axRef.element, newWindow.axRef.element),
              CFEqual(newWindow.axRef.element, axRef.element)
        else {
            return false
        }
        cancelCreatedWindowRetry(windowId: windowId)
        discardDeferredReplacementProtection(windowId: windowId)
        return true
    }

    func deferDestroyedPendingManagedWindowIdentityRebind(
        execution: AdmissionRetryExecution,
        oldWindow: AXManagedWindowIdentity,
        newWindow: AXManagedWindowIdentity,
        axRef: AXWindowRef
    ) -> Bool {
        guard var state = admissionRetryStateByWindowId[execution.windowId],
              !state.exhausted,
              state.generation == execution.generation,
              state.executionPhase == .running(execution.executionOwner),
              !state.identityRebindTargetDestroyed,
              case let .identityRebind(retryOld, retryNew, _, _, _, _) = state.trigger,
              retryOld.token == oldWindow.token,
              retryNew.token == newWindow.token,
              CFEqual(retryOld.axRef.element, oldWindow.axRef.element),
              CFEqual(retryNew.axRef.element, newWindow.axRef.element),
              CFEqual(newWindow.axRef.element, axRef.element)
        else {
            return false
        }
        state.identityRebindTargetDestroyed = true
        admissionRetryStateByWindowId[execution.windowId] = state
        return true
    }

    func isCurrentAXIncarnation(windowId: Int, axRef: AXWindowRef) -> Bool {
        if let entry = controller?.workspaceManager.entry(forWindowId: windowId) {
            guard let entryAXRef = entry.axRef else { return false }
            return CFEqual(entryAXRef.element, axRef.element)
        }
        if let admissionWindowId = UInt32(exactly: windowId),
           let retryState = admissionRetryStateByWindowId[admissionWindowId]
        {
            guard let retryAXRef = retryState.axRef else { return false }
            return CFEqual(retryAXRef.element, axRef.element)
        }
        if let quarantine = admissionQuarantineByWindowId[windowId] {
            return CFEqual(quarantine.axRef.element, axRef.element)
        }
        if let admissionWindowId = UInt32(exactly: windowId),
           deferredCreatedWindowIds.contains(admissionWindowId)
        {
            return false
        }
        if pendingCreatePlacementContext(for: windowId) != nil {
            return false
        }
        return true
    }

    private func resolveFocusedWindowValue(pid: pid_t) -> CFTypeRef? {
        let appElement = AXUIElementCreateApplication(pid)
        var focusedWindow: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindow
        )
        guard result == .success else { return nil }
        return focusedWindow
    }

    private func resolveFocusedAXWindowRef(pid: pid_t) -> AXWindowRef? {
        guard let windowElement = resolveFocusedWindowValue(pid: pid),
              CFGetTypeID(windowElement) == AXUIElementGetTypeID()
        else {
            return nil
        }
        let axElement = unsafeDowncast(windowElement, to: AXUIElement.self)
        return try? AXWindowRef(element: axElement)
    }
}

extension AXEventHandler {
    struct CreatedWindowIdentity {
        var axRef: AXWindowRef?
        var isSteamBootstrap = false
    }

    static func lookupCreatedWindowIdentity(_ token: WindowToken) async throws -> CreatedWindowIdentity {
        let windowId = UInt32(token.windowId)
        let app = NSRunningApplication(processIdentifier: token.pid)
        let axRef: AXWindowRef?
        do {
            if let app, AXManager.shouldTrack(app, pid: token.pid),
               let context = try await AppAXContextRegistry.getOrCreate(app, pid: token.pid)
            {
                axRef = try await context.windowRefAsync(windowId: windowId)
            } else {
                axRef = AXWindowService.axWindowRef(for: windowId, pid: token.pid)
            }
        } catch {
            guard !Task.isCancelled else { throw error }
            axRef = nil
        }
        return CreatedWindowIdentity(axRef: axRef)
    }

    func suspendCreatedWindowLookupExecution(_ execution: AdmissionRetryExecution) {
        guard var state = admissionRetryStateByWindowId[execution.windowId],
              state.generation == execution.generation,
              state.executionPhase == .running(execution.executionOwner)
        else { return }
        switch state.trigger {
        case .create,
             .candidate: break
        default: return
        }
        state.task = nil
        state.executionPhase = .waiting
        admissionRetryStateByWindowId[execution.windowId] = state
    }

    func requestCreatedWindowIdentity(token: WindowToken, execution: AdmissionRetryExecution?) {
        let windowId = UInt32(token.windowId)
        var state: AdmissionRetryState
        if let existing = admissionRetryStateByWindowId[windowId] {
            // A new create can look up identity while keeping the exhausted retry budget.
            if !existing.exhausted || execution != nil {
                guard case .create = existing.trigger else { return }
            }
            if case let .running(owner) = existing.executionPhase,
               execution != .init(windowId: windowId, generation: existing.generation, executionOwner: owner)
            {
                return
            }
            state = existing
        } else {
            guard execution == nil else { return }
            let generation = nextAdmissionRetryGeneration
            nextAdmissionRetryGeneration &+= 1
            state = AdmissionRetryState(
                expectedToken: token, axRef: nil, reason: .axWindowMissing,
                attempt: 0, generation: generation, trigger: .create,
                exhausted: false, task: nil
            )
        }
        state.task?.cancel()
        let executionOwner = nextAdmissionRetryExecutionOwner
        nextAdmissionRetryExecutionOwner &+= 1
        let lookupExecution = AdmissionRetryExecution(
            windowId: windowId, generation: state.generation, executionOwner: executionOwner
        )
        state.expectedToken = token
        state.trigger = .create
        state.identityRebindSource = nil
        state.executionPhase = .running(executionOwner)
        let provider = createdWindowIdentityProvider
        let query = lifecycleQueries.query
        state.task = Task { @MainActor [weak self] in
            let identity: CreatedWindowIdentity
            do {
                identity = try await provider(token)
            } catch {
                guard !Task.isCancelled else { return }
                identity = CreatedWindowIdentity(axRef: nil)
            }
            guard !Task.isCancelled else { return }
            let windowInfo = if identity.axRef != nil { try? await query(windowId) } else { nil as WindowServerInfo? }
            guard !Task.isCancelled else { return }
            self?.completeCreatedWindowIdentity(
                identity, token: token, execution: lookupExecution, windowInfo: windowInfo
            )
        }
        admissionRetryStateByWindowId[windowId] = state
    }

    func completeCreatedWindowIdentity(
        _ identity: CreatedWindowIdentity, token: WindowToken, execution: AdmissionRetryExecution,
        windowInfo: WindowServerInfo?
    ) {
        let windowId = execution.windowId
        guard let controller,
              var state = admissionRetryStateByWindowId[windowId],
              state.generation == execution.generation,
              state.executionPhase == .running(execution.executionOwner),
              state.expectedToken == token,
              case .create = state.trigger
        else { return }
        defer { advanceLifecycleRetryGeneration(windowId: windowId, from: execution.generation) }
        state.task = nil
        state.executionPhase = .waiting
        admissionRetryStateByWindowId[windowId] = state
        if controller.isDiscoveryInProgress {
            deferCreateDuringDiscovery(windowId)
            return
        }
        guard let axRef = identity.axRef, axRef.windowId == Int(windowId) else {
            retryCreatedWindowIdentity(token: token, reason: .axWindowMissing)
            return
        }
        guard windowInfo?.token(matching: windowId) == token else {
            retryCreatedWindowIdentity(token: token, reason: .windowInfoMissing)
            return
        }
        if shouldDeferCreateForInactiveNativeSpace(liveCreateSpace(for: windowId)) {
            deferCreatedWindow(windowId)
            return
        }
        prepareAndTrackCreatedWindow(
            windowId: windowId, windowInfo: windowInfo,
            fallbackToken: token, fallbackAXRef: axRef
        )
    }

    private func retryCreatedWindowIdentity(token: WindowToken, reason: WindowAdmissionPendingReason) {
        _ = preparedCreateCandidate(
            from: .pending(token: token, axRef: nil, reason: reason),
            windowId: UInt32(token.windowId),
            trigger: .create
        )
    }
}

enum WindowAdmissionPendingReason: String, Equatable {
    case windowInfoMissing = "window_info_missing"
    case axWindowMissing = "ax_window_missing"
    case factsDeferred = "facts_deferred"
    case windowServerEvidenceMissing = "window_server_evidence_missing"
    case degenerateGeometry = "degenerate_geometry"

    var hasVerifiedExternalWindowIdentity: Bool {
        self != .windowServerEvidenceMissing
    }
}

enum WindowAdmissionRejectionReason: String, Equatable {
    case invalidIdentity = "invalid_identity"
    case ownedWindow = "owned_window"
    case externalSurface = "external_surface"
    case quarantined = "quarantined"
    case retryExhausted = "retry_exhausted"
    case terminalFrameRefusal = "terminal_frame_refusal"
}

enum ActivationRetryReason: String, Equatable {
    case missingFocusedWindow = "missing_focused_window"
    case pendingFocusMismatch = "pending_focus_mismatch"
    case pendingFocusUnmanagedToken = "pending_focus_unmanaged_token"
    case retryExhausted = "retry_exhausted"
}

extension WindowDecision {
    @MainActor
    var admissionPendingReason: WindowAdmissionPendingReason {
        deferredReason == .windowServerEvidenceMissing ? .windowServerEvidenceMissing : .factsDeferred
    }

    @MainActor
    var admissionRejectionReason: WindowAdmissionRejectionReason {
        .externalSurface
    }
}

extension WindowServerInfo {
    func token(matching windowId: UInt32) -> WindowToken? {
        guard id == windowId else { return nil }
        return WindowToken(pid: pid_t(pid), windowId: Int(windowId))
    }
}

enum ActivationCallOrigin: String {
    case appTerminationProbe
    case external
    case probe
    case retry
}

enum ActivationRequestDisposition {
    case matchesActiveRequest(ManagedFocusRequest)
    case conflictsWithPendingRequest(ManagedFocusRequest)
    case unrelatedNoRequest
}

enum PendingFocusedManagedActivationRequest {
    case matchesActiveRequest(UInt64)
    case conflictsWithPendingRequest(UInt64)
    case unrelatedNoRequest

    init(_ disposition: ActivationRequestDisposition) {
        switch disposition {
        case let .matchesActiveRequest(request):
            self = .matchesActiveRequest(request.requestId)
        case let .conflictsWithPendingRequest(request):
            self = .conflictsWithPendingRequest(request.requestId)
        case .unrelatedNoRequest:
            self = .unrelatedNoRequest
        }
    }

    var requestId: UInt64? {
        switch self {
        case let .matchesActiveRequest(requestId),
             let .conflictsWithPendingRequest(requestId):
            requestId
        case .unrelatedNoRequest:
            nil
        }
    }
}

struct PendingFocusedManagedActivation {
    let source: ActivationEventSource
    let origin: ActivationCallOrigin
    let observationGeneration: UInt64
    let appFullscreen: Bool
    let request: PendingFocusedManagedActivationRequest
    let callbackGeneration: UInt64?
}

enum WindowRuleRetryAuthority: Equatable {
    case automatic
    case explicitRuleApply
}

enum AdmissionRetryTrigger {
    case create
    case candidate(
        token: WindowToken,
        axRef: AXWindowRef,
        placementOrigin: WorkspacePlacementOrigin = .liveCreate
    )
    case focused(
        token: WindowToken,
        source: ActivationEventSource,
        observationGeneration: UInt64,
        callbackGeneration: UInt64?
    )
    case identityRebind(
        oldWindow: AXManagedWindowIdentity,
        newWindow: AXManagedWindowIdentity,
        managedReplacementMetadata: ManagedReplacementMetadata?,
        admissionHints: ManagedWindowAdmissionHints?,
        sizeConstraints: WindowSizeConstraints?,
        minimizedAttribute: Bool? = nil
    )
    case ruleReevaluation(
        token: WindowToken,
        axRef: AXWindowRef,
        authority: WindowRuleRetryAuthority = .automatic
    )

    var allowsTrackedIdentityReplacement: Bool {
        if case .create = self { return true }
        return false
    }

    var placementOrigin: WorkspacePlacementOrigin {
        guard case let .candidate(_, _, placementOrigin) = self else {
            return .liveCreate
        }
        return placementOrigin
    }

    var priority: Int {
        switch self {
        case .create:
            0
        case .ruleReevaluation:
            1
        case .candidate:
            2
        case .focused:
            3
        case .identityRebind:
            4
        }
    }

    var protectionPIDs: Set<pid_t> {
        switch self {
        case .create:
            []
        case let .candidate(token, _, _),
             let .focused(token, _, _, _),
             let .ruleReevaluation(token, _, _):
            [token.pid]
        case let .identityRebind(oldWindow, newWindow, _, _, _, _):
            [oldWindow.token.pid, newWindow.token.pid]
        }
    }

    var protectsMissingEntriesDuringAdmission: Bool {
        if case .ruleReevaluation = self { return false }
        return true
    }

    var focusedAdmissionContinuation: FocusedAdmissionRetryContinuation? {
        guard case let .focused(token, source, observationGeneration, callbackGeneration) = self else {
            return nil
        }
        return FocusedAdmissionRetryContinuation(
            token: token,
            source: source,
            observationGeneration: observationGeneration,
            callbackGeneration: callbackGeneration
        )
    }
}

enum ManagedWindowIdentityRebindResult {
    case committed(WindowState)
    case pending
    case rejected

    var committedEntry: WindowState? {
        guard case let .committed(entry) = self else { return nil }
        return entry
    }

    var isHandled: Bool {
        switch self {
        case .committed,
             .pending:
            true
        case .rejected:
            false
        }
    }
}

struct AdmissionRetryExecution: Equatable, Sendable {
    let windowId: UInt32
    let generation: UInt64
    let executionOwner: UInt64
}

struct FocusedAdmissionRetryContinuation: Equatable, Sendable {
    let token: WindowToken
    let source: ActivationEventSource
    let observationGeneration: UInt64
    let callbackGeneration: UInt64?
}

struct AdmissionRetryState {
    var expectedToken: WindowToken?
    var axRef: AXWindowRef?
    var reason: WindowAdmissionPendingReason
    var attempt: Int
    var generation: UInt64
    var trigger: AdmissionRetryTrigger
    var identityRebindSource: ManagedWindowIdentityRebindSource?
    var focusedAdmissionContinuation: FocusedAdmissionRetryContinuation?
    var exhausted: Bool
    var executionPhase: AdmissionRetryExecutionPhase = .waiting
    var identityRebindTargetDestroyed = false
    var rebindMinimization: WindowMinimizationObservation?
    var preparedSubscriptionRetainCount = 0
    var focusedAdmissionReplayExecutionOwner: UInt64?
    var task: Task<Void, Never>?
}

enum AdmissionRetryExecutionPhase: Equatable {
    case waiting
    case queued
    case running(UInt64)
}

struct ManagedReplacementFocusKey: Hashable, Equatable {
    let pid: pid_t
    let workspaceId: WorkspaceDescriptor.ID
}

struct ManagedWindowIdentityRebindSource {
    let handle: WindowHandle
    let requestOrder: UInt64
    var closedToken: WindowToken?
}

struct AdmissionRetrySchedule {
    let expectedToken: WindowToken?
    let axRef: AXWindowRef?
    let reason: WindowAdmissionPendingReason
    let trigger: AdmissionRetryTrigger
    var identityRebindSource: ManagedWindowIdentityRebindSource?
    let focusedAdmissionContinuation: FocusedAdmissionRetryContinuation?
    let preparedSubscriptionRetainCount: Int
}

struct DeferredReplacementProtection {
    var protectedTokens: Set<WindowToken>
    var scope: RescanScope
    var fallbackProtectedTokens: Set<WindowToken> = []
    var permitsPIDFallback = true
}

enum AdmissionIncarnationRelation: Equatable {
    case same
    case bindsIdentity
    case replacement
}

struct TerminalFrameFailureState {
    let axRef: AXWindowRef
    var count: Int
}

struct AdmissionQuarantine {
    let token: WindowToken
    let axRef: AXWindowRef
}

enum FullRescanIdentityResolution {
    case process(WindowState?)
    case preserve(WindowToken)
}

enum ManagedWindowRetirementReason {
    case destroyed(shouldRecoverFocus: Bool, allowsPreferredRecoveryToken: Bool)
    case authoritativeRescan
    case decisionRejection
    case staleIncarnation
    case terminalFrameRefusal
}

struct ManagedWindowRetirementPolicy {
    let shouldRecoverFocus: Bool
    let allowsPreferredRecoveryToken: Bool
    let traceReason: String
    let removesIdentityAliases: Bool
    let preservesLiveFocusAsExternal: Bool
}

struct WindowIdentityAliasGeneration {
    var pids: Set<pid_t>
    var axRefs: [AXWindowRef]

    init(_ aliases: FullRescanWindowIdentityAliases) {
        pids = aliases.pids
        axRefs = []
        axRefs.reserveCapacity(aliases.axRefs.count)
        for axRef in aliases.axRefs where !contains(axRef) {
            axRefs.append(axRef)
        }
    }

    var isEmpty: Bool {
        pids.isEmpty && axRefs.isEmpty
    }

    func contains(_ axRef: AXWindowRef) -> Bool {
        axRefs.contains { CFEqual($0.element, axRef.element) }
    }

    mutating func remove(pid: pid_t) {
        pids.remove(pid)
        axRefs.removeAll { AXWindowService.processIdentifier($0) == pid }
    }
}

struct WindowIdentityAliasHistory {
    private(set) var current: WindowIdentityAliasGeneration?
    private(set) var previous: WindowIdentityAliasGeneration?

    var pids: Set<pid_t> {
        (current?.pids ?? []).union(previous?.pids ?? [])
    }

    mutating func commit(_ aliases: FullRescanWindowIdentityAliases) {
        previous = current
        current = WindowIdentityAliasGeneration(aliases)
    }

    func contains(pid: pid_t) -> Bool {
        current?.pids.contains(pid) == true || previous?.pids.contains(pid) == true
    }

    func contains(_ axRef: AXWindowRef) -> Bool {
        current?.contains(axRef) == true || previous?.contains(axRef) == true
    }

    func contains(_ lhs: AXWindowRef, and rhs: AXWindowRef) -> Bool {
        current?.contains(lhs) == true && current?.contains(rhs) == true
            || previous?.contains(lhs) == true && previous?.contains(rhs) == true
    }

    mutating func remove(pid: pid_t) {
        current?.remove(pid: pid)
        previous?.remove(pid: pid)
        if current?.isEmpty == true {
            current = nil
        }
        if previous?.isEmpty == true {
            previous = nil
        }
    }

    var isEmpty: Bool {
        current == nil && previous == nil
    }
}

extension PendingFocusedManagedActivation {
    init(facts: ActivationFacts, requestDisposition: ActivationRequestDisposition, appFullscreen: Bool) {
        self.init(
            source: facts.source,
            origin: facts.origin,
            observationGeneration: facts.observationGeneration,
            appFullscreen: appFullscreen,
            request: .init(requestDisposition),
            callbackGeneration: facts.callbackGeneration
        )
    }
}

extension AXEventHandler {
    struct WindowCloseFocusRecoveryContext {
        let workspaceId: WorkspaceDescriptor.ID
        let closedToken: WindowToken
        let expiresAt: Date
    }

    struct RecentMouseFocusIntent {
        let token: WindowToken
        let expiresAt: Date
    }
}

extension AXEventHandler {
    struct PreparedCreate {
        let windowId: UInt32
        let token: WindowToken
        let axRef: AXWindowRef
        let ruleEffects: ManagedWindowRuleEffects
        let admissionHints: ManagedWindowAdmissionHints
        let appFullscreen: Bool
        var isMinimized: Bool?
        let replacementMetadata: ManagedReplacementMetadata
        let structuralReplacementMatch: StructuralReplacementMatch?
        var observedFrame: CGRect?
        var initialPlacementContext: InitialPlacementContext?

        var bundleId: String? {
            replacementMetadata.bundleId
        }

        var workspaceId: WorkspaceDescriptor.ID {
            replacementMetadata.workspaceId
        }

        var mode: TrackedWindowMode {
            replacementMetadata.mode
        }
    }

    enum CreatePreparationOutcome {
        case prepared(PreparedCreate)
        case alreadyTracked(WindowToken)
        case identityRebindPending
        case pending(token: WindowToken?, axRef: AXWindowRef?, reason: WindowAdmissionPendingReason)
        case ignored(token: WindowToken?, reason: WindowAdmissionRejectionReason)
    }

    enum WindowDestroyEvidence {
        case transientLifecycle, windowClosed
    }

    struct PreparedDestroy {
        let token: WindowToken
        let replacementMetadata: ManagedReplacementMetadata
        var evidence: WindowDestroyEvidence
        var destroyedAXWindow: AXWindowRef?

        var bundleId: String? {
            replacementMetadata.bundleId
        }

        var workspaceId: WorkspaceDescriptor.ID {
            replacementMetadata.workspaceId
        }

        var mode: TrackedWindowMode {
            replacementMetadata.mode
        }
    }
}

extension AXEventHandler {
    func protectDeferredReplacement(
        windowId: UInt32,
        token: WindowToken,
        scope: RescanScope
    ) {
        let protectedScope = scope.merged(with: .targeted(
            appPIDs: [token.pid],
            nativeSpaceIds: []
        ))
        if var protection = deferredReplacementProtectionsByWindowId[windowId] {
            protection.protectedTokens.insert(token)
            protection.fallbackProtectedTokens.removeAll()
            protection.permitsPIDFallback = false
            protection.scope = protection.scope.merged(with: protectedScope)
            deferredReplacementProtectionsByWindowId[windowId] = protection
        } else {
            deferredReplacementProtectionsByWindowId[windowId] = DeferredReplacementProtection(
                protectedTokens: [token],
                scope: protectedScope,
                permitsPIDFallback: false
            )
        }
    }

    func recordDeferredReplacementAssessment(
        windowId: UInt32,
        scope: RescanScope
    ) {
        if var protection = deferredReplacementProtectionsByWindowId[windowId] {
            protection.fallbackProtectedTokens.removeAll()
            protection.permitsPIDFallback = false
            protection.scope = protection.scope.merged(with: scope)
            deferredReplacementProtectionsByWindowId[windowId] = protection
        } else {
            deferredReplacementProtectionsByWindowId[windowId] = DeferredReplacementProtection(
                protectedTokens: [],
                scope: scope,
                permitsPIDFallback: false
            )
        }
    }

    func protectMissingEntriesDuringUnsettledAdmission(
        candidates: Set<WindowToken>,
        scope: RescanScope
    ) -> Set<WindowToken> {
        guard !candidates.isEmpty else { return [] }
        let retryWindowIds = Set(
            admissionRetryStateByWindowId.compactMap { windowId, state in
                state.exhausted || !state.trigger.protectsMissingEntriesDuringAdmission
                    ? nil
                    : windowId
            }
        )
        let unsettledWindowIds = deferredCreatedWindowIds.union(retryWindowIds)
        var protectedTokens: Set<WindowToken> = []
        for windowId in unsettledWindowIds {
            let retryState = admissionRetryStateByWindowId[windowId]
            let existingProtection = deferredReplacementProtectionsByWindowId[windowId]
            let exactTokens = candidates.intersection(existingProtection?.protectedTokens ?? [])
            protectedTokens.formUnion(exactTokens)
            guard existingProtection?.permitsPIDFallback != false else { continue }
            let retainedFallbackTokens = candidates.intersection(
                existingProtection?.fallbackProtectedTokens ?? []
            )
            protectedTokens.formUnion(retainedFallbackTokens)
            let pids = fallbackProtectionPIDs(
                windowId: windowId,
                retryState: retryState,
                retainedFallbackTokens: retainedFallbackTokens
            )
            let matchingTokens = Set(candidates.filter { pids.contains($0.pid) })
            if !matchingTokens.isEmpty {
                let protectedScope = scope.merged(with: .targeted(
                    appPIDs: Set(matchingTokens.map(\.pid)),
                    nativeSpaceIds: []
                ))
                if var protection = deferredReplacementProtectionsByWindowId[windowId] {
                    protection.fallbackProtectedTokens.formUnion(matchingTokens)
                    protection.scope = protection.scope.merged(with: protectedScope)
                    deferredReplacementProtectionsByWindowId[windowId] = protection
                } else {
                    deferredReplacementProtectionsByWindowId[windowId] =
                        DeferredReplacementProtection(
                            protectedTokens: [],
                            scope: protectedScope,
                            fallbackProtectedTokens: matchingTokens
                        )
                }
            }
            protectedTokens.formUnion(matchingTokens)
        }
        return protectedTokens
    }

    func rejectDeferredReplacement(windowId: UInt32) {
        guard let protection = deferredReplacementProtectionsByWindowId.removeValue(forKey: windowId)
        else {
            return
        }
        guard !protection.protectedTokens.isEmpty
            || !protection.fallbackProtectedTokens.isEmpty
        else {
            return
        }
        controller?.layoutRefreshController.scheduleMissingConfirmation(scope: protection.scope)
    }

    func discardDeferredReplacementProtection(windowId: UInt32) {
        deferredReplacementProtectionsByWindowId.removeValue(forKey: windowId)
    }

    func finishDeferredReplacementAfterTracking(windowId: UInt32) {
        guard let protection = deferredReplacementProtectionsByWindowId.removeValue(forKey: windowId),
              let controller
        else {
            return
        }
        if protection.protectedTokens.union(protection.fallbackProtectedTokens).contains(where: {
            controller.workspaceManager.entry(for: $0) != nil
        }) {
            controller.layoutRefreshController.scheduleMissingConfirmation(scope: protection.scope)
        }
    }

    func finishDeferredReplacementAfterTracking(windowId: Int) {
        guard let windowId = UInt32(exactly: windowId) else { return }
        finishDeferredReplacementAfterTracking(windowId: windowId)
    }

    func pruneDeferredReplacementProtections(forTerminatedPID pid: pid_t) {
        for windowId in Array(deferredReplacementProtectionsByWindowId.keys) {
            guard var protection = deferredReplacementProtectionsByWindowId[windowId] else {
                continue
            }
            let containedTerminatedPID = protection.protectedTokens.contains { $0.pid == pid }
                || protection.fallbackProtectedTokens.contains { $0.pid == pid }
            guard containedTerminatedPID else { continue }
            protection.protectedTokens = protection.protectedTokens.filter { $0.pid != pid }
            protection.fallbackProtectedTokens = protection.fallbackProtectedTokens.filter {
                $0.pid != pid
            }
            if protection.protectedTokens.isEmpty,
               protection.fallbackProtectedTokens.isEmpty
            {
                deferredReplacementProtectionsByWindowId.removeValue(forKey: windowId)
            } else {
                deferredReplacementProtectionsByWindowId[windowId] = protection
            }
        }
    }

    private func fallbackProtectionPIDs(
        windowId: UInt32,
        retryState: AdmissionRetryState?,
        retainedFallbackTokens: Set<WindowToken>
    ) -> Set<pid_t> {
        var pids = Set(retainedFallbackTokens.map(\.pid))
        pids.formUnion(retryState?.trigger.protectionPIDs ?? [])
        if let expectedPID = retryState?.expectedToken?.pid {
            pids.insert(expectedPID)
        }
        if let axPID = retryState?.axRef.flatMap(AXWindowService.processIdentifier),
           axPID > 0
        {
            pids.insert(axPID)
        }
        pids.formUnion(identityAliasesByWindowId[Int(windowId)]?.pids ?? [])
        if pids.isEmpty, let windowInfo = resolveWindowInfo(windowId) {
            pids.insert(pid_t(windowInfo.pid))
        }
        return pids
    }
}

extension AXEventHandler {
    func clearTerminalFrameFailure(windowId: Int) {
        terminalFrameFailureStateByWindowId.removeValue(forKey: windowId)
    }

    func discardStaleManagedWindowIncarnation(_ entry: WindowState) {
        retireManagedWindow(entry, reason: .staleIncarnation)
    }

    func retireManagedWindow(
        _ entry: WindowState,
        reason: ManagedWindowRetirementReason
    ) {
        guard let controller else { return }
        let token = entry.token
        let workspaceId = entry.workspaceId
        let ownsLiveFocus = controller.workspaceManager.nativeManagedFocusToken == token
            || controller.workspaceManager.externalFocusToken == token
        let policy = retirementPolicy(for: reason)

        var oldFrames: [WindowToken: CGRect] = [:]
        var removedNodeId: NodeId?
        var removedNiriColumn = false
        if let engine = controller.niriEngine {
            oldFrames = engine.captureWindowFrames(in: workspaceId)
            let node = engine.findNode(for: token, in: workspaceId)
            removedNodeId = node?.id
            removedNiriColumn = node.flatMap { engine.column(of: $0) }?.windowNodes.count == 1
        }

        prepareRetirementFocus(entry, policy: policy, ownsLiveFocus: ownsLiveFocus, controller: controller)
        controller.mouseEventHandler.discardNativeTitleBarDrag(for: token)
        _ = controller.workspaceManager.removeWindow(pid: token.pid, windowId: token.windowId)
        if let axRef = entry.axRef {
            noteManagedWindowSubscriptionIdentityChanged()
            finishDeferredReplacementAfterTracking(windowId: token.windowId)
            controller.axManager.removeWindowState(pid: token.pid, expectedWindow: axRef)
        }
        controller.clearManualWindowOverride(for: token)
        if policy.removesIdentityAliases {
            identityAliasesByWindowId.removeValue(forKey: token.windowId)
        }

        controller.layoutRefreshController.requestWindowRemoval(
            .init(
                workspaceId: workspaceId,
                removedNodeId: removedNodeId,
                removedNiriColumn: removedNiriColumn,
                niriOldFrames: oldFrames,
                shouldRecoverFocus: policy.shouldRecoverFocus,
                allowsPreferredRecoveryToken: policy.allowsPreferredRecoveryToken
            )
        )
        if case .terminalFrameRefusal = reason {
            controller.surfaceReconciler.noteRestackOccurred()
        }
    }

    func retireManagedWindowFromAuthoritativeRescan(_ entry: WindowState) {
        retireManagedWindow(entry, reason: .authoritativeRescan)
    }

    func retireManagedWindowAfterDecisionRejection(_ entry: WindowState) {
        retireManagedWindow(entry, reason: .decisionRejection)
    }

    func handleTerminalFrameRefusal(_ refusal: AXFrameTerminalRefusal) {
        guard let controller,
              let entry = terminalRefusalEntry(refusal, controller: controller)
        else { return }

        guard recordTerminalFrameFailure(for: entry) >= 2 else {
            controller.axManager.forceApplyNextFrame(for: entry.windowId)
            controller.layoutRefreshController.requestRelayout(
                reason: .observedConstraintsChanged,
                affectedWorkspaceIds: [entry.workspaceId]
            )
            return
        }

        quarantineAfterTerminalFrameRefusal(entry)
    }

    private func retirementPolicy(
        for reason: ManagedWindowRetirementReason
    ) -> ManagedWindowRetirementPolicy {
        switch reason {
        case let .destroyed(shouldRecoverFocus, allowsPreferredRecoveryToken):
            return ManagedWindowRetirementPolicy(
                shouldRecoverFocus: shouldRecoverFocus,
                allowsPreferredRecoveryToken: allowsPreferredRecoveryToken,
                traceReason: "focused_token_removed",
                removesIdentityAliases: true,
                preservesLiveFocusAsExternal: false
            )
        case .authoritativeRescan:
            return ManagedWindowRetirementPolicy(
                shouldRecoverFocus: false,
                allowsPreferredRecoveryToken: false,
                traceReason: "authoritative_rescan_retirement",
                removesIdentityAliases: true,
                preservesLiveFocusAsExternal: false
            )
        case .decisionRejection:
            return ManagedWindowRetirementPolicy(
                shouldRecoverFocus: false,
                allowsPreferredRecoveryToken: false,
                traceReason: "window_decision_rejected",
                removesIdentityAliases: true,
                preservesLiveFocusAsExternal: true
            )
        case .staleIncarnation:
            return ManagedWindowRetirementPolicy(
                shouldRecoverFocus: false,
                allowsPreferredRecoveryToken: false,
                traceReason: "stale_ax_incarnation",
                removesIdentityAliases: true,
                preservesLiveFocusAsExternal: false
            )
        case .terminalFrameRefusal:
            return ManagedWindowRetirementPolicy(
                shouldRecoverFocus: false,
                allowsPreferredRecoveryToken: false,
                traceReason: "admission_quarantine",
                removesIdentityAliases: false,
                preservesLiveFocusAsExternal: true
            )
        }
    }

    private func terminalRefusalEntry(
        _ refusal: AXFrameTerminalRefusal,
        controller: WMController
    ) -> WindowState? {
        guard isAdmissionRefusal(refusal.failureReason) else { return nil }
        guard WMController.isMeaningfulAdmissionFrame(refusal.targetFrame),
              !WMController.isMeaningfulAdmissionFrame(refusal.observedFrame)
        else {
            controller.adoptObservedMinimumAfterTerminalSizeWriteFailure(refusal)
            return nil
        }
        guard let entry = controller.workspaceManager.entry(forWindowId: refusal.windowId),
              entry.axRef != nil,
              entry.mode == .tiling,
              controller.workspaceManager.hiddenState(for: entry.token) == nil
        else { return nil }
        return entry
    }

    private func isAdmissionRefusal(_ reason: AXFrameWriteFailureReason) -> Bool {
        switch reason {
        case .sizeWriteFailed,
             .verificationMismatch:
            true
        default:
            false
        }
    }

    private func recordTerminalFrameFailure(for entry: WindowState) -> Int {
        guard let axRef = entry.axRef else { return 0 }
        if var state = terminalFrameFailureStateByWindowId[entry.windowId],
           CFEqual(state.axRef.element, axRef.element)
        {
            state.count += 1
            terminalFrameFailureStateByWindowId[entry.windowId] = state
            return state.count
        }
        terminalFrameFailureStateByWindowId[entry.windowId] = TerminalFrameFailureState(
            axRef: axRef,
            count: 1
        )
        return 1
    }

    private func quarantineAfterTerminalFrameRefusal(_ entry: WindowState) {
        guard let axRef = entry.axRef else { return }
        admissionQuarantineByWindowId[entry.windowId] = AdmissionQuarantine(
            token: entry.token,
            axRef: axRef
        )
        retireManagedWindow(entry, reason: .terminalFrameRefusal)
    }

    private func prepareRetirementFocus(
        _ entry: WindowState,
        policy: ManagedWindowRetirementPolicy,
        ownsLiveFocus: Bool,
        controller: WMController
    ) {
        let token = entry.token
        let workspaceId = entry.workspaceId
        clearTerminalFrameFailure(windowId: token.windowId)
        cancelCreatedWindowRetry(windowId: token.windowId)
        cancelSameAppCloseProbe(matchingFocusedToken: token, reason: policy.traceReason)
        if let request = controller.intentLedger.activeManagedRequest(for: token),
           case .awaitingSameAppActivation = request.phase
        {
            controller.cancelManagedFocusRequestAndRestoreSource(request)
        } else {
            clearManagedFocusState(
                matching: token,
                workspaceId: workspaceId,
                preservesExternalFocusIdentity: policy.preservesLiveFocusAsExternal && ownsLiveFocus
            )
        }
        if policy.preservesLiveFocusAsExternal, ownsLiveFocus {
            _ = controller.workspaceManager.externalizeNativeFocus(matching: token)
        }
    }
}
