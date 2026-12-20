// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniAutomation
@testable import PomniCtl
import PomniIPC
import XCTest

final class NuCompletionTests: XCTestCase {
    func testGenerationIsDeterministicAndDelegatesSelectionToTheNativeCommand() {
        let script = CLICompletionGenerator.script(for: .nu)
        XCTAssertFalse(script.contains("#{{"))
        XCTAssertTrue(script.contains("^pomnictl __complete nu ...$place.command | lines"))
        XCTAssertTrue(script.contains("@complete \"nu-complete pomnictl\""))
        XCTAssertTrue(script.contains("export extern pomnictl [...args: string]"))
        XCTAssertEqual(script, CLICompletionGenerator.script(for: .nu))
    }

    func testMissingNushellIsAnExplicitFailure() {
        XCTAssertThrowsError(try NuCompletionTestSupport.nuExecutable(path: "")) { error in
            XCTAssertTrue(error is MissingTestPrerequisite)
        }
    }

    func testNativeErrorsAreFailures() throws {
        for body in ["def broken [", "exit 7"] {
            do {
                _ = try NuCompletionTestSupport.run(body)
                XCTFail("Expected Nushell to fail: \(body)")
            } catch let missing as MissingTestPrerequisite {
                throw missing
            } catch {
                XCTAssertFalse(error is MissingTestPrerequisite)
            }
        }
    }

    func testModuleImportsOnlyTheExternalCommand() throws {
        let output = try NuCompletionTestSupport.run(
            "scope commands | where name =~ 'pomnictl' | get name | to json"
        )
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: output), ["pomnictl"])
    }

    func testImportedCommandPreservesSpecialCharacters() throws {
        let value = "A \"quote\", a \\ path,\n\t\r\u{0001} and $'literal' 🙂"
        let output = try NuCompletionTestSupport.run("pomnictl \(NuCompletionTestSupport.literal(value))")
        XCTAssertEqual(output, Data((value + "\0").utf8))
    }

    func testTopLevelAndActionFamiliesUseCatalogChoices() throws {
        let cases: [(String, [String])] = [
            ("pomnictl ", CLICompletionCatalog.topLevelCommands),
            ("pomnictl query ", CLICompletionCatalog.queryNames),
            ("pomnictl command ", CLICompletionCatalog.commandFirstWords),
            ("pomnictl rule ", CLICompletionCatalog.ruleActionNames),
            ("pomnictl capture ", CLICompletionCatalog.captureActionNames),
            ("pomnictl workspace ", CLICompletionCatalog.workspaceActionNames),
            ("pomnictl window ", CLICompletionCatalog.windowActionNames),
            ("pomnictl completion ", CLIShell.allCases.map(\.rawValue)),
            ("pomnictl que", ["query"])
        ]
        try assertCompletions(cases)
    }

    func testWindowMarkActionAndListFlagCompletions() throws {
        try assertCompletions([
            ("pomnictl window mark ", CLICompletionCatalog.windowMarkActionNames),
            ("pomnictl window mark list ", CLICompletionCatalog.windowMarkListFlags),
            ("pomnictl window mark set saved ", [])
        ])
    }

    func testWindowGatherReachFlagAndValueCompletions() throws {
        let cases: [(String, [String])] = [
            ("pomnictl window gather ", ["--from"]),
            ("pomnictl window gather ow_a ", ["--from"]),
            ("pomnictl window gather --from ", CLICompletionCatalog.windowGatherReaches),
            ("pomnictl window gather --from mo", ["monitor"]),
            ("pomnictl window gather --from all ow_a ", [])
        ]
        try assertCompletions(cases)
    }

    func testNestedCommandsAndLiteralArguments() throws {
        let cases: [(String, [String])] = [
            ("pomnictl command focus ", ["left", "right", "up", "down", "previous", "down-or-left", "up-or-right"]),
            ("pomnictl command scratchpad ", ["assign", "toggle"]),
            ("pomnictl command scratchpad assign ", IPCScratchpadSlots.range.map(String.init)),
            ("pomnictl command scratchpad toggle ", IPCScratchpadSlots.range.map(String.init)),
            ("pomnictl command move-to-monitor ", ["left", "right", "up", "down"]),
            ("pomnictl command resize ", ["horizontal", "vertical"]),
            ("pomnictl command resize horizontal ", ["grow", "shrink"]),
            ("pomnictl capture start ", ["trace", "performance"]),
            ("pomnictl command resize vertical sh", ["shrink"])
        ]
        let layout = try XCTUnwrap(IPCAutomationManifest.commandDescriptors.first {
            $0.arguments.first?.kind == .layout
        })
        try assertCompletions(cases + [(
            "pomnictl command \(layout.commandWords.joined(separator: " ")) ",
            ["default", "niri", "dwindle"]
        )])
    }

    func testQuerySpecificFlagsAndFields() throws {
        let remaining = IPCAutomationManifest.windowFieldCatalog.filter { $0 != "id" }.map { "id,\($0)" }
        try assertCompletions([
            ("pomnictl query windows ", CLICompletionCatalog.queryFlagsByName["windows"] ?? []),
            ("pomnictl query displays --fields ", IPCAutomationManifest.displayFieldCatalog),
            ("pomnictl query workspaces --fields display-n", ["display-name"]),
            ("pomnictl query windows --fields id,ti", ["id,title"]),
            ("pomnictl query windows --fields id,", remaining)
        ])
    }

    func testRulesAndSubscriptionChoices() throws {
        let channels = IPCSubscriptionChannel.allCases.filter { $0 != .focus }.map { "focus,\($0.rawValue)" }
        try assertCompletions([
            ("pomnictl rule add ", CLICompletionCatalog.ruleDefinitionFlags),
            ("pomnictl rule apply ", CLICompletionCatalog.ruleApplyFlags),
            ("pomnictl subscribe ", CLICompletionCatalog.subscribeTokens),
            ("pomnictl watch ", CLICompletionCatalog.watchTokens),
            ("pomnictl subscribe focus,work", ["focus,workspace-bar"]),
            ("pomnictl watch focus,", channels)
        ])
    }

    func testGlobalAndValueTakingFlagsPreserveArgumentPositions() throws {
        let cases: [(String, [String])] = [
            ("pomnictl --json command resize horizontal ", ["grow", "shrink"]),
            ("pomnictl command --format json resize horizontal ", ["grow", "shrink"]),
            ("pomnictl command resize horizontal --format text ", ["grow", "shrink"]),
            ("pomnictl query windows --format ", ["json", "ndjson", "table", "tsv", "text"]),
            ("pomnictl --for", ["--format"]),
            ("pomnictl query windows --app ", []),
            ("pomnictl rule add --title-substring ", []),
            ("pomnictl rule add --layout ", ["auto", "tile", "float"]),
            ("pomnictl rule add --layout fl", ["float"]),
            ("pomnictl rule apply --pid ", []),
            ("pomnictl query windows --app 'Visual Studio Code' --fields ti", ["title"])
        ]
        try assertCompletions(cases)
    }

    func testQuotedWorkspaceTargetsCountAsOneArgument() throws {
        try assertCompletions([
            (
                "pomnictl workspace move-to-monitor 'Design Space' ",
                ["left", "right", "up", "down", "--force"]
            ),
            (
                "pomnictl workspace move-to-monitor \"Design Space\" --force --format json ",
                ["left", "right", "up", "down"]
            )
        ])
    }

    func testFreeArgumentsAndWatchChildrenDoNotGetPomniCompletions() throws {
        try assertCompletions([
            "pomnictl window focus ",
            "pomnictl workspace focus-name ",
            "pomnictl command focus-column 3 ",
            "pomnictl watch focus --exec ",
            "pomnictl watch focus --exec nu --format ",
            "pomnictl watch focus --exec nu --json "
        ].map { ($0, []) })
    }

    func testImportedCommandPreservesExternalArguments() throws {
        let cases: [(String, [String])] = [
            (
                "pomnictl workspace rename 'Design Space' '' --format json",
                ["workspace", "rename", "Design Space", "", "--format", "json"]
            ),
            (
                "pomnictl watch focus --exec nu -c 'print \"a b\"' --format json",
                ["watch", "focus", "--exec", "nu", "-c", "print \"a b\"", "--format", "json"]
            ),
            (
                "pomnictl command set-window-primary-span '-10%' --json",
                ["command", "set-window-primary-span", "-10%", "--json"]
            )
        ]
        let marker = "@@@"
        let output = try NuCompletionTestSupport.run(
            cases.map(\.0).joined(separator: "; print -n \"\(marker)\"; ")
        )
        let text = String(decoding: output, as: UTF8.self)
        let invocations = text.components(separatedBy: marker)
        guard invocations.count == cases.count else {
            return XCTFail("expected \(cases.count) invocations, got \(invocations.count): \(text)")
        }
        for (invocation, (body, expected)) in zip(invocations, cases) {
            let arguments = invocation
                .split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
            XCTAssertEqual(arguments, expected, body)
        }
    }

    func testCompletionGenerationDoesNotOpenIPC() async {
        let environment = CLIRuntimeEnvironment(
            openConnection: {
                XCTFail("Completion generation must not open IPC")
                throw POSIXError(.ENOTCONN)
            },
            sleep: { _ in
                XCTFail("Completion generation must not wait for a connection")
            }
        )
        let result = await CLIRuntime.run(arguments: ["pomnictl", "completion", "nu"], environment: environment)
        XCTAssertEqual(result, CLIExitCode.success.rawValue)
    }

    private func assertCompletions(
        _ cases: [(String, [String])],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let results = try NuCompletionTestSupport.completions(cases.map(\.0))
        for (completions, (input, expected)) in zip(results, cases) {
            XCTAssertEqual(Set(completions), Set(expected), input, file: file, line: line)
        }
    }
}
