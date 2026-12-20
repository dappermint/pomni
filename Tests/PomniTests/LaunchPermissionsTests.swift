// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import Pomni
import XCTest

@MainActor
final class LaunchPermissionsTests: XCTestCase {
    private final class State {
        var accessibilityGranted = false
        var inputMonitoringGranted = false
        var screenRecordingGranted = false
        var requested: [LaunchPermissionKind] = []
    }

    func testOnlyMissingRequiredAccessOrAnUnansweredPreviewChoiceNeedsPrompting() {
        for bits in 0 ..< 16 {
            let snapshot = LaunchPermissionSnapshot(
                accessibilityGranted: bits & 1 != 0,
                inputMonitoringGranted: bits & 2 != 0,
                screenRecordingGranted: bits & 4 != 0
            )
            let declined = bits & 8 != 0
            let canStart = snapshot.accessibilityGranted && snapshot.inputMonitoringGranted
            XCTAssertEqual(snapshot.requiredGranted, canStart, "permissions \(snapshot)")
            XCTAssertEqual(
                snapshot.needsPrompt(screenRecordingDeclined: declined),
                !canStart || (!snapshot.screenRecordingGranted && !declined),
                "permissions \(snapshot), declined \(declined)"
            )
        }
    }

    func testRequestRoutesToSelectedPermissionAndRefreshes() {
        let state = State()
        let model = LaunchPermissionsModel(environment: environment(state), runtimeState: runtimeState())

        model.request(.inputMonitoring)
        XCTAssertEqual(state.requested, [.inputMonitoring])
        XCTAssertFalse(model.snapshot.inputMonitoringGranted)

        state.inputMonitoringGranted = true
        model.refresh()
        XCTAssertTrue(model.snapshot.inputMonitoringGranted)
    }

    func testPrimaryActionDescribesOptionalDegradation() {
        let state = State()
        state.accessibilityGranted = true
        state.inputMonitoringGranted = true
        let model = LaunchPermissionsModel(environment: environment(state), runtimeState: runtimeState())

        XCTAssertEqual(model.primaryActionTitle, "Continue Without Screen Recording")

        state.screenRecordingGranted = true
        model.refresh()
        XCTAssertEqual(model.primaryActionTitle, "Start Pomni")
    }

    func testConfirmStartPersistsDeclineOnlyOnceRequiredPermissionsAreGranted() {
        let state = State()
        state.accessibilityGranted = true
        let directory = temporaryDirectory()
        let model = LaunchPermissionsModel(
            environment: environment(state),
            runtimeState: RuntimeStateStore(directory: directory, deferSaves: false)
        )

        XCTAssertFalse(model.confirmStart())
        XCTAssertFalse(RuntimeStateStore(directory: directory, deferSaves: false).screenRecordingPromptDeclined)

        state.inputMonitoringGranted = true
        XCTAssertTrue(model.confirmStart())
        let reopened = RuntimeStateStore(directory: directory, deferSaves: false)
        XCTAssertTrue(reopened.screenRecordingPromptDeclined)
        let next = LaunchPermissionsModel(environment: environment(state), runtimeState: reopened)
        XCTAssertFalse(next.needsPrompt)
        state.inputMonitoringGranted = false
        next.refresh()
        XCTAssertTrue(next.needsPrompt)
        state.inputMonitoringGranted = true
        state.screenRecordingGranted = true
        let withCapture = LaunchPermissionsModel(environment: environment(state), runtimeState: reopened)
        XCTAssertFalse(withCapture.needsPrompt)
        XCTAssertFalse(reopened.screenRecordingPromptDeclined)
        state.screenRecordingGranted = false
        withCapture.refresh()
        XCTAssertTrue(withCapture.needsPrompt)
        XCTAssertTrue(state.requested.isEmpty)
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LaunchPermissionsTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func runtimeState() -> RuntimeStateStore {
        RuntimeStateStore(directory: temporaryDirectory(), deferSaves: false)
    }

    private func environment(_ state: State) -> LaunchPermissionEnvironment {
        LaunchPermissionEnvironment(
            accessibilityGranted: { state.accessibilityGranted },
            requestAccessibility: { state.requested.append(.accessibility) },
            inputMonitoringGranted: { state.inputMonitoringGranted },
            requestInputMonitoring: { state.requested.append(.inputMonitoring) },
            screenRecordingGranted: { state.screenRecordingGranted },
            requestScreenRecording: { state.requested.append(.screenRecording) }
        )
    }
}
