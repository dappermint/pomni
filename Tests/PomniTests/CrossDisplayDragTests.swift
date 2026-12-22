// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import Pomni
import XCTest

@MainActor
final class CrossDisplayDragTests: XCTestCase {
    @MainActor
    struct Fixture {
        let controller: WMController
        let niri: NiriLayoutEngine
        let monitors: [Monitor]
        let workspaces: [WorkspaceDescriptor.ID]
        let usesPhysicalFrames: Bool

        var manager: WorkspaceManager {
            controller.workspaceManager
        }

        var handler: MouseEventHandler {
            controller.mouseEventHandler
        }

        var source: WorkspaceDescriptor.ID {
            workspaces[0]
        }

        var target: WorkspaceDescriptor.ID {
            workspaces[1]
        }

        func columns(_ workspaceId: WorkspaceDescriptor.ID) -> [[WindowToken]] {
            niri.columns(in: workspaceId).map { $0.windowNodes.map(\.token) }
        }

        func niriNode(_ token: WindowToken) -> NiriWindow? {
            manager.workspace(for: token).flatMap { niri.findNode(for: token, in: $0) }
        }

        func frame(_ token: WindowToken) -> CGRect? {
            guard let workspaceId = manager.workspace(for: token) else { return nil }
            if usesPhysicalFrames, let monitor = manager.monitor(for: workspaceId),
               controller.settings.monitors.effectiveOrientation(for: monitor) == .vertical
            {
                return niri.findNode(for: token, in: workspaceId)?.renderedFrame
            } else {
                return niri.findNode(for: token, in: workspaceId)?.frame
            }
        }

        func layout() {
            for (monitor, workspaceId) in zip(monitors, workspaces) {
                let workingFrame = controller.insetWorkingFrame(for: monitor)
                let gap = controller.innerGap(for: monitor)
                _ = niri.calculateLayout(
                    state: manager.niriViewportState(for: workspaceId),
                    workspaceId: workspaceId,
                    monitorFrame: workingFrame,
                    gaps: (horizontal: gap, vertical: gap),
                    orientation: controller.settings.monitors.effectiveOrientation(for: monitor)
                )
            }
        }

        func drop(_ token: WindowToken, to point: CGPoint) throws {
            layout()
            let workspaceId = try XCTUnwrap(manager.workspace(for: token))
            if case let .crossDisplay(drop) = handler.classifyMoveLocation(
                point, sourceToken: token, sourceWorkspaceId: workspaceId
            ) {
                controller.performCrossDisplayDrop(drop)
            }
            XCTAssertFalse(handler.state.isMoving)
            XCTAssertNil(niri.interactiveMove)
        }
    }

    func testNiriColumnEdgesInsertANewColumnOnTheOtherDisplay() throws {
        for (direction, expectedIndex) in [(Direction.left, 0), (.right, 1)] {
            let fixture = try makeFixture([.niri, .niri])
            let moved = addWindow(1, to: fixture.source, fixture)
            let first = addWindow(2, to: fixture.target, fixture)
            let second = addWindow(3, to: fixture.target, fixture)
            fixture.layout()

            try fixture.drop(moved, to: dropPoint(in: XCTUnwrap(fixture.frame(first)), direction))

            var expected = [[first], [second]]
            expected.insert([moved], at: expectedIndex)
            XCTAssertEqual(fixture.columns(fixture.target), expected)
            XCTAssertEqual(fixture.columns(fixture.source).flatMap(\.self), [])
            XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
            XCTAssertEqual(
                fixture.manager.niriViewportState(for: fixture.target).selectedNodeId,
                fixture.niriNode(moved)?.id
            )
        }
    }

    func testNiriColumnEdgeStacksIntoTheTargetColumnAndActivatesTheWindow() throws {
        for direction in [Direction.up, .down] {
            let fixture = try makeFixture([.niri, .niri])
            let moved = addWindow(1, to: fixture.source, fixture)
            let target = addWindow(2, to: fixture.target, fixture)
            fixture.layout()

            try fixture.drop(moved, to: dropPoint(in: XCTUnwrap(fixture.frame(target)), direction))
            fixture.layout()

            let column = try XCTUnwrap(fixture.niri.columns(in: fixture.target).first)
            XCTAssertEqual(Set(column.windowNodes.map(\.token)), [target, moved])
            XCTAssertTrue(column.activeWindow === fixture.niriNode(moved))
            XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
            let movedFrame = try XCTUnwrap(fixture.frame(moved))
            let targetFrame = try XCTUnwrap(fixture.frame(target))
            XCTAssertEqual(movedFrame.midX, targetFrame.midX)
            XCTAssertEqual(movedFrame.midY > targetFrame.midY, direction == .up)
        }
    }

    func testRefusedNiriStackFallsBackToANewColumnAtTheEnd() throws {
        let fixture = try makeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let target = addWindow(2, to: fixture.target, fixture)
        let other = addWindow(3, to: fixture.target, fixture)
        fixture.manager.setCachedConstraints(constraints(minHeight: 2_000), for: moved)
        fixture.layout()

        try fixture.drop(moved, to: dropPoint(in: XCTUnwrap(fixture.frame(target)), .down))

        XCTAssertEqual(fixture.columns(fixture.target), [[target], [other], [moved]])
        XCTAssertEqual(fixture.niriNode(moved)?.constraints.minSize.height, 2_000)
    }

    func testNiriSwapKeepsBothSlotsAndSelectsTheArrivals() throws {
        let fixture = try makeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let sourceSibling = addWindow(2, to: fixture.source, fixture)
        let partnerSibling = addWindow(3, to: fixture.target, fixture)
        let partner = addWindow(4, to: fixture.target, fixture)
        try stack(sourceSibling, onto: moved, in: fixture.source, fixture)
        try stack(partnerSibling, onto: partner, in: fixture.target, fixture)
        let movedNode = try XCTUnwrap(fixture.niriNode(moved))
        let partnerNode = try XCTUnwrap(fixture.niriNode(partner))
        movedNode.size = 1.4
        partnerNode.size = 0.6
        fixture.layout()

        try fixture.drop(moved, to: XCTUnwrap(fixture.frame(partner)).center)

        XCTAssertEqual(fixture.columns(fixture.source), [[partner, sourceSibling]])
        XCTAssertEqual(fixture.columns(fixture.target), [[moved, partnerSibling]])
        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
        XCTAssertEqual(fixture.manager.workspace(for: partner), fixture.source)
        XCTAssertEqual(partnerNode.size, 1.4)
        XCTAssertEqual(movedNode.size, 0.6)
        XCTAssertEqual(fixture.manager.niriViewportState(for: fixture.source).selectedNodeId, partnerNode.id)
        XCTAssertEqual(fixture.manager.niriViewportState(for: fixture.target).selectedNodeId, movedNode.id)
        XCTAssertNil(fixture.niri.findNode(for: moved, in: fixture.source))
        XCTAssertNil(fixture.niri.findNode(for: partner, in: fixture.target))
    }

    func testRefusedNiriSwapLeavesTheWorldUnchanged() throws {
        let fixture = try makeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let sourceSibling = addWindow(2, to: fixture.source, fixture)
        let partner = addWindow(3, to: fixture.target, fixture)
        try stack(sourceSibling, onto: moved, in: fixture.source, fixture)
        fixture.manager.setCachedConstraints(constraints(minWidth: 0, minHeight: 2_000), for: partner)
        fixture.layout()
        let partnerCenter = try XCTUnwrap(fixture.frame(partner)).center
        fixture.layout()
        let worldSeq = fixture.manager.worldSeq

        try fixture.drop(moved, to: partnerCenter)

        XCTAssertEqual(fixture.manager.worldSeq, worldSeq)
        XCTAssertEqual(fixture.columns(fixture.source), [[moved, sourceSibling]])
        XCTAssertEqual(fixture.columns(fixture.target), [[partner]])
        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
        XCTAssertEqual(fixture.manager.workspace(for: partner), fixture.target)
    }

    func testNiriDropBeyondTheColumnStripAppendsAColumn() throws {
        let fixture = try makeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let first = addWindow(2, to: fixture.target, fixture)
        let second = addWindow(3, to: fixture.target, fixture)
        for column in fixture.niri.columns(in: fixture.target) {
            column.width = .proportion(0.3)
        }
        fixture.layout()
        let stripEnd = try XCTUnwrap(fixture.frame(second)).maxX
        let workingFrame = fixture.controller.insetWorkingFrame(for: fixture.monitors[1])
        let beyond = CGPoint(x: (stripEnd + workingFrame.maxX) / 2, y: workingFrame.midY)
        XCTAssertLessThan(stripEnd + 100, beyond.x)

        try fixture.drop(moved, to: beyond)

        XCTAssertEqual(fixture.columns(fixture.target), [[first], [second], [moved]])
    }

    func testDropIntoAnEmptyWorkspaceOnTheOtherDisplay() throws {
        let fixture = try makeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let stays = addWindow(2, to: fixture.source, fixture)

        try fixture.drop(moved, to: fixture.monitors[1].frame.center)

        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
        XCTAssertEqual(fixture.columns(fixture.source), [[stays]])
        XCTAssertEqual(fixture.columns(fixture.target), [[moved]])
    }

    func testDropOutsideTheTargetViewportStartsItsScrollAnimation() throws {
        let fixture = try makeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let residents = (2 ... 4).map { addWindow($0, to: fixture.target, fixture) }
        for column in fixture.niri.columns(in: fixture.target) {
            column.width = .proportion(0.5)
        }
        fixture.layout()
        let lastVisible = try XCTUnwrap(fixture.frame(residents[1]))
        XCTAssertTrue(fixture.monitors[1].frame.contains(lastVisible.center))
        fixture.controller.motionPolicy.animationsEnabled = true
        fixture.controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }

        try fixture.drop(moved, to: dropPoint(in: lastVisible, .right))

        XCTAssertEqual(fixture.columns(fixture.target), [[residents[0]], [residents[1]], [moved], [residents[2]]])
        XCTAssertEqual(
            fixture.controller.niriLayoutHandler.scrollAnimationByDisplay[fixture.monitors[1].displayId],
            fixture.target
        )
    }

    func testCrossDisplayResolutionDoesNotMutateTheWorld() throws {
        let fixture = try makeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let neighbor = addWindow(2, to: fixture.source, fixture)
        let target = addWindow(3, to: fixture.target, fixture)
        fixture.layout()
        let targetFrame = try XCTUnwrap(fixture.frame(target))
        let neighborFrame = try XCTUnwrap(fixture.frame(neighbor))
        let worldSeq = fixture.manager.worldSeq

        XCTAssertEqual(fixture.handler.classifyMoveLocation(
            neighborFrame.center, sourceToken: moved, sourceWorkspaceId: fixture.source
        ), .sourceDisplay)
        guard case let .crossDisplay(drop) = fixture.handler.classifyMoveLocation(
            targetFrame.center, sourceToken: moved, sourceWorkspaceId: fixture.source
        ) else {
            return XCTFail("expected a cross-display drop")
        }
        XCTAssertEqual(drop.placement, .swap(target: target))
        XCTAssertEqual(drop.previewFrame, targetFrame)
        XCTAssertTrue(fixture.monitors[1].frame.contains(drop.previewFrame))
        XCTAssertNil(fixture.niri.interactiveMove)
        XCTAssertEqual(fixture.manager.worldSeq, worldSeq)
        XCTAssertEqual(fixture.handler.classifyMoveLocation(
            neighborFrame.center, sourceToken: moved, sourceWorkspaceId: fixture.source
        ), .sourceDisplay)
        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
        XCTAssertEqual(fixture.columns(fixture.source), [[moved], [neighbor]])
        XCTAssertEqual(fixture.columns(fixture.target), [[target]])
    }

    func testNativeMoveOnTheSameDisplayStillCorrectsWithoutConfirmedLiveMotion() throws {
        let fixture = try makeNativeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        _ = addWindow(2, to: fixture.target, fixture)
        let start = try beginNativeDrag(moved, fixture)
        fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: start.width / 8, dy: 0) }
        let before = fixture.manager.worldSeq

        fixture.handler.dispatchMouseUp(at: start.center)

        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
        XCTAssertEqual(fixture.manager.worldSeq, before)
        XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
        XCTAssertEqual(fixture.handler.state.nativeTitleBarDrag?.phase, .awaitingCorrection)
    }

    func testNativeMoveReusesCrossDisplayInsertionAndSwaps() throws {
        for swaps in [false, true] {
            let fixture = try makeNativeFixture([.niri, .niri])
            let moved = addWindow(1, to: fixture.source, fixture)
            let resident = addWindow(2, to: fixture.target, fixture)
            let start = try beginNativeDrag(moved, fixture)
            let frame = try XCTUnwrap(fixture.frame(resident))
            let point = swaps ? frame.center : dropPoint(in: frame, .right)
            fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: 1600, dy: 0) }

            fixture.handler.dispatchMouseUp(at: point)

            XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
            XCTAssertEqual(fixture.manager.workspace(for: resident), swaps ? fixture.source : fixture.target)
            XCTAssertNil(fixture.handler.state.nativeTitleBarDrag)
            XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
            XCTAssertFalse(fixture.controller.axManager.isNativeTitleBarDragActive(for: moved))
            if !swaps {
                XCTAssertEqual(fixture.columns(fixture.target), [[resident], [moved]])
            }
        }
    }

    func testAPortraitNiriDisplayContinuesTheLiveDrag() throws {
        let fixture = try makeNativeFixture([.niri, .niri], orientations: [.horizontal, .vertical])
        let moved = addWindow(1, to: fixture.source, fixture)
        let neighbour = addWindow(2, to: fixture.source, fixture)
        let resident = addWindow(3, to: fixture.target, fixture)
        let start = try beginNativeDrag(moved, fixture)
        fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: 30, dy: 0) }
        XCTAssertTrue(fixture.handler.handleNativeTitleBarDragFrameChanged(
            for: try XCTUnwrap(fixture.manager.entry(for: moved))
        ))
        let point = try dropPoint(in: XCTUnwrap(fixture.frame(resident)), .up)
        let observed = CGRect(
            x: point.x - start.width / 2, y: point.y - start.height / 2,
            width: start.width, height: start.height
        )
        fixture.handler.nativeWindowFrameProvider = { _ in observed }
        fixture.handler.dispatchMouseDragged(at: point)

        XCTAssertTrue(fixture.handler.isLiveColumnDragActive)
        XCTAssertEqual(fixture.niri.liveColumnMove?.workspaceId, fixture.target)
        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
        XCTAssertEqual(fixture.columns(fixture.source), [[neighbour]])
        XCTAssertEqual(fixture.columns(fixture.target), [[resident], [moved], []])
        fixture.handler.dispatchMouseUp(at: point)
        XCTAssertFalse(fixture.handler.isLiveColumnDragActive)
        XCTAssertNil(fixture.niri.liveColumnMove)
        XCTAssertEqual(fixture.columns(fixture.target), [[resident], [moved]])
    }

    func testALiveDragReleasedOnAnotherDisplayBeforeADragEventThereDoesNotStayLive() throws {
        let fixture = try makeNativeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        _ = addWindow(2, to: fixture.source, fixture)
        let resident = addWindow(3, to: fixture.target, fixture)
        let start = try beginNativeDrag(moved, fixture)
        fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: 30, dy: 0) }
        XCTAssertTrue(fixture.handler.handleNativeTitleBarDragFrameChanged(
            for: try XCTUnwrap(fixture.manager.entry(for: moved))
        ))
        XCTAssertTrue(fixture.handler.isLiveColumnDragActive)
        let point = try dropPoint(in: XCTUnwrap(fixture.frame(resident)), .right)
        fixture.handler.nativeWindowFrameProvider = { _ in nil }

        fixture.handler.dispatchMouseUp(at: point)

        XCTAssertNil(fixture.niri.liveColumnMove)
        XCTAssertFalse(fixture.handler.isLiveColumnDragActive)
        XCTAssertNotEqual(fixture.handler.state.nativeTitleBarDrag?.liveDrag, true)
    }

    func testNativeMoveWaitsForTheFinalFrameAndDoesNotCommitAgain() throws {
        for missing in [false, true] {
            let fixture = try makeNativeFixture([.niri, .niri])
            let moved = addWindow(1, to: fixture.source, fixture)
            let resident = addWindow(2, to: fixture.target, fixture)
            let start = try beginNativeDrag(moved, fixture)
            let point = try dropPoint(in: XCTUnwrap(fixture.frame(resident)), .right)
            fixture.handler.nativeWindowFrameProvider = { _ in missing ? nil : start }
            XCTAssertTrue(fixture.controller.axManager.excludeFrameWriteForNativeTitleBarDrag(
                pid: moved.pid, windowId: moved.windowId
            ))
            let before = fixture.manager.worldSeq

            fixture.handler.dispatchMouseUp(at: point)

            XCTAssertEqual(fixture.manager.worldSeq, before)
            XCTAssertEqual(fixture.handler.state.nativeTitleBarDrag?.phase, .awaitingFrameChange)
            XCTAssertNil(fixture.controller.layoutRefreshController.layoutState.pendingRefresh)
            fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: 1600, dy: 0) }
            let entry = try XCTUnwrap(fixture.manager.entry(for: moved))
            XCTAssertTrue(fixture.handler.handleNativeTitleBarDragFrameChanged(for: entry))
            XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
            let after = fixture.manager.worldSeq
            XCTAssertFalse(fixture.handler.handleNativeTitleBarDragFrameChanged(for: entry))
            XCTAssertEqual(fixture.manager.worldSeq, after)
        }
    }

    func testNativeFallbackUsesTheReleasePointBeforeQueuedFramesDrain() throws {
        let fixture = try makeNativeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let resident = addWindow(2, to: fixture.target, fixture)
        let start = try beginNativeDrag(moved, fixture, exactTarget: false)
        let point = try dropPoint(in: XCTUnwrap(fixture.frame(resident)), .right)
        let observed = start.offsetBy(dx: 1600, dy: 0)
        fixture.handler.nativeWindowFrameProvider = { _ in observed }
        fixture.controller.axEventHandler.frameObservations.nativeDragQuery = { windowId in
            WindowServerInfo(id: windowId, pid: moved.pid, level: 0, frame: observed)
        }
        fixture.controller.eventIntake.open(sink: fixture.controller.eventInterpreter)
        defer { fixture.controller.eventIntake.close() }
        XCTAssertTrue(fixture.controller.eventIntake.enqueue(.cgs(.frameChanged(windowId: UInt32(moved.windowId)))))

        fixture.handler.receiveTapMouseUp(at: point)

        XCTAssertEqual(fixture.columns(fixture.target), [[resident], [moved]])
        XCTAssertNil(fixture.handler.state.nativeTitleBarDrag)
        XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
        XCTAssertFalse(fixture.controller.eventIntake.hasPendingEvents)
    }

    func testDeferredNativeMoveCannotAdoptAHiddenParkedWindow() throws {
        for layout in [LayoutType.niri] {
            for exactTarget in [false, true] {
                let fixture = try makeNativeFixture([layout, .niri])
                let context = "\(layout), exactTarget: \(exactTarget)"
                let moved = addWindow(1, to: fixture.source, fixture)
                let resident = addWindow(2, to: fixture.target, fixture)
                let start = try beginNativeDrag(moved, fixture, exactTarget: exactTarget)
                fixture.handler.dispatchMouseUp(at: try XCTUnwrap(fixture.frame(resident)).center)
                XCTAssertNotNil(fixture.handler.state.nativeCrossDisplayMove)
                XCTAssertTrue(fixture.handler.tracksNativeTitleBarDrag(windowId: moved.windowId))

                let nextWorkspace = try XCTUnwrap(fixture.manager.createDynamicWorkspace(
                    named: "3",
                    on: fixture.monitors[0].id
                ))
                XCTAssertTrue(fixture.manager.setActiveWorkspace(nextWorkspace.id, on: fixture.monitors[0].id))
                let hidden = HiddenState(
                    proportionalPosition: .zero,
                    referenceMonitorId: fixture.monitors[0].id,
                    reason: .workspaceInactive
                )
                fixture.manager.setHiddenState(hidden, for: moved)
                fixture.controller.axManager.markWindowInactive(moved.windowId)
                let entry = try XCTUnwrap(fixture.manager.entry(for: moved))
                let reference = try XCTUnwrap(entry.axRef)
                let parked = start.offsetBy(dx: fixture.monitors[0].frame.maxX - 1 - start.minX, dy: 0)
                let request = try XCTUnwrap(fixture.controller.axManager.prepareParkFrameApplications([
                    .init(pid: moved.pid, window: reference, frame: parked)
                ]).first)
                XCTAssertTrue(fixture.controller.axManager.processParkFrameApplyResults([
                    WindowAdmissionTestSupport.successfulFrameResult(request: request)
                ]).isEmpty)
                fixture.handler.nativeWindowFrameProvider = { _ in parked }
                fixture.controller.axEventHandler.frameObservations.nativeDragQuery = { windowId in
                    WindowServerInfo(
                        id: windowId, pid: moved.pid, level: 0,
                        frame: ScreenCoordinateSpace.toWindowServer(rect: parked)
                    )
                }
                let before = fixture.manager.worldSeq

                fixture.controller.axEventHandler.handleCGSEvent(.frameChanged(windowId: UInt32(moved.windowId)))

                XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source, context)
                XCTAssertEqual(fixture.manager.workspace(for: resident), fixture.target, context)
                XCTAssertEqual(fixture.manager.hiddenState(for: moved), hidden)
                XCTAssertEqual(fixture.manager.worldSeq, before, context)
                XCTAssertEqual(fixture.controller.axManager.verifiedParkFrame(for: moved.windowId), parked)
                XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
                XCTAssertNil(fixture.handler.state.nativeTitleBarDrag)
                XCTAssertNil(fixture.handler.state.nativeTitleBarDragFallbackToken)
            }
        }
    }

    func testNativeMoveCanEnterAnEmptyWorkspace() throws {
        for target in [LayoutType.niri] {
            let fixture = try makeNativeFixture([.niri, target])
            let moved = addWindow(1, to: fixture.source, fixture)
            let start = try beginNativeDrag(moved, fixture)
            fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: 1600, dy: 0) }

            fixture.handler.dispatchMouseUp(at: fixture.monitors[1].frame.center)

            XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
            XCTAssertNil(fixture.handler.state.nativeTitleBarDrag)
        }
    }

    func testFallbackFrameChangeAfterAClickIsNotAdoptedAsADrag() throws {
        let fixture = try makeNativeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let resident = addWindow(2, to: fixture.target, fixture)
        fixture.layout()
        let start = try XCTUnwrap(fixture.frame(moved))
        fixture.controller.axManager.confirmFrameWrite(for: moved.windowId, frame: start)
        fixture.controller.hasStartedServices = true
        let observed = start.offsetBy(dx: 1600, dy: 0)
        fixture.handler.nativeWindowFrameProvider = { _ in observed }
        fixture.controller.axEventHandler.frameObservations.nativeDragQuery = { windowId in
            WindowServerInfo(id: windowId, pid: moved.pid, level: 0, frame: observed)
        }
        fixture.controller.eventIntake.open(sink: fixture.controller.eventInterpreter)
        defer { fixture.controller.eventIntake.close() }
        XCTAssertFalse(fixture.handler.dispatchMouseDown(at: start.center, modifiers: []))
        XCTAssertTrue(fixture.controller.eventIntake.enqueue(.cgs(.frameChanged(windowId: UInt32(moved.windowId)))))
        let before = fixture.manager.worldSeq

        fixture.handler.receiveTapMouseUp(at: try XCTUnwrap(fixture.frame(resident)).center)

        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
        XCTAssertEqual(fixture.manager.worldSeq, before)
        XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
    }

    func testNativeMovePreservesFocusPolicy() throws {
        for follows in [false, true] {
            let fixture = try makeNativeFixture([.niri, .niri])
            fixture.controller.settings.focus.followsWindowToMonitor = follows
            let moved = addWindow(1, to: fixture.source, fixture)
            _ = addWindow(2, to: fixture.source, fixture)
            let resident = addWindow(3, to: fixture.target, fixture)
            let start = try beginNativeDrag(moved, fixture)
            fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: 1600, dy: 0) }

            fixture.handler.dispatchMouseUp(at: try dropPoint(in: XCTUnwrap(fixture.frame(resident)), .right))

            XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
            XCTAssertEqual(fixture.controller.activeWorkspace()?.id, follows ? fixture.target : fixture.source)
        }
    }

    func testALiveCarryOfAnUnselectedWindowKeepsTheNativeMovesFocusPolicy() throws {
        for follows in [false, true] {
            let fixture = try makeNativeFixture([.niri, .niri])
            fixture.controller.settings.focus.followsWindowToMonitor = follows
            let moved = addWindow(1, to: fixture.source, fixture)
            _ = addWindow(2, to: fixture.source, fixture)
            let resident = addWindow(3, to: fixture.target, fixture)
            XCTAssertNotEqual(fixture.manager.selectedManagedToken, moved)
            let start = try beginNativeDrag(moved, fixture)
            fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: 30, dy: 0) }
            XCTAssertTrue(fixture.handler.handleNativeTitleBarDragFrameChanged(
                for: try XCTUnwrap(fixture.manager.entry(for: moved))
            ))
            fixture.layout()
            let point = try dropPoint(in: XCTUnwrap(fixture.frame(resident)), .right)
            fixture.handler.dispatchMouseDragged(at: point)
            XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)

            fixture.handler.dispatchMouseUp(at: point)

            XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.target)
            XCTAssertEqual(
                fixture.controller.activeWorkspace()?.id,
                follows ? fixture.target : fixture.source,
                "\(follows)"
            )
        }
    }

    func testNativeMoveRefusesSlotsThatCannotFit() throws {
        let fixture = try makeNativeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let resident = addWindow(2, to: fixture.target, fixture)
        let sibling = addWindow(3, to: fixture.source, fixture)
        try stack(sibling, onto: moved, in: fixture.source, fixture)
        fixture.manager.setCachedConstraints(constraints(minHeight: 2_000), for: resident)
        let start = try beginNativeDrag(moved, fixture)
        fixture.handler.nativeWindowFrameProvider = { _ in start.offsetBy(dx: 1600, dy: 0) }
        let before = fixture.manager.worldSeq

        fixture.handler.dispatchMouseUp(at: try XCTUnwrap(fixture.frame(resident)).center)

        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
        XCTAssertEqual(fixture.manager.worldSeq, before)
        XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
        XCTAssertEqual(fixture.handler.state.nativeTitleBarDrag?.phase, .awaitingCorrection)
    }

    func testNativeResizeWithACrossDisplayPointerStaysInItsWorkspace() throws {
        let fixture = try makeNativeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let resident = addWindow(2, to: fixture.target, fixture)
        let start = try beginNativeDrag(moved, fixture)
        fixture.handler.nativeWindowFrameProvider = { _ in
            CGRect(x: start.minX, y: start.minY, width: start.width + 100, height: start.height)
        }

        fixture.handler.dispatchMouseUp(at: try XCTUnwrap(fixture.frame(resident)).center)

        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
        XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
    }

    func testContentDragWithoutWindowDisplacementDoesNotMoveOrCaptureTheWindow() throws {
        let fixture = try makeNativeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let resident = addWindow(2, to: fixture.target, fixture)
        _ = try beginNativeDrag(moved, fixture)
        let before = fixture.manager.worldSeq

        fixture.handler.dispatchMouseUp(at: try XCTUnwrap(fixture.frame(resident)).center)

        XCTAssertEqual(fixture.manager.worldSeq, before)
        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
        XCTAssertNil(fixture.handler.tapInputs.capturedInteractionButton)
        fixture.handler.retireNativeTitleBarDragAtInputBoundary()
        XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
        XCTAssertNil(fixture.handler.state.nativeTitleBarDrag)
    }

    func testDeferredNativeMoveRetainsExcludedFrameCorrectionAtNextInput() throws {
        for (unreadable, receivesFrameEvent) in [(false, false), (false, true), (true, false), (true, true)] {
            for excluded in [false, true] {
                let fixture = try makeNativeFixture([.niri, .niri])
                let moved = addWindow(1, to: fixture.source, fixture)
                let resident = addWindow(2, to: fixture.target, fixture)
                let start = try beginNativeDrag(moved, fixture)
                let entry = try XCTUnwrap(fixture.manager.entry(for: moved))
                let reference = try XCTUnwrap(entry.axRef)
                let refresh = fixture.controller.layoutRefreshController
                refresh.layoutState.activeRefresh = .init(
                    kind: .immediateRelayout, reason: .layoutCommand, affectedWorkspaceIds: [fixture.source]
                )
                defer { refresh.resetState() }
                if excluded {
                    fixture.controller.axManager.applyFramesParallel([.init(
                        pid: moved.pid, window: reference, frame: start.offsetBy(dx: 30, dy: 0)
                    )])
                }
                XCTAssertNil(fixture.controller.axManager.pendingFrameWrite(for: moved.windowId))
                XCTAssertEqual(fixture.controller.axManager.lastAppliedFrame(for: moved.windowId), start)
                if unreadable {
                    fixture.handler.nativeWindowFrameProvider = { _ in nil }
                }

                fixture.handler.dispatchMouseUp(at: try XCTUnwrap(fixture.frame(resident)).center)

                XCTAssertEqual(fixture.handler.state.nativeTitleBarDrag?.phase, .awaitingFrameChange)
                XCTAssertNil(refresh.layoutState.pendingRefresh)
                fixture.handler.nativeWindowFrameProvider = { _ in start }
                if receivesFrameEvent {
                    XCTAssertTrue(fixture.handler.handleNativeTitleBarDragFrameChanged(for: entry))
                }
                fixture.handler.retireNativeTitleBarDragAtInputBoundary()

                if excluded {
                    XCTAssertEqual(refresh.layoutState.pendingRefresh?.kind, .immediateRelayout)
                    XCTAssertEqual(refresh.layoutState.pendingRefresh?.reason, .interactiveGesture)
                    XCTAssertEqual(refresh.layoutState.pendingRefresh?.affectedWorkspaceIds, [fixture.source])
                    XCTAssertNil(fixture.controller.axManager.lastAppliedFrame(for: moved.windowId))
                } else {
                    XCTAssertNil(refresh.layoutState.pendingRefresh)
                    XCTAssertEqual(fixture.controller.axManager.lastAppliedFrame(for: moved.windowId), start)
                }
                XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
                XCTAssertEqual(fixture.manager.workspace(for: resident), fixture.target)
                XCTAssertNil(fixture.handler.state.nativeTitleBarDrag)
                XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
            }
        }
    }

    func testContentDragDoesNotAdoptManagedFramesAcrossDisplays() throws {
        for delayed in [false, true] {
            for pending in [false, true] {
                let fixture = try makeNativeFixture([.niri, .niri])
                let moved = addWindow(1, to: fixture.source, fixture)
                let resident = addWindow(2, to: fixture.target, fixture)
                let start = try beginNativeDrag(moved, fixture)
                let point = try XCTUnwrap(fixture.frame(resident)).center
                let entry = try XCTUnwrap(fixture.manager.entry(for: moved))
                let reference = try XCTUnwrap(entry.axRef)
                if delayed {
                    fixture.handler.dispatchMouseUp(at: point)
                    XCTAssertEqual(fixture.handler.state.nativeTitleBarDrag?.phase, .awaitingFrameChange)
                }
                let managedFrame = start.offsetBy(dx: 30, dy: 0)
                if pending {
                    XCTAssertNotNil(fixture.controller.axManager.stageFrameWrite(for: .init(
                        pid: moved.pid, window: reference, frame: managedFrame
                    )))
                } else {
                    fixture.controller.axManager.confirmFrameWrite(for: moved.windowId, frame: managedFrame)
                }
                fixture.handler.nativeWindowFrameProvider = { _ in managedFrame }
                let before = fixture.manager.worldSeq

                if delayed {
                    XCTAssertTrue(fixture.handler.handleNativeTitleBarDragFrameChanged(for: entry))
                } else {
                    fixture.handler.dispatchMouseUp(at: point)
                }

                XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
                XCTAssertEqual(fixture.manager.workspace(for: resident), fixture.target)
                XCTAssertEqual(fixture.manager.worldSeq, before)
                XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
            }
        }
    }

    func testNativeMoveCannotSurviveInputSuppression() throws {
        let fixture = try makeNativeFixture([.niri, .niri])
        let moved = addWindow(1, to: fixture.source, fixture)
        let resident = addWindow(2, to: fixture.target, fixture)
        let start = try beginNativeDrag(moved, fixture)
        fixture.handler.handleInputSuppressionBegan()
        let target = try XCTUnwrap(fixture.frame(resident)).center
        fixture.handler.nativeWindowFrameProvider = { _ in
            start.offsetBy(dx: target.x - start.midX, dy: target.y - start.midY)
        }
        let before = fixture.manager.worldSeq

        fixture.handler.dispatchMouseUp(at: target)

        XCTAssertEqual(fixture.manager.workspace(for: moved), fixture.source)
        XCTAssertEqual(fixture.manager.worldSeq, before)
        XCTAssertNil(fixture.handler.state.nativeCrossDisplayMove)
    }

    func makeNativeFixture(
        _ layouts: [LayoutType],
        orientations: [Monitor.Orientation]? = nil,
        frames: [CGRect]? = nil
    ) throws -> Fixture {
        let fixture = try makeFixture(
            layouts, sourceOrientation: .horizontal, orientations: orientations, frames: frames
        )
        addTeardownBlock { @MainActor [controller = fixture.controller] in
            controller.hasStartedServices = false
            controller.layoutRefreshController.resetState()
            controller.mouseEventHandler.cleanup()
            controller.surfaceReconciler.cleanup()
            controller.axManager.cleanup()
        }
        return fixture
    }

    func beginNativeDrag(_ token: WindowToken, _ fixture: Fixture, exactTarget: Bool = true) throws -> CGRect {
        fixture.layout()
        let frame = try XCTUnwrap(fixture.frame(token))
        fixture.controller.axManager.confirmFrameWrite(for: token.windowId, frame: frame)
        fixture.controller.hasStartedServices = true
        fixture.handler.nativeWindowFrameProvider = { _ in frame }
        fixture.handler.nativeWindowFrameFallbackProvider = { _ in nil }
        XCTAssertFalse(fixture.handler.dispatchMouseDown(
            at: frame.center, modifiers: [], windowIdUnderPointer: exactTarget ? token.windowId : nil
        ))
        fixture.handler.dispatchMouseDragged(at: CGPoint(
            x: (frame.midX + FrameTolerance.frameWrite).nextUp, y: frame.midY
        ))
        XCTAssertFalse(fixture.handler.state.isMoving)
        XCTAssertNil(fixture.handler.tapInputs.capturedInteractionButton)
        return frame
    }

    func makeFixture(
        _ layouts: [LayoutType],
        sourceOrientation: Monitor.Orientation = .vertical,
        origins: [CGPoint]? = nil,
        size: CGSize = CGSize(width: 1600, height: 900),
        orientations: [Monitor.Orientation]? = nil,
        frames: [CGRect]? = nil
    ) throws -> Fixture {
        let root = TestTemporaryDirectory.make(prefix: "CrossDisplayDragTests")
        let monitors = layouts.indices.map { index in
            let displayId = CGDirectDisplayID(720_000 + index)
            let frame = frames?[index]
                ?? CGRect(origin: origins?[index] ?? CGPoint(x: CGFloat(index) * size.width, y: 0), size: size)
            return Monitor(
                id: .init(displayId: displayId), displayId: displayId,
                frame: frame, visibleFrame: frame, hasNotch: false, name: "Display \(index + 1)"
            )
        }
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
        settings.animationsEnabled = false
        settings.workspaces.configurations = zip(monitors, layouts).enumerated().map { index, pair in
            WorkspaceConfiguration(
                name: "\(index + 1)",
                monitorAssignment: .specificDisplay(OutputId(from: pair.0))
            )
        }
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange(monitors)
        manager.applySettings()
        let niri = NiriLayoutEngine()
        niri.animationClock = controller.animationClock
        controller.niriEngine = niri
        controller.niriLayoutHandler.syncMonitorsToNiriEngine()
        let workspaces = try layouts.indices.map { try XCTUnwrap(manager.workspaceId(named: "\($0 + 1)")) }
        for index in workspaces.indices.reversed() {
            XCTAssertTrue(manager.setActiveWorkspace(
                workspaces[index], on: monitors[index].id, updateInteractionMonitor: index == 0
            ))
        }
        controller.layoutRefreshController.resetState()
        controller.mouseEventHandler.pressedMouseButtonsProvider = { 1 }
        return Fixture(
            controller: controller,
            niri: niri,
            monitors: monitors,
            workspaces: workspaces,
            usesPhysicalFrames: orientations != nil || frames != nil
        )
    }

    func addWindow(
        _ windowId: Int,
        to workspaceId: WorkspaceDescriptor.ID,
        pid: pid_t = 8_660,
        _ fixture: Fixture
    ) -> WindowToken {
        let manager = fixture.manager
        let token = manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: WindowToken(pid: pid, windowId: windowId)),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
        manager.withEngineMutationScope(in: workspaceId) {
            let selection = fixture.niri.columns(in: workspaceId).last?.windowNodes.last?.id
            _ = fixture.niri.addWindow(token: token, to: workspaceId, afterSelection: selection)
        }
        return token
    }

    func stack(
        _ token: WindowToken,
        onto target: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        _ fixture: Fixture
    ) throws {
        let handle = try XCTUnwrap(fixture.manager.handle(for: token))
        let targetHandle = try XCTUnwrap(fixture.manager.handle(for: target))
        XCTAssertTrue(fixture.controller.niriLayoutHandler.insertWindow(
            handle: handle,
            targetHandle: targetHandle,
            position: NiriMemberOrder.storageInsertPosition(for: .before),
            in: workspaceId
        ))
        XCTAssertTrue(try XCTUnwrap(fixture.niri.findColumn(
            containing: XCTUnwrap(fixture.niri.findNode(for: target, in: workspaceId)),
            in: workspaceId
        )).windowNodes.contains { $0.token == token })
    }

    func dropPoint(in frame: CGRect, _ direction: Direction) -> CGPoint {
        switch direction {
        case .left: CGPoint(x: frame.minX + frame.width * 0.1, y: frame.midY)
        case .right: CGPoint(x: frame.maxX - frame.width * 0.1, y: frame.midY)
        case .up: CGPoint(x: frame.midX, y: frame.maxY - frame.height * 0.1)
        case .down: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.1)
        }
    }

    private func constraints(minWidth: CGFloat = 0, minHeight: CGFloat) -> WindowSizeConstraints {
        WindowSizeConstraints(minSize: CGSize(width: minWidth, height: minHeight), maxSize: .zero, isFixed: false)
    }
}
