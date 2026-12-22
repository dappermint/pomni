// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
@testable import Pomni
import XCTest

@MainActor
final class LiveResizeFrameApplicationTests: XCTestCase {
    private let screenFrame = CGRect(x: 137, y: -241, width: 1440, height: 900)

    private struct LayoutFixture {
        let controller: WMController
        let engine: NiriLayoutEngine
        let monitor: Monitor
        let workspaceId: WorkspaceDescriptor.ID
        let left: WindowToken
        let right: WindowToken
    }

    private func makeLayoutFixture(animationsEnabled: Bool = true) throws -> LayoutFixture {
        let controller = WindowAdmissionTestSupport.controller(prefix: "LiveResizeFrameApplicationTests")
        let directory = controller.settings.settingsFileURL.deletingLastPathComponent().deletingLastPathComponent()
        addTeardownBlock { @MainActor in
            controller.hasStartedServices = false
            controller.hotkeys.stop()
            controller.mouseEventHandler.cleanup()
            controller.layoutRefreshController.resetState()
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        controller.setAnimationsEnabled(animationsEnabled)
        XCTAssertEqual(controller.motionPolicy.snapshot().animationsEnabled, animationsEnabled)
        let monitor = Monitor(
            id: .init(displayId: 92),
            displayId: 92,
            frame: screenFrame,
            visibleFrame: screenFrame,
            hasNotch: false,
            name: "Main"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.niriLayoutHandler.enableNiriLayout()
        controller.layoutRefreshController.resetState()
        XCTAssertNil(controller.layoutRefreshController.layoutState.activeRefreshTask)
        XCTAssertNil(controller.layoutRefreshController.layoutState.activeRefresh)
        XCTAssertNil(controller.layoutRefreshController.layoutState.pendingRefresh)
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        let engine = try XCTUnwrap(controller.niriEngine)

        let pid: pid_t = 962_001
        let tokens = [962_101, 962_102].map { windowId in
            controller.workspaceManager.addWindow(
                AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
                pid: pid, windowId: windowId, to: workspaceId
            )
        }
        for token in tokens {
            _ = engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
        }
        controller.layoutRefreshController.renderInteractiveResize(for: workspaceId)
        for (token, frame) in engine.captureWindowFrames(in: workspaceId) {
            controller.axManager.confirmFrameWrite(for: token.windowId, frame: frame)
        }
        return LayoutFixture(
            controller: controller,
            engine: engine,
            monitor: monitor,
            workspaceId: workspaceId,
            left: tokens[0],
            right: tokens[1]
        )
    }

    private func completeRefreshes(_ fixture: LayoutFixture) async throws {
        let refresh = fixture.controller.layoutRefreshController
        while let task = refresh.layoutState.activeRefreshTask {
            try Task.checkCancellation()
            await task.value
        }
        XCTAssertNil(refresh.layoutState.activeRefresh)
        XCTAssertNil(refresh.layoutState.pendingRefresh)
    }
}
