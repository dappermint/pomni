// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import Pomni
import XCTest

@MainActor
final class FocusWithoutRaiseTests: XCTestCase {
    private enum FocusOperation: Equatable {
        case activate(pid_t)
        case focus(WindowToken)
        case submittedFocus(WindowToken)
        case deactivate(WindowToken)
        case activateSameApp(WindowToken)
        case raise
        case order(UInt32)
    }

    private final class ExpiryRecordingSink: EventIntakeSink {
        var expired: [(intentId: IntentID, generation: UInt64)] = []

        func handleIntakeEvent(_ stamped: StampedIntakeEvent) {
            guard case let .intentExpired(intentId, generation) = stamped.event else { return }
            expired.append((intentId, generation))
        }
    }

    private final class FocusRecorder {
        var operations: [FocusOperation] = []
        var deactivateSucceeds = true
        var activateSameAppSucceeds = true
        var onActivateSameApp: ((WindowToken) -> Void)?
        var queuedRaises: [(job: RunLoopJob, completion: @MainActor @Sendable () -> Void)] = []
        var workerAvailable = true
        var coverage: Bool?
        var coverageQueries: [(windowId: UInt32, candidates: Set<UInt32>)] = []
        var heldFocusCompletions: [@MainActor () -> Void]?
    }

    func testSameAppHandoffUsesDedicatedPhaseAndDoesNotConsumeRetryBudget() throws {
        let ledger = IntentLedger()
        let workspaceId = WorkspaceDescriptor.ID()
        let sourceToken = WindowToken(pid: 820_001, windowId: 820_101)
        let targetToken = WindowToken(pid: sourceToken.pid, windowId: 820_102)
        let initial = ledger.beginManagedRequest(
            token: targetToken,
            workspaceId: workspaceId,
            origin: .primaryNavigation
        )
        ledger.beginManagedFocusRetryRuntimeCapture()

        let staged = try XCTUnwrap(ledger.beginSameAppActivationHandoff(
            requestId: initial.requestId,
            sourceToken: sourceToken
        ))

        XCTAssertEqual(
            staged.phase,
            .awaitingSameAppActivation(sourceToken: sourceToken)
        )
        XCTAssertEqual(staged.retryCount, 0)
        XCTAssertNil(ledger.recordRetry(
            requestId: staged.requestId,
            source: .focusedWindowChanged,
            retryLimit: 5
        ))

        let completed = try XCTUnwrap(ledger.completeSameAppActivationHandoff(
            requestId: staged.requestId
        ))
        ledger.endManagedFocusRetryRuntimeCapture()

        XCTAssertEqual(completed.phase, .awaitingConfirmation)
        XCTAssertEqual(completed.retryCount, 0)
        XCTAssertEqual(ledger.managedFocusRetryRuntimeSnapshot().attempts, 0)
        XCTAssertEqual(ledger.managedFocusRetryRuntimeSnapshot().deadlineRearms, 0)
    }

    func testSameAppHandoffArmsItsOwnDeadlineThenTheSettleDeadline() throws {
        let intake = EventIntake()
        let sink = ExpiryRecordingSink()
        intake.open(sink: sink)
        defer { intake.close() }
        let start = ContinuousClock().now
        let resolution = ContinuousClock().minimumResolution
        var now = start
        let wheel = DeadlineWheel()
        wheel.clock = { now }
        wheel.sleepUntil = { _ in throw CancellationError() }
        defer { wheel.stop() }
        let ledger = IntentLedger()
        ledger.deadlineWheel = wheel
        let sourceToken = WindowToken(pid: 820_003, windowId: 820_301)
        let request = ledger.beginManagedRequest(
            token: WindowToken(pid: sourceToken.pid, windowId: 820_302),
            workspaceId: WorkspaceDescriptor.ID(),
            origin: .primaryNavigation
        )
        _ = try XCTUnwrap(ledger.beginSameAppActivationHandoff(
            requestId: request.requestId,
            sourceToken: sourceToken
        ))

        func expire(at instant: ContinuousClock.Instant) -> [(intentId: IntentID, generation: UInt64)] {
            now = instant
            wheel.tick()
            intake.drainNow()
            defer { sink.expired.removeAll() }
            return sink.expired
        }

        let handoffDeadline = start + IntentLedger.sameAppActivationHandoffDeadline
        XCTAssertTrue(expire(at: handoffDeadline - resolution).isEmpty)
        let handoffExpiry = expire(at: handoffDeadline)
        XCTAssertEqual(handoffExpiry.map(\.intentId), [request.requestId])
        let generation = try XCTUnwrap(handoffExpiry.first?.generation)
        XCTAssertTrue(wheel.consumeExpiration(intentId: request.requestId, generation: generation))

        _ = try XCTUnwrap(ledger.completeSameAppActivationHandoff(requestId: request.requestId))
        let settleDeadline = handoffDeadline + IntentLedger.activationSettleDeadline
        XCTAssertTrue(expire(at: settleDeadline - resolution).isEmpty)
        XCTAssertEqual(expire(at: settleDeadline).map(\.intentId), [request.requestId])
    }

    func testStrongerOriginPromotesSameAppHandoffToConfirmationPhase() throws {
        let origins: [ManagedFocusOrigin] = [.keyboardOrProgrammatic]

        for origin in origins {
            let ledger = IntentLedger()
            let workspaceId = WorkspaceDescriptor.ID()
            let sourceToken = WindowToken(pid: 820_002, windowId: 820_201)
            let targetToken = WindowToken(pid: sourceToken.pid, windowId: 820_202)
            let initial = ledger.beginManagedRequest(
                token: targetToken,
                workspaceId: workspaceId,
                origin: .primaryNavigation
            )
            _ = try XCTUnwrap(ledger.beginSameAppActivationHandoff(
                requestId: initial.requestId,
                sourceToken: sourceToken
            ))

            let promoted = ledger.beginManagedRequest(
                token: targetToken,
                workspaceId: workspaceId,
                origin: origin
            )

            XCTAssertEqual(promoted.requestId, initial.requestId)
            XCTAssertEqual(promoted.origin, origin)
            XCTAssertEqual(promoted.phase, .awaitingConfirmation)
        }
    }

    func testSameAppHandoffSourceRekeyPreservesSamePIDAndCancelsCrossPID() throws {
        let workspaceId = WorkspaceDescriptor.ID()
        let source = WindowToken(pid: 820_002, windowId: 820_231)
        let target = WindowToken(pid: source.pid, windowId: 820_232)
        let samePIDSource = WindowToken(pid: source.pid, windowId: 820_233)
        let samePIDLedger = IntentLedger()
        let samePIDRequest = samePIDLedger.beginManagedRequest(
            token: target,
            workspaceId: workspaceId,
            origin: .primaryNavigation
        )
        _ = try XCTUnwrap(samePIDLedger.beginSameAppActivationHandoff(
            requestId: samePIDRequest.requestId,
            sourceToken: source
        ))

        samePIDLedger.rekeyManagedRequest(from: source, to: samePIDSource)

        XCTAssertEqual(samePIDLedger.activeManagedRequest?.requestId, samePIDRequest.requestId)
        XCTAssertEqual(samePIDLedger.activeManagedRequest?.token, target)
        XCTAssertEqual(
            samePIDLedger.activeManagedRequest?.phase,
            .awaitingSameAppActivation(sourceToken: samePIDSource)
        )

        let crossPIDLedger = IntentLedger()
        let deadlineWheel = DeadlineWheel()
        crossPIDLedger.deadlineWheel = deadlineWheel
        let crossPIDRequest = crossPIDLedger.beginManagedRequest(
            token: target,
            workspaceId: workspaceId,
            origin: .primaryNavigation
        )
        _ = try XCTUnwrap(crossPIDLedger.beginSameAppActivationHandoff(
            requestId: crossPIDRequest.requestId,
            sourceToken: source
        ))
        let deadlineGeneration = deadlineWheel.schedule(
            intentId: crossPIDRequest.requestId,
            after: .seconds(10)
        )

        crossPIDLedger.rekeyManagedRequest(
            from: source,
            to: WindowToken(pid: source.pid + 1, windowId: source.windowId)
        )

        XCTAssertNil(crossPIDLedger.activeManagedRequest)
        XCTAssertEqual(crossPIDLedger.intent(id: crossPIDRequest.requestId)?.phase, .cancelled)
        XCTAssertFalse(deadlineWheel.consumeExpiration(
            intentId: crossPIDRequest.requestId,
            generation: deadlineGeneration
        ))
    }

    func testGestureReversalSupersedesUnconfirmedCrossAppFocus() throws {
        let fixture = try makeFixture()
        let controller = fixture.controller
        let manager = controller.workspaceManager
        let workspace = fixture.workspaceId
        let source = addWindow(pid: 820_002, windowId: 820_241, to: workspace, controller: controller)
        let destination = addWindow(pid: 820_003, windowId: 820_242, to: workspace, controller: controller)
        setFocused(source, in: workspace, controller: controller)
        fixture.recorder.heldFocusCompletions = []
        fixture.recorder.operations.removeAll()

        func land(on token: WindowToken) {
            controller.mouseEventHandler.focusViewportSelectionAfterGesture(
                NiriWindow(token: token), in: workspace, orientation: .horizontal
            )
        }

        land(on: source)
        XCTAssertTrue(fixture.recorder.operations.isEmpty)
        land(on: destination)
        let outgoing = try XCTUnwrap(controller.intentLedger.activeManagedRequest)
        XCTAssertEqual(outgoing.token, destination)
        XCTAssertEqual(manager.selectedManagedToken, source)
        XCTAssertEqual(manager.pendingFocusedToken, destination)
        fixture.recorder.operations.removeAll()
        land(on: destination)
        XCTAssertTrue(fixture.recorder.operations.isEmpty)
        XCTAssertEqual(controller.intentLedger.activeManagedRequest?.requestId, outgoing.requestId)

        land(on: source)
        let reversal = try XCTUnwrap(controller.intentLedger.activeManagedRequest)
        XCTAssertEqual(reversal.token, source)
        XCTAssertEqual(manager.pendingFocusedToken, source)
        XCTAssertNotEqual(reversal.requestId, outgoing.requestId)
        XCTAssertFalse(manager.confirmManagedFocus(
            destination, in: workspace, activateWorkspaceOnMonitor: false, requestId: outgoing.requestId
        ))
        XCTAssertEqual(manager.selectedManagedToken, source)
        XCTAssertEqual(manager.pendingFocusedToken, source)
    }

    func testDeferredRetryRaisesAfterImmediateFocusAndProbesOnlyAfterWorkerCompletion() throws {
        for sameApp in [false, true] {
            let fixture = try makeFixture()
            let source = addWindow(
                pid: 830_001,
                windowId: 830_101,
                to: fixture.workspaceId,
                controller: fixture.controller
            )
            let target = addWindow(
                pid: sameApp ? source.pid : source.pid + 1,
                windowId: 830_102, to: fixture.workspaceId, controller: fixture.controller
            )
            setFocused(source, in: fixture.workspaceId, controller: fixture.controller)
            let request = try XCTUnwrap(fixture.controller.focusWindow(
                target, raisesWindow: false, defersRetryRaise: true
            ))
            XCTAssertEqual(fixture.recorder.operations, [.submittedFocus(target)])
            XCTAssertEqual(fixture.recorder.queuedRaises.count, sameApp ? 1 : 0)
            fixture.recorder.operations.removeAll()
            var probes = 0
            fixture.controller.hasStartedServices = true
            fixture.controller.factResolver.factProvider = { _ in probes += 1
                return nil
            }

            fixture.controller.axEventHandler.handleIntentExpired(request.requestId)
            fixture.controller.axEventHandler.handleIntentExpired(request.requestId)

            XCTAssertEqual(fixture.recorder.operations, sameApp ? [] : [.submittedFocus(target)])
            XCTAssertEqual(fixture.recorder.queuedRaises.count, 1)
            XCTAssertEqual(probes, 0)
            XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, source)
            let queued = try XCTUnwrap(fixture.recorder.queuedRaises.first)
            queued.completion()
            queued.completion()
            XCTAssertEqual(probes, 1)
            XCTAssertFalse(fixture.recorder.operations.contains(.raise))
            fixture.recorder.operations.removeAll()

            fixture.controller.axEventHandler.handleIntentExpired(request.requestId)

            XCTAssertEqual(fixture.recorder.operations, [.submittedFocus(target)])
            XCTAssertEqual(fixture.recorder.queuedRaises.count, 2)
            XCTAssertEqual(probes, 1)
        }
    }

    func testDeferredRetryNativeConfirmationCancelsWorkerWithoutDelayingBorderOwnership() throws {
        for immediate in [false, true] {
            let fixture = try makeFixture()
            let target = addWindow(
                pid: 830_003,
                windowId: 830_103,
                to: fixture.workspaceId,
                controller: fixture.controller
            )
            if immediate {
                let source = addWindow(
                    pid: target.pid,
                    windowId: 830_113,
                    to: fixture.workspaceId,
                    controller: fixture.controller
                )
                setFocused(source, in: fixture.workspaceId, controller: fixture.controller)
            }
            let request = try XCTUnwrap(fixture.controller.focusWindow(
                target, raisesWindow: false, defersRetryRaise: true
            ))
            if !immediate {
                fixture.controller.axEventHandler.handleIntentExpired(request.requestId)
            }
            XCTAssertEqual(fixture.recorder.queuedRaises.count, 1)
            let queued = try XCTUnwrap(fixture.recorder.queuedRaises.first)
            let entry = try XCTUnwrap(fixture.controller.workspaceManager.entry(for: target))
            fixture.controller.axEventHandler.handleManagedAppActivation(
                entry: entry, isWorkspaceActive: true, appFullscreen: false, activeRequestId: request.requestId
            )
            XCTAssertTrue(queued.job.isCancelled)
            XCTAssertNil(fixture.controller.intentLedger.activeManagedRequest)
            XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, target)
            var probes = 0
            fixture.controller.hasStartedServices = true
            fixture.controller.factResolver.factProvider = { _ in probes += 1
                return nil
            }
            queued.completion()
            XCTAssertEqual(probes, 0)
        }
    }

    func testDeferredRetrySupersededOrReissuedRequestRejectsOldWorkerCompletion() throws {
        for immediate in [false, true] {
            for sameWindow in [false, true] {
                try assertSupersededOrReissuedRequestRejectsOldWorkerCompletion(
                    immediate: immediate,
                    sameWindow: sameWindow
                )
            }
        }
    }

    private func assertSupersededOrReissuedRequestRejectsOldWorkerCompletion(
        immediate: Bool,
        sameWindow: Bool
    ) throws {
        let fixture = try makeFixture()
        let target = addWindow(
            pid: 830_004,
            windowId: 830_104,
            to: fixture.workspaceId,
            controller: fixture.controller
        )
        let other = addWindow(
            pid: immediate ? target.pid : 830_005,
            windowId: 830_105,
            to: fixture.workspaceId,
            controller: fixture.controller
        )
        if immediate {
            let source = addWindow(
                pid: target.pid,
                windowId: 830_114,
                to: fixture.workspaceId,
                controller: fixture.controller
            )
            setFocused(source, in: fixture.workspaceId, controller: fixture.controller)
        }
        let first = try XCTUnwrap(fixture.controller.focusWindow(
            target, raisesWindow: false, defersRetryRaise: true
        ))
        if !immediate {
            fixture.controller.axEventHandler.handleIntentExpired(first.requestId)
        }
        let old = try XCTUnwrap(fixture.recorder.queuedRaises.first)
        let current = try XCTUnwrap(fixture.controller.focusWindow(
            sameWindow ? target : other, raisesWindow: false, defersRetryRaise: true
        ))
        XCTAssertTrue(old.job.isCancelled)
        if !immediate {
            fixture.controller.axEventHandler.handleIntentExpired(current.requestId)
        }
        XCTAssertEqual(fixture.recorder.queuedRaises.count, 2)
        var probes = 0
        fixture.controller.hasStartedServices = true
        fixture.controller.factResolver.factProvider = { _ in probes += 1
            return nil
        }
        old.completion()
        XCTAssertEqual(probes, 0)
        XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.requestId, current.requestId)
        fixture.recorder.queuedRaises[1].completion()
        XCTAssertEqual(probes, 1)
    }

    func testDeferredRetryUnavailableWorkerStillProbesWithoutMainThreadRaise() throws {
        for immediate in [false, true] {
            let fixture = try makeFixture()
            fixture.recorder.workerAvailable = false
            let target = addWindow(
                pid: 830_006,
                windowId: 830_106,
                to: fixture.workspaceId,
                controller: fixture.controller
            )
            if immediate {
                let source = addWindow(
                    pid: target.pid,
                    windowId: 830_116,
                    to: fixture.workspaceId,
                    controller: fixture.controller
                )
                setFocused(source, in: fixture.workspaceId, controller: fixture.controller)
            }
            var probes = 0
            fixture.controller.hasStartedServices = true
            fixture.controller.factResolver.factProvider = { _ in probes += 1
                return nil
            }
            let request = try XCTUnwrap(fixture.controller.focusWindow(
                target, raisesWindow: false, defersRetryRaise: true
            ))
            if !immediate {
                XCTAssertEqual(probes, 0)
                fixture.recorder.operations.removeAll()
                fixture.controller.axEventHandler.handleIntentExpired(request.requestId)
            }
            XCTAssertEqual(fixture.recorder.operations, [.submittedFocus(target)])
            XCTAssertEqual(probes, 1)
            XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.requestId, request.requestId)
            XCTAssertTrue(fixture.recorder.queuedRaises.isEmpty)
        }
    }

    func testSkippingInitialRaiseFocusesExactWindowWithoutActivationAndFullRetry() throws {
        for sameApp in [false, true] {
            let fixture = try makeFixture()
            let source = addWindow(
                pid: 820_050,
                windowId: 820_150,
                to: fixture.workspaceId,
                controller: fixture.controller
            )
            let target = addWindow(
                pid: sameApp ? source.pid : source.pid + 1,
                windowId: 820_151,
                to: fixture.workspaceId,
                controller: fixture.controller
            )
            setFocused(source, in: fixture.workspaceId, controller: fixture.controller)
            fixture.recorder.operations.removeAll()

            let request = try XCTUnwrap(fixture.controller.focusWindow(target, raisesWindow: false))

            XCTAssertEqual(fixture.recorder.operations, [.submittedFocus(target)])
            XCTAssertEqual(request.origin, .keyboardOrProgrammatic)
            XCTAssertEqual(request.phase, .awaitingConfirmation)
            XCTAssertEqual(fixture.controller.workspaceManager.pendingFocusedToken, target)
            XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, source)
            fixture.recorder.operations.removeAll()

            fixture.controller.axEventHandler.handleIntentExpired(request.requestId)

            XCTAssertEqual(fixture.recorder.operations, [.focus(target), .raise])
        }
    }

    func testSkippingInitialRaiseRetainsNativeConfirmationAndBorderOwnership() throws {
        let fixture = try makeFixture()
        let target = addWindow(
            pid: 820_052,
            windowId: 820_152,
            to: fixture.workspaceId,
            controller: fixture.controller
        )
        let request = try XCTUnwrap(fixture.controller.focusWindow(target, raisesWindow: false))
        let entry = try XCTUnwrap(fixture.controller.workspaceManager.entry(for: target))
        fixture.recorder.operations.removeAll()

        fixture.controller.axEventHandler.handleManagedAppActivation(
            entry: entry,
            isWorkspaceActive: true,
            appFullscreen: false,
            activeRequestId: request.requestId
        )

        XCTAssertNil(fixture.controller.intentLedger.activeManagedRequest)
        XCTAssertNil(fixture.controller.workspaceManager.pendingFocusedToken)
        XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, target)
        fixture.controller.axEventHandler.handleIntentExpired(request.requestId)
        fixture.controller.retryManagedFocusFronting(request)
        XCTAssertTrue(fixture.recorder.operations.isEmpty)
    }

    func testSkippingInitialRaiseCannotReviveStaleSupersededOrCancelledRetry() throws {
        let fixture = try makeFixture()
        let first = addWindow(
            pid: 820_053,
            windowId: 820_153,
            to: fixture.workspaceId,
            controller: fixture.controller
        )
        let replacement = addWindow(
            pid: 820_054,
            windowId: 820_154,
            to: fixture.workspaceId,
            controller: fixture.controller
        )
        let firstRequest = try XCTUnwrap(fixture.controller.focusWindow(first, raisesWindow: false))
        let staleGeneration = fixture.controller.deadlineWheel.schedule(
            intentId: firstRequest.requestId,
            after: .seconds(10)
        )
        _ = fixture.controller.deadlineWheel.schedule(intentId: firstRequest.requestId, after: .seconds(10))
        fixture.recorder.operations.removeAll()

        fixture.controller.axEventHandler.handleIntentExpired(
            firstRequest.requestId,
            deadlineGeneration: staleGeneration
        )

        XCTAssertTrue(fixture.recorder.operations.isEmpty)
        XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.requestId, firstRequest.requestId)
        let replacementRequest = try XCTUnwrap(fixture.controller.focusWindow(replacement, raisesWindow: false))
        fixture.recorder.operations.removeAll()

        fixture.controller.axEventHandler.handleIntentExpired(firstRequest.requestId)
        fixture.controller.retryManagedFocusFronting(firstRequest)

        XCTAssertTrue(fixture.recorder.operations.isEmpty)
        XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.requestId, replacementRequest.requestId)
        _ = fixture.controller.cancelManagedFocusRequest(replacementRequest)
        fixture.controller.axEventHandler.handleIntentExpired(replacementRequest.requestId)
        fixture.controller.retryManagedFocusFronting(replacementRequest)
        XCTAssertTrue(fixture.recorder.operations.isEmpty)
        XCTAssertNil(fixture.controller.intentLedger.activeManagedRequest)
    }

    func testFocusOnlyPreservesHiddenLockAndForeignTransientGates() throws {
        enum Gate {
            case hidden
            case lockScreen
            case foreignTransient
        }

        for gate in [Gate.hidden, .lockScreen, .foreignTransient] {
            let fixture = try makeFixture()
            let target = addWindow(
                pid: 820_021,
                windowId: 820_121,
                to: fixture.workspaceId,
                controller: fixture.controller
            )
            switch gate {
            case .hidden:
                fixture.controller.workspaceManager.setAppHidden(true, pid: target.pid, source: .ax)
            case .lockScreen:
                fixture.controller.isLockScreenActive = true
            case .foreignTransient:
                fixture.controller.focusPolicyEngine.beginLease(
                    owner: .foreignTransientUI,
                    reason: "test",
                    duration: nil
                )
            }

            fixture.controller.focusWindow(target, origin: .primaryNavigation)

            XCTAssertTrue(fixture.recorder.operations.isEmpty, "gate=\(gate)")
        }
    }

    private func makeFixture(
        raiseOnMouseFocus: Bool = false
    ) throws -> (
        controller: WMController,
        workspaceId: WorkspaceDescriptor.ID,
        recorder: FocusRecorder
    ) {
        let recorder = FocusRecorder()
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "PomniFocusWithoutRaiseTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { recorder.operations.append(.activate($0)) },
                focusSpecificWindow: { pid, windowId, _ in
                    recorder.operations.append(.focus(WindowToken(pid: pid, windowId: Int(windowId))))
                },
                submitFocusSpecificWindow: { pid, windowId, _ in
                    recorder.operations.append(.submittedFocus(WindowToken(pid: pid, windowId: Int(windowId))))
                },
                afterSubmittedFocus: { work in
                    if recorder.heldFocusCompletions != nil {
                        recorder.heldFocusCompletions?.append(work)
                    } else {
                        work()
                    }
                },
                deactivateSameAppWindow: { pid, windowId in
                    recorder.operations.append(.deactivate(WindowToken(pid: pid, windowId: Int(windowId))))
                    return recorder.deactivateSucceeds
                },
                activateAndFocusSameAppWindow: { pid, windowId, _ in
                    let token = WindowToken(pid: pid, windowId: Int(windowId))
                    recorder.operations.append(.activateSameApp(token))
                    recorder.onActivateSameApp?(token)
                    return recorder.activateSameAppSucceeds
                },
                raiseWindow: { _ in recorder.operations.append(.raise) },
                orderWindow: { recorder.operations.append(.order($0)) },
                hasOverlappingWindowsAbove: { windowId, candidates, _ in
                    recorder.coverageQueries.append((windowId, candidates))
                    return recorder.coverage
                },
                enqueueRetryRaise: { _, _, job, _, completion in
                    guard recorder.workerAvailable else { return false }
                    recorder.queuedRaises.append((job, completion))
                    return true
                }
            )
        )
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.settings.focus.raiseOnMouseFocus = raiseOnMouseFocus
        return (controller, workspaceId, recorder)
    }

    private func addWindow(
        pid: pid_t,
        windowId: Int,
        to workspaceId: WorkspaceDescriptor.ID,
        controller: WMController,
        mode: TrackedWindowMode = .tiling
    ) -> WindowToken {
        controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId,
            mode: mode
        )
    }

    private func setFocused(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        controller: WMController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            controller.workspaceManager.confirmManagedFocus(
                token,
                in: workspaceId,
                activateWorkspaceOnMonitor: false
            ),
            file: file,
            line: line
        )
    }
}
