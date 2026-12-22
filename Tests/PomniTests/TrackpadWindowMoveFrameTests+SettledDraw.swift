// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import XCTest

extension TrackpadWindowMoveFrameTests {
    private var settledCarryStart: CGFloat {
        1 / 4
    }

    func startSettledCarry(_ fixture: Fixture) {
        let frames = fixture.initialFrames
        let refresh = fixture.controller.layoutRefreshController
        refresh.fastFrameProvider = { token, _ in frames[token] }
        let bounds = Dictionary(uniqueKeysWithValues: frames.map {
            (UInt32($0.key.windowId), ScreenCoordinateSpace.toWindowServer(rect: $0.value))
        })
        refresh.windowBoundsProvider = { ids in bounds.filter { ids.contains($0.key) } }
        let startTime = fixture.events.begin.timestamp
        fixture.handler.liveDragClock = { startTime }
        fixture.begin()
        fixture.send(fixture.event(at: fixture.slideWithinStartingWindow(settledCarryStart)))
        XCTAssertTrue(fixture.handler.state.gestureOwnsWindowInteraction)
        XCTAssertNotNil(fixture.controller.layoutRefreshController.carriedWindowDrawStamp)
    }

    private func drawCarried(_ fixture: Fixture, frame: CGRect, on monitor: Monitor? = nil) throws {
        let context = try XCTUnwrap(fixture.handler.liveColumnContext(for: fixture.workspace))
        fixture.controller.layoutRefreshController.renderCarriedWindow(
            fixture.moved, frame: frame, engine: fixture.base.niri, monitor: monitor ?? fixture.monitor,
            context: context
        )
    }

    private func requireSettledFrame(_ token: WindowToken, in fixture: Fixture) -> Bool {
        fixture.controller.niriLayoutHandler.applyFramesOnDemand(
            wsId: fixture.workspace, state: fixture.base.manager.niriViewportState(for: fixture.workspace),
            engine: fixture.base.niri, monitor: fixture.monitor, isInteractiveMove: true,
            requiringSettledFrameFor: token
        )
    }

    func executePendingRelayout(_ refresh: LayoutRefreshController) throws {
        let request = try XCTUnwrap(refresh.layoutState.pendingRefresh)
        refresh.layoutState.pendingRefresh = nil
        let generation = refresh.layoutState.refreshGeneration
        XCTAssertTrue(refresh.executeImmediateRelayout(refresh: request, generation: generation))
    }

    func testSettledCarryDoesNotAcceptAFrameOnlyReceiptWhenAPeerNeedsShowing() throws {
        let fixture = try makeMoveFixture(.horizontal)
        startSettledCarry(fixture)
        let manager = fixture.base.manager
        let position = HiddenState.proportionalPosition(topLeft: fixture.targetFrame.origin, in: fixture.monitor.frame)
        manager.setHiddenState(.init(
            proportionalPosition: position,
            referenceMonitorId: fixture.monitor.id, reason: .layoutTransient(.right)
        ), for: fixture.target)

        XCTAssertFalse(requireSettledFrame(fixture.moved, in: fixture))
        XCTAssertNil(manager.hiddenState(for: fixture.target))
        XCTAssertNil(fixture.controller.layoutRefreshController.carriedWindowDrawStamp)
        fixture.cancel()
    }

    func testSettledCarryRechecksTheWorldAndPendingWorkAfterFrameSettlement() throws {
        enum Change: CaseIterable {
            case resizePeer, visibility
        }
        for change in Change.allCases {
            let fixture = try makeMoveFixture(.horizontal)
            startSettledCarry(fixture)
            let refresh = fixture.controller.layoutRefreshController
            let manager = fixture.base.manager
            let node = try XCTUnwrap(fixture.base.niriNode(fixture.target))
            let peer = try XCTUnwrap(fixture.base.niri.column(of: node))
            let current = try XCTUnwrap(fixture.base.niri.liveColumnMove?.floatingFrame)
            let ax = fixture.controller.axManager
            ax.confirmFrameWrite(for: fixture.moved.windowId, frame: current)
            ax.confirmFrameWrite(for: fixture.target.windowId, frame: fixture.targetFrame)
            let settlement = AXFrameSettlement(tokens: [fixture.target])
            var settled = false
            settlement.onChange = {
                settled = true
                switch change {
                case .resizePeer:
                    manager.withEngineMutationScope(in: fixture.workspace) {
                        peer.width = .fixed(fixture.targetFrame.width / 2)
                        peer.cachedWidth = 0
                    }
                case .visibility:
                    refresh.requestVisibilityRefresh(
                        reason: .windowDeminiaturized,
                        affectedWorkspaceIds: [fixture.workspace]
                    )
                }
            }
            ax.workspaceFrameSettlements.append(settlement)
            defer { ax.workspaceFrameSettlements.removeAll { $0 === settlement } }
            refresh.carriedWindowDrawStamp = nil

            try drawCarried(fixture, frame: current)

            XCTAssertTrue(settled)
            XCTAssertNil(refresh.carriedWindowDrawStamp, "\(change)")
            fixture.cancel()
        }
    }

    func testSettledCarryClearsItsAcceptedDrawOnReleaseAndCancellation() throws {
        let fixture = try makeMoveFixture(.horizontal)
        let refresh = fixture.controller.layoutRefreshController
        for phase in [NSEvent.Phase.cancelled, .ended, .changed] {
            startSettledCarry(fixture)
            if phase == .changed { fixture.base.niri.cancelInteractions(in: fixture.workspace) }
            let touch = fixture.slideWithinStartingWindow(1 / 8)

            fixture.send(fixture.event(at: touch, phase: phase))

            XCTAssertNil(fixture.handler.liveDragSession)
            XCTAssertNil(refresh.carriedWindowDrawStamp)
            if refresh.layoutState.pendingRefresh != nil { try executePendingRelayout(refresh) }
        }
    }
}
