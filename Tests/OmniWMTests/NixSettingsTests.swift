// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NixSettingsTests: XCTestCase {
    func testLocalEditsSurviveDefaultChangesAndStaySparse() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false)
        let nix = Data(#"{"general":{"ipcEnabled":true},"workspaceBar":{"layout":{"leading":["workspaces"]}}}"#.utf8)
        try nix.write(to: store.defaultsURL)
        var values = try XCTUnwrap(store.loadOutcome().export)
        XCTAssertTrue(values.ipcEnabled)
        XCTAssertEqual(values.workspaceBar.layout?.leading, [.workspaces])
        values.animationsEnabled = false
        try store.saveImmediately(values)
        XCTAssertEqual(try Data(contentsOf: store.defaultsURL), nix)
        let local = try SettingsDocument(Data(contentsOf: store.fileURL))
        XCTAssertNil(local.value["general"]?["ipcEnabled"])
        XCTAssertNil(local.value["workspaceBar"])
        XCTAssertEqual(local.value["general"]?["animationsEnabled"], .boolean(false))
        try Data("general: {ipcEnabled: false, animationsEnabled: true}".utf8)
            .write(to: store.defaultsURL, options: .atomic)
        var received: SettingsExport?
        store.setExternalChangeHandler { received = $0.export }
        store.handlePossibleSettingsFileChange()
        let updated = try XCTUnwrap(received)
        XCTAssertFalse(updated.ipcEnabled)
        XCTAssertFalse(updated.animationsEnabled)
        XCTAssertNil(updated.workspaceBar.layout)
        try SettingsCheck.run(paths: [store.fileURL.path])
    }

    func testClearingAnInheritedOptionalSurvivesReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false)
        try Data("niri: {firstPairRatio: 0.6}".utf8).write(to: store.defaultsURL)
        var values = try XCTUnwrap(store.loadOutcome().export)
        XCTAssertEqual(values.niri.firstPairRatio, 0.6)
        values.niri.firstPairRatio = nil
        try store.saveImmediately(values)
        let reloaded = try XCTUnwrap(store.loadOutcome().export)
        XCTAssertNil(reloaded.niri.firstPairRatio)
        XCTAssertThrowsError(try SettingsDocument(Data("general: {typo: null}".utf8)))
    }

    func testRepairedDefaultsCreateMissingLocalFileOnFirstLaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsFilePersistence(directory: directory, startWatching: false)
        try Data("general: {typo: true}".utf8).write(to: store.defaultsURL)
        XCTAssertNotNil(store.loadOutcome().notice)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
        var received: SettingsExport?
        store.setExternalChangeHandler { received = $0.export }
        try Data("general: {animationsEnabled: false}".utf8).write(to: store.defaultsURL, options: .atomic)
        store.handlePossibleSettingsFileChange()
        XCTAssertFalse(try XCTUnwrap(received).animationsEnabled)
        XCTAssertFalse(store.settingsWritesBlocked)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    func testInvalidDefaultsBlockEditsUntilRepaired() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false)
        try Data("general: {typo: true}".utf8).write(to: store.defaultsURL)
        let data = Data("general: {animationsEnabled: false}".utf8)
        try data.write(to: store.fileURL)
        XCTAssertNotNil(store.loadOutcome().notice)
        XCTAssertThrowsError(try store.saveImmediately(.defaults()))
        XCTAssertEqual(try Data(contentsOf: store.fileURL), data)
        try Data("{}".utf8).write(to: store.defaultsURL, options: .atomic)
        store.handlePossibleSettingsFileChange()
        XCTAssertFalse(store.settingsWritesBlocked)
    }
}
