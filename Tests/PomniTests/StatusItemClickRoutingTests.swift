// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import XCTest

@MainActor
final class StatusItemClickRoutingTests: XCTestCase {
    func testClickRoutesForButtonAndOption() {
        XCTAssertEqual(StatusBarController.clickRoute(isRightClick: false, optionHeld: false), .menu)
        XCTAssertEqual(StatusBarController.clickRoute(isRightClick: true, optionHeld: false), .hiddenIconsBar)
        XCTAssertEqual(StatusBarController.clickRoute(isRightClick: false, optionHeld: true), .hiddenIconsBar)
        XCTAssertEqual(StatusBarController.clickRoute(isRightClick: true, optionHeld: true), .hiddenIconsBar)
    }

    func testHiddenMenuBarIconReturnsWhileRecordingOrSecureInputIsShown() {
        XCTAssertEqual(StatusBarController.labeledImagePosition(showIcon: true, hasStateIcon: false), .imageLeft)
        XCTAssertEqual(StatusBarController.labeledImagePosition(showIcon: false, hasStateIcon: false), .noImage)
        XCTAssertEqual(StatusBarController.labeledImagePosition(showIcon: false, hasStateIcon: true), .imageLeft)
    }

    func testNativeMenuBuildsExpectedItemsAndTogglesState() throws {
        let root = TestTemporaryDirectory.make(prefix: "StatusBarMenuTests")
        let settings = SettingsStore(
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
        let controller = WMController(settings: settings)
        let suite = "StatusBarMenuTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let statusBar = StatusBarController(
            settings: settings,
            controller: controller,
            hiddenBarController: controller.hiddenBarController,
            statusItemDefaults: defaults
        )
        defer {
            statusBar.cleanup()
            defaults.removePersistentDomain(forName: suite)
        }

        statusBar.menuNeedsUpdate(statusBar.menu)
        let titles = statusBar.menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertTrue(titles.first == "Pomni" || titles.first?.hasPrefix("Workspace: ") == true)
        XCTAssertTrue(titles.contains("Open Settings…"))
        XCTAssertTrue(titles.contains("Toggle Overview"))
        XCTAssertTrue(titles.contains("Reload Config"))
        XCTAssertTrue(titles.contains("Prevent Sleep"))
        XCTAssertTrue(titles.contains("Quit Pomni"))

        let settingsItem = try XCTUnwrap(statusBar.menu.items.first { $0.title == "Open Settings…" })
        XCTAssertEqual(settingsItem.keyEquivalent, ",")
        XCTAssertFalse(try XCTUnwrap(statusBar.menu.items.first).isEnabled)

        let quitItem = try XCTUnwrap(statusBar.menu.items.first { $0.title == "Quit Pomni" })
        XCTAssertEqual(quitItem.keyEquivalent, "q")

        let preventSleepItem = try XCTUnwrap(statusBar.menu.items.first { $0.title == "Prevent Sleep" })
        let initialState = SleepPreventionManager.shared.awake.on
        defer {
            if SleepPreventionManager.shared.awake.on != initialState {
                controller.performKeepAwake(initialState ? .on : .off)
            }
        }
        XCTAssertEqual(preventSleepItem.state, initialState ? .on : .off)
        XCTAssertTrue(NSApp.sendAction(
            try XCTUnwrap(preventSleepItem.action),
            to: preventSleepItem.target,
            from: preventSleepItem
        ))
        XCTAssertEqual(SleepPreventionManager.shared.awake.on, !initialState)
        statusBar.menuNeedsUpdate(statusBar.menu)
        let updatedSleepItem = try XCTUnwrap(statusBar.menu.items.first { $0.title == "Prevent Sleep" })
        XCTAssertEqual(updatedSleepItem.state, !initialState ? .on : .off)

        XCTAssertEqual(
            StatusBarController.statusButtonAccessibilityValue(
                workspaceLabel: "Code",
                focusedAppName: "Xcode",
                isSecureInputActive: false
            ),
            "Workspace Code, Focused app Xcode"
        )
        XCTAssertEqual(
            StatusBarController.statusButtonAccessibilityValue(
                workspaceLabel: nil, focusedAppName: nil, isSecureInputActive: false
            ),
            "Window manager controls"
        )
    }
}
