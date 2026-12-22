// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniAutomation
@testable import PomniCtl
import PomniIPC
import XCTest

final class CLIInvocationParsingTests: XCTestCase {
    func testRemoteFamiliesKeepRequestKindOutputFormatAndInvocationFlags() throws {
        let cases: [(arguments: [String], kind: IPCRequestKind)] = [
            (["ping"], .ping),
            (["version"], .version),
            (["--version"], .version),
            (["-V"], .version),
            (["command", "focus", "left"], .command),
            (["query", "windows"], .query),
            (["workspace", "focus-name", "1"], .workspace),
            (["window", "focus", "window-id"], .window)
        ]
        for testCase in cases {
            for formatArguments in [[], ["--format", "json"]] {
                let parsed = try CLIParser.parse(arguments: ["pomnictl"] + formatArguments + testCase.arguments)

                XCTAssertEqual(parsed.request.kind, testCase.kind)
                XCTAssertEqual(parsed.request.version, PomniIPCProtocol.version)
                XCTAssertNotNil(UUID(uuidString: parsed.request.id))
                XCTAssertEqual(parsed.outputFormat, !formatArguments.isEmpty || testCase.kind == .query ? .json : .text)
            }
        }
    }

    func testLocalInvocationsKeepTextOutputWithExplicitJSONFlag() throws {
        for help in ["help", "--help", "-h"] {
            let parsed = try CLIParser.parse(arguments: ["pomnictl", "--format", "json", help])
            XCTAssertEqual(parsed.invocation, .local(.help))
            XCTAssertEqual(parsed.outputFormat, .text)
        }
        for shell in CLIShell.allCases {
            let parsed = try CLIParser.parse(arguments: ["pomnictl", "completion", shell.rawValue, "--json"])
            XCTAssertEqual(parsed.invocation, .local(.completion(shell)))
            XCTAssertEqual(parsed.outputFormat, .text)
        }
    }

    func testPayloadFreeAndUnknownCommandsKeepUsageFailures() {
        for arguments in [
            ["ping", "extra"],
            ["version", "extra"],
            ["--version", "extra"],
            ["-V", "extra"],
            ["unknown"],
            []
        ] {
            XCTAssertThrowsError(try CLIParser.parse(arguments: ["pomnictl"] + arguments)) { error in
                XCTAssertEqual(error as? CLIParseError, .usage(CLIParser.usageText))
            }
        }
    }

    func testPositiveIndexAndWorkspaceArgumentsKeepIdenticalBounds() throws {
        let commands = ["switch-workspace", "focus-column", "focus-window-in-column"]
        for command in commands {
            for value in ["1", "+1", String(Int.max)] {
                XCTAssertNoThrow(try CLIParser.parse(arguments: ["pomnictl", "command", command, value]))
            }
            for value in ["0", "-1", "1.0", " 1", "1 ", String(Int.max) + "0"] {
                XCTAssertThrowsError(try CLIParser.parse(arguments: [
                    "pomnictl",
                    "command",
                    command,
                    value
                ])) { error in
                    XCTAssertEqual(error as? CLIParseError, .usage(CLIParser.usageText))
                }
            }
        }
    }
}
