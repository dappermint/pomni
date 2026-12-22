// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

public enum IPCCommandName: RawRepresentable, CaseIterable, Hashable, Sendable {
    case focus(IPCFocusCommandName)
    case windowMovement(IPCWindowMovementCommandName)
    case workspace(IPCWorkspaceCommandName)
    case monitorFocus(IPCMonitorFocusCommand)
    case column(IPCColumnCommandName)
    case sizing(IPCSizingCommandName)
    case swapWorkspaceWithMonitor
    case raiseAllFloatingWindows
    case toggleFloatingFocus
    case rescueOffscreenWindows
    case workspaceLayout(IPCWorkspaceLayoutCommandName)
    case fullscreen(IPCFullscreenCommand)
    case presentation(IPCPresentationCommand)
    case windowState(IPCWindowStateCommand)
    case openSettings

    public var rawValue: String {
        switch self {
        case let .focus(name):
            name.rawValue
        case let .windowMovement(name):
            name.rawValue
        case let .workspace(name):
            name.rawValue
        case let .monitorFocus(name):
            name.rawValue
        case let .column(name):
            name.rawValue
        case let .sizing(name):
            name.rawValue
        case .swapWorkspaceWithMonitor:
            "swap-workspace-with-monitor"
        case .raiseAllFloatingWindows:
            "raise-all-floating-windows"
        case .toggleFloatingFocus:
            "toggle-floating-focus"
        case .rescueOffscreenWindows:
            "rescue-offscreen-windows"
        case let .workspaceLayout(name):
            name.rawValue
        case let .fullscreen(name):
            name.rawValue
        case let .presentation(name):
            name.rawValue
        case let .windowState(name):
            name.rawValue
        case .openSettings:
            "open-settings"
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "swap-workspace-with-monitor":
            self = .swapWorkspaceWithMonitor
        case "raise-all-floating-windows":
            self = .raiseAllFloatingWindows
        case "toggle-floating-focus":
            self = .toggleFloatingFocus
        case "rescue-offscreen-windows":
            self = .rescueOffscreenWindows
        case "open-settings":
            self = .openSettings
        default:
            var name = IPCFocusCommandName(rawValue: rawValue).map(Self.focus)
            name = name ?? IPCWindowMovementCommandName(rawValue: rawValue).map(Self.windowMovement)
            name = name ?? IPCWorkspaceCommandName(rawValue: rawValue).map(Self.workspace)
            name = name ?? IPCMonitorFocusCommand(rawValue: rawValue).map(Self.monitorFocus)
            name = name ?? IPCColumnCommandName(rawValue: rawValue).map(Self.column)
            name = name ?? IPCSizingCommandName(rawValue: rawValue).map(Self.sizing)
            name = name ?? IPCWorkspaceLayoutCommandName(rawValue: rawValue).map(Self.workspaceLayout)
            name = name ?? IPCFullscreenCommand(rawValue: rawValue).map(Self.fullscreen)
            name = name ?? IPCPresentationCommand(rawValue: rawValue).map(Self.presentation)
            name = name ?? IPCWindowStateCommand(rawValue: rawValue).map(Self.windowState)
            guard let name else { return nil }
            self = name
        }
    }

    public static var allCases: [IPCCommandName] {
        var names: [IPCCommandName] = []
        names.append(contentsOf: IPCFocusCommandName.allCases.map(Self.focus))
        names.append(contentsOf: IPCWindowMovementCommandName.allCases.map(Self.windowMovement))
        names.append(contentsOf: IPCWorkspaceCommandName.allCases.map(Self.workspace))
        names.append(contentsOf: IPCMonitorFocusCommand.allCases.map(Self.monitorFocus))
        names.append(contentsOf: IPCColumnCommandName.allCases.map(Self.column))
        names.append(contentsOf: IPCSizingCommandName.allCases.map(Self.sizing))
        names.append(.swapWorkspaceWithMonitor)
        names.append(.raiseAllFloatingWindows)
        names.append(.toggleFloatingFocus)
        names.append(.rescueOffscreenWindows)
        names.append(contentsOf: IPCWorkspaceLayoutCommandName.allCases.map(Self.workspaceLayout))
        names.append(contentsOf: IPCFullscreenCommand.allCases.map(Self.fullscreen))
        names.append(contentsOf: IPCPresentationCommand.allCases.map(Self.presentation))
        names.append(contentsOf: IPCWindowStateCommand.allCases.map(Self.windowState))
        names.append(.openSettings)
        return names
    }
}
