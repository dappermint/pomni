// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

public enum PomniIPCProtocol {
    public static let version = 25
}

public struct IPCNoPayload: Codable, Equatable, Sendable {
    public init() {}
}

public enum IPCRequestKind: String, Codable, Equatable, Sendable {
    case ping
    case version
    case command
    case query
    case workspace
    case window
}

public enum IPCResponseKind: String, Codable, Equatable, Sendable {
    case ping
    case version
    case command
    case query
    case workspace
    case window
    case error

    public init(requestKind: IPCRequestKind) {
        switch requestKind {
        case .ping:
            self = .ping
        case .version:
            self = .version
        case .command:
            self = .command
        case .query:
            self = .query
        case .workspace:
            self = .workspace
        case .window:
            self = .window
        }
    }
}

public enum IPCResponseStatus: String, Codable, Equatable, Sendable {
    case success
    case executed
    case ignored
    case error
}

public enum IPCErrorCode: String, Codable, Equatable, Sendable, Error {
    case invalidRequest = "invalid_request"
    case invalidArguments = "invalid_arguments"
    case protocolMismatch = "protocol_mismatch"
    case disabled = "ignored_disabled"
    case overviewOpen = "ignored_overview"
    case layoutMismatch = "layout_mismatch"
    case unauthorized = "unauthorized"
    case staleWindowId = "stale_window_id"
    case notFound = "not_found"
    case noChange = "no_change"
    case attachedWindow = "attached_window_follows_parent"
    case windowActionFailed = "window_action_failed"
    case workspaceAssignmentConflict = "workspace_assignment_conflict"
    case workspaceStateConflict = "workspace_state_conflict"
    case busy
    case internalError = "internal_error"
}

public enum IPCWindowMode: String, Codable, Equatable, Sendable {
    case tiling
    case floating
}

public enum IPCHiddenReason: String, Codable, Equatable, Sendable {
    case workspaceInactive = "workspace-inactive"
    case tabInactive = "tab-inactive"
    case layoutTransient = "layout-transient"
}

public enum IPCColumnViewport: String, Codable, CaseIterable, Equatable, Sendable {
    case before
    case intersecting
    case after
}

public enum IPCColumnDisplayMode: String, Codable, CaseIterable, Equatable, Sendable {
    case normal
    case tabbed
}

public enum IPCLayoutReason: String, Codable, Equatable, Sendable {
    case standard
    case nativeFullscreen = "native-fullscreen"
}

public enum IPCManualWindowOverride: String, Codable, Equatable, Sendable {
    case forceTile = "force-tile"
    case forceFloat = "force-float"
}

public enum IPCDisplayOrientation: String, Codable, Equatable, Sendable {
    case horizontal
    case vertical
}

public struct IPCWorkspaceRef: Codable, Equatable, Sendable {
    public let id: String
    public let rawName: String
    public let displayName: String
    public let number: Int?

    public init(id: String, rawName: String, displayName: String, number: Int?) {
        self.id = id
        self.rawName = rawName
        self.displayName = displayName
        self.number = number
    }
}

public struct IPCDisplayRef: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let isMain: Bool

    public init(id: String, name: String, isMain: Bool) {
        self.id = id
        self.name = name
        self.isMain = isMain
    }
}

public struct IPCAppRef: Codable, Equatable, Sendable {
    public let name: String
    public let bundleId: String?

    public init(name: String, bundleId: String?) {
        self.name = name
        self.bundleId = bundleId
    }
}

public struct IPCWorkspaceWindowCounts: Codable, Equatable, Sendable {
    public let total: Int
    public let tiled: Int
    public let floating: Int

    public init(total: Int, tiled: Int, floating: Int) {
        self.total = total
        self.tiled = tiled
        self.floating = floating
    }
}

public struct IPCSize: Codable, Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct IPCSpan: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
}

public struct IPCInsets: Codable, Equatable, Sendable {
    public let top: Double
    public let left: Double
    public let bottom: Double
    public let right: Double

    public init(top: Double, left: Double, bottom: Double, right: Double) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
}

public struct IPCRect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}
