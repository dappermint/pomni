// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation
import PomniIPC

extension WMController {
    func shouldRaiseManagedFocus(
        _ origin: ManagedFocusOrigin,
        entry: borrowing WindowState,
        request: ManagedFocusRequest? = nil
    ) -> Bool {
        guard origin.allowsSameAppHandoff else { return true }
        guard entry.mode == .tiling, let windowId = UInt32(exactly: entry.windowId) else { return true }
        var candidates: Set<UInt32> = []
        for workspaceId in workspaceManager.visibleWorkspaceIds() {
            workspaceManager.windowQueries.forEachWindow(in: workspaceId, mode: .floating) { floatingEntry in
                if workspaceManager.isFloatingWindowDisplayable(floatingEntry),
                   let floatingId = UInt32(exactly: floatingEntry.windowId)
                {
                    candidates.insert(floatingId)
                }
            }
        }
        guard !candidates.isEmpty else { return true }
        let landingFrame: CGRect?
        if let request, request.origin.checksNiriLandingCoverage {
            landingFrame = settledKeyboardFocusFrame(for: entry)
        } else {
            landingFrame = nil
        }
        return windowFocusOperations.hasOverlappingWindowsAbove(windowId, candidates, landingFrame) != true
    }

    @discardableResult
    func applyManagedFocusRequest(
        _ request: ManagedFocusRequest,
        entry: WindowState,
        validatesPointer: Bool,
        allowsRaise: Bool? = nil,
        isRetry: Bool = false,
        preferredSameAppSourceToken: WindowToken? = nil,
        raisesWindow: Bool = true,
        queuesCoveredFocus: Bool = false
    ) -> Bool {
        guard let liveRequest = intentLedger.activeManagedRequest(requestId: request.requestId),
              liveRequest.token == entry.token,
              liveRequest.workspaceId == entry.workspaceId,
              workspaceManager.pendingManagedFocusMatches(
                  token: liveRequest.token,
                  workspaceId: liveRequest.workspaceId,
                  requestId: liveRequest.requestId
              )
        else { return false }

        let allowsRaise = allowsRaise ?? shouldRaiseManagedFocus(liveRequest.origin, entry: entry, request: liveRequest)
        guard let axRef = entry.axRef else {
            return focusHostedWindow(entry, request: liveRequest, raisesWindow: allowsRaise)
        }
        if allowsRaise {
            return frontManagedFocusRequest(liveRequest, entry: entry, raisesWindow: raisesWindow)
        }
        guard canFocusWindow(pid: entry.pid, windowId: entry.windowId) else {
            cancelManagedFocusRequestAndRestoreSource(liveRequest)
            return false
        }
        if case .awaitingSameAppActivation = liveRequest.phase {
            return false
        }
        let sourceToken = preferredSameAppSourceToken ?? workspaceManager.renderableFocusToken
        if let sourceToken,
           sourceToken != liveRequest.token,
           sourceToken.pid == liveRequest.token.pid,
           let sourceEntry = workspaceManager.entry(for: sourceToken),
           sourceEntry.pid == entry.pid,
           isManagedWindowDisplayable(sourceToken),
           let sourceWindowId = UInt32(exactly: sourceEntry.windowId)
        {
            guard let stagedRequest = intentLedger.beginSameAppActivationHandoff(
                requestId: liveRequest.requestId,
                sourceToken: sourceToken,
                isRetry: isRetry
            ) else {
                return false
            }
            guard windowFocusOperations.deactivateSameAppWindow(entry.pid, sourceWindowId) else {
                cancelManagedFocusRequest(stagedRequest)
                return false
            }
            return false
        }
        if queuesCoveredFocus, let sourceToken, sourceToken.pid != entry.pid {
            return submitWindowFocus(pid: entry.pid, windowId: entry.windowId, axRef: axRef)
        }
        return performWindowFocusOnly(pid: entry.pid, windowId: entry.windowId, axRef: axRef)
    }

    private func focusHostedWindow(
        _ entry: WindowState,
        request: ManagedFocusRequest,
        raisesWindow: Bool
    ) -> Bool {
        guard canFocusWindow(pid: entry.pid, windowId: entry.windowId) else {
            cancelManagedFocusRequestAndRestoreSource(request)
            return false
        }
        return hostedWindowManager.focus(entry.token, raisesWindow: raisesWindow)
    }

    func completeSameAppFocusHandoff(_ request: ManagedFocusRequest) {
        guard let liveRequest = intentLedger.activeManagedRequest(requestId: request.requestId),
              liveRequest.token == request.token,
              case let .awaitingSameAppActivation(sourceToken, isRetry) = liveRequest.phase,
              let entry = workspaceManager.entry(for: liveRequest.token),
              entry.workspaceId == liveRequest.workspaceId,
              workspaceManager.pendingManagedFocusMatches(
                  token: liveRequest.token,
                  workspaceId: liveRequest.workspaceId,
                  requestId: liveRequest.requestId
              )
        else {
            return
        }
        guard canFocusWindow(pid: entry.pid, windowId: entry.windowId) else {
            cancelManagedFocusRequestAndRestoreSource(
                liveRequest,
                sourceToken: sourceToken
            )
            return
        }
        let raisesWindow = shouldRaiseManagedFocus(liveRequest.origin, entry: entry, request: liveRequest)
        guard let axRef = entry.axRef else {
            _ = hostedWindowManager.focus(entry.token, raisesWindow: raisesWindow)
            return
        }
        if raisesWindow {
            windowFocusOperations.activateApp(entry.pid)
        }
        guard windowFocusOperations.activateAndFocusSameAppWindow(
            entry.pid,
            UInt32(entry.windowId),
            axRef.element
        ) else {
            cancelManagedFocusRequestAndRestoreSource(
                liveRequest,
                sourceToken: sourceToken
            )
            return
        }
        if raisesWindow {
            windowFocusOperations.raiseWindow(axRef.element)
        }
        confirmSameAppFocusHandoff(liveRequest, sourceToken: sourceToken, isRetry: isRetry)
    }

    private func frontManagedFocusRequest(
        _ liveRequest: ManagedFocusRequest,
        entry: WindowState,
        raisesWindow: Bool
    ) -> Bool {
        guard let axRef = entry.axRef else { return hostedWindowManager.focus(entry.token) }
        let applied = raisesWindow
            ? performWindowFronting(pid: entry.pid, windowId: entry.windowId, axRef: axRef)
            : submitWindowFocus(pid: entry.pid, windowId: entry.windowId, axRef: axRef)
        if applied, case .awaitingSameAppActivation = liveRequest.phase {
            _ = intentLedger.completeSameAppActivationHandoff(
                requestId: liveRequest.requestId
            )
        } else if !applied,
                  case let .awaitingSameAppActivation(sourceToken, _) = liveRequest.phase
        {
            cancelManagedFocusRequestAndRestoreSource(
                liveRequest,
                sourceToken: sourceToken
            )
        }
        return applied
    }

    private func confirmSameAppFocusHandoff(
        _ liveRequest: ManagedFocusRequest,
        sourceToken: WindowToken,
        isRetry: Bool
    ) {
        guard let confirmationRequest = intentLedger.completeSameAppActivationHandoff(
            requestId: liveRequest.requestId
        ) else {
            cancelManagedFocusRequestAndRestoreSource(
                liveRequest,
                sourceToken: sourceToken
            )
            return
        }
        if isRetry {
            _ = axEventHandler.handleAppActivation(
                pid: confirmationRequest.token.pid,
                source: confirmationRequest.lastActivationSource ?? .focusedWindowChanged,
                origin: .retry
            )
        } else {
            axEventHandler.probeFocusedWindowAfterFronting(
                expectedToken: confirmationRequest.token,
                workspaceId: confirmationRequest.workspaceId
            )
        }
    }
}

extension WMController {
    @discardableResult
    func cancelManagedFocusRequest(_ request: ManagedFocusRequest) -> ManagedFocusRequest? {
        cancelManagedFocusRequest(request, restoringSameAppSource: nil)
    }

    @discardableResult
    func cancelManagedFocusRequestAndRestoreSource(
        _ request: ManagedFocusRequest,
        sourceToken: WindowToken? = nil
    ) -> ManagedFocusRequest? {
        let resolvedSourceToken: WindowToken? = if let sourceToken {
            sourceToken
        } else if case let .awaitingSameAppActivation(sourceToken, _) = request.phase {
            sourceToken
        } else {
            nil
        }
        return cancelManagedFocusRequest(
            request,
            restoringSameAppSource: resolvedSourceToken
        )
    }

    @discardableResult
    private func cancelManagedFocusRequest(
        _ request: ManagedFocusRequest,
        restoringSameAppSource sourceToken: WindowToken?
    ) -> ManagedFocusRequest? {
        guard let liveRequest = intentLedger.activeManagedRequest(requestId: request.requestId),
              liveRequest.token == request.token,
              liveRequest.workspaceId == request.workspaceId,
              let canceledRequest = intentLedger.cancelManagedRequest(requestId: request.requestId)
        else {
            return nil
        }
        _ = workspaceManager.cancelManagedFocusRequest(
            matching: canceledRequest.token,
            workspaceId: canceledRequest.workspaceId,
            requestId: canceledRequest.requestId
        )
        if let sourceToken {
            restoreSameAppFocusSource(sourceToken, canceledRequest: canceledRequest)
        }
        return canceledRequest
    }

    func restoreSameAppFocusSource(
        _ sourceToken: WindowToken,
        canceledRequest: ManagedFocusRequest
    ) {
        guard sourceToken.pid == canceledRequest.token.pid,
              sourceToken != canceledRequest.token,
              workspaceManager.renderableFocusToken == sourceToken,
              !hasFrontmostOwnedWindow,
              let sourceEntry = workspaceManager.entry(for: sourceToken),
              isManagedWindowDisplayable(sourceToken),
              focusPolicyEngine.activeLease == nil,
              canFocusWindow(pid: sourceEntry.pid, windowId: sourceEntry.windowId)
        else {
            return
        }
        if hasStartedServices,
           axEventHandler.frontmostApplicationPIDProvider() != sourceEntry.pid
        {
            return
        }
        guard let axRef = sourceEntry.axRef else {
            _ = hostedWindowManager.focus(sourceToken)
            return
        }
        axEventHandler.noteMouseFocusIntent(token: sourceToken)
        _ = windowFocusOperations.activateAndFocusSameAppWindow(
            sourceEntry.pid,
            UInt32(sourceEntry.windowId),
            axRef.element
        )
    }
}

extension WMController {
    @discardableResult
    func focusWindow(
        _ token: WindowToken,
        origin: ManagedFocusOrigin = .keyboardOrProgrammatic,
        raisesWindow: Bool = true,
        defersRetryRaise: Bool = false,
        requiresWorkerRaise: Bool = false,
        gestureLandingOrientation: Monitor.Orientation? = nil,
        queuesCoveredFocus: Bool = false,
        requiresAppliedFocus: Bool = false
    ) -> ManagedFocusRequest? {
        let token = workspaceManager.entry(for: token)?.target.hostedMetadata == nil
            ? token : hostedWindowManager.activeSheet(for: token) ?? token
        guard let entry = focusableEntry(for: token) else { return nil }
        let active = intentLedger.activeManagedRequest
        let handoff = prepareFocusHandoff(for: token, activeRequest: active)
        let isSameAppFocus = (defersRetryRaise || gestureLandingOrientation != nil)
            && (handoff.preferredSourceToken ?? workspaceManager.renderableFocusToken)?.pid == token.pid
        let needsWorkerRaise = if !raisesWindow, !requiresWorkerRaise, let gestureLandingOrientation {
            !isSameAppFocus || (gestureLandingOrientation == .horizontal && entry.hiddenState?.offscreenSide != nil)
        } else {
            !raisesWindow && requiresWorkerRaise
        }
        let request = publishManagedFocusRequest(
            entry, origin: origin, defersRetryRaise: defersRetryRaise,
            requiresWorkerRaise: needsWorkerRaise
        )

        let allowsRaise = shouldRaiseManagedFocus(request.origin, entry: entry, request: request)
        let applied = applyManagedFocusRequest(
            request,
            entry: entry,
            validatesPointer: false,
            allowsRaise: allowsRaise,
            preferredSameAppSourceToken: handoff.preferredSourceToken,
            raisesWindow: raisesWindow,
            queuesCoveredFocus: queuesCoveredFocus
        )
        settleFocusHandoff(handoff, request: request, applied: applied)
        if requiresAppliedFocus, !applied {
            cancelManagedFocusRequest(request)
            return nil
        }
        if applied, allowsRaise, needsWorkerRaise || (defersRetryRaise && isSameAppFocus) {
            dispatchRetryRaise(
                for: request,
                refronting: false,
                allowsParkedWindow: needsWorkerRaise && defersRetryRaise
            )
        }
        guard entry.axRef != nil else { return request }
        windowFocusOperations.afterSubmittedFocus { [weak self] in
            guard let self,
                  intentLedger.activeManagedRequest(requestId: request.requestId)?.phase == .awaitingConfirmation
            else { return }
            axEventHandler.probeFocusedWindowAfterFronting(
                expectedToken: request.token,
                workspaceId: request.workspaceId
            )
        }
        return request
    }

    func focusWindowAfterLayout(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> LayoutRefreshController.PostLayoutAction {
        { [weak self] in
            guard let self,
                  activeWorkspace()?.id == workspaceId,
                  workspaceManager.entry(for: token)?.workspaceId == workspaceId
            else { return }
            focusWindow(token, raisesWindow: false, requiresWorkerRaise: true)
        }
    }

    func focusWindow(_ handle: WindowHandle) {
        focusWindow(handle.id)
    }

    private func focusableEntry(for token: WindowToken) -> WindowState? {
        guard let entry = workspaceManager.entry(for: token) else { return nil }
        guard !isLockScreenActive else { return nil }
        if hasStartedServices {
            guard !isFrontmostAppLockScreen() else { return nil }
        }
        if isManagedWindowSuppressedByMacOS(token) {
            return nil
        }
        if isManagedWindowSuspendedForNativeFullscreen(token) {
            if workspaceManager.showsNativeFullscreenPlaceholder(for: token) {
                selectNativeFullscreenPlaceholder(entry)
            }
            return nil
        }

        return entry
    }

    private func prepareFocusHandoff(
        for token: WindowToken,
        activeRequest: ManagedFocusRequest?
    ) -> FocusHandoffSelection {
        var promotedHandoffSourceToken: WindowToken?
        var supersededHandoff: (request: ManagedFocusRequest, sourceToken: WindowToken)?
        var preferredSameAppSourceToken: WindowToken?
        if let activeRequest {
            switch activeRequest.phase {
            case let .awaitingSameAppActivation(sourceToken, _):
                if activeRequest.token == token {
                    promotedHandoffSourceToken = sourceToken
                } else if let canceledRequest = cancelManagedFocusRequest(activeRequest) {
                    supersededHandoff = (canceledRequest, sourceToken)
                }
            case .awaitingConfirmation:
                if activeRequest.token != token, activeRequest.token.pid == token.pid {
                    preferredSameAppSourceToken = activeRequest.token
                }
            }
        }
        return FocusHandoffSelection(
            promotedSourceToken: promotedHandoffSourceToken,
            superseded: supersededHandoff,
            preferredSourceToken: preferredSameAppSourceToken
        )
    }

    private func publishManagedFocusRequest(
        _ entry: WindowState,
        origin: ManagedFocusOrigin,
        defersRetryRaise: Bool,
        requiresWorkerRaise: Bool
    ) -> ManagedFocusRequest {
        let request = intentLedger.beginManagedRequest(
            token: entry.token,
            workspaceId: entry.workspaceId,
            origin: origin
        )
        if defersRetryRaise || requiresWorkerRaise {
            intentLedger.enableDeferredRetryRaise(for: request, required: requiresWorkerRaise)
        }
        _ = workspaceManager.beginManagedFocusRequest(
            request.token,
            in: request.workspaceId,
            onMonitor: workspaceManager.monitorId(for: request.workspaceId),
            requestId: request.requestId
        )

        return request
    }

    private func settleFocusHandoff(_ handoff: FocusHandoffSelection, request: ManagedFocusRequest, applied: Bool) {
        if let promotedHandoffSourceToken = handoff.promotedSourceToken,
           !request.origin.allowsSameAppHandoff,
           !applied
        {
            cancelManagedFocusRequestAndRestoreSource(
                request,
                sourceToken: promotedHandoffSourceToken
            )
        }
        let replacementIsStaged: Bool
        if case .some(.awaitingSameAppActivation) = intentLedger.activeManagedRequest(
            requestId: request.requestId
        )?.phase {
            replacementIsStaged = true
        } else {
            replacementIsStaged = false
        }
        if let supersededHandoff = handoff.superseded, !applied, !replacementIsStaged {
            cancelManagedFocusRequest(request)
            restoreSameAppFocusSource(
                supersededHandoff.sourceToken,
                canceledRequest: supersededHandoff.request
            )
        }
    }

    private struct FocusHandoffSelection {
        let promotedSourceToken: WindowToken?
        let superseded: (request: ManagedFocusRequest, sourceToken: WindowToken)?
        let preferredSourceToken: WindowToken?
    }
}

extension WMController {
    func dispatchRetryRaise(for request: ManagedFocusRequest, refronting: Bool, allowsParkedWindow: Bool = false) {
        guard let entry = workspaceManager.entry(for: request.token),
              entry.workspaceId == request.workspaceId,
              let expectedWindow = entry.axRef,
              let handle = workspaceManager.handle(for: request.token),
              !isManagedWindowSuppressedByMacOS(request.token),
              let job = intentLedger.beginDeferredRetryRaise(for: request)
        else { return }
        let handleIdentity = ObjectIdentifier(handle)
        let applied = !refronting || applyManagedFocusRequest(
            request, entry: entry, validatesPointer: true, allowsRaise: true, isRetry: true, raisesWindow: false
        )
        let completion: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            surfaceReconciler.noteRestackOccurred()
            guard let liveRequest = intentLedger.completeDeferredRetryRaise(job: job),
                  let currentEntry = workspaceManager.entry(for: liveRequest.token),
                  currentEntry.workspaceId == liveRequest.workspaceId,
                  let currentAXRef = currentEntry.axRef,
                  sameAXWindowIdentity(currentAXRef, expectedWindow),
                  workspaceManager.handle(for: liveRequest.token).map(ObjectIdentifier.init) == handleIdentity,
                  !isManagedWindowSuppressedByMacOS(liveRequest.token),
                  workspaceManager.pendingManagedFocusMatches(
                      token: liveRequest.token,
                      workspaceId: liveRequest.workspaceId,
                      requestId: liveRequest.requestId
                  )
            else { return }
            axEventHandler.handleAppActivation(
                pid: liveRequest.token.pid,
                source: liveRequest.lastActivationSource ?? .focusedWindowChanged,
                origin: .retry
            )
        }
        let allowsLayoutHiddenWindow = permitsParkedRetryRaise(for: entry, allowsParkedWindow: allowsParkedWindow)
        if !applied || job.isCancelled
            || !windowFocusOperations.enqueueRetryRaise(
                entry.pid,
                expectedWindow,
                job,
                allowsLayoutHiddenWindow,
                completion
            )
        {
            completion()
        }
    }

    private func permitsParkedRetryRaise(for entry: WindowState, allowsParkedWindow: Bool) -> Bool {
        guard entry.hiddenState?.offscreenSide != nil,
              let monitor = workspaceManager.monitor(for: entry.workspaceId)
        else { return false }
        return allowsParkedWindow || settings.monitors.effectiveOrientation(for: monitor) == .vertical
    }

    @discardableResult
    func retryManagedFocusFronting(_ request: ManagedFocusRequest) -> Bool {
        guard let liveRequest = intentLedger.activeManagedRequest(requestId: request.requestId),
              liveRequest.token == request.token,
              let entry = workspaceManager.entry(for: liveRequest.token),
              entry.workspaceId == request.workspaceId,
              !isManagedWindowSuppressedByMacOS(liveRequest.token)
        else {
            return false
        }
        let allowsRaise = shouldRaiseManagedFocus(liveRequest.origin, entry: entry, request: liveRequest)
        if allowsRaise, entry.axRef != nil, intentLedger.defersRetryRaise(for: liveRequest) {
            dispatchRetryRaise(for: liveRequest, refronting: true)
            return true
        }
        _ = applyManagedFocusRequest(
            liveRequest,
            entry: entry,
            validatesPointer: true,
            allowsRaise: allowsRaise,
            isRetry: true
        )
        return false
    }
}

extension WMController {
    func retargetHostedChildFocus(afterMoving parent: WindowToken, to workspace: WorkspaceDescriptor.ID) {
        guard let request = intentLedger.activeManagedRequest, request.token != parent,
              request.workspaceId != workspace,
              workspaceManager.hostedFamilyRoot(for: request.token) == parent,
              workspaceManager.workspace(for: parent) == workspace,
              workspaceManager.workspace(for: request.token) == workspace,
              workspaceManager.pendingFocusedToken == nil || workspaceManager.pendingFocusedToken == request.token,
              let retargeted = intentLedger.retargetManagedRequest(
                  requestId: request.requestId, token: request.token, to: workspace
              ) else { return }
        _ = workspaceManager.beginManagedFocusRequest(
            retargeted.token, in: workspace, onMonitor: workspaceManager.monitorId(for: workspace),
            requestId: retargeted.requestId
        )
    }
}

struct InitialPlacementContext {
    let rung: WorkspacePlacementRung
    let anchor: InitialTabAnchor?

    init(_ rung: WorkspacePlacementRung, captured: borrowing WindowCreatePlacementContext) {
        self.rung = rung
        anchor = captured.initialPlacementAnchor
    }

    func tabAnchor(for window: WindowToken, in workspaceId: WorkspaceDescriptor.ID) -> WindowToken? {
        guard let anchor, anchor.workspaceId == workspaceId,
              anchor.activatingPID == nil || anchor.activatingPID == window.pid else { return nil }
        return anchor.token
    }
}

struct InitialWindowPlacement {
    let workspaceId: WorkspaceDescriptor.ID
    let niri: NiriInitialPlacement?
}

extension WMController {
    func initialPlacement(
        for token: WindowToken,
        metadata: borrowing ManagedReplacementMetadata,
        context: borrowing InitialPlacementContext,
        resolvedMonitorId: inout Monitor.ID?
    ) -> InitialWindowPlacement? {
        guard !initialPlacementPolicies.isEmpty, metadata.mode == .tiling,
              context.rung != .existingEntry, context.rung != .structuralReplacement, context.rung != .trackedParent
        else { return nil }
        let index = matchingInitialPlacement(for: metadata, resolvedMonitorId: &resolvedMonitorId)
        let policy = index.map { initialPlacementPolicies.decision(at: $0) }
        let manager = workspaceManager
        let originalWorkspace = metadata.workspaceId
        let topology = manager.spaceTopology
        guard !topology.isWindowOnFullscreenSpace(token.windowId),
              !topology.isWindowOnKnownInactiveSpace(token.windowId),
              !manager.isAppHidden(pid: token.pid)
        else { return nil }

        let workspaceId: WorkspaceDescriptor.ID
        let redirectedMonitorId: Monitor.ID?
        if let name = policy?.workspace, context.rung != .workspaceRule {
            guard let destination = manager.workspaceId(named: name)
                ?? settings.workspaces.rawName(matchingPlacementDisplayName: name).flatMap(manager.workspaceId(named:)),
                let monitor = manager.monitor(for: destination),
                topology.isDisplayShowingFullscreenSpace(on: monitor) != true
            else { return nil }
            workspaceId = destination
            redirectedMonitorId = monitor.id
        } else {
            workspaceId = originalWorkspace
            redirectedMonitorId = nil
        }

        let niri: NiriInitialPlacement?
        if let action = policy?.niri {
            niri = NiriInitialPlacement(
                workspaceId: workspaceId, action: action, anchor: context.tabAnchor(for: token, in: workspaceId)
            )
        } else {
            niri = nil
        }
        guard workspaceId != originalWorkspace || niri != nil else { return nil }
        guard !manager.hasPreparedAdmissionRestore(for: token, metadata: metadata) else { return nil }
        if let redirectedMonitorId { resolvedMonitorId = redirectedMonitorId }
        return InitialWindowPlacement(workspaceId: workspaceId, niri: niri)
    }

    private func matchingInitialPlacement(
        for metadata: borrowing ManagedReplacementMetadata, resolvedMonitorId: inout Monitor.ID?
    ) -> Int? {
        if !initialPlacementPolicies.needsWorkspaceName, !initialPlacementPolicies.needsDisplayName {
            return initialPlacementPolicies.firstBundleIndex(bundleId: metadata.bundleId)
        }
        let manager = workspaceManager
        if initialPlacementPolicies.needsDisplayName {
            resolvedMonitorId = manager.monitorId(for: metadata.workspaceId)
        }
        let workspaceId = initialPlacementPolicies.needsWorkspaceName ? metadata.workspaceId : nil
        let monitorId = resolvedMonitorId
        return manager.workspaceCatalog.withPlacementName(workspaceId, bundleId: metadata.bundleId) { name, bundleId in
            settings.workspaces.firstInitialPlacementIndex(
                in: initialPlacementPolicies, bundleId: bundleId, workspaceName: name,
                monitorId: monitorId, monitors: manager.monitors.span
            )
        }
    }
}

struct InputTapFailure: Equatable {
    let keyboardFailures: Int
    let mouseFailures: Int
    let lastFailure: Date
    let missingPermission: LaunchPermissionKind?

    var message: String {
        if keyboardFailures == 0 {
            return "Pomni couldn’t capture mouse input. Mouse gestures and drag actions may not work."
        }
        if mouseFailures == 0 {
            return "Pomni couldn’t capture keyboard input. Window Switcher shortcuts and some hotkeys may not work."
        }
        return "Pomni couldn’t capture keyboard or mouse input. Window Switcher shortcuts, some hotkeys and mouse gestures may not work."
    }

    var remediation: String {
        if let missingPermission {
            return "Enable \(missingPermission.title) for Pomni in System Settings, then try again."
        }
        return "Permissions appear enabled. Try again or restart Pomni."
    }

    var details: String {
        "Keyboard attempts failed \(keyboardFailures) times and mouse attempts failed \(mouseFailures) times. Last failure at \(lastFailure.formatted())."
    }
}

extension WMController {
    func configureInputTapRecovery(_ recovery: InputTapRecovery) {
        recovery.sessionAvailability = { [weak self] in
            guard let self, hasStartedServices, isEnabled, !isLockScreenActive else { return .suspended }
            return lockScreenObserver.screenLockedProvider() == true ? .transitioning : .ready
        }
        recovery.onChange = { [weak self] in self?.refreshInputTapStatus() }
    }

    func retryInputTaps() {
        hotkeys.tapRecovery.retryNow()
        mouseEventHandler.tapRecovery.retryNow()
    }

    func refreshInputTapStatus() {
        refreshHotkeyFailureSnapshots()
        let keyboard = hotkeys.tapRecovery
        let mouse = mouseEventHandler.tapRecovery
        let failure = currentInputTapFailure(keyboard: keyboard, mouse: mouse)
        let next = failure.map { DiagnosticsIssue(kind: .inputTapUnavailable($0)) }
        guard next != inputTapIssue else { return }
        inputTapIssue = next
        refreshStatusBar()
    }

    private func currentInputTapFailure(keyboard: InputTapRecovery, mouse: InputTapRecovery) -> InputTapFailure? {
        guard hasStartedServices, keyboard.needsAttention || mouse.needsAttention,
              let lastFailure = [keyboard.lastFailure, mouse.lastFailure].compactMap({ $0 }).max()
        else { return nil }
        let permission: LaunchPermissionKind?
        if !AXIsProcessTrusted() {
            permission = .accessibility
        } else {
            permission = HotkeyCenter.inputMonitoringAccessGranted() ? nil : .inputMonitoring
        }
        return InputTapFailure(
            keyboardFailures: keyboard.failureCount,
            mouseFailures: mouse.failureCount,
            lastFailure: lastFailure,
            missingPermission: permission
        )
    }
}

extension WMController {
    func innerGap(for monitor: Monitor) -> CGFloat {
        innerGap(for: monitor, scale: backingScaleFactor(for: monitor))
    }

    func innerGap(for monitor: Monitor, scale: CGFloat) -> CGFloat {
        let key = InnerGapCacheEntry.Key(
            monitor: monitor, scale: scale, revision: settings.layoutConfigurationRevision,
            runtimeGap: workspaceManager.gaps
        )
        if let cachedInnerGap, cachedInnerGap.key == key { return cachedInnerGap.value }
        let rawGap = settings.gaps.settings(for: monitor)?.innerGap == nil
            ? CGFloat(workspaceManager.gaps)
            : settings.gaps.resolved(for: monitor).innerGap
        let value = max(rawGap, 0)
        cachedInnerGap = InnerGapCacheEntry(
            key: key, monitorRevision: workspaceManager.monitorRevision, value: value
        )
        return value
    }

    func innerGap(for workspaceId: WorkspaceDescriptor.ID) -> CGFloat {
        guard let monitor = workspaceManager.monitor(for: workspaceId) else {
            return CGFloat(workspaceManager.gaps)
        }
        return innerGap(for: monitor)
    }

    func layoutFrames(
        for monitor: Monitor,
        scale: CGFloat
    ) -> MonitorLayoutFrames {
        let key = MonitorLayoutCacheEntry.Key(
            monitor: monitor, scale: scale, revision: settings.layoutConfigurationRevision
        )
        if let cachedMonitorLayout, cachedMonitorLayout.key == key { return cachedMonitorLayout.value }
        let value = buildLayoutFrames(for: monitor, scale: scale)
        cachedMonitorLayout = MonitorLayoutCacheEntry(
            key: key, monitorRevision: workspaceManager.monitorRevision, value: value
        )
        return value
    }

    private func buildLayoutFrames(for monitor: Monitor, scale: CGFloat) -> MonitorLayoutFrames {
        let bar = workspaceBarReservedInsets(for: monitor)
        let gaps = settings.gaps.resolved(for: monitor)
        let menuBarInset = max(0, monitor.frame.maxY - monitor.visibleFrame.maxY)
        let normalizedTop = normalizedTopStrut(
            top: gaps.outerGapTop,
            menuBarInset: menuBarInset,
            reservedTopInset: bar.top
        )
        let rawStruts = Struts(
            left: gaps.outerGapLeft + bar.left,
            right: gaps.outerGapRight + bar.right,
            top: normalizedTop,
            bottom: gaps.outerGapBottom + bar.bottom
        )
        let clearance: CGFloat = 0
        let effectiveStruts = Struts(
            left: max(rawStruts.left, bar.left + clearance),
            right: max(rawStruts.right, bar.right + clearance),
            top: max(rawStruts.top, bar.top + clearance),
            bottom: max(rawStruts.bottom, bar.bottom + clearance)
        )
        let rawWorkingFrame = computeWorkingArea(parentArea: monitor.visibleFrame, scale: scale, struts: rawStruts)
        let workingFrame = computeWorkingArea(parentArea: monitor.visibleFrame, scale: scale, struts: effectiveStruts)
        let fullscreenLayoutFrame: CGRect
        if gaps.fullscreenUsesOuterGaps {
            fullscreenLayoutFrame = rawWorkingFrame
        } else {
            (fullscreenLayoutFrame, _) = ungappedFullscreenFrames(
                for: monitor, scale: scale, reserved: bar, clearance: clearance
            )
        }
        return MonitorLayoutFrames(
            workingFrame: workingFrame,
            fullscreenLayoutFrame: fullscreenLayoutFrame
        )
    }

    func niriInteractionGeometry(
        for monitor: Monitor
    ) -> NiriInteractionGeometry {
        niriInteractionGeometry(for: monitor, scale: backingScaleFactor(for: monitor))
    }

    func niriInteractionGeometry(
        for monitor: Monitor,
        scale: CGFloat
    ) -> NiriInteractionGeometry {
        let gap = innerGap(for: monitor, scale: scale)
        let frames = layoutFrames(for: monitor, scale: scale)
        return NiriInteractionGeometry(
            workingFrame: niriWorkingFrame(frames.workingFrame, gap: gap),
            innerGap: gap,
            scale: scale
        )
    }

    func settledKeyboardFocusFrame(for entry: borrowing WindowState) -> CGRect? {
        let workspaceId = entry.workspaceId
        guard entry.layoutReason == .standard,
              let monitorId = workspaceManager.monitorIdShowingWorkspace(workspaceId),
              !workspaceManager.animationDriver.hasInteractiveViewportMotion(in: workspaceId),
              let geometry = niriFocusArea(on: monitorId)
        else { return nil }
        let state = workspaceManager.niriViewportState(for: workspaceId)
        guard let engine = niriEngine,
              let orientation = engine.monitors[monitorId]?.orientation
        else { return nil }
        return engine.settledKeyboardFocusFrame(
            for: entry.token,
            selection: NiriViewportSelection(state: state, workspaceId: workspaceId),
            area: geometry.area, gap: geometry.gap, orientation: orientation
        )
    }

    private func niriFocusArea(on monitorId: Monitor.ID) -> (area: WorkingAreaContext, gap: CGFloat)? {
        let monitorRevision = workspaceManager.monitorRevision
        let revision = settings.layoutConfigurationRevision
        let runtimeGap = workspaceManager.gaps
        let usesEdgeGaps = settings.niri.layoutUsesEdgeGaps
        if let cached = Self.cachedNiriFocusArea(
            layout: cachedMonitorLayout, gap: cachedInnerGap,
            monitor: (monitorId, monitorRevision), configuration: (revision, runtimeGap), usesEdgeGaps: usesEdgeGaps
        ) {
            return cached
        }
        guard let monitor = workspaceManager.monitor(byId: monitorId) else { return nil }
        let geometry = niriInteractionGeometry(for: monitor)
        let area = WorkingAreaContext(
            workingFrame: geometry.workingFrame, viewFrame: monitor.frame, scale: geometry.scale
        )
        return (area, geometry.innerGap)
    }

    private static func cachedNiriFocusArea(
        layout: borrowing MonitorLayoutCacheEntry?,
        gap: borrowing InnerGapCacheEntry?,
        monitor: (id: Monitor.ID, revision: UInt64),
        configuration: (revision: UInt64, runtimeGap: Double),
        usesEdgeGaps: Bool
    ) -> (area: WorkingAreaContext, gap: CGFloat)? {
        switch layout {
        case .none:
            return nil
        case let .some(layout):
            switch gap {
            case .none:
                return nil
            case let .some(gap):
                guard layout.key.revision == configuration.revision, gap.key.revision == configuration.revision,
                      layout.monitorRevision == monitor.revision, gap.monitorRevision == monitor.revision,
                      layout.key.monitor.id.displayId == monitor.id.displayId,
                      gap.key.monitor.id.displayId == monitor.id.displayId,
                      layout.key.scale == gap.key.scale, gap.key.runtimeGap == configuration.runtimeGap
                else { return nil }
                let viewFrame = layout.key.monitor.frame
                let scale = layout.key.scale
                let gapValue = gap.value
                var workingFrame = layout.value.workingFrame
                if !usesEdgeGaps {
                    workingFrame = workingFrame.insetBy(dx: -gapValue, dy: -gapValue)
                }
                return (WorkingAreaContext(workingFrame: workingFrame, viewFrame: viewFrame, scale: scale), gapValue)
            }
        }
    }

    func insetWorkingFrame(for monitor: Monitor) -> CGRect {
        let scale = backingScaleFactor(for: monitor)
        return layoutFrames(for: monitor, scale: scale).workingFrame
    }

    func computeMonitorWorkingFrame(for monitor: borrowing Monitor) -> CGRect {
        buildLayoutFrames(for: monitor, scale: monitor.backingScale).workingFrame
    }

    func niriWorkingFrame(for monitor: Monitor) -> CGRect {
        let scale = backingScaleFactor(for: monitor)
        let frames = layoutFrames(for: monitor, scale: scale)
        return niriWorkingFrame(frames.workingFrame, gap: innerGap(for: monitor, scale: scale))
    }

    func niriWorkingFrame(_ workingFrame: CGRect, gap: CGFloat) -> CGRect {
        settings.niri.edgeGaps ? workingFrame : workingFrame.insetBy(dx: -gap, dy: -gap)
    }

    func niriFullscreenLayoutFrame(
        _ fullscreenLayoutFrame: CGRect,
        workingFrame: CGRect,
        monitor: Monitor,
        gap: CGFloat
    ) -> CGRect {
        guard settings.gaps.resolvedFullscreenUsesOuterGaps(for: monitor) else { return fullscreenLayoutFrame }
        return niriWorkingFrame(workingFrame, gap: gap).insetBy(dx: gap, dy: gap)
    }

    func fullscreenLayoutFrame(for monitor: Monitor) -> CGRect {
        let scale = backingScaleFactor(for: monitor)
        return layoutFrames(for: monitor, scale: scale).fullscreenLayoutFrame
    }

    func backingScaleFactor(for monitor: Monitor) -> CGFloat {
        layoutRefreshController.backingScale(for: monitor)
    }

    func workspaceBarReservedInsets(for monitor: Monitor) -> Struts {
        let resolved = settings.workspaceBar.resolved(for: monitor)
        return WorkspaceBarGeometry.resolve(
            monitor: monitor,
            resolved: resolved,
            isVisible: isWorkspaceBarConfiguredVisible(on: monitor, resolved: resolved)
        ).reservedInsets
    }

    private func ungappedFullscreenFrames(
        for monitor: Monitor,
        scale: CGFloat,
        reserved: Struts,
        clearance: CGFloat
    ) -> (layout: CGRect, borderSafe: CGRect) {
        let layout = computeWorkingArea(
            parentArea: monitor.visibleFrame,
            scale: scale,
            struts: reserved
        )
        let borderSafe = computeWorkingArea(
            parentArea: monitor.visibleFrame,
            scale: scale,
            struts: Struts(
                left: reserved.left + max(0, clearance),
                right: reserved.right + max(0, clearance),
                top: reserved.top + max(0, clearance),
                bottom: reserved.bottom + max(0, clearance)
            )
        )
        return (layout, borderSafe)
    }
}

extension Struts {
    var ipcInsets: IPCInsets {
        IPCInsets(top: Double(top), left: Double(left), bottom: Double(bottom), right: Double(right))
    }
}

extension WMController {
    func updateMonitorOrientations() {
        var orientations: [Monitor.ID: Monitor.Orientation] = [:]
        for monitor in workspaceManager.monitors {
            orientations[monitor.id] = .horizontal
        }
        workspaceManager.withEngineMutationScope {
            niriEngine?.updateMonitorOrientations(orientations)
        }
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
    }

    func isNiriStrip(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        true
    }

    func isLandscapeNiriStrip(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        isNiriStrip(workspaceId) && isOnLandscapeDisplay(workspaceId)
    }

    func isOnLandscapeDisplay(_ workspaceId: WorkspaceDescriptor.ID) -> Bool {
        workspaceManager.monitor(for: workspaceId) != nil
    }

    func updateMonitorNiriSettings() {
        guard niriEngine != nil else { return }
        niriLayoutHandler.refreshResolvedMonitorSettings(rebalanceChangedSpans: true)
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        noteVisibleContainersChanged()
    }

    func updateMonitorGapSettings() {
        workspaceManager.invalidateNiriCachedPrimarySpans()
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        publishDisplayChanged()
    }

    func publishDisplayChanged() {}

    func updateWorkspaceConfig() {
        workspaceManager.applySettings()
        refreshStatusBar()
        syncMonitorsToNiriEngine()
        layoutRefreshController.requestRelayout(reason: .workspaceConfigChanged)
    }

    func updateAppRules() {
        windowRuleEngine.rebuild(rules: settings.effectiveAppRules)
        reloadRuleShortcutYields()
        layoutRefreshController.requestFullRescan(reason: .appRulesChanged)
    }

    func enableNiriLayout(
        centerFocusedColumn: CenterFocusedColumn = .never,
        alwaysCenterSingleColumn: Bool = false
    ) {
        niriLayoutHandler.enableNiriLayout(
            centerFocusedColumn: centerFocusedColumn,
            alwaysCenterSingleColumn: alwaysCenterSingleColumn
        )
    }

    func syncMonitorsToNiriEngine() {
        niriLayoutHandler.syncMonitorsToNiriEngine()
    }

    func updateNiriConfig(
        visibleContainerCount: Int? = nil,
        infiniteLoop: Bool? = nil,
        centerFocusedColumn: CenterFocusedColumn? = nil,
        alwaysCenterSingleColumn: Bool? = nil,
        singleWindowFit: SingleWindowFit? = nil,
        edgeOverscroll: NiriEdgeOverscroll? = nil,
        containerPrimarySpanPresets: [Double]? = nil,
        defaultContainerPrimarySpan: Double?? = nil,
        shrinkToFit: Bool? = nil
    ) {
        niriLayoutHandler.updateNiriConfig(
            visibleContainerCount: visibleContainerCount,
            infiniteLoop: infiniteLoop,
            centerFocusedColumn: centerFocusedColumn,
            alwaysCenterSingleColumn: alwaysCenterSingleColumn,
            singleWindowFit: singleWindowFit,
            edgeOverscroll: edgeOverscroll,
            containerPrimarySpanPresets: containerPrimarySpanPresets,
            defaultContainerPrimarySpan: defaultContainerPrimarySpan,
            shrinkToFit: shrinkToFit
        )
    }

    func setVisibleContainerCount(_ count: Int) -> Bool {
        let niri = settings.niri
        if count == 0 {
            guard niri.fitToVisibleContainerCount else { return false }
            niri.fitToVisibleContainerCount = false
        } else {
            guard !niri.fitToVisibleContainerCount || niri.visibleContainerCount != count else { return false }
            niri.visibleContainerCount = count
            niri.fitToVisibleContainerCount = true
        }
        applyNiriVisibleContainerSettings()
        return true
    }

    func setCenterFocusedColumn(_ mode: CenterFocusedColumn) -> ExternalCommandResult {
        guard settings.niri.centerFocusedColumnUntracked != mode else { return .noChange }
        guard settings.permitsCenterFocusedColumnEdit() else { return .workspaceStateConflict }
        let niri = settings.niri
        niri.centerFocusedColumn = mode
        guard niri.centerFocusedColumnUntracked == mode else { return .noChange }
        guard let engine = niriEngine else { return .executed }
        workspaceManager.withEngineMutationScope {
            engine.updateConfiguration(centerFocusedColumn: mode)
            for monitor in workspaceManager.monitors {
                engine.updateMonitorCentering(niri.centerFocusedColumnUntracked(for: monitor), for: monitor.id)
            }
        }
        layoutRefreshController.requestRelayout(reason: .layoutConfigChanged)
        return .executed
    }

    func rebalanceNiriSizesForVisibleContainerCountChange(on monitorId: Monitor.ID? = nil) {
        niriLayoutHandler.balanceSizesAllWorkspaces(on: monitorId, onlyAutomaticSpans: true)
    }

    var niriEngine: NiriLayoutEngine? {
        get { workspaceManager.niriEngine }
        set { workspaceManager.niriEngine = newValue }
    }
}

private struct LayoutHistoryWindowMove {
    let token: WindowToken
    let source: WorkspaceDescriptor.ID
    let target: WorkspaceDescriptor.ID
}

enum LiveCrossDisplaySnapshot {
    case niri(NiriLayoutSnapshot, ViewportState)

    func forEachToken(_ body: (WindowToken) -> Void) {
        switch self {
        case let .niri(snapshot, _):
            for column in snapshot.columns.indices {
                for index in snapshot.columns[column].windows.indices {
                    body(snapshot.columns[column].windows[index])
                }
            }
        }
    }
}

extension WMController {
    func captureLiveCrossDisplayLayout(in workspaceId: WorkspaceDescriptor.ID) -> LiveCrossDisplaySnapshot? {
        guard workspaceManager.descriptor(for: workspaceId) != nil, let engine = niriEngine else { return nil }
        engine.assertSanctionedMutation()
        let state = workspaceManager.niriViewportState(for: workspaceId)
        let focused = state.selectedNodeId.flatMap { engine.findNode(by: $0, in: workspaceId) as? NiriWindow }?.token
        if engine.root(for: workspaceId) == nil { return .niri(.empty, state) }
        guard let snapshot = engine.layoutSnapshot(in: workspaceId, focused: focused) else { return nil }
        return .niri(snapshot, state)
    }

    func recordLiveCrossDisplayLayouts(
        _ snapshots: consuming [WorkspaceDescriptor.ID: LiveCrossDisplaySnapshot]
    ) {
        let captured = consume snapshots
        let participants = liveCrossDisplayParticipants(captured)
        guard let first = participants.first else { return }
        let moves = liveCrossDisplayHistoryMoves(captured, participants: participants)
        workspaceManager.withBatchedCrossWorkspaceDrop(into: first, niriWorkspaceIds: []) { _ in
            for workspaceId in participants {
                guard let snapshot = captured[workspaceId] else { continue }
                recordLiveCrossDisplayLayout(consume snapshot, in: workspaceId, moves: moves, snapshots: captured)
            }
            return []
        }
    }

    private func recordLiveCrossDisplayLayout(
        _ saved: consuming LiveCrossDisplaySnapshot,
        in workspaceId: WorkspaceDescriptor.ID,
        moves: borrowing [LayoutHistoryWindowMove],
        snapshots: borrowing [WorkspaceDescriptor.ID: LiveCrossDisplaySnapshot]
    ) {
        var niriAway: [NiriLayoutAway] = []
        for index in snapshots.indices {
            let peerId = snapshots[index].key
            var tokens: [WindowToken] = []
            for move in moves.indices where moves[move].source == peerId && moves[move].target == workspaceId {
                tokens.append(moves[move].token)
            }
            guard !tokens.isEmpty else { continue }
            if case let .niri(snapshot, _) = snapshots[index].value {
                niriAway.append(NiriLayoutAway(workspaceId: peerId, tokens: tokens, snapshot: snapshot))
            }
        }
        guard case let .niri(snapshot, _) = consume saved else { return }
        guard !niriAway.isEmpty || moves.contains(where: { $0.source == workspaceId }) else {
            niriEngine?.recordLayoutChange(in: workspaceId, since: consume snapshot)
            return
        }
        let entry = NiriLayoutSnapshot(
            columns: snapshot.columns, manualWidthColumnCount: snapshot.manualWidthColumnCount,
            manualHeightColumnCount: snapshot.manualHeightColumnCount, focused: snapshot.focused,
            shrinkToFitColumnIds: snapshot.shrinkToFitColumnIds, shrinkToFitGeometry: snapshot.shrinkToFitGeometry,
            away: niriAway
        )
        niriEngine?.recordForeignLayoutHistory(entry: consume entry, in: workspaceId)
    }

    func restoreLiveCrossDisplayLayouts(
        _ snapshots: borrowing [WorkspaceDescriptor.ID: LiveCrossDisplaySnapshot],
        into origin: WorkspaceDescriptor.ID
    ) {
        let participants = liveCrossDisplayParticipants(snapshots)
        guard let first = participants.first, let engine = niriEngine else { return }
        let forwards = liveCrossDisplayHistoryMoves(snapshots, participants: participants)
        let moves = forwards.map { LayoutHistoryWindowMove(token: $0.token, source: $0.target, target: $0.source) }
        let target = participants.contains(origin) ? origin : first
        workspaceManager.withBatchedCrossWorkspaceDrop(into: target, niriWorkspaceIds: participants) { states in
            var niriArrivals: [WorkspaceDescriptor.ID: [NiriWindow]] = [:]
            for workspaceId in participants {
                var arrivals: [NiriWindow] = []
                for move in moves where move.target == workspaceId {
                    guard let window = engine.findNode(for: move.token, in: move.source) else { continue }
                    _ = engine.detachWindowForTransfer(window, from: move.source, sourceState: &states[move.source]!)
                    arrivals.append(window)
                }
                niriArrivals[workspaceId] = arrivals
            }
            for workspaceId in participants {
                guard case let .niri(snapshot, viewport)? = snapshots[workspaceId] else { continue }
                engine.restoreLayoutSnapshot(
                    snapshot,
                    in: workspaceId,
                    arrivals: niriArrivals[workspaceId] ?? []
                )
                restoreLiveCrossDisplayViewport(
                    viewport,
                    focused: snapshot.focused,
                    in: workspaceId,
                    states: &states
                )
            }
            return moves.map { CrossWorkspaceDropAssignment(token: $0.token, workspaceId: $0.target) }
        }
        if hasStartedServices {
            layoutRefreshController.requestImmediateRelayout(
                reason: .interactiveGesture, affectedWorkspaceIds: Set(participants)
            )
        }
    }

    private func restoreLiveCrossDisplayViewport(
        _ saved: ViewportState,
        focused: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        states: inout [WorkspaceDescriptor.ID: ViewportState]
    ) {
        guard let engine = niriEngine, var state = states[workspaceId] else { return }
        state.jumpOffset(to: saved.viewOffset)
        state.activeColumnIndex = min(saved.activeColumnIndex, max(0, engine.columns(in: workspaceId).count - 1))
        state.selectedNodeId = focused.flatMap { engine.findNode(for: $0, in: workspaceId)?.id }
        states[workspaceId] = state
    }

    private func liveCrossDisplayParticipants(
        _ snapshots: borrowing [WorkspaceDescriptor.ID: LiveCrossDisplaySnapshot]
    ) -> [WorkspaceDescriptor.ID] {
        var result: [WorkspaceDescriptor.ID] = []
        for index in snapshots.indices {
            let id = snapshots[index].key
            if workspaceManager.descriptor(for: id) != nil {
                result.append(id)
            }
        }
        return result
    }

    private func liveCrossDisplayHistoryMoves(
        _ snapshots: borrowing [WorkspaceDescriptor.ID: LiveCrossDisplaySnapshot],
        participants: [WorkspaceDescriptor.ID]
    ) -> [LayoutHistoryWindowMove] {
        var moves: [LayoutHistoryWindowMove] = []
        for workspaceId in participants {
            snapshots[workspaceId]?.forEachToken { token in
                guard let current = workspaceManager.workspace(for: token), current != workspaceId,
                      participants.contains(current), workspaceManager.entry(for: token)?.mode == .tiling,
                      niriEngine?.findNode(for: token, in: current) != nil
                else { return }
                moves.append(LayoutHistoryWindowMove(token: token, source: workspaceId, target: current))
            }
        }
        return moves
    }
}
