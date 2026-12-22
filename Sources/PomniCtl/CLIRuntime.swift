// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniIPC

struct CLIRuntimeEnvironment: Sendable {
    let openConnection: @Sendable () throws -> IPCClientConnection

    static let live = CLIRuntimeEnvironment(
        openConnection: { try IPCClient().openConnection() }
    )
}

enum CLIRuntime {
    static func run(arguments: [String], environment: CLIRuntimeEnvironment = .live) async -> Int32 {
        let outputFormat = CLIParser.outputFormat(arguments: arguments)

        do {
            let parsed = try CLIParser.parse(arguments: arguments)

            switch parsed.invocation {
            case let .local(action):
                CLIRenderer.write(localActionOutput(action))
                return CLIExitCode.success.rawValue
            case let .remote(request):
                let connection = try environment.openConnection()
                defer {
                    Task {
                        await connection.close()
                    }
                }

                try await connection.send(request)
                let response = try await connection.readResponse()
                CLIRenderer.write(try CLIRenderer.responseOutput(response, format: parsed.outputFormat))
                return CLIRenderer.exitCode(for: response).rawValue
            }
        } catch let error as CLIParseError {
            return CLIRuntimeOutput.reportParseError(error, format: outputFormat)
        } catch {
            return CLIRuntimeOutput.report(error, format: outputFormat)
        }
    }

    private static func localActionOutput(_ action: CLILocalAction) -> CLIRenderedOutput {
        let text: String

        switch action {
        case .help:
            text = CLIParser.usageText
        case let .completion(shell):
            text = CLICompletionGenerator.script(for: shell)
        }

        let terminated = text.hasSuffix("\n") ? text : text + "\n"
        return CLIRenderedOutput(data: Data(terminated.utf8), destination: .standardOutput)
    }
}
