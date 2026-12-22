// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
@testable import Pomni
import XCTest

@MainActor
final class AppRevealFocusTests: XCTestCase {
    func testHiddenSelectionOnlyRequestsUnhideBeforeAuthoritativeNotification() throws {
        let fixture = try makeFixture(pid: 91_001, windowId: 91_101)
        var unhiddenPIDs: [pid_t] = []
        let handler = makeHandler(controller: fixture.controller) { pid in
            unhiddenPIDs.append(pid)
            return true
        }
        fixture.controller.workspaceManager.setAppHidden(
            true,
            pid: fixture.token.pid,
            source: .service
        )
        let plannedSeq = fixture.controller.workspaceManager.worldSeq
        let focusedToken = fixture.controller.workspaceManager.selectedManagedToken
        let pendingToken = fixture.controller.workspaceManager.pendingFocusedToken
        let activeWorkspaceId = fixture.controller.workspaceManager.activeWorkspace(on: fixture.monitor.id)?.id

        XCTAssertTrue(handler.navigateToExplicitlySelectedWindow(handle: fixture.handle))

        XCTAssertEqual(unhiddenPIDs, [fixture.token.pid])
        XCTAssertTrue(fixture.controller.workspaceManager.isAppHidden(pid: fixture.token.pid))
        XCTAssertEqual(fixture.controller.workspaceManager.worldSeq, plannedSeq)
        XCTAssertEqual(fixture.controller.workspaceManager.selectedManagedToken, focusedToken)
        XCTAssertEqual(fixture.controller.workspaceManager.pendingFocusedToken, pendingToken)
        XCTAssertEqual(
            fixture.controller.workspaceManager.activeWorkspace(on: fixture.monitor.id)?.id,
            activeWorkspaceId
        )
        let open = try XCTUnwrap(
            fixture.controller.intentLedger.openAppRevealFocusIntent(pid: fixture.token.pid)
        )
        XCTAssertEqual(open.payload.token, fixture.token)
        XCTAssertEqual(open.payload.workspaceId, fixture.workspaceId)
        XCTAssertEqual(open.payload.handleIdentity, ObjectIdentifier(fixture.handle))
    }

    func testHiddenSelectionCarriesPointerSelectionOriginIntoCompletedFocus() async throws {
        let fixture = try makeFixture(pid: 91_016, windowId: 91_116)
        let handler = makeHandler(controller: fixture.controller) { _ in true }
        fixture.controller.workspaceManager.setAppHidden(
            true,
            pid: fixture.token.pid,
            source: .service
        )

        XCTAssertTrue(handler.navigateToExplicitlySelectedWindow(
            handle: fixture.handle,
            focusOrigin: .pointerSelection
        ))
        let open = try XCTUnwrap(
            fixture.controller.intentLedger.openAppRevealFocusIntent(pid: fixture.token.pid)
        )
        XCTAssertEqual(open.intent.origin, .pointerSelection)

        fixture.controller.axEventHandler.handleAppUnhidden(
            pid: fixture.token.pid,
            source: .service
        )
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        let request = try XCTUnwrap(fixture.controller.intentLedger.activeManagedRequest)
        XCTAssertEqual(request.token, fixture.token)
        XCTAssertEqual(request.origin, .pointerSelection)
    }

    func testBarSelectionRestoresMinimizedWindowBeforeFocusing() throws {
        let fixture = try makeFixture(pid: 91_030, windowId: 91_130)
        var unminimizedWindowIds: [Int] = []
        let handler = makeHandler(
            controller: fixture.controller,
            unminimizeWindow: { window in
                unminimizedWindowIds.append(window.windowId)
                return true
            },
            unhideApplication: { _ in true }
        )
        fixture.controller.axEventHandler.updateWindowMinimizedState(true, token: fixture.token, requestRefresh: false)
        XCTAssertFalse(fixture.controller.canFocusWindow(pid: fixture.token.pid, windowId: fixture.token.windowId))

        XCTAssertTrue(handler.focusWindowFromBar(handle: fixture.handle, focusOrigin: .pointerSelection))

        XCTAssertEqual(unminimizedWindowIds, [fixture.token.windowId])
        XCTAssertEqual(fixture.controller.workspaceManager.entry(for: fixture.token)?.observedState.isMinimized, false)
    }

    func testSelectingABackgroundMinimizedWindowWaitsForOrderInBeforeFocusing() async throws {
        let fixture = try makeFixture(pid: 91_033, windowId: 91_133)
        let controller = fixture.controller
        let handler = makeHandler(controller: controller) { _ in
            XCTFail("The application is already visible")
            return false
        }
        let events = controller.axEventHandler
        XCTAssertTrue(events.updateWindowNativeWithdrawalState(true, token: fixture.token, requestRefresh: false))
        XCTAssertTrue(events.updateWindowMinimizedState(true, token: fixture.token, requestRefresh: false))

        XCTAssertTrue(handler.focusWindowFromBar(handle: fixture.handle))
        XCTAssertTrue(controller.axManager.isWindowNativeSuppressed(fixture.token))
        XCTAssertNil(controller.workspaceManager.pendingFocusedToken)

        XCTAssertTrue(events.updateWindowNativeWithdrawalState(false, token: fixture.token))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        XCTAssertFalse(controller.axManager.isWindowNativeSuppressed(fixture.token))
        XCTAssertEqual(controller.workspaceManager.pendingFocusedToken, fixture.token)
    }

    func testRestoringAHiddenMinimizedWindowWaitsForBothNotificationsInEitherOrder() async throws {
        for unhideFirst in [true, false] {
            let fixture = try makeFixture(pid: 91_036, windowId: 91_136)
            let controller = fixture.controller
            let handler = makeHandler(controller: controller) { _ in true }
            let events = controller.axEventHandler
            XCTAssertTrue(events.updateWindowNativeWithdrawalState(true, token: fixture.token, requestRefresh: false))
            XCTAssertTrue(events.updateWindowMinimizedState(true, token: fixture.token, requestRefresh: false))
            controller.workspaceManager.setAppHidden(true, pid: fixture.token.pid, source: .service)

            XCTAssertTrue(handler.focusWindowFromBar(handle: fixture.handle))
            let ledger = controller.intentLedger
            let id = try XCTUnwrap(ledger.openAppRevealFocusIntent(pid: fixture.token.pid)?.intent.id)
            for unhide in [unhideFirst, !unhideFirst] {
                if unhide {
                    events.handleAppUnhidden(pid: fixture.token.pid, source: .service)
                } else {
                    XCTAssertTrue(events.updateWindowNativeWithdrawalState(false, token: fixture.token))
                }
                await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
                if unhide == unhideFirst {
                    XCTAssertEqual(ledger.intent(id: id)?.phase, .pending)
                    XCTAssertNil(controller.workspaceManager.pendingFocusedToken)
                }
            }
            XCTAssertEqual(ledger.intent(id: id)?.phase, .confirmed)
            XCTAssertEqual(ledger.activeManagedRequest?.token, fixture.token)
        }
    }

    func testReopeningAfterAMinimizedSelectionRespectsANewerWorkspaceChoice() throws {
        let fixture = try makeFixture(pid: 91_034, windowId: 91_134)
        let controller = fixture.controller
        let handler = makeHandler(controller: controller) { _ in false }
        let events = controller.axEventHandler
        XCTAssertTrue(events.updateWindowNativeWithdrawalState(true, token: fixture.token, requestRefresh: false))
        XCTAssertFalse(handler.focusWindowFromBar(handle: fixture.handle))
        XCTAssertTrue(events.updateWindowMinimizedState(true, token: fixture.token, requestRefresh: false))
        XCTAssertTrue(handler.focusWindowFromBar(handle: fixture.handle))

        let manager = controller.workspaceManager
        let other = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertNotNil(manager.focusWorkspace(id: other))
        XCTAssertTrue(events.updateWindowNativeWithdrawalState(false, token: fixture.token))
        XCTAssertEqual(manager.activeWorkspace(on: fixture.monitor.id)?.id, other)
        XCTAssertNil(manager.pendingFocusedToken)
    }

    func testExpiredRestoreDoesNotFocusALateReopeningWindow() throws {
        let fixture = try makeFixture(pid: 91_035, windowId: 91_135)
        let controller = fixture.controller
        let handler = makeHandler(controller: controller) { _ in false }
        let events = controller.axEventHandler
        XCTAssertTrue(events.updateWindowNativeWithdrawalState(true, token: fixture.token, requestRefresh: false))
        XCTAssertTrue(events.updateWindowMinimizedState(true, token: fixture.token, requestRefresh: false))
        XCTAssertTrue(handler.focusWindowFromBar(handle: fixture.handle))
        let intent = try XCTUnwrap(controller.intentLedger.lastIntent {
            guard case let .appRevealFocus(payload) = $0.kind else { return false }
            return payload.token == fixture.token
        })

        controller.deadlineWheel.cancel(intentId: intent.id)
        events.handleIntentExpired(intent.id)
        XCTAssertTrue(events.updateWindowNativeWithdrawalState(false, token: fixture.token))
        XCTAssertEqual(controller.intentLedger.intent(id: intent.id)?.phase, .expired)
        XCTAssertNil(controller.workspaceManager.pendingFocusedToken)
    }

    func testBarSelectionLeavesWindowMinimizedWhenRestoreIsRefused() throws {
        let fixture = try makeFixture(pid: 91_031, windowId: 91_131)
        let handler = makeHandler(
            controller: fixture.controller,
            unminimizeWindow: { _ in false },
            unhideApplication: { _ in true }
        )
        fixture.controller.axEventHandler.updateWindowMinimizedState(true, token: fixture.token, requestRefresh: false)

        XCTAssertFalse(handler.focusWindowFromBar(handle: fixture.handle, focusOrigin: .pointerSelection))

        XCTAssertEqual(fixture.controller.workspaceManager.entry(for: fixture.token)?.observedState.isMinimized, true)
    }

    func testBarSelectionDoesNotRestoreWindowThatIsNotMinimized() throws {
        let fixture = try makeFixture(pid: 91_032, windowId: 91_132)
        var unminimizeCount = 0
        let handler = makeHandler(
            controller: fixture.controller,
            unminimizeWindow: { _ in
                unminimizeCount += 1
                return true
            },
            unhideApplication: { _ in true }
        )

        _ = handler.focusWindowFromBar(handle: fixture.handle, focusOrigin: .pointerSelection)

        XCTAssertEqual(unminimizeCount, 0)
    }

    func testPendingRevealCancelsWhenApplicationTerminates() throws {
        let fixture = try makeFixture(pid: 91_018, windowId: 91_118)
        let handler = makeHandler(controller: fixture.controller) { _ in false }
        fixture.controller.workspaceManager.setAppHidden(
            true,
            pid: fixture.token.pid,
            source: .service
        )

        XCTAssertTrue(handler.navigateToExplicitlySelectedWindow(handle: fixture.handle))
        let intentId = try XCTUnwrap(
            fixture.controller.intentLedger.openAppRevealFocusIntent(pid: fixture.token.pid)?.intent.id
        )

        fixture.controller.axEventHandler.handleAppTerminated(pid: fixture.token.pid)

        XCTAssertEqual(fixture.controller.intentLedger.intent(id: intentId)?.phase, .cancelled)
        XCTAssertNil(fixture.controller.intentLedger.openAppRevealFocusIntent(pid: fixture.token.pid))
        XCTAssertNil(fixture.controller.workspaceManager.handle(for: fixture.token))
        XCTAssertFalse(fixture.controller.workspaceManager.isAppHidden(pid: fixture.token.pid))
    }

    func testNewestExplicitRevealWins() {
        let ledger = IntentLedger()
        let firstToken = WindowToken(pid: 91_003, windowId: 91_103)
        let secondToken = WindowToken(pid: 91_004, windowId: 91_104)
        let first = ledger.beginAppRevealFocus(
            token: firstToken,
            workspaceId: UUID(),
            handleIdentity: ObjectIdentifier(WindowHandle(id: firstToken)),
            pendingApps: [firstToken.pid: 2],
            focusFingerprint: emptyFocusFingerprint()
        )
        let second = ledger.beginAppRevealFocus(
            token: secondToken,
            workspaceId: UUID(),
            handleIdentity: ObjectIdentifier(WindowHandle(id: secondToken)),
            pendingApps: [secondToken.pid: 4],
            focusFingerprint: emptyFocusFingerprint()
        )

        XCTAssertEqual(ledger.intent(id: first.id)?.phase, .superseded)
        XCTAssertEqual(ledger.intent(id: second.id)?.phase, .pending)
        XCTAssertNil(ledger.openAppRevealFocusIntent(pid: firstToken.pid))
        XCTAssertEqual(ledger.openAppRevealFocusIntent(pid: secondToken.pid)?.intent.id, second.id)
    }

    func testAggregateRevealDrainsEveryHiddenApplicationBeforeConfirmation() throws {
        let ledger = IntentLedger()
        let firstToken = WindowToken(pid: 91_020, windowId: 91_120)
        let secondPID: pid_t = 91_021
        let intent = ledger.beginAppRevealFocus(
            token: firstToken,
            workspaceId: UUID(),
            handleIdentity: ObjectIdentifier(WindowHandle(id: firstToken)),
            pendingApps: [firstToken.pid: 2, secondPID: 8],
            focusFingerprint: emptyFocusFingerprint()
        )

        XCTAssertEqual(
            ledger.drainAppRevealFocus(
                intentId: intent.id,
                pid: firstToken.pid,
                appVisibilityGeneration: 3
            ),
            .awaitingApps
        )
        XCTAssertNil(ledger.openAppRevealFocusIntent(pid: firstToken.pid))
        XCTAssertEqual(ledger.openAppRevealFocusIntent(pid: secondPID)?.intent.id, intent.id)
        let pendingIntent = try XCTUnwrap(ledger.intent(id: intent.id))
        guard case let .appRevealFocus(pendingPayload) = pendingIntent.kind else {
            return XCTFail("Expected app reveal payload")
        }
        XCTAssertEqual(
            pendingPayload.coordinatedAppGenerations,
            [firstToken.pid: 2, secondPID: 8]
        )
        XCTAssertEqual(pendingPayload.pendingAppPIDs, [secondPID])
        XCTAssertNil(ledger.confirmAppRevealFocus(intentId: intent.id))
        XCTAssertEqual(ledger.intent(id: intent.id)?.phase, .pending)

        XCTAssertEqual(
            ledger.drainAppRevealFocus(
                intentId: intent.id,
                pid: secondPID,
                appVisibilityGeneration: 9
            ),
            .ready
        )
        XCTAssertNotNil(ledger.confirmAppRevealFocus(intentId: intent.id))
        XCTAssertEqual(ledger.intent(id: intent.id)?.phase, .confirmed)
    }

    func testAggregateRevealExpiryRemovesEveryPendingApplicationLookup() {
        let ledger = IntentLedger()
        let token = WindowToken(pid: 91_025, windowId: 91_125)
        let secondPID: pid_t = 91_026
        let intent = ledger.beginAppRevealFocus(
            token: token,
            workspaceId: UUID(),
            handleIdentity: ObjectIdentifier(WindowHandle(id: token)),
            pendingApps: [token.pid: 2, secondPID: 4],
            focusFingerprint: emptyFocusFingerprint()
        )

        XCTAssertNotNil(ledger.markExpired(id: intent.id))

        XCTAssertEqual(ledger.intent(id: intent.id)?.phase, .expired)
        XCTAssertNil(ledger.openAppRevealFocusIntent(pid: token.pid))
        XCTAssertNil(ledger.openAppRevealFocusIntent(pid: secondPID))
    }

    func testExternalOrOwnedFocusFingerprintChangeRejectsRevealContinuation() throws {
        for ownedSurface in [false, true] {
            let fixture = try makeFixture(pid: ownedSurface ? 91_032 : 91_005, windowId: ownedSurface ? 91_132 : 91_105)
            let handler = makeHandler(controller: fixture.controller) { _ in true }
            fixture.controller.workspaceManager.setAppHidden(
                true,
                pid: fixture.token.pid,
                source: .service
            )
            XCTAssertTrue(handler.navigateToExplicitlySelectedWindow(handle: fixture.handle))
            let intentId = try XCTUnwrap(
                fixture.controller.intentLedger.openAppRevealFocusIntent(pid: fixture.token.pid)?.intent.id
            )
            if ownedSurface {
                XCTAssertTrue(fixture.controller.workspaceManager.recordOwnedSurfaceFocus())
            } else {
                _ = fixture.controller.workspaceManager.recordExternalFocus(pid: 99_999, windowId: 99_999)
            }
            fixture.controller.workspaceManager.setAppHidden(
                false,
                pid: fixture.token.pid,
                source: .service
            )

            XCTAssertFalse(handler.completeAppRevealFocus(intentId: intentId))
            XCTAssertEqual(fixture.controller.intentLedger.intent(id: intentId)?.phase, .cancelled)
        }
    }

    func testClosedTargetRejectsRevealContinuation() throws {
        let fixture = try makeFixture(pid: 91_006, windowId: 91_106)
        let handler = makeHandler(controller: fixture.controller) { _ in true }
        fixture.controller.workspaceManager.setAppHidden(
            true,
            pid: fixture.token.pid,
            source: .service
        )
        XCTAssertTrue(handler.navigateToExplicitlySelectedWindow(handle: fixture.handle))
        let intentId = try XCTUnwrap(
            fixture.controller.intentLedger.openAppRevealFocusIntent(pid: fixture.token.pid)?.intent.id
        )
        _ = fixture.controller.workspaceManager.removeWindow(
            pid: fixture.token.pid,
            windowId: fixture.token.windowId
        )
        fixture.controller.workspaceManager.setAppHidden(
            false,
            pid: fixture.token.pid,
            source: .service
        )

        XCTAssertFalse(handler.completeAppRevealFocus(intentId: intentId))
        XCTAssertEqual(fixture.controller.intentLedger.intent(id: intentId)?.phase, .cancelled)
    }

    func testRevealFocusFingerprintRekeysOnlyExactExternalOwner() {
        let oldToken = WindowToken(pid: 91_033, windowId: 91_133)
        let newToken = WindowToken(pid: oldToken.pid, windowId: 91_134)
        let unrelatedToken = WindowToken(pid: oldToken.pid, windowId: 91_135)
        var exact = AppRevealFocusFingerprint(
            selectedManagedToken: nil,
            pendingFocusedToken: nil,
            pendingFocusedWorkspaceId: nil,
            nativeFocusOwner: .external(pid: oldToken.pid, windowId: oldToken.windowId),
            interactionMonitorId: nil,
            activeWorkspaceIdsByMonitor: [:]
        )
        var unrelated = AppRevealFocusFingerprint(
            selectedManagedToken: nil,
            pendingFocusedToken: nil,
            pendingFocusedWorkspaceId: nil,
            nativeFocusOwner: .external(pid: unrelatedToken.pid, windowId: unrelatedToken.windowId),
            interactionMonitorId: nil,
            activeWorkspaceIdsByMonitor: [:]
        )

        exact.rekey(from: oldToken, to: newToken)
        unrelated.rekey(from: oldToken, to: newToken)

        XCTAssertEqual(exact.nativeFocusOwner, .external(pid: newToken.pid, windowId: newToken.windowId))
        XCTAssertEqual(
            unrelated.nativeFocusOwner,
            .external(pid: unrelatedToken.pid, windowId: unrelatedToken.windowId)
        )
    }

    func testNewerWorkspaceSelectionRejectsRevealContinuation() throws {
        let fixture = try makeFixture(pid: 91_010, windowId: 91_110)
        let handler = makeHandler(controller: fixture.controller) { _ in true }
        fixture.controller.workspaceManager.setAppHidden(
            true,
            pid: fixture.token.pid,
            source: .service
        )
        XCTAssertTrue(handler.navigateToExplicitlySelectedWindow(handle: fixture.handle))
        let intentId = try XCTUnwrap(
            fixture.controller.intentLedger.openAppRevealFocusIntent(pid: fixture.token.pid)?.intent.id
        )
        let otherWorkspaceId = try XCTUnwrap(
            fixture.controller.workspaceManager.workspaceId(for: "2", createIfMissing: true)
        )
        XCTAssertNotNil(fixture.controller.workspaceManager.focusWorkspace(id: otherWorkspaceId))
        fixture.controller.workspaceManager.setAppHidden(
            false,
            pid: fixture.token.pid,
            source: .service
        )

        XCTAssertFalse(handler.completeAppRevealFocus(intentId: intentId))
        XCTAssertEqual(fixture.controller.intentLedger.intent(id: intentId)?.phase, .cancelled)
        XCTAssertEqual(
            fixture.controller.workspaceManager.activeWorkspace(on: fixture.monitor.id)?.id,
            otherWorkspaceId
        )
    }

    func testHiddenNativeFullscreenSelectionRequestsAndCompletesReveal() throws {
        let fixture = try makeFixture(pid: 91_011, windowId: 91_111)
        let handler = makeHandler(controller: fixture.controller) { _ in true }
        XCTAssertTrue(
            fixture.controller.workspaceManager.requestNativeFullscreenEnter(
                fixture.token,
                in: fixture.workspaceId
            )
        )
        XCTAssertTrue(fixture.controller.workspaceManager.markNativeFullscreenSuspended(fixture.token))
        fixture.controller.workspaceManager.setAppHidden(
            true,
            pid: fixture.token.pid,
            source: .service
        )

        XCTAssertTrue(handler.navigateToExplicitlySelectedWindow(handle: fixture.handle))
        let intentId = try XCTUnwrap(
            fixture.controller.intentLedger.openAppRevealFocusIntent(pid: fixture.token.pid)?.intent.id
        )
        fixture.controller.workspaceManager.setAppHidden(
            false,
            pid: fixture.token.pid,
            source: .service
        )

        XCTAssertTrue(handler.completeAppRevealFocus(intentId: intentId))
        XCTAssertEqual(fixture.controller.intentLedger.intent(id: intentId)?.phase, .confirmed)
    }

    private struct Fixture {
        let controller: WMController
        let monitor: Monitor
        let workspaceId: WorkspaceDescriptor.ID
        let token: WindowToken
        let handle: WindowHandle
    }

    private func makeFixture(pid: pid_t, windowId: Int) throws -> Fixture {
        let settings = makeSettingsStore()
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        let monitor = Monitor(
            id: .init(displayId: 91_000),
            displayId: 91_000,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 860),
            hasNotch: false,
            name: "App Reveal Focus Test"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        controller.enableNiriLayout()
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(
                element: AXUIElementCreateApplication(pid),
                windowId: windowId
            ),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
        _ = controller.niriEngine?.addWindow(token: token, to: workspaceId, afterSelection: nil)
        let handle = try XCTUnwrap(controller.workspaceManager.handle(for: token))
        return Fixture(
            controller: controller,
            monitor: monitor,
            workspaceId: workspaceId,
            token: token,
            handle: handle
        )
    }

    private func makeHandler(
        controller: WMController,
        unminimizeWindow: @escaping (AXWindowRef) -> Bool = { _ in true },
        unhideApplication: @escaping (pid_t) -> Bool
    ) -> WindowActionHandler {
        WindowActionHandler(
            controller: controller,
            visibleOwnedWindowsProvider: { [] },
            frontOwnedWindow: { _ in },
            requestApplicationUnhide: { pid in
                unhideApplication(pid) ? .requestReportedSent : .requestReportedNotSent
            },
            unminimizeWindow: unminimizeWindow
        )
    }

    private func assertOrdered(
        _ fragments: [String],
        in text: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var cursor = text.startIndex
        for fragment in fragments {
            guard let range = text.range(of: fragment, range: cursor ..< text.endIndex) else {
                XCTFail("Missing ordered fragment: \(fragment)\n\(text)", file: file, line: line)
                return
            }
            cursor = range.upperBound
        }
    }

    private func emptyFocusFingerprint() -> AppRevealFocusFingerprint {
        AppRevealFocusFingerprint(
            selectedManagedToken: nil,
            pendingFocusedToken: nil,
            pendingFocusedWorkspaceId: nil,
            nativeFocusOwner: .none,
            interactionMonitorId: nil,
            activeWorkspaceIdsByMonitor: [:]
        )
    }

    private func makeSettingsStore() -> SettingsStore {
        let root = TestTemporaryDirectory.make(prefix: "PomniAppRevealFocusTests")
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
