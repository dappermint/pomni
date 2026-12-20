// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import SwiftUI
import XCTest

@MainActor
final class SettingsControlCoverageTests: XCTestCase {
    func testZoomSliderUpdatesTheLiveSettingAndPersistsTheLastEdit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = SettingsFilePersistence(directory: directory, startWatching: false)
        let settings = SettingsStore(persistence: persistence, runtimeState: RuntimeStateStore(directory: directory))
        let original = try Data(contentsOf: persistence.fileURL)
        let slider = SettingsValueSlider(
            label: "Zoom", value: Bindable(settings.overview).zoom, range: 0.5 ... 1.5, step: 0.05,
            valueText: "100%", width: 56
        )
        XCTAssertEqual(slider.value, try SettingsDocument(original).export.overview.zoom)
        XCTAssertEqual(try Data(contentsOf: persistence.fileURL), original)

        slider.value = 0.75
        XCTAssertEqual(settings.overview.zoom, 0.75)
        slider.value = 1.25
        XCTAssertEqual(settings.overview.zoom, 1.25)

        XCTAssertTrue(persistence.flushNow())
        let saved = try SettingsDocument(Data(contentsOf: persistence.fileURL)).export
        XCTAssertEqual(saved.overview.zoom, 1.25)
        XCTAssertEqual(saved, settings.toExport())
    }
}
