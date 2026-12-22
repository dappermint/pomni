// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import XCTest

final class OverviewSettingsYAMLTests: XCTestCase {
    func testDefaultsMatchOverviewContract() {
        let defaults = SettingsExport.defaults()

        XCTAssertEqual(defaults.overview.enabled, true)
        XCTAssertEqual(defaults.overview.zoom, 1.0)
        XCTAssertEqual(defaults.overview.invertScrollDirection, false)
        XCTAssertEqual(defaults.overview.mouseScrollSpeed, 1)
        XCTAssertNil(defaults.overview.mouseButton)
        XCTAssertEqual(defaults.overview.backdrop, color(0.05, 0.05, 0.08, 0))
        XCTAssertEqual(defaults.overview.windowBorders.normal, color(0.3, 0.3, 0.35, 0.5))
        XCTAssertEqual(defaults.overview.windowBorders.hovered, color(0.4, 0.6, 1.0, 1.0))
        XCTAssertEqual(defaults.overview.windowBorders.selected, color(0.3, 0.8, 0.4, 1.0))
    }

    func testRoundTripsCanonicalOverviewTables() throws {
        var export = SettingsExport.defaults()
        export.overview.enabled = false
        export.overview.zoom = 1.25
        export.overview.invertScrollDirection = true
        export.overview.mouseScrollSpeed = 1.75
        export.overview.mouseButton = 4
        export.overview.backdrop = color(0.1, 0.2, 0.3, 0.4)
        export.overview.windowBorders.normal = color(0.2, 0.3, 0.4, 0.5)
        export.overview.windowBorders.hovered = color(0.3, 0.4, 0.5, 0.6)
        export.overview.windowBorders.selected = color(0.4, 0.5, 0.6, 0.7)

        let data = try SettingsYAMLFixture.initialSource(export)
        let fields = try SettingsYAMLFixture.fields(in: data)
        let decoded = try SettingsYAMLFixture.decode(data)

        XCTAssertNotNil(fields["overview"])
        XCTAssertEqual(fields["overview"]?["enabled"], .boolean(false))
        XCTAssertNotNil(fields["overview"]?["backdrop"])
        XCTAssertNotNil(fields["overview"]?["windowBorders"]?["normal"])
        XCTAssertNotNil(fields["overview"]?["windowBorders"]?["hovered"])
        XCTAssertNotNil(fields["overview"]?["windowBorders"]?["selected"])
        XCTAssertEqual(decoded.overview.zoom, export.overview.zoom)
        XCTAssertEqual(decoded.overview.enabled, false)
        XCTAssertEqual(decoded.overview.invertScrollDirection, true)
        XCTAssertEqual(decoded.overview.mouseScrollSpeed, 1.75)
        XCTAssertEqual(decoded.overview.mouseButton, 4)
        XCTAssertEqual(decoded.overview.backdrop, export.overview.backdrop)
        XCTAssertEqual(decoded.overview.windowBorders.normal, export.overview.windowBorders.normal)
        XCTAssertEqual(decoded.overview.windowBorders.hovered, export.overview.windowBorders.hovered)
        XCTAssertEqual(decoded.overview.windowBorders.selected, export.overview.windowBorders.selected)
    }

    func testMissingEnabledDefaultsToOn() throws {
        var export = SettingsExport.defaults()
        export.overview.enabled = nil
        let source = String(decoding: try SettingsYAMLFixture.initialSource(export), as: UTF8.self)
        XCTAssertEqual(try SettingsYAMLFixture.decode(Data(source.utf8)).overview.enabled, true)
    }

    func testMalformedOverviewTypesRejectDecode() throws {
        for (path, value) in [
            (["overview", "zoom"], SettingsValue.string("large")),
            (["overview", "backdrop", "red"], .string("dark")),
            (["overview", "windowBorders", "selected", "alpha"], .boolean(true))
        ] {
            var tree = try SettingsValue.fields(of: .defaults())
            tree.set(value, at: path[...])
            XCTAssertThrowsError(try SettingsDocument(Data(tree.text.utf8))) { error in
                XCTAssertTrue(
                    error.localizedDescription.contains(path.joined(separator: ".")),
                    error.localizedDescription
                )
            }
        }
    }

    @MainActor
    func testApplyExportClampsZoomAndColorComponents() {
        let defaults = SettingsExport.defaults()
        var export = defaults
        export.overview.zoom = .nan
        export.overview.backdrop = color(-1, 2, .nan, .infinity)
        export.overview.windowBorders.normal = color(.infinity, -.infinity, 0.25, 0.75)
        export.overview.windowBorders.hovered = color(1.5, -0.5, .nan, 0.4)
        export.overview.windowBorders.selected = color(0.2, .nan, 2, -1)

        let settings = makeSettingsStore()
        settings.applyExport(export)

        XCTAssertEqual(settings.overview.zoom, defaults.overview.zoom)
        XCTAssertEqual(settings.overview.backdropColor, color(0, 1, defaults.overview.backdrop.blue, 0))
        XCTAssertEqual(
            settings.overview.normalBorderColor,
            color(
                defaults.overview.windowBorders.normal.red,
                defaults.overview.windowBorders.normal.green,
                0.25,
                0.75
            )
        )
        XCTAssertEqual(
            settings.overview.hoveredBorderColor,
            color(1, 0, defaults.overview.windowBorders.hovered.blue, 0.4)
        )
        XCTAssertEqual(
            settings.overview.selectedBorderColor,
            color(0.2, defaults.overview.windowBorders.selected.green, 1, 0)
        )
    }

    @MainActor
    func testApplyExportClampsFiniteZoomBoundsAndExportsNormalizedValues() {
        let settings = makeSettingsStore()
        var export = SettingsExport.defaults()

        export.overview.zoom = 0.25
        settings.applyExport(export)
        XCTAssertEqual(settings.overview.zoom, 0.5)

        export.overview.zoom = 2
        settings.applyExport(export)
        XCTAssertEqual(settings.overview.zoom, 1.5)
        XCTAssertEqual(settings.toExport().overview.zoom, 1.5)
    }

    @MainActor
    func testAutosavePersistsEveryOverviewSetting() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PomniOverviewAutosaveTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let persistence = SettingsFilePersistence(
            directory: root.appendingPathComponent("config", isDirectory: true),
            startWatching: false,
            deferSaves: false
        )
        let settings = SettingsStore(
            persistence: persistence,
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: true
        )

        settings.overview.zoom = 1.25
        settings.overview.invertScrollDirection = true
        settings.overview.mouseScrollSpeed = 0.05
        try settings.setOverviewMouseButton(2)
        settings.overview.backdropColor = color(0.1, 0.2, 0.3, 0.4)
        settings.overview.normalBorderColor = color(0.2, 0.3, 0.4, 0.5)
        settings.overview.hoveredBorderColor = color(0.3, 0.4, 0.5, 0.6)
        settings.overview.selectedBorderColor = color(0.4, 0.5, 0.6, 0.7)

        let persisted = try SettingsDocument(Data(contentsOf: persistence.fileURL)).export
        XCTAssertEqual(persisted.overview.zoom, settings.overview.zoom)
        XCTAssertEqual(persisted.overview.invertScrollDirection, true)
        XCTAssertEqual(persisted.overview.mouseScrollSpeed, 0.05)
        XCTAssertEqual(persisted.overview.mouseButton, 2)
        XCTAssertEqual(persisted.overview.backdrop, settings.overview.backdropColor)
        XCTAssertEqual(persisted.overview.windowBorders.normal, settings.overview.normalBorderColor)
        XCTAssertEqual(persisted.overview.windowBorders.hovered, settings.overview.hoveredBorderColor)
        XCTAssertEqual(persisted.overview.windowBorders.selected, settings.overview.selectedBorderColor)
    }

    @MainActor
    func testWheelSpeedLoadsWithinSupportedRange() {
        let settings = makeSettingsStore()
        for (value, expected) in [(0.0, 0.05), (0.05, 0.05), (2.0, 2.0), (3.0, 2.0), (.nan, 1.0)] {
            var export = SettingsExport.defaults()
            export.overview.mouseScrollSpeed = value
            settings.applyExport(export)
            XCTAssertEqual(settings.overview.mouseScrollSpeed, expected)
            XCTAssertEqual(settings.toExport().overview.mouseScrollSpeed, expected)
        }
    }

    private func color(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double) -> SettingsColor {
        SettingsColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    @MainActor
    private func makeSettingsStore() -> SettingsStore {
        let root = TestTemporaryDirectory.make(prefix: "PomniOverviewSettingsTests")
        return SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
    }
}
