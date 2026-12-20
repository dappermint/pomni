// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class SettingsListOwnerTests: XCTestCase {
    func testHandOrderedWorkspaceFilePreservesOtherRowsOnRenameAddAndDelete() throws {
        var renamed = WorkspaceConfiguration(name: "8", displayName: "Notes")
        let removed = WorkspaceConfiguration(name: "1")
        let retained = WorkspaceConfiguration(name: "4")
        let added = WorkspaceConfiguration(name: "2")
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var export = SettingsExport.defaults()
        export.workspaceConfigurations = [renamed, removed, retained]
        let settings = try makeStore(in: directory, source: SettingsYAMLFixture.initialSource(export))
        XCTAssertEqual(settings.workspaces.configurations, [removed, retained, renamed])
        let index = try XCTUnwrap(settings.workspaces.configurations.firstIndex { $0.id == renamed.id })
        renamed.displayName = "Research"
        settings.workspaces.configurations[index] = renamed
        XCTAssertEqual(try makeStore(in: directory).workspaces.configurations, [removed, retained, renamed])

        settings.workspaces.configurations = (settings.workspaces.configurations + [added])
            .sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(try makeStore(in: directory).workspaces.configurations, [removed, added, retained, renamed])
        settings.workspaces.configurations.removeAll { $0.id == removed.id }
        XCTAssertNil(settings.configNotice)
        XCTAssertEqual(try makeStore(in: directory).workspaces.configurations, [added, retained, renamed])
    }

    func testDeletingFirstEqualPresetKeepsOneOccurrence() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = "niri: {containerPrimarySpanPresets: [0.50, 0.5, 0.75]}"
        let settings = try makeStore(in: directory, source: Data(source.utf8))
        let expected = Array(settings.niri.containerPrimarySpanPresets.dropFirst())
        settings.niri.containerPrimarySpanPresets.removeFirst()
        XCTAssertNil(settings.configNotice)
        let saved = try Data(contentsOf: settings.settingsFileURL)
        XCTAssertEqual(try SettingsDocument(saved).export.niri.containerPrimarySpanPresets, expected)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeStore(in directory: URL, source: Data? = nil) throws -> SettingsStore {
        let storage = SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false)
        if let source { try source.write(to: storage.fileURL) }
        return SettingsStore(persistence: storage, runtimeState: RuntimeStateStore(directory: directory))
    }
}
