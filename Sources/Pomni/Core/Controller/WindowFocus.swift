// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Dispatch
import Foundation
import PomniIPC

enum PomniFocusNotificationKey {
    static let oldWorkspaceId = "oldWorkspaceId"
    static let newWorkspaceId = "newWorkspaceId"
    static let oldWorkspaceName = "oldWorkspaceName"
    static let newWorkspaceName = "newWorkspaceName"
    static let oldMonitorIndex = "oldMonitorIndex"
    static let newMonitorIndex = "newMonitorIndex"
    static let oldMonitorName = "oldMonitorName"
    static let newMonitorName = "newMonitorName"
    static let oldWindowId = "oldWindowId"
    static let newWindowId = "newWindowId"
    static let oldWindowToken = "oldWindowToken"
    static let newWindowToken = "newWindowToken"
    static let oldHandleId = "oldHandleId"
    static let newHandleId = "newHandleId"
}

extension Notification.Name {
    static let pomniFocusChanged = Notification.Name("Pomni.FocusChanged")
    static let pomniFocusedWorkspaceChanged = Notification.Name("Pomni.FocusedWorkspaceChanged")
    static let pomniFocusedMonitorChanged = Notification.Name("Pomni.FocusedMonitorChanged")
}

@MainActor
final class FocusNotificationDispatcher {
    struct ChangeSet: Equatable {
        let focusChanged: Bool
        let workspaceChanged: Bool
        let monitorChanged: Bool
    }

    weak var controller: WMController?

    private var lastNotifiedWorkspaceId: WorkspaceDescriptor.ID?
    private var lastNotifiedMonitorId: Monitor.ID?
    private var lastNotifiedFocusedToken: WindowToken?
    private var lastNotifiedFocusedWindowId: Int?

    init(controller: WMController) {
        self.controller = controller
    }

    @discardableResult
    func notifyFocusChangesIfNeeded() -> ChangeSet {
        guard let controller else {
            return ChangeSet(focusChanged: false, workspaceChanged: false, monitorChanged: false)
        }
        let projection = controller.interactionWorkspaceProjection()
        let currentMonitorId = projection.monitor?.id
        let currentWorkspaceId = projection.workspace?.id

        let focusChanged = notifyWindowFocusIfNeeded(controller: controller)
        let workspaceChanged = notifyWorkspaceIfNeeded(currentWorkspaceId, controller: controller)
        let monitorChanged = notifyMonitorIfNeeded(currentMonitorId, controller: controller)

        return ChangeSet(
            focusChanged: focusChanged,
            workspaceChanged: workspaceChanged,
            monitorChanged: monitorChanged
        )
    }

    private func notifyWindowFocusIfNeeded(controller: WMController) -> Bool {
        let currentToken = controller.workspaceManager.nativeManagedFocusToken
        let currentWindowId = currentToken
            .flatMap { controller.workspaceManager.entry(for: $0)?.windowId }

        if currentToken != lastNotifiedFocusedToken || currentWindowId != lastNotifiedFocusedWindowId {
            controller.refreshFocusedRuleShortcutYield(for: currentToken)
            var info: [AnyHashable: Any] = [:]
            if let oldToken = lastNotifiedFocusedToken {
                info[PomniFocusNotificationKey.oldWindowToken] = oldToken
                info[PomniFocusNotificationKey.oldHandleId] = oldToken
            }
            if let newToken = currentToken {
                info[PomniFocusNotificationKey.newWindowToken] = newToken
                info[PomniFocusNotificationKey.newHandleId] = newToken
            }
            if let oldWindowId = lastNotifiedFocusedWindowId {
                info[PomniFocusNotificationKey.oldWindowId] = oldWindowId
            }
            if let newWindowId = currentWindowId { info[PomniFocusNotificationKey.newWindowId] = newWindowId }

            NotificationCenter.default.post(
                name: .pomniFocusChanged, object: controller, userInfo: info.isEmpty ? nil : info
            )
            lastNotifiedFocusedToken = currentToken
            lastNotifiedFocusedWindowId = currentWindowId
            return true
        }
        return false
    }

    private func notifyWorkspaceIfNeeded(
        _ currentWorkspaceId: WorkspaceDescriptor.ID?,
        controller: WMController
    ) -> Bool {
        guard currentWorkspaceId != lastNotifiedWorkspaceId else { return false }
        var workspaceInfo: [AnyHashable: Any] = [:]
        if let oldId = lastNotifiedWorkspaceId {
            workspaceInfo[PomniFocusNotificationKey.oldWorkspaceId] = oldId
            if let name = controller.workspaceManager.descriptor(for: oldId)?
                .name { workspaceInfo[PomniFocusNotificationKey.oldWorkspaceName] = name }
        }
        let newName = currentWorkspaceId.flatMap { controller.workspaceManager.descriptor(for: $0)?.name }
        if let newId = currentWorkspaceId {
            workspaceInfo[PomniFocusNotificationKey.newWorkspaceId] = newId
            if let newName { workspaceInfo[PomniFocusNotificationKey.newWorkspaceName] = newName }
        }
        NotificationCenter.default.post(
            name: .pomniFocusedWorkspaceChanged, object: controller,
            userInfo: workspaceInfo.isEmpty ? nil : workspaceInfo
        )
        lastNotifiedWorkspaceId = currentWorkspaceId
        return true
    }

    private func notifyMonitorIfNeeded(_ currentMonitorId: Monitor.ID?, controller: WMController) -> Bool {
        guard currentMonitorId != lastNotifiedMonitorId else { return false }
        var monitorInfo: [AnyHashable: Any] = [:]
        if let oldId = lastNotifiedMonitorId {
            monitorInfo[PomniFocusNotificationKey.oldMonitorIndex] = oldId.displayId
            if let name = controller.workspaceManager.monitor(byId: oldId)?
                .name { monitorInfo[PomniFocusNotificationKey.oldMonitorName] = name }
        }
        let newName = currentMonitorId.flatMap { controller.workspaceManager.monitor(byId: $0)?.name }
        if let newId = currentMonitorId {
            monitorInfo[PomniFocusNotificationKey.newMonitorIndex] = newId.displayId
            if let newName { monitorInfo[PomniFocusNotificationKey.newMonitorName] = newName }
        }
        NotificationCenter.default.post(
            name: .pomniFocusedMonitorChanged, object: controller, userInfo: monitorInfo.isEmpty ? nil : monitorInfo
        )
        lastNotifiedMonitorId = currentMonitorId
        return true
    }
}

struct KeyboardFocusTarget {
    let token: WindowToken
    let axRef: AXWindowRef
    let workspaceId: WorkspaceDescriptor.ID?
    let isManaged: Bool

    var pid: pid_t {
        token.pid
    }

    var windowId: Int {
        token.windowId
    }
}

extension KeyboardFocusTarget: Equatable {
    static func == (lhs: KeyboardFocusTarget, rhs: KeyboardFocusTarget) -> Bool {
        lhs.token == rhs.token
            && lhs.workspaceId == rhs.workspaceId
            && lhs.isManaged == rhs.isManaged
    }
}

enum ManagedFocusOrigin: Equatable {
    case keyboardOrProgrammatic
    case primaryNavigation
    case viewportGesture
    case pointerSelection
    case pointerHover

    var allowsMouseToFocusedWarp: Bool {
        self == .keyboardOrProgrammatic || self == .primaryNavigation
    }

    var checksNiriLandingCoverage: Bool {
        self == .primaryNavigation || self == .viewportGesture
    }

    var allowsSameAppHandoff: Bool {
        checksNiriLandingCoverage
    }

    var preservesViewportOnActivation: Bool {
        self == .pointerHover || self == .viewportGesture
    }

    func merged(with origin: ManagedFocusOrigin) -> ManagedFocusOrigin {
        mergeRank >= origin.mergeRank ? self : origin
    }

    private var mergeRank: Int {
        switch self {
        case .keyboardOrProgrammatic: 4
        case .primaryNavigation: 3
        case .pointerSelection: 2
        case .viewportGesture: 2
        case .pointerHover: 1
        }
    }
}

struct ManagedFocusRequest: Equatable {
    enum Phase: Equatable, Sendable {
        case awaitingSameAppActivation(sourceToken: WindowToken, isRetry: Bool = false)
        case awaitingConfirmation
    }

    enum Status: Equatable {
        case pending
        case confirmed
    }

    let requestId: UInt64
    var token: WindowToken
    var workspaceId: WorkspaceDescriptor.ID
    var origin: ManagedFocusOrigin
    var phase: Phase
    var retryCount: Int = 0
    var lastActivationSource: ActivationEventSource?
    var status: Status = .pending
}

@MainActor
final class WindowFocusDispatcher {
    static let shared = WindowFocusDispatcher()

    private let queue: DispatchQueue
    private let focus: @Sendable (pid_t, UInt32) -> Void
    private var submittedCount: UInt64 = 0
    private var completedCount: UInt64 = 0
    private var waiters: [(sequence: UInt64, work: @MainActor () -> Void)] = []

    init(
        label: String = "Pomni-WindowFocus",
        focus: @escaping @Sendable (pid_t, UInt32) -> Void = { Pomni.focusWindow(pid: $0, windowId: $1) }
    ) {
        queue = DispatchQueue(label: label, qos: .userInteractive)
        self.focus = focus
    }

    func submit(pid: pid_t, windowId: UInt32) {
        submittedCount &+= 1
        let focus = focus
        queue.async { [weak self] in
            focus(pid, windowId)
            scheduleOnMainRunLoop {
                self?.completeSubmission()
            }
        }
    }

    func afterSubmitted(_ work: @escaping @MainActor () -> Void) {
        guard completedCount != submittedCount else {
            work()
            return
        }
        waiters.append((submittedCount, work))
    }

    nonisolated func waitForSubmitted() {
        queue.sync {}
    }

    func drain() {
        guard completedCount != submittedCount else { return }
        queue.sync {}
    }

    private func completeSubmission() {
        completedCount &+= 1
        while let waiter = waiters.first, waiter.sequence <= completedCount {
            waiters.removeFirst()
            waiter.work()
        }
    }
}

@MainActor
struct WindowFocusOperations {
    let activateApp: (pid_t) -> Void
    let focusSpecificWindow: (pid_t, UInt32, AXUIElement) -> Void
    let submitFocusSpecificWindow: (pid_t, UInt32, AXUIElement) -> Void
    let afterSubmittedFocus: (@escaping @MainActor () -> Void) -> Void
    let deactivateSameAppWindow: (pid_t, UInt32) -> Bool
    let activateAndFocusSameAppWindow: (pid_t, UInt32, AXUIElement) -> Bool
    let raiseWindow: (AXUIElement) -> Void
    let orderWindow: (UInt32) -> Void
    let hasOverlappingWindowsAbove: (UInt32, Set<UInt32>, CGRect?) -> Bool?
    let enqueueRetryRaise: (pid_t, AXWindowRef, RunLoopJob, Bool, @escaping @MainActor @Sendable () -> Void) -> Bool

    init(
        activateApp: @escaping (pid_t) -> Void,
        focusSpecificWindow: @escaping (pid_t, UInt32, AXUIElement) -> Void,
        submitFocusSpecificWindow: ((pid_t, UInt32, AXUIElement) -> Void)? = nil,
        afterSubmittedFocus: ((@escaping @MainActor () -> Void) -> Void)? = nil,
        deactivateSameAppWindow: @escaping (pid_t, UInt32) -> Bool = { _, _ in false },
        activateAndFocusSameAppWindow: @escaping (pid_t, UInt32, AXUIElement) -> Bool = { _, _, _ in false },
        raiseWindow: @escaping (AXUIElement) -> Void,
        orderWindow: @escaping (UInt32) -> Void = { _ in },
        hasOverlappingWindowsAbove: @escaping (UInt32, Set<UInt32>, CGRect?) -> Bool? = { _, _, _ in nil },
        enqueueRetryRaise: @escaping (
            pid_t, AXWindowRef, RunLoopJob, Bool, @escaping @MainActor @Sendable () -> Void
        ) -> Bool = { pid, window, job, allowsLayoutHiddenWindow, completion in
            guard let context = AppAXContextRegistry.contexts[pid] else { return false }
            return context.enqueueRetryRaise(
                window,
                job: job,
                awaitingSubmittedFocus: WindowFocusDispatcher.shared.waitForSubmitted,
                allowsLayoutHiddenWindow: allowsLayoutHiddenWindow,
                completion: completion
            )
        }
    ) {
        self.activateApp = activateApp
        self.focusSpecificWindow = focusSpecificWindow
        self.submitFocusSpecificWindow = submitFocusSpecificWindow ?? focusSpecificWindow
        self.afterSubmittedFocus = afterSubmittedFocus ?? { $0() }
        self.deactivateSameAppWindow = deactivateSameAppWindow
        self.activateAndFocusSameAppWindow = activateAndFocusSameAppWindow
        self.raiseWindow = raiseWindow
        self.orderWindow = orderWindow
        self.hasOverlappingWindowsAbove = hasOverlappingWindowsAbove
        self.enqueueRetryRaise = enqueueRetryRaise
    }

    static let live = WindowFocusOperations(
        activateApp: { pid in
            WindowFocusDispatcher.shared.drain()
            ({
                if let runningApp = NSRunningApplication(processIdentifier: pid) {
                    runningApp.activate(options: [])
                }
            })()
        },
        focusSpecificWindow: { pid, windowId, _ in
            WindowFocusDispatcher.shared.drain()
            ({
                Pomni.focusWindow(pid: pid, windowId: windowId)
            })()
        },
        submitFocusSpecificWindow: { pid, windowId, _ in
            WindowFocusDispatcher.shared.submit(pid: pid, windowId: windowId)
        },
        afterSubmittedFocus: { WindowFocusDispatcher.shared.afterSubmitted($0) },
        deactivateSameAppWindow: { pid, windowId in
            WindowFocusDispatcher.shared.drain()
            return {
                Pomni.deactivateSameAppWindow(pid: pid, windowId: windowId)
            }()
        },
        activateAndFocusSameAppWindow: { pid, windowId, element in
            WindowFocusDispatcher.shared.drain()
            return {
                Pomni.activateAndFocusSameAppWindow(
                    pid: pid,
                    windowId: windowId,
                    windowRef: element
                )
            }()
        },
        raiseWindow: { element in
            WindowFocusDispatcher.shared.drain()
            _ = {
                performAXAction(element, kAXRaiseAction as CFString, noteKey: "performRaiseFailed")
            }()
        },
        orderWindow: { windowId in
            WindowFocusDispatcher.shared.drain()
            ({
                SkyLight.shared.orderWindow(windowId, relativeTo: 0, order: .above)
            })()
        },
        hasOverlappingWindowsAbove: { windowId, candidates, landingFrame in
            let target = landingFrame.flatMap { ScreenCoordinateSpace.toWindowServerIfCached(rect: $0) }
            return SkyLight.shared.hasOverlappingWindowsAbove(windowId, among: candidates, landingFrame: target)
        }
    )
}

@MainActor
final class FloatingWindowRaiser {
    private weak var controller: WMController?
    private let visibleOwnedWindowsProvider: () -> [NSWindow]
    private let frontOwnedWindow: (NSWindow) -> Void

    init(
        controller: WMController,
        visibleOwnedWindowsProvider: @escaping () -> [NSWindow],
        frontOwnedWindow: @escaping (NSWindow) -> Void
    ) {
        self.controller = controller
        self.visibleOwnedWindowsProvider = visibleOwnedWindowsProvider
        self.frontOwnedWindow = frontOwnedWindow
    }

    private enum RaisableSurfaceBatchKey: Hashable {
        case application(pid_t)
        case ownedApplication
    }

    @MainActor
    private enum RaisableSurface {
        case managed(WindowState)
        case owned(NSWindow)

        var windowId: Int {
            switch self {
            case let .managed(entry):
                entry.windowId
            case let .owned(window):
                window.windowNumber
            }
        }

        var sortPid: pid_t {
            switch self {
            case let .managed(entry):
                entry.pid
            case .owned:
                getpid()
            }
        }

        var batchKey: RaisableSurfaceBatchKey {
            switch self {
            case let .managed(entry):
                .application(entry.pid)
            case .owned:
                .ownedApplication
            }
        }
    }

    private struct FloatingWindowRaisePlan {
        let batches: [[RaisableSurface]]
    }

    func raiseAllFloatingWindows() -> ExternalCommandResult {
        guard let controller, canRaiseWindows(controller) else { return .ignoredDisabled }
        let restored = controller.restoreVisibleWorkspaceInactiveFloatingWindows()
        guard let plan = makeRaiseAllFloatingPlan() else { return restored > 0 ? .executed : .noChange }
        raise(plan, controller: controller)
        return .executed
    }

    private func raise(_ plan: FloatingWindowRaisePlan, controller: WMController) {
        for batch in plan.batches {
            for surface in batch {
                controller.performWindowOrdering(windowId: surface.windowId)
            }
            guard let anchor = batch.last else { continue }
            front(surface: anchor)
        }
    }

    func toggleFloatingFocus() -> ExternalCommandResult {
        guard let controller, canRaiseWindows(controller),
              let workspaceId = controller.activeWorkspace()?.id
        else { return .noChange }
        let workspaceManager = controller.workspaceManager

        if workspaceManager.isFloatingFocusToggleSource(controller.focusedManagedTokenForCommand(), in: workspaceId) {
            guard let target = workspaceManager.preferredFocusToken(in: workspaceId) else { return .noChange }
            return controller.windowActionHandler.navigateToWindowInternal(token: target, workspaceId: workspaceId)
                ? .executed
                : .noChange
        }

        controller.layoutRefreshController.restoreWorkspaceInactiveFloatingWindows(activeWorkspaceIds: [workspaceId])
        guard let target = workspaceManager.floatingFocusToggleTarget(in: workspaceId) else { return .noChange }
        if let plan = makeRaiseAllFloatingPlan(in: workspaceId) {
            raise(plan, controller: controller)
        }
        controller.focusWindow(target)
        return .executed
    }

    private func canRaiseWindows(_ controller: WMController) -> Bool {
        guard !controller.isLockScreenActive else { return false }
        if controller.hasStartedServices {
            return !controller.isFrontmostAppLockScreen()
        }
        return true
    }

    private func makeRaiseAllFloatingPlan(in workspaceId: WorkspaceDescriptor.ID? = nil) -> FloatingWindowRaisePlan? {
        guard let controller else { return nil }

        let workspaceIds = workspaceId.map { [$0] } ?? Array(controller.workspaceManager.visibleWorkspaceIds())
        let managedSurfaces = workspaceIds
            .flatMap { controller.workspaceManager.floatingEntries(in: $0) }
            .filter { controller.workspaceManager.isFloatingWindowDisplayable($0) }
            .map(RaisableSurface.managed)
        let ownedSurfaces = workspaceId != nil ? [] : visibleOwnedWindowsProvider()
            .filter { $0.windowNumber > 0 }
            .map(RaisableSurface.owned)
        let surfaces = managedSurfaces + ownedSurfaces
        guard !surfaces.isEmpty else { return nil }

        let preferredWindowId = preferredWindowId(in: surfaces)
        let orderedSurfaces = surfaces.sorted { lhs, rhs in
            switch (lhs.windowId == preferredWindowId, rhs.windowId == preferredWindowId) {
            case (true, false):
                return false
            case (false, true):
                return true
            default:
                if lhs.sortPid != rhs.sortPid {
                    return lhs.sortPid < rhs.sortPid
                }
                return lhs.windowId < rhs.windowId
            }
        }

        var surfacesByBatchKey: [RaisableSurfaceBatchKey: [RaisableSurface]] = [:]
        var batchOrder: [RaisableSurfaceBatchKey] = []

        for surface in orderedSurfaces {
            if surfacesByBatchKey[surface.batchKey] == nil {
                batchOrder.append(surface.batchKey)
                surfacesByBatchKey[surface.batchKey] = []
            }
            surfacesByBatchKey[surface.batchKey, default: []].append(surface)
        }

        if let preferredBatchKey = orderedSurfaces.last?.batchKey,
           let focusIndex = batchOrder.firstIndex(of: preferredBatchKey)
        {
            let preferredBatchKey = batchOrder.remove(at: focusIndex)
            batchOrder.append(preferredBatchKey)
        }

        let batches = batchOrder.compactMap { surfacesByBatchKey[$0] }
        return FloatingWindowRaisePlan(batches: batches)
    }

    private func preferredWindowId(in surfaces: [RaisableSurface]) -> Int? {
        guard let controller else { return nil }

        let candidateWindowIds = Set(surfaces.map(\.windowId))
        let preferredOwnedWindowId = (NSApp?.orderedWindows ?? [])
            .map(\.windowNumber)
            .first(where: candidateWindowIds.contains)
            ?? [NSApp?.keyWindow, NSApp?.mainWindow]
            .compactMap { $0?.windowNumber }
            .first(where: candidateWindowIds.contains)
        if let preferredOwnedWindowId {
            return preferredOwnedWindowId
        }

        if let focusedToken = controller.workspaceManager.renderableFocusToken,
           candidateWindowIds.contains(focusedToken.windowId)
        {
            return focusedToken.windowId
        }

        guard let interactionWorkspaceId = controller.activeWorkspace()?.id else { return nil }
        let lastFloatingFocusedToken = controller.workspaceManager.lastFloatingFocusedToken(
            in: interactionWorkspaceId
        )
        guard let lastFloatingFocusedToken,
              candidateWindowIds.contains(lastFloatingFocusedToken.windowId)
        else {
            return nil
        }
        return lastFloatingFocusedToken.windowId
    }

    private func front(surface: RaisableSurface) {
        guard let controller else { return }

        switch surface {
        case let .managed(entry):
            controller.performWindowFronting(entry)
        case let .owned(window):
            frontOwnedWindow(window)
        }
    }
}

@MainActor
final class FloatDemotionTracker {
    private var floatDemotionFirstSamplesByToken: [WindowToken: ContinuousClock.Instant] = [:]
    static let floatDemotionStabilityInterval: Duration = .milliseconds(300)
    var now: @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }

    func clearSample(for token: WindowToken) {
        floatDemotionFirstSamplesByToken.removeValue(forKey: token)
    }

    func mode(
        for token: WindowToken,
        decision: WindowDecision
    ) -> TrackedWindowMode {
        guard !decision.heuristicReasons.contains(.attributeFetchFailed),
              !decision.heuristicReasons.contains(.disabledFullscreenButton),
              !decision.heuristicReasons.contains(.missingFullscreenButton),
              !decision.heuristicReasons.contains(.nonStandardSubrole),
              !decision.heuristicReasons.contains(.noButtonsOnNonStandardSubrole)
        else {
            return .tiling
        }

        let now = self.now()
        guard let firstSampledAt = floatDemotionFirstSamplesByToken[token] else {
            floatDemotionFirstSamplesByToken[token] = now
            return .tiling
        }
        guard firstSampledAt.duration(to: now) >= Self.floatDemotionStabilityInterval else {
            return .tiling
        }

        floatDemotionFirstSamplesByToken.removeValue(forKey: token)
        return .floating
    }
}
