// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class ConfigDiagnosticsTests: XCTestCase {
    func testRejectedEditDiagnosticUsesResolvedConfigAndExactDecodePaths() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMResolvedXDGConfig-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let settingsURL = directory.appendingPathComponent(SettingsFilePersistence.fileName, isDirectory: false)
        let source = String(decoding: try SettingsYAMLFixture.initialSource(.defaults()), as: UTF8.self)
            .replacingOccurrences(of: "followsMouse: false", with: "followsMouse: \"false\"")
        let reason: String
        do {
            _ = try SettingsDocument(Data(source.utf8))
            return XCTFail("Expected strict type rejection")
        } catch {
            reason = SettingsFileError.diagnosticDescription(for: error)
        }

        let issues = SettingsConfigDiagnostics.issues(
            directoryURL: directory,
            notice: .invalidRejected(reason: reason)
        )
        let issue = try XCTUnwrap(issues.first)

        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issue.configFileURL, settingsURL)
        let lines = source.components(separatedBy: "\n")
        let index = try XCTUnwrap(lines.firstIndex { $0.contains("followsMouse:") })
        XCTAssertEqual(reason, "settings.yaml:\(index + 1): focus.followsMouse: Expected a boolean.")
        XCTAssertTrue(issue.message.contains(settingsURL.path))
        XCTAssertTrue(issue.message.contains("focus.followsMouse"))
        XCTAssertTrue(issue.remediation.contains(settingsURL.path))
    }

    func testTypeErrorsUseYAMLTypesAtTheField() throws {
        let cases = [
            ("focus: false", "focus", "a mapping"),
            ("workspaces: false", "workspaces", "a list"),
            ("launcher: { shellExecutable: false }", "launcher.shellExecutable", "a string"),
            ("gaps: { size: false }", "gaps.size", "a number"),
            ("gestures: { fingerCount: false }", "gestures.fingerCount", "an integer")
        ]
        for (field, path, expected) in cases {
            let source = ["{", field, "}"]
            let fieldLine = try XCTUnwrap(source.firstIndex(of: field)) + 1
            XCTAssertThrowsError(try SettingsDocument(Data(source.joined(separator: "\n").utf8))) {
                XCTAssertEqual($0.localizedDescription, "settings.yaml:\(fieldLine): \(path): Expected \(expected).")
            }
        }
        XCTAssertThrowsError(try SettingsValue.boolean(false).decode(UInt32.self)) {
            XCTAssertEqual(
                SettingsFileError.diagnosticDescription(for: $0, root: "displayId"),
                "displayId: Expected an integer."
            )
        }
    }

    func testUnknownKeysReportTheirLocationInSettings() {
        for (source, key) in [
            ("{ broken: true }", "broken"),
            ("{ general: { broken: false } }", "general.broken"),
            ("{ appRules: [{bundleId: 'org.example.App', broken: true}] }", "broken")
        ] {
            XCTAssertThrowsError(try SettingsDocument(Data(source.utf8))) { error in
                XCTAssertTrue(error.localizedDescription.contains("settings.yaml:1:"), error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains(key), error.localizedDescription)
            }
        }
    }

    func testNoNoticeProducesNoIssueAndBlockedWritesPreserveTheirReason() throws {
        let directory = FileManager.default.temporaryDirectory
        XCTAssertTrue(SettingsConfigDiagnostics.issues(directoryURL: directory, notice: nil).isEmpty)
        let reason = "Read-only directory"
        let issue = try XCTUnwrap(SettingsConfigDiagnostics.issues(
            directoryURL: directory, notice: .persistenceWriteBlocked(reason: reason)
        ).first)
        XCTAssertEqual(issue.severity, .critical)
        XCTAssertTrue(issue.message.contains(reason))
        XCTAssertTrue(issue.revealsConfigFolder)
    }
}
