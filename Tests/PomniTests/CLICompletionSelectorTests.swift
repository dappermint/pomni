// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import PomniAutomation
@testable import PomniCtl
import PomniIPC
import XCTest

final class CLICompletionSelectorTests: XCTestCase {
    func testValueTakingFlagsAndQuotedArgumentsKeepTheCommandPosition() {
        assertSuggestions([
            (["pomnictl", "--json", "command", "resize", "horizontal", ""], ["grow", "shrink"]),
            (["pomnictl", "command", "--format", "json", "resize", "horizontal", "sh"], ["shrink"]),
            (["pomnictl", "query", "windows", "--app", "Visual Studio Code", "--fields", "ti"], ["title"]),
            (["pomnictl", "rule", "add", "--title-substring", ""], []),
            (["pomnictl", "rule", "add", "--layout", "fl"], ["float"])
        ])
    }

    func testWorkspaceMovementCountsOnlyPositionalsAndExcludesUsedFlags() {
        let movement = ["pomnictl", "workspace", CLICompletionCatalog.workspaceMoveActionName, "Design Space"]
        let directions = CLICompletionCatalog.workspaceMoveDirections
        let flags = CLICompletionCatalog.workspaceMoveOptionalFlags
        assertSuggestions([
            (movement + [""], directions + flags),
            (movement + flags + ["--format", "json", ""], directions),
            (movement + ["left", ""], flags),
            (movement + ["left", "extra", ""], [])
        ])
    }

    func testFieldsAndChannelListsPreservePrefixesWithoutRepeatingSelections() {
        let query = ["pomnictl", "query", "windows", "--fields"]
        let remainingFields = IPCAutomationManifest.windowFieldCatalog.filter { $0 != "id" }.map { "id," + $0 }
        let channels = IPCSubscriptionChannel.allCases.filter { $0 != .focus }.map { "focus," + $0.rawValue }
        assertSuggestions([
            (query + ["id,ti"], ["id,title"]),
            (query + ["id,"], remainingFields),
            (["pomnictl", "subscribe", "focus,work"], ["focus,workspace-bar"]),
            (["pomnictl", "watch", "focus,"], channels)
        ])
    }

    func testGatherMarksAndNestedLiteralSlotsRemainSeparate() {
        let gather = ["pomnictl", "window", "gather"]
        assertSuggestions([
            (gather + ["ow_a", ""], [CLICompletionCatalog.windowGatherReachFlag]),
            (gather + [CLICompletionCatalog.windowGatherReachFlag, ""], CLICompletionCatalog.windowGatherReaches),
            (gather + [CLICompletionCatalog.windowGatherReachFlag, "all", "ow_a", ""], []),
            (["pomnictl", "window", "mark", "list", ""], CLICompletionCatalog.windowMarkListFlags),
            (["pomnictl", "window", "mark", "set", "saved", ""], []),
            (["pomnictl", "command", "scratchpad", "assign", ""], IPCScratchpadSlots.range.map(String.init)),
            (["pomnictl", "command", "resize", "vertical", ""], ["grow", "shrink"])
        ])
    }

    func testGlobalFlagsAndTheirValuesComeFromTheCatalog() {
        let formats = CLICompletionCatalog.flagValuesByName["--format"] ?? []
        let sortValues = CLICompletionCatalog.flagValuesByName["--sort"] ?? []
        assertSuggestions([
            (["pomnictl", "--for"], ["--format"]),
            (["pomnictl", "query", "windows", "--format", ""], formats),
            (["pomnictl", "query", "windows", "--sort", ""], sortValues),
            (["pomnictl", "--json", "query", "windows", "--j"], []),
            (["pomnictl", "completion", "n"], ["nu"])
        ])
    }

    func testWatchChildrenAndFreeArgumentsReceiveNoCandidates() {
        for words in [
            ["pomnictl", "watch", "focus", "--exec", ""],
            ["pomnictl", "watch", "focus", "--exec", "nu", "--format", ""],
            ["pomnictl", "window", "focus", ""],
            ["pomnictl", "workspace", "focus-name", ""],
            ["pomnictl", "command", "focus-column", "3", ""]
        ] {
            XCTAssertEqual(CLICompletionSelector.suggestions(words: words), [], words.joined(separator: " "))
        }
    }

    func testFishAppliesItsOwnCaseInsensitiveAndSubstringMatching() throws {
        for prefix in ["uery", "QUE", "que"] {
            XCTAssertEqual(
                try CLICompletionTestSupport.complete(shell: .fish, words: ["pomnictl", prefix]),
                ["query"], prefix
            )
        }
    }

    func testUnfilteredSelectionPreservesCommaListsAndUsedFlags() {
        XCTAssertEqual(
            CLICompletionSelector.suggestions(
                words: ["pomnictl", "query", "windows", "--fields", "id,ti"], filterPrefix: false
            ),
            ["id,title"]
        )
        XCTAssertEqual(
            CLICompletionSelector.suggestions(
                words: ["pomnictl", "subscribe", "focus,work"], filterPrefix: false
            ),
            ["focus,workspace-bar"]
        )
        let flags = CLICompletionSelector.suggestions(
            words: ["pomnictl", "--json", "query", "windows", "--j"], filterPrefix: false
        )
        XCTAssertFalse(flags.contains("--json"))
        XCTAssertTrue(flags.contains("--format"))
        XCTAssertEqual(
            CLICompletionSelector.suggestions(
                words: ["pomnictl", "watch", "focus", "--exec", "QUE"], filterPrefix: false
            ),
            []
        )
    }

    private func assertSuggestions(
        _ cases: [([String], [String])],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for (words, expected) in cases {
            XCTAssertEqual(
                CLICompletionSelector.suggestions(words: words), expected.sorted(),
                words.joined(separator: " "), file: file, line: line
            )
        }
    }
}
