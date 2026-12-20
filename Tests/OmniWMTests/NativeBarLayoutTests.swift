// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NativeBarLayoutTests: XCTestCase {
    func testOrderedRegionsDriveTheNativeBarAndSurviveEdits() throws {
        let document = try SettingsDocument(Data("""
        workspaceBar:
          layout:
            leading: [apple-menu, app-menu, workspaces, stats]
            center: [scratchpads]
            trailing: [launcher]
            launcherBundleID: com.example.Launcher
            palette: {accent: "#B3A6BC"}
        """.utf8))
        let settings = WorkspaceBarSettings()
        settings.applyIdentity(document.export.workspaceBar)
        let layout = try XCTUnwrap(settings.export().layout)
        XCTAssertEqual(layout.leading, [.appleMenu, .appMenu, .workspaces, .stats])
        XCTAssertEqual(layout.center, [.scratchpads])
        XCTAssertEqual(layout.trailing, [.launcher])
        XCTAssertEqual(layout.palette?["accent"], "#B3A6BC")
        XCTAssertEqual(layout.launcherBundleID, "com.example.Launcher")
        var edited = document.export
        edited.workspaceBar.showLabels.toggle()
        let saved = try document.updating(from: document.export, to: edited).data
        XCTAssertEqual(try SettingsDocument(saved).export.workspaceBar.layout, layout)
    }

    func testRejectsUnknownDuplicateAndEmptyItems() {
        for invalid in ["leading: [missing]", "center: [stats], trailing: [stats]", "leading: []"] {
            XCTAssertThrowsError(try SettingsDocument(Data("workspaceBar: {layout: {\(invalid)}}".utf8)))
        }
    }
}
