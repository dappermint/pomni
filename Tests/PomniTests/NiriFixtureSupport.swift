// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import Pomni
import XCTest

@MainActor
struct NiriTestFixture {
    struct WorkspaceSpec {
        let name: String
        var layoutType: LayoutType = .niri
        var monitor: Monitor?
    }

    let controller: WMController
    let monitors: [Monitor]
    private let workspaceIdsByName: [String: WorkspaceDescriptor.ID]

    init(
        prefix: String,
        monitors: [Monitor],
        workspaces: [WorkspaceSpec],
        bootRestoreCatalog: PersistedWindowRestoreCatalog? = nil
    ) throws {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: prefix,
            bootRestoreCatalog: bootRestoreCatalog
        )
        controller.workspaceManager.applyMonitorConfigurationChange(monitors)
        let names = Set(workspaces.map(\.name))
        controller.settings.workspaces.configurations.removeAll { names.contains($0.name) }
        for spec in workspaces {
            controller.settings.workspaces.configurations.append(
                WorkspaceConfiguration(
                    name: spec.name,
                    monitorAssignment: spec.monitor.map { .specificDisplay(OutputId(from: $0)) } ?? .main
                )
            )
        }
        controller.workspaceManager.applySettings()
        var workspaceIdsByName: [String: WorkspaceDescriptor.ID] = [:]
        for spec in workspaces {
            workspaceIdsByName[spec.name] = try XCTUnwrap(
                controller.workspaceManager.workspaceId(for: spec.name, createIfMissing: true)
            )
        }
        controller.niriLayoutHandler.enableNiriLayout()
        self.controller = controller
        self.monitors = monitors
        self.workspaceIdsByName = workspaceIdsByName
    }

    static func monitor(displayId: UInt32, x: CGFloat = 0, width: CGFloat = 1_200, height: CGFloat = 800) -> Monitor {
        Monitor(
            id: .init(displayId: displayId),
            displayId: displayId,
            frame: CGRect(x: x, y: 0, width: width, height: height),
            visibleFrame: CGRect(x: x, y: 0, width: width, height: height),
            hasNotch: false,
            name: "Display \(displayId)"
        )
    }

    var manager: WorkspaceManager {
        controller.workspaceManager
    }

    var engine: NiriLayoutEngine {
        controller.niriEngine!
    }

    var handler: NiriLayoutHandler {
        controller.niriLayoutHandler
    }

    func workspace(_ name: String) -> WorkspaceDescriptor.ID {
        workspaceIdsByName[name]!
    }

    func token(_ id: Int) -> WindowToken {
        WindowToken(pid: 73_000 + pid_t(id), windowId: 73_000 + id)
    }

    func add(_ ids: [Int], to workspaceId: WorkspaceDescriptor.ID) {
        for id in ids {
            let token = token(id)
            _ = manager.addWindow(
                AXWindowRef(element: AXUIElementCreateApplication(token.pid), windowId: token.windowId),
                pid: token.pid,
                windowId: token.windowId,
                to: workspaceId
            )
            _ = engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
        }
    }
}
