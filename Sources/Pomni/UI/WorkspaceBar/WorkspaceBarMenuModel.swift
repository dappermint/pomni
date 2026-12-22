// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum WorkspaceBarMenuAction: Equatable {
    case focusWorkspace(WorkspaceDescriptor.ID)
    case moveFocusedWindow(toWorkspace: WorkspaceDescriptor.ID)
    case setLayout(WorkspaceDescriptor.ID, LayoutType)
    case moveWorkspaceToMonitor(WorkspaceDescriptor.ID, Monitor.ID)
    case moveWindowsToWorkspace([WindowToken], WorkspaceDescriptor.ID)
    case moveWindowsToMonitor([WindowToken], Monitor.ID)
    case toggleFloating(WindowToken)
    case createAppRule(WindowToken)
    case closeWindow(WindowToken)
}

indirect enum WorkspaceBarMenuItem: Equatable {
    case action(String, WorkspaceBarMenuAction, isChecked: Bool = false)
    case submenu(String, [WorkspaceBarMenuItem])
    case header(String)
    case separator
}

struct WorkspaceBarMenuFacts: Equatable {
    struct Workspace: Equatable {
        let id: WorkspaceDescriptor.ID
        let name: String
    }

    struct Display: Equatable {
        let id: Monitor.ID
        let name: String
        let workspaces: [Workspace]
    }

    let displays: [Display]
    let focusedWindowWorkspaceId: WorkspaceDescriptor.ID?
}

struct WorkspaceBarWorkspaceMenuTarget: Equatable {
    let id: WorkspaceDescriptor.ID
    let monitorId: Monitor.ID
    let isConfigured: Bool
}

struct WorkspaceBarWindowMenuTarget: Equatable {
    let token: WindowToken
    let title: String
    let workspaceId: WorkspaceDescriptor.ID
    let monitorId: Monitor.ID
    let isFloating: Bool
    let canMove: Bool
}

enum WorkspaceBarMenuBuilder {
    static func workspaceMenu(
        for target: WorkspaceBarWorkspaceMenuTarget,
        facts: WorkspaceBarMenuFacts
    ) -> [WorkspaceBarMenuItem] {
        var items: [WorkspaceBarMenuItem] = [.action("Focus Workspace", .focusWorkspace(target.id))]
        if let focused = facts.focusedWindowWorkspaceId, focused != target.id {
            items.append(.action("Move Focused Window Here", .moveFocusedWindow(toWorkspace: target.id)))
        }
        let otherDisplays = facts.displays.filter { $0.id != target.monitorId }
        if target.isConfigured || !otherDisplays.isEmpty { items.append(.separator) }
        if target.isConfigured {
            items.append(.submenu("Layout", layoutItems(for: target)))
        }
        if !otherDisplays.isEmpty {
            items.append(.submenu(
                "Move Workspace to Display",
                otherDisplays.map { .action($0.name, .moveWorkspaceToMonitor(target.id, $0.id)) }
            ))
        }
        return items
    }

    static func windowMenu(
        for windows: [WorkspaceBarWindowMenuTarget],
        facts: WorkspaceBarMenuFacts
    ) -> [WorkspaceBarMenuItem] {
        guard let first = windows.first else { return [] }
        guard windows.count > 1 else { return singleWindowItems(for: first, facts: facts) }
        let movable = windows.filter(\.canMove).map(\.token)
        var items = moveItems(
            tokens: movable,
            sourceWorkspaceId: first.workspaceId,
            facts: facts,
            workspaceTitle: "Move All to Workspace",
            monitorTitle: "Move All to Display"
        )
        if !items.isEmpty { items.append(.separator) }
        items += windows.map { window in
            .submenu(window.title, singleWindowItems(for: window, facts: facts))
        }
        return items
    }

    private static func singleWindowItems(
        for window: WorkspaceBarWindowMenuTarget,
        facts: WorkspaceBarMenuFacts
    ) -> [WorkspaceBarMenuItem] {
        var items = moveItems(
            tokens: window.canMove ? [window.token] : [],
            sourceWorkspaceId: window.workspaceId,
            facts: facts,
            workspaceTitle: "Move to Workspace",
            monitorTitle: "Move to Display"
        )
        if !items.isEmpty { items.append(.separator) }
        if window.canMove {
            items.append(.action(window.isFloating ? "Tile Window" : "Float Window", .toggleFloating(window.token)))
        }
        items.append(.action("Create App Rule…", .createAppRule(window.token)))
        items += [.separator, .action("Close Window", .closeWindow(window.token))]
        return items
    }

    private static func moveItems(
        tokens: [WindowToken],
        sourceWorkspaceId: WorkspaceDescriptor.ID,
        facts: WorkspaceBarMenuFacts,
        workspaceTitle: String,
        monitorTitle: String
    ) -> [WorkspaceBarMenuItem] {
        guard !tokens.isEmpty else { return [] }
        let workspaceTargets = workspaceTargetItems(
            tokens: tokens,
            excluding: sourceWorkspaceId,
            facts: facts
        )
        let monitorTargets = facts.displays.filter { display in
            !display.workspaces.contains { $0.id == sourceWorkspaceId }
        }
        var items: [WorkspaceBarMenuItem] = []
        if !workspaceTargets.isEmpty { items.append(.submenu(workspaceTitle, workspaceTargets)) }
        if !monitorTargets.isEmpty {
            items.append(.submenu(
                monitorTitle, monitorTargets.map { .action($0.name, .moveWindowsToMonitor(tokens, $0.id)) }
            ))
        }
        return items
    }

    private static func workspaceTargetItems(
        tokens: [WindowToken],
        excluding sourceWorkspaceId: WorkspaceDescriptor.ID,
        facts: WorkspaceBarMenuFacts
    ) -> [WorkspaceBarMenuItem] {
        let sections = facts.displays.compactMap { display -> (String, [WorkspaceBarMenuItem])? in
            let items = display.workspaces
                .filter { $0.id != sourceWorkspaceId }
                .map { WorkspaceBarMenuItem.action($0.name, .moveWindowsToWorkspace(tokens, $0.id)) }
            return items.isEmpty ? nil : (display.name, items)
        }
        guard facts.displays.count > 1 else { return sections.flatMap(\.1) }
        return sections.flatMap { [.header($0.0)] + $0.1 }
    }

    private static func layoutItems(for target: WorkspaceBarWorkspaceMenuTarget) -> [WorkspaceBarMenuItem] {
        [
            .action(
                LayoutType.niri.localizedDisplayName,
                .setLayout(target.id, .niri),
                isChecked: true
            )
        ]
    }
}
