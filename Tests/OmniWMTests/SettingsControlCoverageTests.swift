// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class SettingsControlCoverageTests: XCTestCase {
    func testPersistentSlidersGoThroughTheDraftControl() throws {
        let slider = try NSRegularExpression(pattern: #"\bSlider\s*\("#)
        let native = try uiFiles().compactMap { url, text -> String? in
            let range = NSRange(text.startIndex..., in: text)
            return slider.firstMatch(in: text, range: range) == nil ? nil : url.lastPathComponent
        }
        XCTAssertEqual(
            Set(native),
            ["SettingsValueSlider.swift", "AppWindowCornerSettings.swift"],
            "The second slider writes macOS global window corner preferences."
        )
    }

    private func uiFiles() throws -> [(URL, String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: root.appendingPathComponent("Sources/OmniWM/UI"),
            includingPropertiesForKeys: nil
        ))
        return try files.compactMap { item in
            guard let url = item as? URL, url.pathExtension == "swift" else { return nil }
            return try (url, String(contentsOf: url, encoding: .utf8))
        }
    }
}
