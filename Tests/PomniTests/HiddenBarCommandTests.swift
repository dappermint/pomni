// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import PomniIPC
import XCTest

final class HiddenBarCommandTests: XCTestCase {
    func testHiddenBarPanelManifestResolves() throws {
        let descriptors = IPCAutomationManifest.commandDescriptors(matching: ["hidden-bar", "panel"])
        let descriptor = try XCTUnwrap(descriptors.first { $0.name == .presentation(.hiddenBar) })

        XCTAssertEqual(descriptor.commandWords, ["hidden-bar", "panel"])
        XCTAssertEqual(descriptor.path, "command hidden-bar panel")
        XCTAssertEqual(
            try IPCCommandRequest(name: descriptor.name, argumentValues: []),
            .init(.presentation(.hiddenBar))
        )
    }

    @MainActor
    func testHiddenBarCommandReportsDisabledUnavailableShownAndDismissed() throws {
        let settings = makeSettingsStore()
        settings.workspaceBar.enabled = true
        settings.hiddenBar.enabled = false
        var readable = false
        let data = try PropertyListSerialization.data(fromPropertyList: [], format: .binary, options: 0)
        let hider = NativeMenuBarHider(preferences: NativeMenuBarPreferences(read: {
            guard readable else { throw NativeMenuBarPreferencesError.unavailable }
            return data
        }, write: { _ in XCTFail("Opening the panel should not change menu bar settings") }))
        let hidden = HiddenBarController(settings: settings, hider: hider)
        let controller = WMController(settings: settings, hiddenBarController: hidden)
        defer { hidden.cleanup() }
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        controller.workspaceManager.applyMonitorConfigurationChange([
            Monitor(
                id: .init(displayId: 92020),
                displayId: 92020,
                frame: frame,
                visibleFrame: frame,
                hasNotch: false,
                name: "Test"
            )
        ])
        let router = IPCCommandRouter(controller: controller, sessionToken: "test")
        let request = IPCCommandRequest(.presentation(.hiddenBar))
        XCTAssertEqual(router.handle(request), .ignoredDisabled)
        XCTAssertFalse(hidden.isPanelVisible)
        settings.hiddenBar.enabled = true
        XCTAssertEqual(router.handle(request), .noChange)
        XCTAssertFalse(hidden.isPanelVisible)

        readable = true
        hider.refreshAvailability()
        XCTAssertEqual(router.handle(request), .executed)
        XCTAssertTrue(hidden.isPanelVisible)
        XCTAssertEqual(router.handle(request), .executed)
        XCTAssertFalse(hidden.isPanelVisible)
    }

    @MainActor
    func testFailedActivationShowsAPassiveRecoveryHintAndCleansUp() throws {
        let settings = makeSettingsStore()
        settings.workspaceBar.enabled = true
        settings.hiddenBar.enabled = true
        let key = MenuBarItemKey(bundleID: "test.missing", ordinal: 0)
        settings.hiddenBar.hiddenBundleIDs = [key.bundleID]
        let hidden = HiddenBarController(settings: settings)
        defer { hidden.cleanup() }
        hidden.activate(key)
        let notice = try XCTUnwrap(hidden.activationNotice.panel)
        XCTAssertTrue(notice.isVisible)
        XCTAssertFalse(notice.canBecomeKey)
        XCTAssertTrue(notice.ignoresMouseEvents)
        XCTAssertTrue(notice.title.contains("Full Disk Access"))
        hidden.setEnabled(false)
        XCTAssertFalse(notice.isVisible)
        XCTAssertFalse(OwnedWindowRegistry.shared.contains(window: notice))
    }

    @MainActor
    private func makeSettingsStore() -> SettingsStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PomniHiddenBarCommandTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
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
