// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import PomniIPC
import XCTest

final class SystemStatsCommandTests: XCTestCase {
    func testToggleSystemStatsManifestResolves() throws {
        let descriptors = IPCAutomationManifest.commandDescriptors(matching: ["toggle-system-stats"])
        let descriptor = try XCTUnwrap(descriptors.first { $0.name == .presentation(.systemStats) })

        XCTAssertEqual(descriptor.commandWords, ["toggle-system-stats"])
        XCTAssertEqual(
            try IPCCommandRequest(name: descriptor.name, argumentValues: []),
            .init(.presentation(.systemStats))
        )
    }

    @MainActor
    func testSystemStatsCommandRequiresAnAnchorAndTogglesAKeyboardAccessiblePanel() throws {
        let settings = makeSettingsStore()
        settings.workspaceBar.enabled = false
        let controller = WMController(settings: settings)
        addTeardownBlock { @MainActor in
            controller.systemStatsPopupController.dismiss()
            controller.hasStartedServices = false
            controller.workspaceBarManager.cleanup()
            controller.layoutRefreshController.resetState()
            controller.mouseEventHandler.cleanup()
            controller.surfaceReconciler.cleanup()
            controller.axManager.cleanup()
        }
        let router = IPCCommandRouter(controller: controller, sessionToken: "test")

        let request = IPCCommandRequest(.presentation(.systemStats))
        let popup = controller.systemStatsPopupController
        XCTAssertEqual(router.handle(request), .ignoredDisabled)
        XCTAssertFalse(popup.isVisible)
        settings.workspaceBar.enabled = true
        settings.workspaceBar.systemStatsButton = true
        XCTAssertEqual(router.handle(request), .noChange)
        XCTAssertFalse(popup.isVisible)

        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let monitor = Monitor(
            id: .init(displayId: 92021),
            displayId: 92021,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "Test"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let manager = controller.workspaceBarManager
        manager.setup(controller: controller, settings: settings)
        let snapshot = WorkspaceBarSnapshot(
            projection: WorkspaceBarProjection(items: [], scratchpads: []),
            showLabels: true, showSystemStatsButton: true, backgroundOpacity: 0.6,
            barHeight: 24, accentColor: nil, textColor: nil
        )
        manager.apply([DesiredBarSurface(monitor: monitor, visible: true, snapshot: snapshot)])
        let bar = try XCTUnwrap(manager.barsByMonitor[monitor.id])
        bar.primary.panel.orderFrontRegardless()
        bar.statsAnchorView = bar.primary.panel.contentView
        XCTAssertEqual(router.handle(request), .executed)
        XCTAssertTrue(popup.isVisible)
        XCTAssertEqual(popup.anchoredMonitorId, monitor.id)
        let panel = try XCTUnwrap(popup.panel)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)

        bar.statsAnchorView = nil
        XCTAssertEqual(router.handle(request), .executed)
        XCTAssertFalse(popup.isVisible)
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(popup.anchoredMonitorId)
    }

    func testSystemStatsButtonSettingRoundTrips() throws {
        XCTAssertFalse(SettingsExport.defaults().workspaceBar.systemStatsButton)

        var export = SettingsExport.defaults()
        export.workspaceBar.systemStatsButton = true
        let data = try SettingsYAMLFixture.initialSource(export)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("systemStatsButton: true"))
        XCTAssertTrue(try SettingsYAMLFixture.decode(data).workspaceBar.systemStatsButton)
    }

    @MainActor
    private func makeSettingsStore() -> SettingsStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PomniSystemStatsTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { @MainActor in
            try FileManager.default.removeItem(at: root)
        }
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
