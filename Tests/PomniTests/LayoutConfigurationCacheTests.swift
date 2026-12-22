// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import XCTest

@MainActor
final class LayoutConfigurationCacheTests: XCTestCase {
    func testLayoutTracksDirectSettingsAndDisplayGeometryChanges() {
        let controller = makeController()
        let monitor = makeMonitor()
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame, monitor.visibleFrame)
        controller.settings.gaps.outerGapLeft = 17
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 17)
        let changed = makeMonitor(frame: CGRect(x: 1000, y: 100, width: 800, height: 700))
        XCTAssertEqual(controller.layoutFrames(for: changed, scale: 2).workingFrame.minX, 1017)
        let dock = makeMonitor(visibleFrame: CGRect(x: 0, y: 40, width: 1000, height: 760))
        XCTAssertEqual(controller.layoutFrames(for: dock, scale: 2).workingFrame.minY, 40)
        controller.settings.gaps.fullscreenUsesOuterGaps = true
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).fullscreenLayoutFrame.minX, 17)
        controller.settings.gaps.fullscreenUsesOuterGaps = false
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).fullscreenLayoutFrame.minX, 0)
    }

    func testLayoutTracksWorkspaceBarSettingsAndRuntimeVisibilityToggle() {
        let controller = makeController()
        let monitor = makeMonitor()
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        controller.settings.workspaceBar.enabled = true
        controller.settings.workspaceBar.reserveLayoutSpace = true
        controller.settings.workspaceBar.position = .left
        controller.settings.workspaceBar.height = 30
        controller.settings.workspaceBar.revealModifier = .off
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 30)
        XCTAssertTrue(controller.toggleWorkspaceBarVisibility())
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 0)
        XCTAssertTrue(controller.toggleWorkspaceBarVisibility())
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 30)
        controller.settings.workspaceBar.height = 40
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 40)
        controller.settings.workspaceBar.reserveLayoutSpace = false
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 0)
    }

    func testMonitorOverridesRemainDistinctAndUpdateWithoutAutosave() {
        let controller = makeController()
        let monitor = makeMonitor()
        let other = Monitor(
            id: .init(displayId: 95_802), displayId: 95_802,
            frame: monitor.frame, visibleFrame: monitor.visibleFrame, hasNotch: false, name: "Other"
        )
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 0)
        controller.settings.gaps.update(
            MonitorGapSettings(monitorName: monitor.name, outerGapLeft: 11), for: monitor
        )
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 11)
        controller.settings.workspaceBar.enabled = true
        controller.settings.workspaceBar.update(
            MonitorBarSettings(
                monitorName: monitor.name, enabled: true, reserveLayoutSpace: true, position: .left, height: 30
            ),
            for: monitor
        )
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 41)
        XCTAssertEqual(controller.layoutFrames(for: other, scale: 2).workingFrame.minX, 0)
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 41)
    }

    func testSettingsImportRefreshesCachedValuesWithAutosaveDisabled() {
        let controller = makeController()
        let monitor = makeMonitor()
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 0)
        var imported = controller.settings.toExport()
        imported.gaps.outer.left = 27
        controller.settings.applyExport(imported)
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minX, 27)
        XCTAssertEqual(controller.layoutFrames(for: monitor, scale: 2).workingFrame.minY, 0)
    }

    func testInnerGapTracksRuntimeGapOverridesAndScale() {
        let controller = makeController()
        let monitor = makeMonitor()
        controller.workspaceManager.setGaps(to: 13)
        XCTAssertEqual(controller.innerGap(for: monitor, scale: 2), 13)
        controller.workspaceManager.setGaps(to: 19)
        XCTAssertEqual(controller.innerGap(for: monitor, scale: 2), 19)
        controller.settings.gaps.update(MonitorGapSettings(monitorName: monitor.name, innerGap: 7), for: monitor)
        XCTAssertEqual(controller.innerGap(for: monitor, scale: 2), 7)
        controller.settings.gaps.remove(for: monitor)
        controller.workspaceManager.setGaps(to: 0)
        XCTAssertEqual(controller.innerGap(for: monitor, scale: 2), 0)
    }

    func testBackingScaleSnapshotRefreshesOnScreenNotificationAndClearsOnReset() async {
        let controller = makeController()
        let refresh = controller.layoutRefreshController
        let missing = makeMonitor()
        XCTAssertEqual(refresh.backingScale(for: missing), 2)
        refresh.setup()
        XCTAssertEqual(refresh.backingScale(for: missing), 2)
        for screen in NSScreen.screens {
            guard let displayId = screen.displayId else { continue }
            XCTAssertEqual(refresh.layoutState.backingScaleByDisplay?[displayId], screen.backingScaleFactor)
        }
        refresh.layoutState.backingScaleByDisplay = [missing.displayId: 3]
        XCTAssertEqual(refresh.backingScale(for: missing), 3)
        let handled = expectation(description: "Screen notification refreshes backing scales")
        refresh.screenParametersHandledForTests = { handled.fulfill() }
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        await fulfillment(of: [handled], timeout: failureBound)
        XCTAssertEqual(refresh.backingScale(for: missing), 2)
        refresh.resetState()
        XCTAssertNil(refresh.layoutState.backingScaleByDisplay)
        XCTAssertEqual(refresh.backingScale(for: missing), 2)
    }

    private func makeMonitor(
        frame: CGRect = CGRect(x: 0, y: 0, width: 1000, height: 800),
        visibleFrame: CGRect? = nil
    ) -> Monitor {
        Monitor(
            id: .init(displayId: 95_801), displayId: 95_801,
            frame: frame, visibleFrame: visibleFrame ?? frame, hasNotch: false, name: "Cache Test"
        )
    }

    private func makeController() -> WMController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LayoutCacheTests-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config"), startWatching: false, deferSaves: false
            ),
            runtimeState: RuntimeStateStore(directory: root.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: false
        )
        settings.workspaceBar.enabled = false
        settings.gaps.outerGapLeft = 0
        settings.gaps.outerGapRight = 0
        settings.gaps.outerGapTop = 0
        settings.gaps.outerGapBottom = 0
        return WMController(settings: settings)
    }
}
