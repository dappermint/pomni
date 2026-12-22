// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import Pomni
import XCTest

final class WorkspaceBarFeatureSwitchTests: XCTestCase {
    @MainActor
    func testGlobalOffOverridesMonitorEnabledAndRestoresPreference() {
        let settings = makeSettingsStore()
        let monitor = Monitor(
            id: .init(displayId: 76_001),
            displayId: 76_001,
            frame: CGRect(x: 0, y: 0, width: 1_440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1_440, height: 860),
            hasNotch: false,
            name: "Built-in"
        )
        settings.workspaceBar.enabled = false
        settings.workspaceBar.reserveLayoutSpace = true
        settings.workspaceBar.update(
            MonitorBarSettings(
                monitorName: monitor.name,
                monitorDisplayId: monitor.displayId,
                enabled: true,
                reserveLayoutSpace: true
            ),
            for: monitor
        )
        let controller = WMController(settings: settings)

        XCTAssertFalse(settings.workspaceBar.resolved(for: monitor).enabled)
        XCTAssertFalse(controller.workspaceBarRefreshIsEnabled)
        XCTAssertFalse(controller.isWorkspaceBarVisible(on: monitor))
        XCTAssertEqual(
            controller.insetWorkingFrame(for: monitor),
            CGRect(x: 0, y: 0, width: 1_440, height: 860)
        )

        settings.workspaceBar.enabled = true
        XCTAssertTrue(settings.workspaceBar.resolved(for: monitor).enabled)
        XCTAssertTrue(controller.workspaceBarRefreshIsEnabled)
        XCTAssertTrue(controller.isWorkspaceBarVisible(on: monitor))
        XCTAssertEqual(settings.workspaceBar.settings(for: monitor)?.enabled, true)

        settings.workspaceBar.enabled = false
        XCTAssertFalse(settings.workspaceBar.resolved(for: monitor).enabled)
        XCTAssertEqual(settings.workspaceBar.settings(for: monitor)?.enabled, true)
    }

    @MainActor
    private func makeSettingsStore() -> SettingsStore {
        let root = TestTemporaryDirectory.make(prefix: "PomniWorkspaceBarFeatureSwitchTests")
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
