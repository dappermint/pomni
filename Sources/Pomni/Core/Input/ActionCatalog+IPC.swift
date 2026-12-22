// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import PomniAutomation
import PomniIPC

extension ActionCatalog {
    static func ipcCommandName(for command: HotkeyCommand) -> IPCCommandName? {
        switch command {
        case .focus: .focus(.spatial)
        case .move: .windowMovement(.spatial)
        case let .monitorFocus(command): .monitorFocus(command)
        case .moveColumn: .column(.move)
        case .raiseAllFloatingWindows: .raiseAllFloatingWindows
        case .toggleFloatingFocus: .toggleFloatingFocus
        case .rescueOffscreenWindows: .rescueOffscreenWindows
        case let .fullscreen(command): .fullscreen(command)
        case let .presentation(command): .presentation(command)
        case .openApp,
             .renameWorkspace,
             .overviewShortcut:
            nil
        case let .windowState(command): .windowState(command)
        case .openSettings: .openSettings
        case let .focusNavigation(action): action.ipcCommandName()
        case let .windowMovement(action): action.ipcCommandName()
        case let .column(action): action.ipcCommandName()
        case let .workspace(action): action.ipcCommandName()
        case let .sizing(action): action.ipcCommandName()
        }
    }
}
