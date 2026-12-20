// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class SettingsListIdentityTests: XCTestCase {
    func testImplicitRuleIDsSurviveReloadAndReordering() throws {
        let explicit = UUID()
        let first = #"{ bundleId: "org.example.Editor", layout: "float" }"#
        let other = #"{ bundleId: "org.example.Browser", layout: "tile" }"#
        let named = #"{ id: "\#(explicit)", bundleId: "org.example.Music", layout: "float" }"#
        func load(_ rows: [String]) throws -> [UUID] {
            let source = "appRules: [" + rows.joined(separator: ", ") + "]"
            return try SettingsDocument(Data(source.utf8)).export.appRules.map(\.id)
        }
        let rows = [first, first, other, named]
        let ids = try load(rows)
        XCTAssertEqual(Set(ids).count, rows.count)
        XCTAssertEqual(ids.last, explicit)
        XCTAssertEqual(try load(rows), ids)
        XCTAssertEqual(try load([other, named, first, first]), [ids[2], explicit, ids[0], ids[1]])
    }

    func testEntriesWithoutIDsCanBeLocatedByTheirNativeIDsAfterAnotherLoad() throws {
        let source = #"""
        launcher: {entries: [{name: Editor}]}
        appTheming: {custom: [{name: Palette}]}
        """#
        let bytes = Data(source.utf8)
        let first = try SettingsDocument(bytes)
        let second = try SettingsDocument(bytes)
        let launcherID = try XCTUnwrap(first.export.launcher.entries.first?.id)
        let themeID = try XCTUnwrap(first.export.appTheming.custom.first?.id)
        XCTAssertEqual(second.export.launcher.entries.first?.id, launcherID)
        XCTAssertEqual(second.export.appTheming.custom.first?.id, themeID)
    }
}
