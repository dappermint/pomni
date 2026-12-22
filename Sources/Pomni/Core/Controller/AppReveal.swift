// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
final class AppRevealActions {
    private weak var controller: WMController?
    private let requestApplicationUnhide: (pid_t) -> WindowActionHandler.AppUnhideRequestResult

    init(
        controller: WMController,
        requestApplicationUnhide: @escaping (pid_t) -> WindowActionHandler.AppUnhideRequestResult
    ) {
        self.controller = controller
        self.requestApplicationUnhide = requestApplicationUnhide
    }

    func requestIfNeeded(
        handle: WindowHandle,
        destination: AppRevealFocusDestination,
        restoringMinimizedWindow: Bool = false,
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> Bool {
        guard let controller else { return false }
        guard let currentHandle = controller.workspaceManager.handle(for: handle.id) else { return false }
        guard currentHandle === handle else { return false }
        guard let entry = controller.workspaceManager.entry(for: handle) else { return false }
        let pendingApps = pendingAppRevealApplications(
            controller: controller,
            targetPID: entry.pid,
            destination: destination
        )
        guard !pendingApps.isEmpty || (restoringMinimizedWindow && entry.observedState.isNativeWithdrawn) else {
            return performAppRevealDestination(
                destination,
                token: handle.id,
                workspaceId: entry.workspaceId,
                focusOrigin: focusOrigin,
                controller: controller
            )
        }
        guard entry.layoutReason == .standard
            || controller.isManagedWindowSuspendedForNativeFullscreen(entry.token)
        else {
            return false
        }
        return requestUnhide(
            pendingApps, handle: handle, entry: entry,
            destination: destination, focusOrigin: focusOrigin
        )
    }

    private func requestUnhide(
        _ pendingApps: [pid_t: UInt64], handle: WindowHandle, entry: WindowState,
        destination: AppRevealFocusDestination, focusOrigin: ManagedFocusOrigin
    ) -> Bool {
        guard let controller else { return false }
        let intent = controller.intentLedger.beginAppRevealFocus(
            token: entry.token,
            workspaceId: entry.workspaceId,
            handleIdentity: ObjectIdentifier(handle),
            pendingApps: pendingApps,
            focusFingerprint: Self.appRevealFocusFingerprint(controller: controller),
            destination: destination,
            origin: focusOrigin
        )
        var requestFailed = false
        for pid in pendingApps.keys.sorted() {
            if case .applicationUnavailable = requestApplicationUnhide(pid) {
                requestFailed = true
            }
        }
        guard !requestFailed else {
            controller.intentLedger.cancelAppRevealFocus(intentId: intent.id)
            return false
        }
        return true
    }

    @discardableResult
    func completeAppRevealFocus(intentId: IntentID) -> Bool {
        guard let controller else {
            return false
        }
        guard let intent = controller.intentLedger.openIntent(id: intentId) else {
            return false
        }
        guard case let .appRevealFocus(payload) = intent.kind else {
            controller.intentLedger.cancelAppRevealFocus(intentId: intentId)
            return false
        }

        return AppRevealCompletion(
            controller: controller,
            actions: self,
            intentId: intentId,
            payload: payload,
            focusOrigin: intent.origin
        )
        .perform()
    }

    private func pendingAppRevealApplications(
        controller: WMController,
        targetPID: pid_t,
        destination: AppRevealFocusDestination
    ) -> [pid_t: UInt64] {
        switch destination {
        case .window:
            guard controller.workspaceManager.isAppHidden(pid: targetPID) else { return [:] }
            return [
                targetPID: controller.workspaceManager.appVisibilityGeneration(for: targetPID)
            ]
        }
    }

    private func performAppRevealDestination(
        _ destination: AppRevealFocusDestination,
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        focusOrigin: ManagedFocusOrigin,
        controller: WMController
    ) -> Bool {
        switch destination {
        case .window:
            controller.windowActionHandler.navigateToWindowInternal(
                token: token,
                workspaceId: workspaceId,
                focusOrigin: focusOrigin
            )
        }
    }

    static func appRevealFocusFingerprint(controller: WMController) -> AppRevealFocusFingerprint {
        AppRevealFocusFingerprint(
            selectedManagedToken: controller.workspaceManager.selectedManagedToken,
            pendingFocusedToken: controller.workspaceManager.pendingFocusedToken,
            pendingFocusedWorkspaceId: controller.workspaceManager.pendingFocusedWorkspaceId,
            nativeFocusOwner: controller.workspaceManager.nativeFocusOwner,
            interactionMonitorId: controller.workspaceManager.interactionMonitorId,
            activeWorkspaceIdsByMonitor: Dictionary(
                uniqueKeysWithValues: controller.workspaceManager.monitors.compactMap { monitor in
                    controller.workspaceManager.activeWorkspace(on: monitor.id).map {
                        (monitor.id, $0.id)
                    }
                }
            )
        )
    }

    static func suspendedNativeFullscreenOriginalToken(
        for currentToken: WindowToken,
        controller: WMController
    ) -> WindowToken? {
        guard controller.workspaceManager.showsNativeFullscreenPlaceholder(for: currentToken),
              let record = controller.workspaceManager.nativeFullscreenRecord(for: currentToken),
              record.transition == .suspended
        else {
            return nil
        }
        return record.originalToken
    }
}

@MainActor
struct AppRevealCompletion {
    let controller: WMController
    let actions: AppRevealActions
    let intentId: IntentID
    let payload: AppRevealFocusPayload
    let focusOrigin: ManagedFocusOrigin

    func perform() -> Bool {
        guard validateFocus(), drainPendingApps(), validateCoordinatedApps(), let handle = validatedHandle() else {
            return false
        }
        guard controller.intentLedger.confirmAppRevealFocus(intentId: intentId) != nil else {
            return false
        }
        return completeDestination(handle: handle)
    }

    private func validateFocus() -> Bool {
        guard controller.intentLedger.newestFocusIntentId() == payload.focusIntentWatermark else {
            return reject()
        }
        guard AppRevealActions.appRevealFocusFingerprint(controller: controller) == payload.focusFingerprint else {
            return reject()
        }
        return true
    }

    private func drainPendingApps() -> Bool {
        for pid in payload.pendingAppPIDs {
            guard let expectedGeneration = payload.coordinatedAppGenerations[pid] else {
                return reject()
            }
            guard !controller.workspaceManager.isAppHidden(pid: pid) else {
                return reject()
            }
            let generation = controller.workspaceManager.appVisibilityGeneration(for: pid)
            guard generation == expectedGeneration &+ 1 else {
                return reject()
            }
            guard controller.intentLedger.drainAppRevealFocus(
                intentId: intentId,
                pid: pid,
                appVisibilityGeneration: generation
            ) != nil else {
                return reject()
            }
        }
        return true
    }

    private func validateCoordinatedApps() -> Bool {
        for (pid, expectedGeneration) in payload.coordinatedAppGenerations {
            guard !controller.workspaceManager.isAppHidden(pid: pid) else {
                return reject()
            }
            guard controller.workspaceManager.appVisibilityGeneration(for: pid) == expectedGeneration &+ 1 else {
                return reject()
            }
        }
        return true
    }

    private func validatedHandle() -> WindowHandle? {
        guard !controller.workspaceManager.isAppHidden(pid: payload.token.pid) else {
            _ = reject()
            return nil
        }
        guard let handle = controller.workspaceManager.handle(for: payload.token) else {
            _ = reject()
            return nil
        }
        guard ObjectIdentifier(handle) == payload.handleIdentity else {
            _ = reject()
            return nil
        }
        guard let entry = controller.workspaceManager.entry(for: handle) else {
            _ = reject()
            return nil
        }
        guard entry.pid == payload.token.pid else {
            _ = reject()
            return nil
        }
        guard entry.workspaceId == payload.workspaceId else {
            _ = reject()
            return nil
        }
        guard entry.layoutReason == .standard
            || controller.isManagedWindowSuspendedForNativeFullscreen(entry.token)
        else {
            _ = reject()
            return nil
        }
        if entry.observedState.isNativeWithdrawn,
           !controller.isManagedWindowSuspendedForNativeFullscreen(entry.token)
        {
            return nil
        }
        return handle
    }

    private func completeDestination(handle: WindowHandle) -> Bool {
        switch payload.destination {
        case .window:
            if let originalToken = AppRevealActions.suspendedNativeFullscreenOriginalToken(
                for: handle.id,
                controller: controller
            ) {
                controller.activateNativeFullscreenPlaceholder(originalToken)
                return true
            }
            return controller.windowActionHandler.navigateToWindowInternal(
                token: handle.id,
                workspaceId: payload.workspaceId,
                focusOrigin: focusOrigin
            )
        }
    }

    private func reject() -> Bool {
        controller.intentLedger.cancelAppRevealFocus(intentId: intentId)
        return false
    }
}

@MainActor
final class StopApplicationReveal {
    let isHidden: () -> Bool?
    let requestUnhide: () -> Bool
    let observe: (@escaping @MainActor @Sendable () -> Void) -> (() -> Void)
    private var continuation: CheckedContinuation<Bool, Never>?
    private var removeObserver: (() -> Void)?
    private var deadlineTask: Task<Void, Never>?
    private var revealDeadline: TimeInterval = 0

    init(
        isHidden: @escaping () -> Bool?,
        requestUnhide: @escaping () -> Bool,
        observe: @escaping (@escaping @MainActor @Sendable () -> Void) -> (() -> Void)
    ) {
        self.isHidden = isHidden
        self.requestUnhide = requestUnhide
        self.observe = observe
    }

    convenience init(pid: pid_t) {
        let app = NSRunningApplication(processIdentifier: pid)
        self.init(
            isHidden: { guard let app, !app.isTerminated else { return nil }
                return app.isHidden
            },
            requestUnhide: { app?.unhide() == true },
            observe: { WorkspaceEventObservation.observeApplicationVisibility(pid: pid, hidden: false, changed: $0) }
        )
    }

    func reveal(deadline: TimeInterval) async -> Bool {
        revealDeadline = deadline
        guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return false }
        guard let hidden = isHidden() else { return false }
        if !hidden { return true }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                removeObserver = observe { [weak self] in self?.visibilityChanged() }
                let sent = requestUnhide()
                if isHidden() == false { finish(true) }
                else if !sent { finish(false) }
                else { startDeadline(deadline) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(false) }
        }
    }

    func visibilityChanged() {
        guard let hidden = isHidden() else { finish(false)
            return
        }
        if !hidden { finish(true) }
    }

    private func startDeadline(_ deadline: TimeInterval) {
        deadlineTask = Task {
            do { try await Task.sleep(for: .seconds(max(0, deadline - ProcessInfo.processInfo.systemUptime))) }
            catch { return }
            finish(false)
        }
    }

    private func finish(_ revealed: Bool) {
        removeObserver?()
        removeObserver = nil
        deadlineTask?.cancel()
        deadlineTask = nil
        let pending = continuation
        continuation = nil
        pending?.resume(returning: revealed && ProcessInfo.processInfo.systemUptime < revealDeadline)
    }
}
