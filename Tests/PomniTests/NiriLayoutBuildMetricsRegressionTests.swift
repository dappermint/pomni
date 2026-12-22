// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import Pomni
import QuartzCore
import XCTest

@MainActor
final class NiriLayoutBuildMetricsRegressionTests: XCTestCase {
    func testAnimationSnapshotReflectsMinimizationAndWorldSequence() throws {
        let fixture = try makeFixture()
        let refresh = fixture.controller.layoutRefreshController
        let before = try XCTUnwrap(refresh.buildRefreshInput(
            workspaceId: fixture.workspaceId,
            monitor: fixture.monitor,
            resolveConstraints: false,
            isActiveWorkspace: true
        ))
        XCTAssertEqual(before.windows.map(\.token), [fixture.token])
        XCTAssertTrue(before.excludedTokens.isEmpty)

        fixture.controller.workspaceManager.setWindowMinimized(true, token: fixture.token)
        let after = try XCTUnwrap(refresh.buildRefreshInput(
            workspaceId: fixture.workspaceId,
            monitor: fixture.monitor,
            resolveConstraints: false,
            isActiveWorkspace: true
        ))
        XCTAssertEqual(after.windows.map(\.token), [fixture.token])
        XCTAssertEqual(after.excludedTokens, [fixture.token])
        XCTAssertGreaterThan(after.plannedSeq, before.plannedSeq)
    }

    private struct Fixture {
        let controller: WMController
        let engine: NiriLayoutEngine
        let monitor: Monitor
        let workspaceId: WorkspaceDescriptor.ID
        let token: WindowToken
    }

    func testAnimationBuildUsesPositionOnlyAXForTrustedSameSizeFrame() throws {
        let fixture = try makeFixture()
        let target = try addWindowAndTargetFrame(to: fixture)
        fixture.controller.axManager.confirmFrameWrite(
            for: fixture.token.windowId,
            frame: target.offsetBy(dx: -30, dy: 0)
        )

        XCTAssertTrue(
            fixture.controller.layoutRefreshController.niriHandler.applyFramesOnDemand(
                wsId: fixture.workspaceId,
                state: fixture.controller.workspaceManager.niriViewportState(for: fixture.workspaceId),
                engine: fixture.engine,
                monitor: fixture.monitor,
                animationTime: CACurrentMediaTime()
            )
        )

        XCTAssertEqual(
            fixture.controller.axManager.recentFrameWriteFailureComponents(for: fixture.token.windowId),
            .position
        )
    }

    func testNavigationRelayoutOnlyReusesTrustedMatchingSizes() throws {
        let fixture = try makeFixture()
        let target = try addWindowAndTargetFrame(to: fixture)
        let refresh = fixture.controller.layoutRefreshController
        let input = try XCTUnwrap(refresh.buildRefreshInput(
            workspaceId: fixture.workspaceId, monitor: fixture.monitor,
            resolveConstraints: false, isActiveWorkspace: true
        ))
        func change(_ navigation: SpringAnimation.Navigation) throws -> LayoutFrameChange {
            let context = NiriLayoutDiffContext(
                engine: fixture.engine, workspaceId: fixture.workspaceId,
                canRestoreHiddenWorkspaceWindows: true, reassertHidden: true, navigation: navigation
            )
            return try XCTUnwrap(refresh.niriHandler.layoutDiff(
                windows: input.windows, frames: [fixture.token: target], hiddenHandles: [:], context: context
            ).frameChanges.first)
        }

        XCTAssertEqual(try change(.forward).components, .all)
        let previous = target.offsetBy(dx: -target.width, dy: 0)
        fixture.controller.axManager.confirmFrameWrite(for: fixture.token.windowId, frame: previous)
        let move = try change(.forward)
        XCTAssertEqual(move.components, .position)
        XCTAssertTrue(move.isForwardNavigationSample)
        XCTAssertFalse(move.writing(target, components: .position).isForwardNavigationSample)
        let reversal = try change(.reversal)
        XCTAssertEqual(reversal.components, .position)
        XCTAssertFalse(reversal.isForwardNavigationSample)
        XCTAssertEqual(try change(.none).components, .all)

        var resized = previous
        resized.size.width /= 2
        fixture.controller.axManager.confirmFrameWrite(for: fixture.token.windowId, frame: resized)
        let resize = try change(.forward)
        XCTAssertEqual(resize.components, .all)
        XCTAssertFalse(resize.isForwardNavigationSample)
    }

    private func addWindowAndTargetFrame(to fixture: Fixture) throws -> CGRect {
        fixture.controller.workspaceManager.withEngineMutationScope(in: fixture.workspaceId) {
            fixture.engine.addWindow(
                token: fixture.token,
                to: fixture.workspaceId,
                afterSelection: nil
            )
        }
        let gap = fixture.controller.innerGap(for: fixture.monitor)
        let frames = fixture.engine.calculateLayout(
            state: fixture.controller.workspaceManager.niriViewportState(for: fixture.workspaceId),
            workspaceId: fixture.workspaceId,
            monitorFrame: fixture.controller.insetWorkingFrame(for: fixture.monitor),
            gaps: (horizontal: gap, vertical: gap),
            orientation: .horizontal
        )
        return try XCTUnwrap(frames[fixture.token])
    }

    private func makeFixture() throws -> Fixture {
        let controller = makeController()
        let monitor = Monitor(
            id: .init(displayId: 95_100),
            displayId: 95_100,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 860),
            hasNotch: false,
            name: "Niri Layout Build Metrics"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        controller.niriLayoutHandler.enableNiriLayout()
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(95_101), windowId: 9_511),
            pid: 95_101,
            windowId: 9_511,
            to: workspaceId
        )
        let engine = try XCTUnwrap(controller.niriEngine)
        return Fixture(
            controller: controller,
            engine: engine,
            monitor: monitor,
            workspaceId: workspaceId,
            token: token
        )
    }

    private func makeController() -> WMController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "NiriLayoutBuildMetricsRegressionTests-\(UUID().uuidString)",
            isDirectory: true
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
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
        return WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
    }
}
