// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import Observation
@testable import Pomni
import SwiftUI
import Synchronization
import XCTest

@MainActor
final class SettingsDomainOwnerTests: XCTestCase {
    func testImportRetainsDomainIdentityAndPropertySpecificObservation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = makeSettings(directory: directory)
        let focus = settings.focus
        let niri = settings.niri
        let bar = settings.workspaceBar
        let workspaces = settings.workspaces
        let observed = Mutex(0)
        withObservationTracking {
            _ = settings.focus.moveMouseToFocusedWindow
        } onChange: {
            observed.withLock { $0 += 1 }
        }
        settings.focus.raiseOnMouseFocus.toggle()
        XCTAssertEqual(observed.withLock { $0 }, 0)
        var values = settings.toExport()
        values.focus.moveMouseToFocusedWindow.toggle()
        values.niri.visibleContainerCount = 4
        values.workspaceBar.showLabels.toggle()
        let savedBeforeImport = try Data(contentsOf: settings.settingsFileURL)

        settings.applyExport(values)

        XCTAssertTrue(settings.focus === focus)
        XCTAssertTrue(settings.niri === niri)
        XCTAssertTrue(settings.workspaceBar === bar)
        XCTAssertTrue(settings.workspaces === workspaces)
        XCTAssertEqual(observed.withLock { $0 }, 1)
        XCTAssertEqual(settings.toExport(), values)
        XCTAssertEqual(try Data(contentsOf: settings.settingsFileURL), savedBeforeImport)
        settings.focus.moveMouseToFocusedWindow.toggle()
        XCTAssertEqual(try SettingsDocument(Data(contentsOf: settings.settingsFileURL)).export, settings.toExport())
    }

    func testDomainBindingTracksImportsAndPersistsEdits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = makeSettings(directory: directory)
        let binding = Bindable(settings.focus).moveMouseToFocusedWindow
        var values = settings.toExport()
        values.focus.moveMouseToFocusedWindow = true
        settings.applyExport(values)
        XCTAssertTrue(binding.wrappedValue)

        binding.wrappedValue = false

        XCTAssertFalse(settings.focus.moveMouseToFocusedWindow)
        XCTAssertEqual(
            try SettingsDocument(Data(contentsOf: settings.settingsFileURL)).export,
            settings.toExport()
        )
    }

    func testWorkspaceOwnerKeepsIndependentObservationAndImportNormalization() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false)
        let settings = SettingsStore(persistence: persistence, runtimeState: RuntimeStateStore(directory: directory))
        let observed = Mutex(0)
        withObservationTracking {
            _ = settings.workspaces.configurations
        } onChange: {
            observed.withLock { $0 += 1 }
        }
        var values = settings.toExport()
        let inherited = WorkspaceConfiguration(name: "2")
        let explicit = WorkspaceConfiguration(name: "1")
        values.workspaceConfigurations = [inherited, explicit, inherited]

        try SettingsYAMLFixture.initialSource(values).write(to: settings.settingsFileURL, options: .atomic)
        persistence.handlePossibleSettingsFileChange()

        XCTAssertEqual(observed.withLock { $0 }, 1)
        XCTAssertEqual(settings.workspaces.configurations, [explicit, inherited])
        XCTAssertEqual(settings.workspaces.configuredNames(), ["1", "2"])
        XCTAssertEqual(settings.workspaces.layoutType(for: "2"), .niri)
        XCTAssertEqual(settings.workspaces.layoutType(for: "1"), .niri)
        XCTAssertEqual(settings.workspaces.layoutType(for: "3"), .niri)
        XCTAssertEqual(settings.workspaces.displayName(for: "3"), "3")
        let stored = try SettingsDocument(Data(contentsOf: settings.settingsFileURL)).export
        XCTAssertEqual(stored.workspaceConfigurations, values.workspaceConfigurations)
    }

    func testClickFocusWithoutScrollingImportsAndPersistsEdits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = makeSettings(directory: directory)
        let focus = settings.focus
        var imported = settings.toExport()
        imported.focus.clickFocusWithoutScrolling = true
        settings.applyExport(imported)
        XCTAssertTrue(settings.focus === focus)
        XCTAssertTrue(focus.clickFocusWithoutScrolling)
        focus.clickFocusWithoutScrolling = false
        let saved = try SettingsDocument(Data(contentsOf: settings.settingsFileURL)).export
        XCTAssertFalse(saved.focus.clickFocusWithoutScrolling)
        focus.clickFocusWithoutScrolling = true
        XCTAssertTrue(
            try SettingsDocument(Data(contentsOf: settings.settingsFileURL)).export
                .focus.clickFocusWithoutScrolling
        )
    }

    private func makeSettings(directory: URL) -> SettingsStore {
        SettingsStore(
            persistence: SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false),
            runtimeState: RuntimeStateStore(directory: directory, deferSaves: false)
        )
    }
}
