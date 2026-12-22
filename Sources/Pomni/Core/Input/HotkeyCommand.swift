// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniAutomation
import PomniIPC

struct PhysicalHotkeyTrigger: Equatable, Hashable, Sendable {
    let keyCode: UInt32
    let modifiers: UInt32
    let isRepeat: Bool
}

struct HotkeyInvocation: Equatable, Sendable {
    let command: HotkeyCommand
    let trigger: PhysicalHotkeyTrigger?

    init(command: HotkeyCommand, trigger: PhysicalHotkeyTrigger? = nil) {
        self.command = command
        self.trigger = trigger
    }
}

enum LayoutCompatibility: String {
    case shared = "Shared"
    case niri = "Niri"

    var localizedDisplayName: String {
        Self.localizedNames[self] ?? rawValue
    }

    private static let localizedNames: [LayoutCompatibility: String] = [
        .shared: "Shared",
        .niri: "Niri"
    ]
}

enum HotkeyCommand: Equatable, Hashable {
    case focus(Direction)
    case move(Direction)
    case monitorFocus(IPCMonitorFocusCommand)
    case fullscreen(IPCFullscreenCommand)
    case moveColumn(Direction)

    case overviewShortcut(OverviewShortcut)

    case raiseAllFloatingWindows
    case toggleFloatingFocus
    case rescueOffscreenWindows
    case windowState(IPCWindowStateCommand)

    case openSettings
    case renameWorkspace

    case presentation(IPCPresentationCommand)
    case openApp(String)
    case focusNavigation(FocusNavigationAction)
    case windowMovement(WindowMovementAction)
    case column(ColumnAction)
    case workspace(WorkspaceAction)
    case sizing(SizingAction)

    var isPresentationLocal: Bool {
        if case .overviewShortcut = self { return true }
        return false
    }

    var displayName: String {
        ActionCatalog.title(for: self) ?? String(describing: self)
    }

    var layoutCompatibility: LayoutCompatibility {
        switch self {
        case let .sizing(action): action.compatibility
        case let .workspace(action): action.compatibility
        default: ActionCatalog.layoutCompatibility(for: self) ?? .shared
        }
    }
}
