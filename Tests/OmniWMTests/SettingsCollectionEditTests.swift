// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class SettingsCollectionEditTests: XCTestCase {
    func testDuplicateKeysCannotHideBehindAnEmptyValue() {
        for first in ["", "null", "6"] {
            let source = "gaps:\n  size: \(first)\n  size: 7\n"
            XCTAssertThrowsError(try SettingsDocument(Data(source.utf8)), source)
        }
    }

    func testStringScalarsSurviveSavingAndReloading() throws {
        let names = ["true", "null", "off", "1", "1.0", "2026-12-20", "yes", "a: b", "#abc", "תל אביב"]
        let tree = SettingsValue.record([
            "workspaceBar": .record(["excludedBundleIDs": .list(names.map(SettingsValue.string))])
        ])
        let original = try SettingsDocument(tree)
        let reloaded = try SettingsDocument(original.data)
        XCTAssertEqual(reloaded.value, tree)
        XCTAssertEqual(reloaded.export.workspaceBar.excludedBundleIDs, names)
    }

    func testReorderingAndEditingRulesPreservesIDsAndSiblingSettings() throws {
        let source = """
        general: {ipcEnabled: true}
        appRules:
          - {bundleId: org.example.First, layout: tile}
          - {bundleId: org.example.Second, layout: float}
        """
        let document = try SettingsDocument(Data(source.utf8))
        var desired = document.export
        desired.appRules.reverse()
        desired.appRules[0].layout = .tile
        let changed = try document.updating(from: document.export, to: desired)
        let result = try SettingsDocument(changed.data)
        XCTAssertEqual(result.export, desired)
        XCTAssertEqual(result.value["general"], .record(["ipcEnabled": .boolean(true)]))
        XCTAssertNil(result.value["focus"])
    }

    func testMapEditsReplaceOnlyTheChangedEntryAndRemoveDeletedKeys() throws {
        let source = """
        workspaceBar:
          iconOverrides: {"one.app": One, "two.app": Two, "three.app": Three}
        """
        let document = try SettingsDocument(Data(source.utf8))
        var desired = document.export
        desired.workspaceBar.iconOverrides["two.app"] = "Updated"
        desired.workspaceBar.iconOverrides["one.app"] = nil
        let changed = try document.updating(from: document.export, to: desired)
        let result = try SettingsDocument(changed.data)
        XCTAssertEqual(result.export, desired)
        XCTAssertEqual(result.value["workspaceBar"], .record([
            "iconOverrides": .record(["two.app": .string("Updated"), "three.app": .string("Three")])
        ]))
    }

    func testUpdatingOneFieldOfANixGeneratedDocumentDoesNotMaterialiseDefaults() throws {
        let source = #"{"general":{"ipcEnabled":true},"gaps":{"size":11}}"#
        let document = try SettingsDocument(Data(source.utf8))
        var desired = document.export
        desired.gaps.size = 13
        let changed = try document.updating(from: document.export, to: desired)
        let result = try SettingsDocument(changed.data)
        XCTAssertEqual(result.export, desired)
        XCTAssertEqual(result.value, .record([
            "general": .record(["ipcEnabled": .boolean(true)]),
            "gaps": .record(["size": .integer(13)])
        ]))
    }
}
