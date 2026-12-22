// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniIPC

@MainActor
struct WindowRuleReevaluation {
    struct Evidence {
        var windowInfo: WindowServerInfo?
        var facts: AXWindowService.CollectedFacts?
    }

    let controller: WMController
    private(set) var context: WindowRuleReevaluationContext
    private let stillWantsExplicitApply: (() -> Bool)?
    private let epochSeq: UInt64
    private let epochDomains: InvalidationDomain = [.workspace, .layout, .focus, .fullscreen]
    private var liveWindowsByToken: [WindowToken: AXWindowRef] = [:]
    private var topLevelInventoryTokens: Set<WindowToken> = []
    private var tokensToReevaluate: Set<WindowToken> = []
    private var resolvedAnyTarget = false
    private var relayoutNeeded = false
    private var ruleRelayoutNeeded = false
    private var evaluatedAnyWindow = false
    private var affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []

    init(
        controller: WMController,
        context: WindowRuleReevaluationContext,
        stillWantsExplicitApply: (() -> Bool)?
    ) {
        self.controller = controller
        self.context = context
        self.stillWantsExplicitApply = stillWantsExplicitApply
        epochSeq = controller.workspaceManager.worldSeq
    }

    private var nativeEpochIsCurrent: Bool {
        !Task.isCancelled && controller.workspaceManager.isSeqEpochCurrent(epochSeq, domains: epochDomains)
    }

    private func outcome(stale: Bool) -> WindowRuleReevaluationOutcome {
        WindowRuleReevaluationOutcome(
            resolvedAnyTarget: resolvedAnyTarget,
            evaluatedAnyWindow: stale ? false : evaluatedAnyWindow,
            relayoutNeeded: stale ? false : relayoutNeeded,
            stale: stale
        )
    }

    mutating func run(
        for targets: Set<WindowRuleReevaluationTarget>,
        didApply: (borrowing WMController.WindowDecisionEvaluation) -> Void
    ) async -> WindowRuleReevaluationOutcome {
        let pidTargets = collectDirectTargets(targets)
        guard await collectPIDTargets(pidTargets), nativeEpochIsCurrent else { return outcome(stale: true) }
        guard !tokensToReevaluate.isEmpty else { return outcome(stale: false) }
        var evidence = await batchedWindowServerInfo(for: tokensToReevaluate)
        guard nativeEpochIsCurrent else { return outcome(stale: true) }
        if context == .automatic, !(await prepareAutomaticFacts(into: &evidence)) {
            return outcome(stale: true)
        }
        if context == .explicitRuleApply, stillWantsExplicitApply?() == false {
            context = .automatic
        }
        applyPreparedTargets(evidence, didApply: didApply)
        return outcome(stale: false)
    }

    private mutating func prepareAutomaticFacts(into evidence: inout [WindowToken: Evidence]?) async -> Bool {
        guard evidence != nil else { return true }
        for token in tokensToReevaluate {
            guard let entry = controller.workspaceManager.entry(for: token),
                  entry.target.hostedMetadata == nil, let current = entry.axRef,
                  let ref = liveWindowsByToken[token], sameAXWindowIdentity(current, ref),
                  let worker = AppAXContextRegistry.contexts[token.pid]?.axThread
            else { continue }
            let app = controller.resolvedAppInfo(for: token.pid)
            let policy = app?.activationPolicy
            let bundleId = app?.bundleId
            let needsTitle = controller.windowRuleEngine.requiresTitle(for: bundleId, appName: app?.name)
            let read = controller.axEventHandler.ruleReevaluation.readWindowFacts
            do {
                let facts = try await worker.runInLoop { _ in
                    read(ref, policy, bundleId, needsTitle)
                }
                evidence?[token, default: Evidence()].facts = facts
            } catch {
                guard nativeEpochIsCurrent else { return false }
                tokensToReevaluate.remove(token)
                continue
            }
            guard nativeEpochIsCurrent, AppAXContextRegistry.contexts[token.pid]?.axThread === worker,
                  let bound = controller.workspaceManager.entry(for: token)?.axRef,
                  sameAXWindowIdentity(ref, bound)
            else { return false }
        }
        return true
    }

    private mutating func prepareWindow(
        _ token: WindowToken,
        evidence: Evidence?,
        windowServerLookupAttempted: Bool
    ) -> RuleReevaluationWindow? {
        let existingEntry = controller.workspaceManager.entry(for: token)
        guard existingEntry?.target.hostedMetadata == nil else { return nil }
        let axRef = liveWindowsByToken[token] ?? existingEntry?.axRef
        guard let axRef else { return nil }
        let isTracked = existingEntry?.token != nil
        let createPlacementContext = isTracked
            ? nil : controller.axEventHandler.pendingCreatePlacementContext(for: token.windowId)
        let placementOrigin: WorkspacePlacementOrigin = createPlacementContext == nil
            ? .discovery
            : .liveCreate

        evaluatedAnyWindow = true
        let evaluation = controller.evaluateWindowDisposition(
            axRef: axRef,
            pid: token.pid,
            windowInfo: evidence?.windowInfo,
            windowServerLookupAttempted: windowServerLookupAttempted,
            preparedFacts: evidence?.facts
        )
        let ruleEffects = evaluation.decision.disposition == .undecided
            ? existingEntry?.ruleEffects ?? evaluation.decision.ruleEffects
            : evaluation.decision.ruleEffects
        let admissionHints = evaluation.decision.disposition == .undecided
            ? existingEntry?.admissionHints ?? evaluation.decision.admissionHints
            : evaluation.decision.admissionHints

        guard let decidedMode = controller.trackedModePreservingAutomaticFallbackState(
            decision: evaluation.decision,
            existingEntry: existingEntry,
            context: context
        ) else {
            reject(token, existingEntry: existingEntry, evaluation: evaluation)
            return nil
        }
        guard let admission = controller.resolveWindowAdmission(
            evaluation: evaluation,
            axRef: axRef,
            requestedMode: decidedMode,
            existingMode: existingEntry?.mode
        ) else {
            controller.axEventHandler.scheduleGeometryAdmissionRetry(
                token: token, axRef: axRef, existingEntry: existingEntry,
                placementOrigin: placementOrigin, ruleAuthority: retryAuthority
            )
            return nil
        }
        return RuleReevaluationWindow(
            token: token, axRef: axRef, existingEntry: existingEntry,
            evaluation: evaluation, ruleEffects: ruleEffects, admissionHints: admissionHints,
            admission: admission, placementOrigin: placementOrigin,
            createPlacementContext: createPlacementContext
        )
    }

    private mutating func reject(
        _ token: WindowToken,
        existingEntry: WindowState?,
        evaluation: WMController.WindowDecisionEvaluation
    ) {
        controller.axEventHandler.cancelTrackedTilingPromotionRetry(windowId: token.windowId)
        if let existingEntry {
            affectedWorkspaceIds.insert(existingEntry.workspaceId)
            controller.axEventHandler.retireManagedWindowAfterDecisionRejection(existingEntry)
            relayoutNeeded = true
        } else if evaluation.decision.disposition != .undecided {
            controller.axEventHandler.discardCreatePlacementContext(for: token.windowId)
        }
    }

    private mutating func apply(_ window: RuleReevaluationWindow) {
        let candidate = ManagedReplacementCandidateFacts(
            bundleId: window.evaluation.facts.ax.bundleId,
            mode: window.replacementMode,
            facts: window.evaluation.facts
        )
        let structuralMatch = window.existingEntry == nil
            ? controller.axEventHandler.structuralReplacementMatch(
                token: window.token,
                candidate: candidate
            )
            : nil
        let workspaceId = workspaceForReevaluatedWindow(window, structuralMatch: structuralMatch)

        if window.existingEntry == nil,
           let windowId = UInt32(exactly: window.token.windowId),
           let structuralMatch,
           controller.axEventHandler.rekeyStructuralManagedReplacement(
               match: structuralMatch,
               identity: .init(
                   token: window.token,
                   axRef: window.axRef
               ),
               windowId: windowId,
               candidate: candidate,
               readOnlyAdmissionFrame: window.admission.readOnlyFrame,
               admissionHints: window.admissionHints
           )
        {
            affectedWorkspaceIds.insert(workspaceId)
            relayoutNeeded = true
            ruleRelayoutNeeded = true
            return
        }

        admitIfNeeded(window, workspaceId: workspaceId)
        updateTracking(window)
        updateGeometry(window, workspaceId: workspaceId)
        updateReplacementMetadata(window)
        finishApplication(window, workspaceId: workspaceId)
    }

    private func workspaceForReevaluatedWindow(
        _ window: RuleReevaluationWindow,
        structuralMatch: AXEventHandler.StructuralReplacementMatch?
    ) -> WorkspaceDescriptor.ID {
        controller.resolvedWorkspacePlacement(
            for: window.evaluation,
            axRef: window.axRef,
            existingEntry: window.existingEntry,
            structuralReplacementWorkspaceId: structuralMatch?.workspaceId,
            placementMode: window.mode,
            placementContext: WorkspacePlacementContext(
                origin: window.placementOrigin,
                createPlacementContext: window.createPlacementContext,
                fallbackWorkspaceId: controller.activeWorkspace()?.id,
                reevaluation: context
            )
        ).workspaceId
    }

    private func admitIfNeeded(_ window: RuleReevaluationWindow, workspaceId: WorkspaceDescriptor.ID) {
        let shouldAdmit = window.existingEntry.map {
            LayoutRefreshController.shouldReadmitTrackedWindow(
                entry: $0,
                target: .init(
                    workspaceId: workspaceId,
                    mode: window.existingEntry?.mode ?? window.mode,
                    ruleEffects: window.ruleEffects
                ),
                shouldPreservePreFullscreenState: false,
                appFullscreen: false
            )
        } ?? true
        if shouldAdmit {
            let displacedFocusRequest: UInt64? = if let source = window.existingEntry?.workspaceId,
                                                    source != workspaceId,
                                                    let request = controller.intentLedger
                                                        .activeManagedRequest(for: window.token),
                                                    request.workspaceId == source
            {
                request.requestId
            } else {
                nil
            }
            _ = controller.workspaceManager.addWindow(
                window.axRef,
                pid: window.token.pid,
                windowId: window.token.windowId,
                to: workspaceId,
                mode: window.existingEntry?.mode ?? window.mode,
                ruleEffects: window.ruleEffects,
                admissionHints: window.admissionHints,
                lifetimeAuthority: WMController.ruleReevaluationLifetimeAuthority(
                    existing: window.existingEntry?.lifetimeAuthority,
                    observedInTopLevelInventory: topLevelInventoryTokens.contains(window.token)
                ),
                allowsNativeFocusAdoption: !window.evaluation.appFullscreen,
                managedReplacementMetadata: window.admissionMetadata(workspaceId: workspaceId)
            )
            if let displacedFocusRequest {
                _ = controller.intentLedger.cancelManagedRequest(requestId: displacedFocusRequest)
            }
        }
    }

    private func updateTracking(_ window: RuleReevaluationWindow) {
        if window.existingEntry != nil {
            _ = controller.workspaceManager.updateAdmissionHints(
                window.admissionHints,
                for: window.token
            )
        }
        if window.existingEntry == nil {
            controller.axEventHandler.discardCreatePlacementContext(for: window.token.windowId)
        }
    }

    private func updateGeometry(_ window: RuleReevaluationWindow, workspaceId: WorkspaceDescriptor.ID) {
        if let oldMode = window.existingEntry?.mode, oldMode != window.mode {
            _ = controller.transitionWindowMode(
                for: window.token,
                to: window.mode,
                preferredMonitor: controller.workspaceManager.monitor(for: workspaceId),
                observedFrame: window.admission.geometry?.frame
            )
        } else if window.mode == .floating {
            controller.seedFloatingGeometryIfNeeded(
                for: window.token,
                preferredMonitor: controller.workspaceManager.monitor(for: workspaceId),
                observedFrame: window.admission.geometry?.frame
            )
        }
    }
}

extension WindowRuleReevaluation {
    private mutating func updateReplacementMetadata(_ window: RuleReevaluationWindow) {
        if let updatedEntry = controller.workspaceManager.entry(for: window.token) {
            _ = controller.workspaceManager.setManagedReplacementMetadata(
                window.updatedMetadata(for: updatedEntry), for: window.token
            )
        }
    }

    private mutating func finishApplication(_ window: RuleReevaluationWindow, workspaceId: WorkspaceDescriptor.ID) {
        if window.existingEntry == nil
            || (window.existingEntry?.ruleEffects ?? .none) != window.ruleEffects
            || window.existingEntry?.workspaceId != workspaceId
            || window.existingEntry?.mode != window.mode
        {
            if let oldWorkspaceId = window.existingEntry?.workspaceId {
                affectedWorkspaceIds.insert(oldWorkspaceId)
            }
            affectedWorkspaceIds.insert(workspaceId)
            relayoutNeeded = true
            ruleRelayoutNeeded = true
        }
        if controller.workspaceManager.entry(for: window.token) != nil,
           let windowId = UInt32(exactly: window.token.windowId)
        {
            controller.axEventHandler.finishRuleReevaluationAfterTracking(
                windowId: windowId,
                wasNewlyManaged: window.existingEntry == nil
            )
        }
    }

    private mutating func applyPreparedTargets(
        _ evidence: [WindowToken: Evidence]?,
        didApply: (borrowing WMController.WindowDecisionEvaluation) -> Void
    ) {
        for token in tokensToReevaluate.sorted(by: {
            if $0.pid == $1.pid { return $0.windowId < $1.windowId }
            return $0.pid < $1.pid
        }) {
            guard let window = prepareWindow(
                token, evidence: evidence?[token],
                windowServerLookupAttempted: evidence != nil
            ) else { continue }
            apply(window)
            if context == .explicitRuleApply { didApply(window.evaluation) }
        }
        finish()
    }

    private func finish() {
        controller.workspaceManager.promoteLifetimeAuthorityForObservedTopLevelWindows(
            topLevelInventoryTokens
        )

        let evaluatedPIDs = Set(tokensToReevaluate.map(\.pid))
        controller.axManager.bindManagedWindows(
            controller.workspaceManager.allEntries().filter { evaluatedPIDs.contains($0.pid) }
        )

        if ruleRelayoutNeeded {
            controller.layoutRefreshController.requestRelayout(
                reason: .windowRuleReevaluation,
                affectedWorkspaceIds: affectedWorkspaceIds
            )
        }
    }

    private var retryAuthority: WindowRuleRetryAuthority {
        context == .explicitRuleApply ? .explicitRuleApply : .automatic
    }

    private mutating func collectDirectTargets(_ targets: Set<WindowRuleReevaluationTarget>) -> Set<pid_t> {
        var pidTargets: Set<pid_t> = []
        for target in targets {
            switch target {
            case let .window(token):
                let existingEntry = controller.workspaceManager.entry(for: token)
                if let axRef = resolveAXWindowRef(for: token) {
                    resolvedAnyTarget = true
                    tokensToReevaluate.insert(token)
                    liveWindowsByToken[token] = axRef
                } else if existingEntry != nil {
                    resolvedAnyTarget = true
                    tokensToReevaluate.insert(token)
                }
            case let .pid(pid):
                pidTargets.insert(pid)
            }
        }

        return pidTargets
    }

    private mutating func collectPIDTargets(_ pidTargets: Set<pid_t>) async -> Bool {
        for pid in pidTargets {
            let managedEntries = controller.workspaceManager.entries(forPid: pid)
            if !managedEntries.isEmpty {
                resolvedAnyTarget = true
            }
            let inventory: [AXWindowRef]? = if let provider = controller.axEventHandler.ruleReevaluation
                .pidInventoryForTests
            {
                await provider(pid)
            } else if let app = NSRunningApplication(processIdentifier: pid) {
                await controller.axManager.windowsForApp(app)
            } else {
                nil
            }
            if let inventory {
                guard nativeEpochIsCurrent
                else {
                    return false
                }
                if !inventory.isEmpty {
                    resolvedAnyTarget = true
                }
                for axRef in inventory {
                    let token = WindowToken(pid: pid, windowId: axRef.windowId)
                    tokensToReevaluate.insert(token)
                    liveWindowsByToken[token] = axRef
                    topLevelInventoryTokens.insert(token)
                }
            }

            for entry in managedEntries {
                tokensToReevaluate.insert(entry.token)
            }
        }

        return true
    }

    private func batchedWindowServerInfo(
        for tokens: Set<WindowToken>
    ) async -> [WindowToken: Evidence]? {
        let windowIds = Set(tokens.compactMap { UInt32(exactly: $0.windowId) })
        guard !windowIds.isEmpty else { return nil }
        let infoByWindowId: [UInt32: WindowServerInfo]
        do {
            infoByWindowId = try await controller.axEventHandler.resolveWindowInfo(windowIds)
        } catch {
            return [:]
        }
        return tokens.reduce(into: [:]) { result, token in
            guard let windowId = UInt32(exactly: token.windowId),
                  let info = WMController.exactWindowServerInfo(infoByWindowId[windowId], for: token)
            else {
                return
            }
            result[token] = Evidence(windowInfo: info)
        }
    }

    private func resolveAXWindowRef(for token: WindowToken) -> AXWindowRef? {
        controller.workspaceManager.entry(for: token)?.axRef
            ?? controller.axEventHandler.ruleReevaluation.axWindowRefProvider(token)
    }
}

@MainActor
final class WindowRuleReevaluationScheduler {
    private weak var controller: WMController?
    private var pendingWindowRuleReevaluationTask: Task<Void, Never>?
    private(set) var pendingWindowRuleReevaluationTargets: Set<WindowRuleReevaluationTarget> = []
    private var pendingWindowRuleReevaluationGeneration: UInt64 = 0
    private let reevaluate: (WMController, Set<WindowRuleReevaluationTarget>) async -> WindowRuleReevaluationOutcome
    var readWindowFacts: @Sendable (
        AXWindowRef, NSApplication.ActivationPolicy?, String?, Bool
    ) -> AXWindowService.CollectedFacts = AXWindowService.collectWindowFacts
    var pidInventoryForTests: ((pid_t) async -> [AXWindowRef])?
    var axWindowRefProvider: (WindowToken) -> AXWindowRef? = { token in
        AXWindowService.axWindowRef(for: UInt32(token.windowId), pid: token.pid)
    }

    init(
        controller: WMController,
        reevaluate: @escaping (WMController, Set<WindowRuleReevaluationTarget>) async
            -> WindowRuleReevaluationOutcome = {
                await $0.reevaluateWindowRules(for: $1)
            }
    ) {
        self.controller = controller
        self.reevaluate = reevaluate
    }

    func reset() {
        pendingWindowRuleReevaluationTask?.cancel()
        pendingWindowRuleReevaluationTask = nil
        pendingWindowRuleReevaluationTargets.removeAll()
        pendingWindowRuleReevaluationGeneration &+= 1
    }

    func schedule(
        targets: Set<WindowRuleReevaluationTarget>
    ) {
        guard let controller,
              controller.windowRuleEngine.needsWindowReevaluation,
              !targets.isEmpty
        else {
            return
        }

        pendingWindowRuleReevaluationTargets.formUnion(targets)
        pendingWindowRuleReevaluationTask?.cancel()
        pendingWindowRuleReevaluationGeneration &+= 1
        let generation = pendingWindowRuleReevaluationGeneration
        pendingWindowRuleReevaluationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(25))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.pendingWindowRuleReevaluationGeneration == generation,
                  let controller = self.controller
            else { return }
            guard controller.niriLayoutHandler.scrollAnimationByDisplay.isEmpty else {
                self.pendingWindowRuleReevaluationTask = nil
                self.schedule(targets: self.pendingWindowRuleReevaluationTargets)
                return
            }
            let targets = self.pendingWindowRuleReevaluationTargets
            let outcome = await self.reevaluate(controller, targets)
            guard !Task.isCancelled, self.pendingWindowRuleReevaluationGeneration == generation else { return }
            self.pendingWindowRuleReevaluationTask = nil
            if outcome.stale {
                self.schedule(targets: targets)
            } else {
                self.pendingWindowRuleReevaluationTargets.removeAll()
            }
        }
    }
}

struct RuleReevaluationWindow {
    let token: WindowToken
    let axRef: AXWindowRef
    let existingEntry: WindowState?
    let evaluation: WMController.WindowDecisionEvaluation
    let ruleEffects: ManagedWindowRuleEffects
    let admissionHints: ManagedWindowAdmissionHints
    let admission: WindowAdmission
    let placementOrigin: WorkspacePlacementOrigin
    let createPlacementContext: WindowCreatePlacementContext?

    var mode: TrackedWindowMode {
        admission.mode
    }

    var replacementMode: TrackedWindowMode {
        mode
    }

    func admissionMetadata(workspaceId: WorkspaceDescriptor.ID) -> ManagedReplacementMetadata {
        let parentWindowId = self.evaluation.facts.windowServer.flatMap { $0.parentId == 0 ? nil : $0.parentId }
        return ManagedReplacementMetadata(
            bundleId: self.evaluation.facts.ax.bundleId ?? self.existingEntry?.managedReplacementMetadata?.bundleId,
            workspaceId: workspaceId,
            mode: self.existingEntry?.mode ?? self.mode,
            role: self.evaluation.facts.ax.role ?? self.existingEntry?.managedReplacementMetadata?.role,
            subrole: self.evaluation.facts.ax.subrole ?? self.existingEntry?.managedReplacementMetadata?.subrole,
            title: self.evaluation.facts.ax.title ?? self.existingEntry?.managedReplacementMetadata?.title,
            windowLevel: self.evaluation.facts.windowServer?.level ?? self.existingEntry?.managedReplacementMetadata?
                .windowLevel,
            parentWindowId: parentWindowId ?? self.existingEntry?.managedReplacementMetadata?.parentWindowId,
            frame: self.evaluation.facts.windowServer?.frame ?? self.existingEntry?.managedReplacementMetadata?.frame,
            transientWindowServerEvidence: self.existingEntry?.managedReplacementMetadata?
                .transientWindowServerEvidence == true
                || self.evaluation.facts.windowServer?.hasTransientSurfaceEvidence == true,
            degradedWindowServerChildEvidence: self.existingEntry?.managedReplacementMetadata?
                .degradedWindowServerChildEvidence == true
                || self.evaluation.facts.degradedWindowServerChildEvidence,
            isModal: self.evaluation.facts.ax.isModal ?? self.existingEntry?.managedReplacementMetadata?.isModal
        )
    }

    func updatedMetadata(for updatedEntry: WindowState) -> ManagedReplacementMetadata {
        let parentWindowId = if let windowServer = self.evaluation.facts.windowServer {
            windowServer.parentId == 0 ? nil : windowServer.parentId
        } else {
            updatedEntry.managedReplacementMetadata?.parentWindowId
        }
        return ManagedReplacementMetadata(
            bundleId: self.evaluation.facts.ax.bundleId ?? updatedEntry.managedReplacementMetadata?.bundleId,
            workspaceId: updatedEntry.workspaceId,
            mode: updatedEntry.mode,
            role: self.evaluation.facts.ax.role ?? updatedEntry.managedReplacementMetadata?.role,
            subrole: self.evaluation.facts.ax.subrole ?? updatedEntry.managedReplacementMetadata?.subrole,
            title: self.evaluation.facts.ax.title ?? updatedEntry.managedReplacementMetadata?.title,
            windowLevel: self.evaluation.facts.windowServer?.level ?? updatedEntry.managedReplacementMetadata?
                .windowLevel,
            parentWindowId: parentWindowId,
            frame: self.evaluation.facts.windowServer?.frame ?? updatedEntry.managedReplacementMetadata?.frame,
            transientWindowServerEvidence: updatedEntry.managedReplacementMetadata?
                .transientWindowServerEvidence == true
                || self.evaluation.facts.windowServer?.hasTransientSurfaceEvidence == true,
            degradedWindowServerChildEvidence: updatedEntry.managedReplacementMetadata?
                .degradedWindowServerChildEvidence == true
                || self.evaluation.facts.degradedWindowServerChildEvidence,
            isModal: self.evaluation.facts.ax.isModal ?? updatedEntry.managedReplacementMetadata?.isModal
        )
    }
}
