// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
@testable import Pomni
import XCTest

@MainActor
final class InputTapRecoveryTests: XCTestCase {
    private final class Tap {
        var attempts = 0
        var enablementChecks = 0
        var available = false
        var enabled = false

        var operations: HotkeyTapOperations {
            HotkeyTapOperations(
                create: { _, _, _ in
                    self.attempts += 1
                    return self.available ? CFMachPortCreate(kCFAllocatorDefault, nil, nil, nil) : nil
                },
                isEnabled: { _ in
                    self.enablementChecks += 1
                    return self.enabled
                },
                setEnabled: { _, enabled in self.enabled = enabled }
            )
        }
    }

    func testFailedManualRetryPublishesAllShortcutFailuresAfterRebuilding() async throws {
        let tap = Tap()
        let center = HotkeyCenter(tapOverride: tap.operations)
        let sided = try XCTUnwrap(KeySymbolMapper.fromHumanReadable("Left Option+B"))
        center.updateBindings([
            HotkeyBinding(id: "focus.left", command: .focus(.left), binding: sided)
        ])
        var snapshots: [[HotkeyCommand: HotkeyRegistrationFailureReason]] = []
        center.tapRecovery.sleep = { _ in }
        center.tapRecovery.onChange = { [weak center] in
            if let center { snapshots.append(center.registrationFailures) }
        }
        center.start()
        defer { center.stop() }
        let task = try XCTUnwrap(center.tapRecovery.retryTask)
        await task.value
        let expected: [HotkeyCommand: HotkeyRegistrationFailureReason] = [
            .focus(.left): .eventTapUnavailable
        ]
        XCTAssertEqual(snapshots, [expected])
        center.tapRecovery.retryNow()
        XCTAssertEqual(center.registrationFailures, expected)
        XCTAssertEqual(snapshots, [expected, expected])
    }
}

extension InputTapRecoveryTests {
    func testUnlockAfterExhaustionRechecksOnceWithoutRenewingCreationAttempts() async throws {
        let recovery = InputTapRecovery()
        var attempts = 0
        var checks = 0
        var state = InputTapRecovery.Availability.ready
        recovery.sessionAvailability = { state }
        recovery.sleep = { _ in }
        recovery.failed { attempts += 1 }
        let initial = try XCTUnwrap(recovery.retryTask)
        await initial.value
        XCTAssertEqual(attempts, InputTapRecovery.backoff.count)
        XCTAssertTrue(recovery.needsAttention)

        state = .transitioning
        recovery.sleep = { _ in
            checks += 1
            if checks == 2 { state = .ready }
        }
        recovery.retryNow()
        recovery.retryNow()
        XCTAssertEqual(attempts, InputTapRecovery.backoff.count)
        XCTAssertTrue(recovery.needsAttention)
        await recovery.retryTask?.value
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(attempts, InputTapRecovery.backoff.count + 1)
        XCTAssertTrue(recovery.needsAttention)
        XCTAssertNil(recovery.retryTask)

        state = .transitioning
        recovery.retryNow()
        let pending = try XCTUnwrap(recovery.retryTask)
        state = .ready
        recovery.retryNow()
        await pending.value
        XCTAssertEqual(attempts, InputTapRecovery.backoff.count + 2)
        XCTAssertNil(recovery.retryTask)
    }

    func testLiveLockRechecksWithoutAnotherUnlockNotification() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "InputTapTransition")
        controller.hasStartedServices = true
        defer { controller.hasStartedServices = false }
        for recorded in [false, true] {
            let recovery = controller.hotkeys.tapRecovery
            var locked = true
            var attempts = 0
            var waits = 0
            controller.isLockScreenActive = recorded
            controller.lockScreenObserver.screenLockedProvider = { locked }
            recovery.sleep = { _ in
                waits += 1
                if waits == 2 { locked = false }
            }
            recovery.failed { [weak recovery] in
                XCTAssertFalse(locked)
                attempts += 1
                recovery?.clear()
            }
            let task = try XCTUnwrap(recovery.retryTask)
            await task.value
            if recorded {
                XCTAssertEqual(attempts, 0)
                controller.isLockScreenActive = false
                controller.retryInputTaps()
                await recovery.retryTask?.value
            }
            XCTAssertEqual(attempts, 1)
            XCTAssertNil(recovery.lastFailure)
            recovery.clear()
        }
    }

    func testPersistentLockDisagreementStopsRecheckingAndOffersRetry() async throws {
        let recovery = InputTapRecovery()
        var waits = 0
        var changes = 0
        recovery.sleep = { _ in waits += 1 }
        recovery.onChange = { changes += 1 }
        recovery.sessionAvailability = { .transitioning }
        recovery.failed { [weak recovery] in recovery?.clear() }
        let task = try XCTUnwrap(recovery.retryTask)
        await task.value
        XCTAssertEqual(waits, InputTapRecovery.backoff.count)
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(recovery.needsAttention)
        XCTAssertEqual(recovery.failureCount, 1)
        recovery.sessionAvailability = { .ready }
        recovery.retryNow()
        XCTAssertFalse(recovery.needsAttention)
    }

    func testLockedSessionDefersBothRetriesUntilUnlock() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "InputTapLock")
        controller.hasStartedServices = true
        defer { controller.hasStartedServices = false }
        for recovery in [controller.hotkeys.tapRecovery, controller.mouseEventHandler.tapRecovery] {
            var attempts = 0
            var waits = 0
            recovery.sleep = { [weak controller] _ in
                waits += 1
                if waits == 2 { controller?.isLockScreenActive = true }
            }
            recovery.failed { [weak recovery] in
                attempts += 1
                if attempts == 2 { recovery?.clear() }
            }
            let pending = try XCTUnwrap(recovery.retryTask)
            controller.lockScreenObserver.screenLockedProvider = { true }
            XCTAssertFalse(controller.isLockScreenActive)
            await pending.value
            controller.retryInputTaps()
            XCTAssertEqual(attempts, 0)
            XCTAssertFalse(recovery.needsAttention)
            XCTAssertNil(controller.inputTapIssue)
            XCTAssertTrue(controller.isLockScreenActive)
            controller.lockScreenObserver.screenLockedProvider = { false }
            controller.retryInputTaps()
            XCTAssertEqual(attempts, 0)
            controller.isLockScreenActive = false
            controller.retryInputTaps()
            XCTAssertEqual(attempts, 1)
            await recovery.retryTask?.value
            XCTAssertEqual(attempts, 2)
            XCTAssertNil(recovery.lastFailure)
        }
    }

    func testLastAttemptSuccessPublishesRecoveryOnlyOnce() async throws {
        let recovery = InputTapRecovery()
        var attempts = 0
        var updates = 0
        recovery.sleep = { _ in }
        recovery.onChange = { updates += 1 }
        recovery.failed { [weak recovery] in
            attempts += 1
            if attempts == InputTapRecovery.backoff.count { recovery?.clear() }
        }
        let task = try XCTUnwrap(recovery.retryTask)
        await task.value
        XCTAssertEqual(updates, 1)
        XCTAssertFalse(recovery.needsAttention)
    }

    func testPersistentMouseFailureSurfacesOnceAndClearsAfterManualRetry() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "InputTapRecovery")
        controller.lockScreenObserver.screenLockedProvider = { false }
        let recovery = controller.mouseEventHandler.tapRecovery
        controller.hasStartedServices = true
        defer {
            controller.hasStartedServices = false
            recovery.clear()
        }
        var ready = false
        var attempts = 0
        let key = NSApp?.keyWindow
        recovery.sleep = { _ in }
        recovery.failed { [weak recovery] in
            attempts += 1
            if ready { recovery?.clear() }
        }
        XCTAssertNil(controller.inputTapIssue)
        let retry = try XCTUnwrap(recovery.retryTask)
        await retry.value

        let issue = try XCTUnwrap(controller.inputTapIssue)
        XCTAssertTrue(issue.message.contains("mouse input"))
        XCTAssertTrue(key === NSApp?.keyWindow)
        recovery.failed {}
        ready = true
        controller.retryInputTaps()
        XCTAssertEqual(attempts, InputTapRecovery.backoff.count + 1)
        XCTAssertNil(controller.inputTapIssue)
    }

    func testMouseCleanupCancelsPendingRetry() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "InputTapCleanup")
        let mouse = controller.mouseEventHandler
        mouse.tapRecovery.sleep = { _ in }
        mouse.tapRecovery.failed { XCTFail("Retried after cleanup") }
        let task = try XCTUnwrap(mouse.tapRecovery.retryTask)
        mouse.cleanup()
        await task.value
        mouse.tapRecovery.retryNow()
        XCTAssertNil(mouse.tapRecovery.lastFailure)
    }

    func testOnlyMissingPermissionsLinkToSystemSettings() {
        for permission: LaunchPermissionKind? in [nil, .accessibility, .inputMonitoring] {
            let failure = InputTapFailure(
                keyboardFailures: 3,
                mouseFailures: 1,
                lastFailure: .now,
                missingPermission: permission
            )
            let issue = DiagnosticsIssue(kind: .inputTapUnavailable(failure))
            XCTAssertTrue(issue.localizedMessage.contains("keyboard or mouse"))
            XCTAssertEqual(issue.remediation.contains("Permissions appear enabled"), permission == nil)
        }
    }
}

extension InputTapRecoveryTests {
    func testRetiredTaskCannotConsumeReplacementAttempts() async throws {
        let recovery = InputTapRecovery()
        var replacementStarted = false
        var cancelled: [Bool] = []
        var delays: [Duration] = []
        recovery.sleep = { [weak recovery] _ in
            guard let recovery, !replacementStarted else { return }
            replacementStarted = true
            recovery.clear()
            recovery.sleep = { delays.append($0) }
            recovery.failed { cancelled.append(Task.isCancelled) }
        }
        recovery.failed { XCTFail("Retired callback ran") }
        let first = try XCTUnwrap(recovery.retryTask)
        await first.value
        await recovery.retryTask?.value
        XCTAssertEqual(cancelled, Array(repeating: false, count: InputTapRecovery.backoff.count))
        XCTAssertEqual(delays, InputTapRecovery.backoff)
    }
}
