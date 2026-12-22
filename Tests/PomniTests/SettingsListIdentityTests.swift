// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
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

    func testRetiredAppThemingDataIsPreservedWithoutReenablingExports() throws {
        let source = Data("appTheming: {custom: [{name: Old, enabled: true}]}".utf8)
        let first = try SettingsDocument(source)
        XCTAssertNil(try SettingsValue.fields(of: first.export)["appTheming"])
        var settings = first.export
        settings.animationsEnabled.toggle()
        let edited = try first.updating(from: first.export, to: settings)
        XCTAssertEqual(try SettingsDocument(edited.data).value["appTheming"], first.value["appTheming"])
    }

    func testRetiredDwindleAndFirstPairKeysAndHotkeysDecodeWithoutError() throws {
        let source = Data(#"""
        general:
          defaultLayoutType: niri
        niri:
          firstPairRatio: 0.666666667
        dwindle:
          smartSplit: true
        monitorDwindleOverrides:
          - monitorName: Main
            defaultSplitRatio: 1.0
        gestures:
          dwindleGroupDragAcrossDisplays: group
        workspaces:
          - id: AD36F001-C57E-41A5-AC1D-DF5249D007F0
            name: "1"
            layoutType: niri
            monitorAssignment:
              type: main
        hotkeys:
          - id: toggleSplit
            binding: Control+Option+Slash
          - id: toggleWorkspaceLayout
            binding: Control+Option+Comma
          - id: resizeFocusedWindow.grow
            binding: Control+Option+Equal
          - id: resizeFocusedWindow.shrink
            binding: Control+Option+Minus
        """#.utf8)
        let doc = try SettingsDocument(source)
        let exported = try SettingsValue.fields(of: doc.export)
        XCTAssertNil(exported["dwindle"])
        XCTAssertNil(exported["monitorDwindleOverrides"])
        XCTAssertNil(exported["general"]?["defaultLayoutType"])
        XCTAssertNil(exported["niri"]?["firstPairRatio"])
        XCTAssertNil(exported["gestures"]?["dwindleGroupDragAcrossDisplays"])
        XCTAssertFalse(doc.keySources.local.contains("dwindle"))
        XCTAssertFalse(doc.keySources.local.contains("monitorDwindleOverrides"))
        XCTAssertFalse(doc.keySources.local.contains("general.defaultLayoutType"))
        XCTAssertFalse(doc.keySources.local.contains("niri.firstPairRatio"))
        XCTAssertFalse(doc.keySources.local.contains("gestures.dwindleGroupDragAcrossDisplays"))
        XCTAssertThrowsError(try SettingsDocument(Data("niri: {notARealKey: 1}".utf8)))
    }
}
