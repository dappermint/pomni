// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

public enum IPCResultKind: String, Codable, Equatable, Sendable {
    case pong
    case version
    case workspaceBar = "workspace-bar"
    case activeWorkspace = "active-workspace"
    case focusedMonitor = "focused-monitor"
    case apps
    case focusedWindow = "focused-window"
    case windows
    case workspaces
    case displays
}

public struct IPCPingResult: Codable, Equatable, Sendable {
    public let message: String

    public init(message: String = "pong") {
        self.message = message
    }
}

public struct IPCVersionResult: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let appVersion: String?
    public let gitHash: String?
    public let buildConfiguration: String?
    public let executableSHA256: String?

    public init(
        protocolVersion: Int = PomniIPCProtocol.version,
        appVersion: String?,
        gitHash: String? = nil,
        buildConfiguration: String? = nil,
        executableSHA256: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.appVersion = appVersion
        self.gitHash = gitHash
        self.buildConfiguration = buildConfiguration
        self.executableSHA256 = executableSHA256
    }
}

public struct IPCResult: Codable, Equatable, Sendable {
    public enum Payload: Equatable, Sendable {
        case pong(IPCPingResult)
        case version(IPCVersionResult)
        case workspaceBar(IPCWorkspaceBarQueryResult)
        case activeWorkspace(IPCActiveWorkspaceQueryResult)
        case focusedMonitor(IPCFocusedMonitorQueryResult)
        case apps(IPCAppsQueryResult)
        case focusedWindow(IPCFocusedWindowQueryResult)
        case windows(IPCWindowsQueryResult)
        case workspaces(IPCWorkspacesQueryResult)
        case displays(IPCDisplaysQueryResult)
    }

    public let kind: IPCResultKind
    public let payload: Payload

    public init(kind: IPCResultKind, payload: Payload) {
        self.kind = kind
        self.payload = payload
    }

    public init(pong: IPCPingResult) {
        self.init(kind: .pong, payload: .pong(pong))
    }

    public init(version: IPCVersionResult) {
        self.init(kind: .version, payload: .version(version))
    }

    public init(workspaceBar: IPCWorkspaceBarQueryResult) {
        self.init(kind: .workspaceBar, payload: .workspaceBar(workspaceBar))
    }

    public init(activeWorkspace: IPCActiveWorkspaceQueryResult) {
        self.init(kind: .activeWorkspace, payload: .activeWorkspace(activeWorkspace))
    }

    public init(focusedMonitor: IPCFocusedMonitorQueryResult) {
        self.init(kind: .focusedMonitor, payload: .focusedMonitor(focusedMonitor))
    }

    public init(apps: IPCAppsQueryResult) {
        self.init(kind: .apps, payload: .apps(apps))
    }

    public init(focusedWindow: IPCFocusedWindowQueryResult) {
        self.init(kind: .focusedWindow, payload: .focusedWindow(focusedWindow))
    }

    public init(windows: IPCWindowsQueryResult) {
        self.init(kind: .windows, payload: .windows(windows))
    }

    public init(workspaces: IPCWorkspacesQueryResult) {
        self.init(kind: .workspaces, payload: .workspaces(workspaces))
    }

    public init(displays: IPCDisplaysQueryResult) {
        self.init(kind: .displays, payload: .displays(displays))
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case payload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(IPCResultKind.self, forKey: .kind)
        func decoded<Value: Decodable>() throws -> Value {
            try container.decode(Value.self, forKey: .payload)
        }

        switch kind {
        case .pong: payload = try .pong(decoded())
        case .version: payload = try .version(decoded())
        case .workspaceBar: payload = try .workspaceBar(decoded())
        case .activeWorkspace: payload = try .activeWorkspace(decoded())
        case .focusedMonitor: payload = try .focusedMonitor(decoded())
        case .apps: payload = try .apps(decoded())
        case .focusedWindow: payload = try .focusedWindow(decoded())
        case .windows: payload = try .windows(decoded())
        case .workspaces: payload = try .workspaces(decoded())
        case .displays: payload = try .displays(decoded())
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)

        switch payload {
        case let .pong(payload): try container.encode(payload, forKey: .payload)
        case let .version(payload): try container.encode(payload, forKey: .payload)
        case let .workspaceBar(payload): try container.encode(payload, forKey: .payload)
        case let .activeWorkspace(payload): try container.encode(payload, forKey: .payload)
        case let .focusedMonitor(payload): try container.encode(payload, forKey: .payload)
        case let .apps(payload): try container.encode(payload, forKey: .payload)
        case let .focusedWindow(payload): try container.encode(payload, forKey: .payload)
        case let .windows(payload): try container.encode(payload, forKey: .payload)
        case let .workspaces(payload): try container.encode(payload, forKey: .payload)
        case let .displays(payload): try container.encode(payload, forKey: .payload)
        }
    }
}

public struct IPCResponse: Codable, Equatable, Sendable {
    public let version: Int
    public let id: String
    public let kind: IPCResponseKind
    public let ok: Bool
    public let status: IPCResponseStatus
    public let code: IPCErrorCode?
    public let result: IPCResult?

    public init(
        version: Int = PomniIPCProtocol.version,
        id: String,
        kind: IPCResponseKind,
        ok: Bool,
        status: IPCResponseStatus,
        code: IPCErrorCode? = nil,
        result: IPCResult? = nil
    ) {
        self.version = version
        self.id = id
        self.kind = kind
        self.ok = ok
        self.status = status
        self.code = code
        self.result = result
    }

    public static func success(
        id: String,
        kind: IPCResponseKind,
        status: IPCResponseStatus = .success,
        result: IPCResult? = nil
    ) -> IPCResponse {
        IPCResponse(id: id, kind: kind, ok: true, status: status, result: result)
    }

    public static func failure(
        id: String,
        kind: IPCResponseKind,
        status: IPCResponseStatus = .error,
        code: IPCErrorCode,
        result: IPCResult? = nil
    ) -> IPCResponse {
        IPCResponse(id: id, kind: kind, ok: false, status: status, code: code, result: result)
    }
}
