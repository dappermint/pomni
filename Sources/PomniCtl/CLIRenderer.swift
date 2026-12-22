// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniIPC

enum CLIOutputDestination: Equatable {
    case standardOutput
    case standardError

    var handle: FileHandle {
        switch self {
        case .standardOutput: FileHandle.standardOutput
        case .standardError: FileHandle.standardError
        }
    }
}

struct CLIRenderedOutput: Equatable {
    let data: Data
    let destination: CLIOutputDestination
}

enum CLILocalErrorCode: String, Codable, Equatable, Sendable {
    case invalidArguments = "invalid_arguments"
    case transportFailure = "transport_failure"
    case internalError = "internal_error"
}

struct CLILocalFailureEnvelope: Codable, Equatable, Sendable {
    let ok: Bool
    let source: String
    let status: IPCResponseStatus
    let code: CLILocalErrorCode
    let message: String
    let exitCode: Int32

    init(code: CLILocalErrorCode, message: String, exitCode: CLIExitCode) {
        ok = false
        source = "cli"
        status = .error
        self.code = code
        self.message = message
        self.exitCode = exitCode.rawValue
    }
}

enum CLIRenderer {
    static func exitCode(for response: IPCResponse) -> CLIExitCode {
        guard !response.ok else { return .success }
        return response.code == .internalError ? .internalError : .rejected
    }

    static func responseOutput(_ response: IPCResponse, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        if format.prefersJSON {
            return CLIRenderedOutput(
                data: try IPCWire.encodeResponseLine(response, prettyPrinted: true),
                destination: .standardOutput
            )
        }
        return CLIRenderedOutput(
            data: Data((formattedResponseText(response) + "\n").utf8),
            destination: .standardOutput
        )
    }

    static func parseErrorOutput(_ error: CLIParseError, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        switch error {
        case let .usage(text):
            try localFailureOutput(code: .invalidArguments, message: text, exitCode: .invalidArguments, format: format)
        }
    }

    static func transportErrorOutput(_ error: Error, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        try localFailureOutput(
            code: .transportFailure,
            message: "pomnictl: \(error)",
            exitCode: .transportFailure,
            format: format
        )
    }

    static func internalErrorOutput(_ error: Error, format: CLIOutputFormat) throws -> CLIRenderedOutput {
        try localFailureOutput(
            code: .internalError,
            message: "pomnictl: \(error)",
            exitCode: .internalError,
            format: format
        )
    }

    static func write(_ output: CLIRenderedOutput) {
        output.destination.handle.write(output.data)
    }

    private static func localFailureOutput(
        code: CLILocalErrorCode,
        message: String,
        exitCode: CLIExitCode,
        format: CLIOutputFormat
    ) throws -> CLIRenderedOutput {
        if format.prefersJSON {
            let envelope = CLILocalFailureEnvelope(code: code, message: message, exitCode: exitCode)
            var data = try IPCWire.makeEncoder(prettyPrinted: true).encode(envelope)
            data.append(0x0A)
            return CLIRenderedOutput(data: data, destination: .standardOutput)
        }
        let text = message.hasSuffix("\n") ? message : message + "\n"
        return CLIRenderedOutput(data: Data(text.utf8), destination: .standardError)
    }

    private static func formattedResponseText(_ response: IPCResponse) -> String {
        guard response.ok, let result = response.result else {
            return humanReadableStatus(for: response)
        }
        return formattedPayload(result.payload)
    }

    private static func formattedPayload(_ payload: IPCResult.Payload) -> String {
        switch payload {
        case let .pong(pong):
            return pong.message
        case let .version(version):
            return humanReadableVersion(version)
        case let .workspaceBar(payload):
            return "workspace-bar monitors: \(payload.monitors.count)"
        case let .activeWorkspace(payload):
            return "display: \(payload.display?.name ?? "-") workspace: \(payload.workspace?.displayName ?? "-")"
        case let .focusedMonitor(payload):
            return "display: \(payload.display?.name ?? "-") active-workspace: \(payload.activeWorkspace?.displayName ?? "-")"
        case let .apps(payload):
            if payload.apps.isEmpty { return "none" }
            return payload.apps.map { "\($0.appName)\t\($0.bundleId)" }.joined(separator: "\n")
        case let .focusedWindow(payload):
            guard let window = payload.window else { return "none" }
            return "\(window.id)\t\(window.app?.name ?? "-")\t\(window.title ?? "-")"
        case let .windows(payload):
            if payload.windows.isEmpty { return "none" }
            return payload.windows.map { window in
                let parts = [
                    window.id ?? "-",
                    window.workspace?.displayName ?? "-",
                    window.app?.name ?? "-",
                    window.title ?? "-"
                ]
                return parts.joined(separator: "\t")
            }.joined(separator: "\n")
        case let .workspaces(payload):
            if payload.workspaces.isEmpty { return "none" }
            return payload.workspaces.map { ws in
                let parts = [
                    ws.displayName ?? ws.rawName ?? ws.id ?? "-",
                    ws.display?.name ?? "-",
                    ws.layout?.rawValue ?? "-",
                    ws.counts.map { String($0.total) } ?? "-"
                ]
                return parts.joined(separator: "\t")
            }.joined(separator: "\n")
        case let .displays(payload):
            if payload.displays.isEmpty { return "none" }
            return payload.displays.map { display in
                let parts = [
                    display.name ?? display.id ?? "-",
                    display.id ?? "-",
                    display.activeWorkspace?.displayName ?? "-"
                ]
                return parts.joined(separator: "\t")
            }.joined(separator: "\n")
        }
    }

    private static func humanReadableStatus(for response: IPCResponse) -> String {
        if response.ok {
            return response.status.rawValue
        }
        if response.code == .protocolMismatch,
           let result = response.result,
           case let .version(version) = result.payload
        {
            return "error: protocol_mismatch (server protocol \(version.protocolVersion), app \(version.appVersion ?? "unknown"))"
        }
        if let code = response.code {
            return "\(response.status.rawValue): \(code.rawValue)"
        }
        return response.status.rawValue
    }

    private static func humanReadableVersion(_ version: IPCVersionResult) -> String {
        let detail = [
            "protocol \(version.protocolVersion)",
            version.gitHash.map { "build \($0)" },
            version.buildConfiguration,
            version.executableSHA256.map { "sha256 \($0.prefix(12))" }
        ].compactMap(\.self).joined(separator: ", ")
        if let appVersion = version.appVersion {
            return "\(appVersion) (\(detail))"
        }
        return detail
    }
}
