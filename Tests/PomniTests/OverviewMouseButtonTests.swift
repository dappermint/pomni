// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import XCTest

@MainActor
final class OverviewMouseButtonTests: XCTestCase {
    func testPressTogglesOnceAndConsumesDragAndReleaseAcrossReassignment() throws {
        let controller = makeController()
        defer { controller.windowActionHandler.invalidateOverviewDeferredActionsForServiceStop() }
        let handler = controller.mouseEventHandler
        try controller.settings.setOverviewMouseButton(2)
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        XCTAssertTrue(controller.windowActionHandler.isOverviewOpen())
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        XCTAssertTrue(controller.windowActionHandler.isOverviewOpen())
        try controller.settings.setOverviewMouseButton(4)
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseDragged, button: 2))
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseUp, button: 4))
        XCTAssertEqual(handler.tapInputs.capturedOtherMouseButton, 2)
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseUp, button: 2))
        XCTAssertNil(handler.tapInputs.capturedOtherMouseButton)
        XCTAssertTrue(controller.windowActionHandler.isOverviewOpen())
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 4))
        XCTAssertFalse(controller.windowActionHandler.isOverviewOpen())
        try controller.settings.setOverviewMouseButton(nil)
        controller.isEnabled = false
        controller.isLockScreenActive = true
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseUp, button: 4))
        XCTAssertNil(handler.tapInputs.capturedOtherMouseButton)
    }

    func testUnassignedDisabledLockedAndOwnedInputDoNotActivateOverview() throws {
        let controller = makeController()
        let handler = controller.mouseEventHandler
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        try controller.settings.setOverviewMouseButton(2)
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 3))
        controller.isEnabled = false
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        controller.isEnabled = true
        controller.isLockScreenActive = true
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        controller.isLockScreenActive = false
        handler.tapInputs.capturedInteractionButton = .right
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        handler.tapInputs.capturedInteractionButton = nil
        handler.tapInputs.gesturePhase = .armed
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        handler.tapInputs.gesturePhase = .idle
        handler.state.isMoving = true
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        handler.state.isMoving = false
        XCTAssertFalse(controller.windowActionHandler.isOverviewOpen())
        XCTAssertNil(handler.tapInputs.capturedOtherMouseButton)
    }

    func testDisablingOverviewPassesNewPressAndConsumesCapturedRelease() throws {
        let controller = makeController()
        let handler = controller.mouseEventHandler
        try controller.settings.setOverviewMouseButton(2)
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        XCTAssertTrue(controller.isOverviewOpen())

        controller.setOverviewEnabled(false)

        XCTAssertFalse(controller.isOverviewOpen())
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseUp, button: 2))
        XCTAssertFalse(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        XCTAssertNil(handler.tapInputs.capturedOtherMouseButton)
        controller.setOverviewEnabled(true)
        XCTAssertTrue(handler.receiveTapOtherMouseButton(type: .otherMouseDown, button: 2))
        XCTAssertTrue(controller.isOverviewOpen())
        controller.windowActionHandler.invalidateOverviewDeferredActionsForServiceStop()
    }

    func testDisabledPresentationCommandsDoNotRegisterBindingsOrOpenOverview() {
        let controller = makeController()
        let savedBindings = controller.settings.hotkeyBindings
        controller.updateHotkeyBindings(savedBindings)
        let originalCount = controller.hotkeys.configuration.bindings.count

        controller.setOverviewEnabled(false)

        XCTAssertEqual(controller.hotkeys.configuration.bindings.count, originalCount - 1)
        XCTAssertEqual(controller.commandHandler.performCommand(.presentation(.overview)), .ignoredDisabled)
        controller.windowActionHandler.toggleOverview()
        XCTAssertFalse(controller.isOverviewOpen())
        XCTAssertEqual(controller.settings.hotkeyBindings, savedBindings)

        controller.setOverviewEnabled(true)
        XCTAssertEqual(controller.hotkeys.configuration.bindings.count, originalCount)
    }

    func testRecoveryPreservesHeldCaptureAndReleasesStaleCaptureAndCleanup() {
        let controller = makeController()
        let handler = controller.mouseEventHandler
        for button: Int64 in 2 ... 5 {
            handler.tapInputs.capturedOtherMouseButton = button
            handler.pressedMouseButtonsProvider = { 1 << Int(button) }
            handler.recoverAfterTapDisable()
            XCTAssertEqual(handler.tapInputs.capturedOtherMouseButton, button)
            handler.pressedMouseButtonsProvider = { 0 }
            handler.recoverAfterTapDisable()
            XCTAssertNil(handler.tapInputs.capturedOtherMouseButton)
        }
        handler.tapInputs.capturedOtherMouseButton = 3
        handler.cleanup()
        XCTAssertNil(handler.tapInputs.capturedOtherMouseButton)
    }

    private func makeController() -> WMController {
        InputControllerTestSupport.controller(for: self)
    }
}
