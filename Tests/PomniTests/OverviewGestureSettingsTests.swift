// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import XCTest

@MainActor
final class OverviewGestureSettingsTests: XCTestCase {
    func testRejectedWorkspaceEditsRetainEnabledFingerAndAxisValues() {
        withSettings { settings in
            settings.gestures.scrollEnabled = false
            settings.gestures.overviewGestureEnabled = true
            settings.gestures.overviewGestureFingerCount = .four
            settings.gestures.workspaceSwipeEnabled = false
            settings.gestures.workspaceSwipeFingerCount = .four
            settings.gestures.workspaceSwipeAxis = .vertical
            var candidate = settings.gestures.export()
            candidate.workspaceSwipeEnabled = true
            XCTAssertNotNil(settings.updateGestureSettings(candidate, monitors: []))
            XCTAssertFalse(settings.gestures.workspaceSwipeEnabled)

            settings.gestures.workspaceSwipeFingerCount = .three
            settings.gestures.workspaceSwipeEnabled = true
            candidate = settings.gestures.export()
            candidate.workspaceSwipeFingerCount = .four
            XCTAssertNotNil(settings.updateGestureSettings(candidate, monitors: []))
            XCTAssertEqual(settings.gestures.workspaceSwipeFingerCount, .three)

            settings.gestures.workspaceSwipeAxis = .horizontal
            settings.gestures.workspaceSwipeFingerCount = .four
            candidate = settings.gestures.export()
            candidate.workspaceSwipeAxis = .vertical
            XCTAssertNotNil(settings.updateGestureSettings(candidate, monitors: []))
            XCTAssertEqual(settings.gestures.workspaceSwipeAxis, .horizontal)
        }
    }

    func testColumnEnableCannotForceWorkspaceSwipeIntoOverviewAssignment() {
        withSettings { settings in
            configureColumnAndOverview(settings)
            settings.gestures.scrollEnabled = false
            settings.gestures.workspaceSwipeEnabled = true
            settings.gestures.workspaceSwipeFingerCount = .four
            settings.gestures.workspaceSwipeAxis = .horizontal
            let original = settings.gestures.export()
            var candidate = original
            candidate.scrollEnabled = true

            XCTAssertNotNil(settings.updateGestureSettings(
                candidate,
                monitors: [makeMonitor(orientation: .horizontal)]
            ))
            XCTAssertEqual(settings.gestures.export(), original)
        }
    }

    func testHorizontalColumnAndOverviewCanShareFingers() {
        withSettings { settings in
            configureColumnAndOverview(settings, overviewEnabled: false)
            var candidate = settings.gestures.export()
            candidate.overviewGestureEnabled = true

            XCTAssertNil(settings.updateGestureSettings(candidate, monitors: [makeMonitor(orientation: .horizontal)]))
            XCTAssertEqual(settings.gestures.export(), candidate)
        }
    }

    func testDisableThenReassignRemainsPossible() {
        withSettings { settings in
            let monitors = [makeMonitor(orientation: .vertical)]
            configureColumnAndOverview(settings)
            settings.gestures.overviewGestureFingerCount = .three
            var availability: [Bool] = []
            settings.onTrackpadGestureAvailabilityChanged = { availability.append($0) }
            var candidate = settings.gestures.export()
            candidate.overviewGestureEnabled = false
            XCTAssertNil(settings.updateGestureSettings(candidate, monitors: monitors))
            candidate.overviewGestureFingerCount = .four
            XCTAssertNil(settings.updateGestureSettings(candidate, monitors: monitors))
            candidate.scrollEnabled = false
            XCTAssertNil(settings.updateGestureSettings(candidate, monitors: monitors))
            candidate.overviewGestureEnabled = true
            XCTAssertNil(settings.updateGestureSettings(candidate, monitors: monitors))
            XCTAssertEqual(settings.gestures.export(), candidate)
            XCTAssertEqual(availability, [false, true])
        }
    }

    func testDisablingGestureIsAllowedWhenChangedMonitorContextHasAnotherConflict() {
        withSettings { settings in
            configureColumnAndOverview(settings)
            settings.gestures.workspaceSwipeEnabled = true
            settings.gestures.workspaceSwipeFingerCount = .three
            var candidate = settings.gestures.export()
            candidate.workspaceSwipeEnabled = false

            XCTAssertNil(settings.updateGestureSettings(candidate, monitors: [makeMonitor(orientation: .vertical)]))
            XCTAssertFalse(settings.gestures.workspaceSwipeEnabled)
            candidate.overviewGestureEnabled = false
            XCTAssertNil(settings.updateGestureSettings(candidate, monitors: [makeMonitor(orientation: .vertical)]))
            XCTAssertFalse(settings.gestures.overviewGestureEnabled)
        }
    }

    private func configureColumnAndOverview(_ settings: SettingsStore, overviewEnabled: Bool = true) {
        settings.gestures.scrollEnabled = true
        settings.gestures.fingerCount = .four
        settings.gestures.workspaceSwipeEnabled = false
        settings.gestures.overviewGestureEnabled = overviewEnabled
        settings.gestures.overviewGestureFingerCount = .four
    }

    private func withSettings(_ body: (SettingsStore) -> Void) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false),
            runtimeState: RuntimeStateStore(directory: directory, deferSaves: false),
            autosaveEnabled: false
        )
        body(settings)
    }

    private func makeMonitor(orientation: Monitor.Orientation) -> Monitor {
        let frame = CGRect(
            x: 0,
            y: 0,
            width: orientation == .horizontal ? 1920 : 1080,
            height: orientation == .horizontal ? 1080 : 1920
        )
        return Monitor(
            id: .init(displayId: 1),
            displayId: 1,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "Display"
        )
    }
}
