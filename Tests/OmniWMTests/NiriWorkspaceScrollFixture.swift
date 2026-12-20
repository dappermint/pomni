// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
struct NiriWorkspaceScrollFixture {
    let controller: WMController
    let workspace: WorkspaceDescriptor.ID
    let monitor: Monitor
    let engine: NiriLayoutEngine

    var manager: WorkspaceManager {
        controller.workspaceManager
    }

    var state: ViewportState {
        manager.niriViewportState(for: workspace)
    }

    var selectedToken: WindowToken? {
        guard let id = state.selectedNodeId else { return nil }
        return (engine.findNode(by: id, in: workspace) as? NiriWindow)?.token
    }

    init(
        center: CenterFocusedColumn = .never,
        overscroll: Bool = false,
        windowCount: Int = 5,
        layout: LayoutType = .niri
    ) throws {
        controller = WindowAdmissionTestSupport.controller(prefix: "NiriWorkspaceScroll")
        monitor = Self.makeMonitor()
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        let workspaceName = "1"
        controller.settings.workspaces.configurations = [
            WorkspaceConfiguration(name: workspaceName, layoutType: layout),
            WorkspaceConfiguration(name: "2")
        ]
        manager.applySettings()
        workspace = try XCTUnwrap(manager.workspaceId(for: workspaceName, createIfMissing: true))
        _ = manager.focusWorkspace(named: workspaceName)
        XCTAssertEqual(controller.settings.workspaces.layoutType(for: workspaceName), layout)
        controller.motionPolicy.animationsEnabled = false
        controller.settings.borders.enabled = false
        controller.settings.workspaceBar.enabled = false
        controller.settings.niri.shrinkToFit = false
        controller.settings.niri.centerFocusedColumn = center
        controller.settings.niri.visibleContainerCount = 2
        controller.settings.niri.allowOverscroll = overscroll
        controller.niriLayoutHandler.enableNiriLayout(centerFocusedColumn: center)
        engine = try XCTUnwrap(controller.niriEngine)
        prepareRuntime()
        guard layout == .niri else { return }

        let pid: pid_t = 95_301
        for index in 0 ..< windowCount {
            let token = WindowToken(pid: pid, windowId: Int(pid) + index)
            _ = WindowAdmissionTestSupport.track(token, in: workspace, controller: controller)
            manager.setCachedConstraints(.unconstrained, for: token)
        }
        _ = try reconcile()
        try selectInteriorColumn()
        _ = try reconcile()
        controller.layoutRefreshController.layoutState.hasCompletedInitialRefresh = true
    }

    private static func makeMonitor() -> Monitor {
        let displayID: CGDirectDisplayID = 95_300
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 900)
        return Monitor(
            id: .init(displayId: displayID), displayId: displayID, frame: frame, visibleFrame: frame,
            hasNotch: false, name: "Workspace Scroll"
        )
    }

    private func prepareRuntime() {
        let refresh = controller.layoutRefreshController
        refresh.resetState()
        refresh.layoutState.backingScaleByDisplay = [monitor.displayId: 2]
        refresh.displayLinkActivationForTests = { _ in true }
    }

    private func selectInteriorColumn() throws {
        let columns = engine.columns(in: workspace)
        let index = columns.count / 2
        let selected = try XCTUnwrap(columns[index].windowNodes.first)
        manager.withNiriViewportState(for: workspace) {
            $0.activeColumnIndex = index
            $0.selectedNodeId = selected.id
        }
        XCTAssertTrue(manager.setManagedFocus(selected.token, in: workspace, onMonitor: monitor.id))
        _ = manager.commitWorkspaceSelection(nodeId: selected.id, focusedToken: selected.token, in: workspace)
    }

    func reconcile() throws -> WorkspaceLayoutPlan {
        let plans = controller.layoutRefreshController.buildWorkspacePlansInBatch {
            controller.niriLayoutHandler.layoutWithNiriEngine(activeWorkspaces: [workspace])
        }
        return try XCTUnwrap(plans.first)
    }

    func stop() {
        controller.deadlineWheel.stop()
        controller.intentLedger.reset()
        controller.layoutRefreshController.resetState()
        controller.mouseEventHandler.cleanup()
        controller.surfaceReconciler.cleanup()
        controller.axManager.cleanup()
    }
}
