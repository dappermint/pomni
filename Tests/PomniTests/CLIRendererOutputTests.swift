// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import PomniCtl
import PomniIPC
import XCTest

final class CLIRendererOutputTests: XCTestCase {
    private func windowResponse(titles: [String], workspace: IPCWorkspaceRef? = nil) -> IPCResponse {
        IPCResponse.success(
            id: "1",
            kind: .query,
            result: IPCResult(
                windows: IPCWindowsQueryResult(
                    windows: titles.enumerated().map { index, title in
                        IPCWindowQuerySnapshot(id: "w-\(index)", workspace: workspace, title: title)
                    }
                )
            )
        )
    }

    func testJSONPreservesTerminalControlsAndIsPrettyPrinted() throws {
        let response = windowResponse(titles: ["ESC\u{1B}CSI\u{9B}LS\u{2028}PS\u{2029}"])
        let output = try CLIRenderer.responseOutput(response, format: .json)
        XCTAssertEqual(output.data, try IPCWire.encodeResponseLine(response, prettyPrinted: true))
        XCTAssertEqual(try IPCWire.decodeResponse(from: output.data), response)
    }

    func testTextOutputIsConciseTabSeparatedLines() throws {
        let workspace = IPCWorkspaceRef(id: "ws", rawName: "1", displayName: "One", number: 1)
        let response = windowResponse(titles: ["Alpha", "Beta"], workspace: workspace)
        let output = try CLIRenderer.responseOutput(response, format: .text)
        let text = try XCTUnwrap(String(data: output.data, encoding: .utf8))
        XCTAssertEqual(text, "w-0\tOne\t-\tAlpha\nw-1\tOne\t-\tBeta\n")
    }

    func testFishCompletionScriptContainsCoreCommands() {
        let script = CLICompletionGenerator.script(for: .fish)
        for token in ["ping", "version", "help", "completion", "query", "command", "workspace", "window", "displays"] {
            XCTAssertTrue(script.contains(token), "missing completion token: \(token)")
        }
    }
}
