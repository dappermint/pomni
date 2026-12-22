// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniIPC

actor IPCApplicationBridge {
    private let controller: WMController
    private let appVersion: String?
    private let sessionToken: String
    private let authorizationToken: String

    @MainActor
    init(
        controller: WMController,
        appVersion: String? = Bundle.main.appVersion,
        sessionToken: String,
        authorizationToken: String
    ) {
        self.controller = controller
        self.appVersion = appVersion
        self.sessionToken = sessionToken
        self.authorizationToken = authorizationToken
    }

    func mismatchResponse(for envelope: IPCRequestEnvelope) async -> IPCResponse {
        let id = envelope.id ?? ""
        let kind = envelope.kind.flatMap(IPCRequestKind.init(rawValue:))
        let responseKind = kind.map(IPCResponseKind.init(requestKind:)) ?? .error

        guard envelope.authorizationToken == authorizationToken else {
            return .failure(id: id, kind: responseKind, code: .unauthorized)
        }

        let versionResult = await versionResult()
        if kind == .version {
            return .success(id: id, kind: .version, result: versionResult)
        }

        return .failure(id: id, kind: responseKind, code: .protocolMismatch, result: versionResult)
    }

    func response(for request: IPCRequest) async -> IPCResponse {
        guard request.authorizationToken == authorizationToken else {
            return IPCResponse(failing: request, code: .unauthorized)
        }

        if request.version != PomniIPCProtocol.version {
            let versionResult = await versionResult()
            if request.kind == .version {
                return .success(id: request.id, kind: .version, result: versionResult)
            }
            return IPCResponse(failing: request, code: .protocolMismatch, result: versionResult)
        }

        return await payloadResponse(for: request)
    }

    private func payloadResponse(for request: IPCRequest) async -> IPCResponse {
        switch request.payload {
        case .none:
            if request.kind == .version {
                return .success(id: request.id, kind: .version, result: await versionResult())
            }
            return await MainActor.run {
                responseWithoutPayload(for: request)
            }
        case let .command(command):
            let result = await commandResult { $0.handle(command) }
            return Self.response(for: result, id: request.id, kind: .command)
        case let .query(query):
            return await MainActor.run { self.response(for: query, id: request.id) }
        case let .workspace(workspace):
            let result = await commandResult { $0.handle(workspace) }
            return Self.response(for: result, id: request.id, kind: .workspace)
        case let .window(window):
            let result = await commandResult { $0.handle(window) }
            return Self.response(for: result, id: request.id, kind: .window)
        }
    }

    @MainActor
    private func responseWithoutPayload(for request: IPCRequest) -> IPCResponse {
        let queryRouter = IPCQueryRouter(
            controller: controller,
            appVersion: appVersion,
            sessionToken: sessionToken
        )

        switch request.kind {
        case .ping:
            return .success(id: request.id, kind: .ping, result: IPCResult(pong: queryRouter.pingResult()))
        case .version,
             .command,
             .query,
             .workspace,
             .window:
            return IPCResponse(failing: request, code: .invalidRequest)
        }
    }

    private func versionResult() async -> IPCResult {
        let executableSHA256 = await PomniBuildInfo.executableSHA256.value
        return IPCResult(version: IPCQueryRouter.versionResult(
            appVersion: appVersion,
            executableSHA256: executableSHA256
        ))
    }

    private func commandResult(
        _ handle: @escaping @MainActor @Sendable (IPCCommandRouter) -> ExternalCommandResult
    ) async -> ExternalCommandResult {
        let controller = controller
        let sessionToken = sessionToken
        let perform: @MainActor @Sendable (WMController) -> ExternalCommandResult = { controller in
            handle(IPCCommandRouter(controller: controller, sessionToken: sessionToken))
        }
        return await withCheckedContinuation { continuation in
            let intake = IPCCommandIntake(
                perform: perform,
                completion: { continuation.resume(returning: $0) }
            )
            if !EventIntake.post(.ipcCommand(intake)) {
                Task { @MainActor in
                    continuation.resume(returning: perform(controller))
                }
            }
        }
    }

    @MainActor
    private func response(for query: IPCQueryRequest, id: String) -> IPCResponse {
        if let validationFailure = IPCQuerySelection.validate(query, sessionToken: sessionToken) {
            return .failure(id: id, kind: .query, code: validationFailure)
        }
        let queryRouter = IPCQueryRouter(controller: controller, appVersion: appVersion, sessionToken: sessionToken)
        return .success(id: id, kind: .query, result: IPCResult(query: query, queryRouter: queryRouter))
    }

    nonisolated static func response(
        for result: ExternalCommandResult,
        id: String,
        kind: IPCResponseKind
    ) -> IPCResponse {
        switch result {
        case .executed:
            return .success(id: id, kind: kind, status: .executed)
        case .ignoredDisabled:
            return .failure(id: id, kind: kind, status: .ignored, code: .disabled)
        case .ignoredOverview:
            return .failure(id: id, kind: kind, status: .ignored, code: .overviewOpen)
        case .ignoredLayoutMismatch:
            return .failure(id: id, kind: kind, status: .ignored, code: .layoutMismatch)
        case .staleWindowId:
            return .failure(id: id, kind: kind, code: .staleWindowId)
        case .workspaceAssignmentConflict:
            return .failure(id: id, kind: kind, code: .workspaceAssignmentConflict)
        case .workspaceStateConflict:
            return .failure(id: id, kind: kind, code: .workspaceStateConflict)
        case .notFound:
            return .failure(id: id, kind: kind, code: .notFound)
        case .noChange:
            return .failure(id: id, kind: kind, status: .ignored, code: .noChange)
        case .attachedWindow:
            return .failure(id: id, kind: kind, code: .attachedWindow)
        case .windowActionFailed:
            return .failure(id: id, kind: kind, code: .windowActionFailed)
        case .invalidArguments:
            return .failure(id: id, kind: kind, code: .invalidArguments)
        }
    }
}
