// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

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
