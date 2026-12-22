// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import XCTest

final class ContiguousSectionsSettingsExportTests: XCTestCase {
    func testAllMovedFieldsRemainRequired() throws {
        let sections = [
            "gestures": [
                "scrollEnabled", "scrollSensitivity", "scrollModifierKey",
                "fingerCount", "invertDirection", "trackpadScrollStyle",
                "workspaceSwipeEnabled", "workspaceSwipeFingerCount", "workspaceSwipeAxis"
            ],
            "statusBar": ["showWorkspaceName", "showAppNames", "useWorkspaceId"],
            "hiddenBar": ["enabled", "hiddenBundleIDs", "nativeMenuBundleIDs", "rehideIntervalSeconds"]
        ]
        for (section, keys) in sections {
            try SettingsYAMLFixture.assertRequiredFields(keys, in: section)
        }
    }

    @MainActor
    func testStatusBarIconStaysShownWhenOmittedAndRoundTripsWhenHidden() throws {
        let source = String(decoding: try SettingsYAMLFixture.initialSource(.defaults()), as: UTF8.self)
        let omitted = try removing(key: "showIcon", from: "statusBar", in: source)
        let decoded = try SettingsYAMLFixture.decode(Data(omitted.utf8))
        XCTAssertNotEqual(decoded.statusBar.showIcon, false)
        let settings = StatusBarSettings()
        settings.showIcon = false
        settings.apply(decoded.statusBar)
        XCTAssertTrue(settings.showIcon)

        var hidden = SettingsExport.defaults()
        hidden.statusBar.showIcon = false
        XCTAssertEqual(
            try SettingsYAMLFixture.decode(SettingsYAMLFixture.initialSource(hidden)).statusBar.showIcon,
            false
        )
    }

    @MainActor
    func testStatusBarLayoutDefaultsOffForExistingFilesAndRoundTrips() throws {
        let source = String(decoding: try SettingsYAMLFixture.initialSource(.defaults()), as: UTF8.self)
        let omitted = try removing(key: "showLayout", from: "statusBar", in: source)
        let decoded = try SettingsYAMLFixture.decode(Data(omitted.utf8))
        let settings = StatusBarSettings()
        settings.showLayout = true
        settings.apply(decoded.statusBar)
        XCTAssertFalse(settings.showLayout)
        XCTAssertEqual(decoded.statusBar.showLayout, false)

        for enabled in [true, false] {
            settings.showLayout = enabled
            var export = SettingsExport.defaults()
            export.statusBar = settings.export()
            XCTAssertEqual(
                try SettingsYAMLFixture.decode(SettingsYAMLFixture.initialSource(export)).statusBar.showLayout,
                enabled
            )
        }
    }

    private func removing(key: String, from section: String, in source: String) throws -> String {
        var tree = SettingsValue.record(try SettingsYAMLFixture.fields(in: Data(source.utf8)))
        let parts = section.split(separator: ".").map(String.init) + [key]
        XCTAssertNotNil(parts.reduce(Optional(tree)) { $0?[$1] })
        tree.set(nil, at: parts[...])
        return tree.text
    }
}
