// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import PomniCtl
import XCTest

enum CLICompletionTestSupport {
    static func complete(shell: CLIShell, words: [String]) throws -> [String] {
        try completions(shell: shell, inputs: [words])[0]
    }

    static func completions(shell: CLIShell, inputs: [[String]]) throws -> [[String]] {
        guard !inputs.isEmpty else { return [] }
        let registration = CLICompletionGenerator.script(for: shell)
        let lines = inputs.map { words in
            words.dropLast().map(Self.quote).joined(separator: " ") + " " + (words.last ?? "")
        }
        let setup: String
        let commands: [String]
        let executable: String
        switch shell {
        case .zsh:
            executable = "/bin/zsh"
            setup = ""
            commands = inputs.map { words in
                "pomnictl __complete zsh \(words.count) \(words.map(Self.quote).joined(separator: " ")) || exit $?"
            }
        case .bash:
            executable = "/bin/bash"
            setup = "complete() { builtin complete \"$@\"; completion_command=\"$2\"; }; " + registration
            commands = lines.map { line in
                "export COMP_LINE=\(Self.quote(line)) COMP_POINT=\(line.utf8.count); eval \"$completion_command\" || exit $?"
            }
        case .fish:
            executable = try fishExecutable()
            setup = registration
            commands = lines.map { "complete -C \(Self.quote($0)); or exit $status" }
        case .nu:
            return try NuCompletionTestSupport.completions(lines)
        }
        // Keep empty completions distinct while sharing one real shell and registration.
        let script = setup + "\n" + commands.joined(separator: "\nprintf '\\000'\n")
        let output = try run(executable, arguments: ["-c", script])
        let groups = output.components(separatedBy: "\0")
        guard groups.count == inputs.count else {
            throw CompletionError.unexpectedResultCount(
                shell: shell.rawValue,
                expected: inputs.count,
                actual: groups.count
            )
        }
        return groups.map { group in
            group.split(separator: "\n").map { String($0.prefix(while: { $0 != "\t" })) }
        }
    }

    private enum CompletionError: Error {
        case unexpectedResultCount(shell: String, expected: Int, actual: Int)
    }

    static func run(_ executable: String, arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        let products = Bundle(for: CLICompletionTemplateTests.self).bundleURL.deletingLastPathComponent().path
        environment["PATH"] = products + ":" + (environment["PATH"] ?? "")
        process.environment = environment
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .exit)
        XCTAssertEqual(process.terminationStatus, 0, errorText)
        XCTAssertTrue(errorText.isEmpty, errorText)
        return String(decoding: data, as: UTF8.self)
    }

    static func fishExecutable() throws -> String {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let executable = path.split(separator: ":").map { String($0) + "/fish" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        return try XCTUnwrap(executable, "Fish must be available for registration checks")
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
