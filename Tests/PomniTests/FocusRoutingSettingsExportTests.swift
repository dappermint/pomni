// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import XCTest

final class FocusRoutingSettingsExportTests: XCTestCase {
    func testDefaultSectionsKeepCanonicalTableShapeAndValues() throws {
        let defaults = SettingsExport.defaults()
        let data = try SettingsYAMLFixture.initialSource(defaults)
        let tree = try SettingsYAMLFixture.fields(in: data)

        XCTAssertEqual(tree["focus"], .record([
            "clickFocusWithoutScrolling": .boolean(false),
            "raiseOnMouseFocus": .boolean(false),
            "lockModifier": .string("off"),
            "moveMouseToFocusedWindow": .boolean(false),
            "followsWindowToMonitor": .boolean(false),
            "crossesMonitorAtEdge": .boolean(false),
            "moveCrossesMonitorAtEdge": .boolean(false)
        ]))
        XCTAssertEqual(tree["mouseWarp"], .record([
            "margin": .integer(1),
            "enabled": .boolean(true),
            "constrainToArrangement": .boolean(false),
            "crossingAlignment": .string("proportional")
        ]))
        XCTAssertEqual(tree["routing"], .record([
            "mode": .string("macOS"),
            "arrangements": .list([])
        ]))
        XCTAssertEqual(try SettingsYAMLFixture.decode(data), defaults)
    }

    func testCrossingAlignmentRoundTripsAndDefaultsToProportionalForExistingConfigurations() throws {
        for alignment in MouseWarpAlignment.allCases {
            var export = SettingsExport.defaults()
            export.mouseWarp.crossingAlignment = alignment
            let data = try SettingsYAMLFixture.initialSource(export)
            XCTAssertEqual(try SettingsYAMLFixture.decode(data), export, alignment.rawValue)
        }

        var export = SettingsExport.defaults()
        export.mouseWarp.crossingAlignment = .center
        let source = String(decoding: try SettingsYAMLFixture.initialSource(export), as: UTF8.self)
        let missing = try removing(key: "crossingAlignment", from: "mouseWarp", in: source)
        let result = try SettingsDocument(Data(missing.utf8))
        XCTAssertEqual(result.export.mouseWarp.crossingAlignment, SettingsExport.defaults().mouseWarp.crossingAlignment)

        var values = try SettingsValue.fields(of: .defaults())
        values.set(nil, at: ["mouseWarp", "crossingAlignment"][...])
        let decoded = try SettingsFileModel(from: SettingsDecoder(value: values))
        XCTAssertEqual(decoded.mouseWarp.crossingAlignment, SettingsExport.defaults().mouseWarp.crossingAlignment)
    }

    func testClickFocusWithoutScrollingRoundTripsAndDefaultsForExistingConfigurations() throws {
        var export = SettingsExport.defaults()
        export.focus.clickFocusWithoutScrolling = true
        let data = try SettingsYAMLFixture.initialSource(export)
        XCTAssertEqual(try SettingsYAMLFixture.decode(data), export)
        let source = String(decoding: data, as: UTF8.self)
        let missing = try removing(key: "clickFocusWithoutScrolling", from: "focus", in: source)
        let result = try SettingsDocument(Data(missing.utf8))
        XCTAssertFalse(result.export.focus.clickFocusWithoutScrolling)

        let malformed = source.replacingOccurrences(
            of: "clickFocusWithoutScrolling: true", with: "clickFocusWithoutScrolling: \"true\""
        )
        XCTAssertThrowsError(try SettingsYAMLFixture.decode(Data(malformed.utf8)))
    }

    func testExistingSectionFieldsRemainRequired() throws {
        let sections = [
            "focus": [
                "raiseOnMouseFocus", "lockModifier", "moveMouseToFocusedWindow",
                "followsWindowToMonitor", "crossesMonitorAtEdge", "moveCrossesMonitorAtEdge"
            ],
            "mouseWarp": ["margin", "enabled", "constrainToArrangement"],
            "routing": ["mode", "arrangements"]
        ]
        for (section, keys) in sections {
            try SettingsYAMLFixture.assertRequiredFields(keys, in: section)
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
