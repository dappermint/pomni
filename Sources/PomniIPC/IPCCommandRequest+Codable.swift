// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import PomniAutomation

extension IPCCommandRequest: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: IPCCommandCodingKeys.self)
        let name = try container.decode(IPCCommandName.self, forKey: .name)
        let args = try container.commandArguments(for: name)
        try self.init(name: name, argumentValues: args)
    }

    public func encode(to encoder: Encoder) throws {
        var writer = try IPCCommandArgumentWriter(encoder: encoder, name: name.rawValue)
        switch command {
        case let .focus(command):
            try command.encodeArguments(to: &writer)
        case let .windowMovement(command):
            try command.encodeArguments(to: &writer)
        case let .workspace(command):
            try command.encodeArguments(to: &writer)
        case let .column(command):
            try command.encodeArguments(to: &writer)
        case let .sizing(command):
            try command.encodeArguments(to: &writer)
        case let .swapWorkspaceWithMonitor(direction):
            try writer.encode(direction: direction)
        case let .workspaceLayout(command):
            try command.encodeArguments(to: &writer)
        case .monitorFocus,
             .raiseAllFloatingWindows,
             .toggleFloatingFocus,
             .rescueOffscreenWindows,
             .fullscreen,
             .presentation,
             .windowState,
             .openSettings:
            break
        }
    }
}
