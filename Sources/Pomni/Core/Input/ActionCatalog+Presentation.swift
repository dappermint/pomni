// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import PomniAutomation
import PomniIPC

extension ActionCatalog {
    static func appendPresentationBindings(_ specs: inout [ActionSpec]) {
        specs.append(contentsOf: [
            action(
                id: "raiseAllFloatingWindows",
                command: .raiseAllFloatingWindows,
                category: .layout,
                binding: KeyBinding(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey | shiftKey)),
                keywords: ["float", "floating", "raise"]
            ),
            toggleFloatingFocusActionSpec,
            action(
                id: "rescueOffscreenWindows",
                command: .rescueOffscreenWindows,
                category: .layout,
                binding: .unassigned,
                keywords: ["rescue", "offscreen", "off-screen"]
            ),
            IPCWindowStateCommand.toggleFloating.actionSpec(),
            IPCWindowStateCommand.close.actionSpec(),
            openSettingsActionSpec,
            renameWorkspaceActionSpec,
            IPCPresentationCommand.workspaceBar.actionSpec(),
            IPCPresentationCommand.hiddenBar.actionSpec(),
            IPCPresentationCommand.overview.actionSpec(),
            IPCPresentationCommand.systemStats.actionSpec()
        ])
    }

    private static var toggleFloatingFocusActionSpec: ActionSpec {
        action(
            id: "toggleFloatingFocus",
            command: .toggleFloatingFocus,
            category: .focus,
            binding: .unassigned,
            keywords: ["float", "floating", "tiled", "focus", "toggle"]
        )
    }

    static var renameWorkspaceTitle: String {
        "Rename Workspace"
    }

    private static var renameWorkspaceActionSpec: ActionSpec {
        action(
            id: "renameWorkspace",
            command: .renameWorkspace,
            category: .workspace,
            binding: .unassigned,
            visibility: .unassignable,
            keywords: ["rename", "name", "label", "display name", "workspace"]
        )
    }

    static var openSettingsTitle: String {
        "Open Settings"
    }

    private static var openSettingsActionSpec: ActionSpec {
        action(
            id: "openSettings",
            command: .openSettings,
            category: .focus,
            binding: .unassigned,
            keywords: ["settings", "preferences", "options"]
        )
    }
}
