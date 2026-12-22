// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
import Foundation
@testable import Pomni
import PomniIPC
import XCTest

@MainActor
final class ActiveLayoutRoutingTests: XCTestCase {
    private let screenFrame = CGRect(x: 0, y: 0, width: 1600, height: 900)
    private let staleNiriFrame = CGRect(x: 40, y: 60, width: 320, height: 240)

    func testLayoutTopologyProjectsNiriEngine() throws {
        let controller = makeController()
        controller.niriLayoutHandler.enableNiriLayout()
        let niriEngine = try XCTUnwrap(controller.niriEngine)
        let workspaceId = try makeTransientWorkspace(named: "60", controller: controller)
        let token = addManagedWindow(pid: 950, windowId: 1, to: workspaceId, controller: controller)

        controller.workspaceManager.withEngineMutationScope {
            _ = niriEngine.addWindow(token: token, to: workspaceId, afterSelection: nil)
        }

        let topology = controller.workspaceManager.layoutTopology(for: workspaceId)

        XCTAssertTrue(topology.hasColumns)
        XCTAssertTrue(topology.containsNiriWindow(token))
        XCTAssertFalse(topology.isFullscreen(token))
    }

    func testEntryOrderingFollowsNiriColumnsForNiriWorkspace() throws {
        let controller = makeController()
        controller.niriLayoutHandler.enableNiriLayout()
        let niriEngine = try XCTUnwrap(controller.niriEngine)
        let workspaceId = try makeTransientWorkspace(named: "62", controller: controller)
        let firstToken = addManagedWindow(pid: 952, windowId: 1, to: workspaceId, controller: controller)
        let secondToken = addManagedWindow(pid: 952, windowId: 2, to: workspaceId, controller: controller)

        controller.workspaceManager.withEngineMutationScope {
            _ = niriEngine.addWindow(token: secondToken, to: workspaceId, afterSelection: nil)
            _ = niriEngine.addWindow(token: firstToken, to: workspaceId, afterSelection: nil)
        }

        let seededColumnTokens = niriEngine.columns(in: workspaceId).flatMap { $0.windowNodes.map(\.token) }
        XCTAssertEqual(seededColumnTokens, [secondToken, firstToken])

        let entries = controller.workspaceManager.entries(in: workspaceId)
        let ordered = WorkspaceEntryOrdering.orderedEntries(
            entries,
            topology: controller.workspaceManager.layoutTopology(for: workspaceId)
        )

        XCTAssertEqual(ordered.map(\.token), [secondToken, firstToken])
    }

    func testEntryOrderingListsColumnMembersTopToBottom() throws {
        let controller = makeController()
        let workspaceId = try makeTransientWorkspace(named: "64", controller: controller)
        let bottomToken = addManagedWindow(pid: 954, windowId: 1, to: workspaceId, controller: controller)
        let topToken = addManagedWindow(pid: 954, windowId: 2, to: workspaceId, controller: controller)
        let entries = controller.workspaceManager.entries(in: workspaceId)
        let topology = LayoutTopology(columns: [
            .group([
                LayoutTopology.Tile(nodeId: NodeId(), token: bottomToken, isFullscreen: false),
                LayoutTopology.Tile(nodeId: NodeId(), token: topToken, isFullscreen: false)
            ])
        ])

        let ordered = WorkspaceEntryOrdering.orderedEntries(entries, topology: topology)

        XCTAssertEqual(ordered.map(\.token), [topToken, bottomToken])
    }

    func testEntryOrderingPlacesNiriColumnsFirstThenRemainingEntries() throws {
        let controller = makeController()
        controller.niriLayoutHandler.enableNiriLayout()
        let niriEngine = try XCTUnwrap(controller.niriEngine)
        let workspaceId = try makeTransientWorkspace(named: "65", controller: controller)
        let tokens = (1 ... 4).map { addManagedWindow(pid: 955, windowId: $0, to: workspaceId, controller: controller) }
        let columns = [tokens[2], tokens[0], tokens[1]]
        controller.workspaceManager.withEngineMutationScope {
            for token in columns {
                _ = niriEngine.addWindow(token: token, to: workspaceId, afterSelection: nil)
            }
        }
        let entries = controller.workspaceManager.entries(in: workspaceId)
        XCTAssertEqual(entries.map(\.token), tokens)

        let ordered = WorkspaceEntryOrdering.orderedEntries(
            entries,
            topology: controller.workspaceManager.layoutTopology(for: workspaceId)
        )

        XCTAssertEqual(ordered.map(\.token), columns + [tokens[3]])
    }

    func testKeyboardFocusFrameQueriesActiveNiriEngine() throws {
        let controller = makeController()
        controller.niriLayoutHandler.enableNiriLayout()
        let niriEngine = try XCTUnwrap(controller.niriEngine)
        let workspaceId = try makeTransientWorkspace(named: "64", controller: controller)
        let token = addManagedWindow(pid: 954, windowId: 1, to: workspaceId, controller: controller)
        let niriFrame = staleNiriFrame

        controller.workspaceManager.withEngineMutationScope {
            let node = niriEngine.addWindow(token: token, to: workspaceId, afterSelection: nil)
            node.renderedFrame = niriFrame
        }

        XCTAssertEqual(controller.preferredKeyboardFocusFrame(for: token), niriFrame)
    }

    func testFocusConfirmationActivatesNiriEngine() throws {
        let controller = makeController()
        controller.niriLayoutHandler.enableNiriLayout()
        let niriEngine = try XCTUnwrap(controller.niriEngine)
        let workspaceId = try makeTransientWorkspace(named: "68", controller: controller)
        let mainToken = addManagedWindow(pid: 958, windowId: 1, to: workspaceId, controller: controller)
        _ = addManagedWindow(pid: 958, windowId: 2, to: workspaceId, controller: controller)

        var niriNode: NiriWindow?
        controller.workspaceManager.withEngineMutationScope {
            niriNode = niriEngine.addWindow(token: mainToken, to: workspaceId, afterSelection: nil)
        }
        let entry = try XCTUnwrap(controller.workspaceManager.entry(for: mainToken))

        controller.axEventHandler.handleManagedAppActivation(
            entry: entry,
            isWorkspaceActive: true,
            appFullscreen: false,
            confirmRequest: false
        )

        XCTAssertEqual(
            controller.workspaceManager.niriViewportState(for: workspaceId).selectedNodeId,
            niriNode?.id
        )
    }

    func testTabRailsProjectForActiveNiriWorkspace() throws {
        let controller = makeController()
        controller.niriLayoutHandler.enableNiriLayout()
        let niriEngine = try XCTUnwrap(controller.niriEngine)
        let monitor = Monitor(
            id: .init(displayId: 20_001), displayId: 20_001,
            frame: screenFrame, visibleFrame: screenFrame,
            hasNotch: false, name: "Rails"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let niriWorkspaceId = try makeTransientWorkspace(named: "70", controller: controller)
        let otherWorkspaceId = try makeTransientWorkspace(named: "71", controller: controller)

        let token = addManagedWindow(pid: 960, windowId: 1, to: niriWorkspaceId, controller: controller)
        let secondToken = addManagedWindow(pid: 960, windowId: 2, to: niriWorkspaceId, controller: controller)
        controller.workspaceManager.withEngineMutationScope {
            let firstNode = niriEngine.addWindow(token: token, to: niriWorkspaceId, afterSelection: nil)
            let secondNode = niriEngine.addWindow(
                token: secondToken,
                to: niriWorkspaceId,
                afterSelection: firstNode.id
            )
            if let column = niriEngine.columns(in: niriWorkspaceId).first {
                var state = ViewportState(selectedNodeId: firstNode.id)
                _ = niriEngine.consumeWindow(
                    secondNode,
                    into: column,
                    enteringFrom: .right,
                    context: .init(
                        workspaceId: niriWorkspaceId,
                        motion: .disabled,
                        workingFrame: screenFrame,
                        gaps: 10,
                        orientation: .horizontal
                    ),
                    state: &state
                )
                column.displayMode = .tabbed
                column.frame = staleNiriFrame.offsetBy(dx: 700, dy: 0)
                column.renderedFrame = staleNiriFrame
            }
        }
        let column = try XCTUnwrap(niriEngine.columns(in: niriWorkspaceId).first)
        XCTAssertTrue(column.isTabbed)

        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(niriWorkspaceId, on: monitor.id))
        XCTAssertEqual(controller.niriLayoutHandler.desiredTabRailInfos().map(\.workspaceId), [niriWorkspaceId])
        let renderedCommands = controller.niriLayoutHandler.niriTabRailGeometryCommands(
            engine: niriEngine,
            workspaceId: niriWorkspaceId,
            monitor: controller.layoutRefreshController.buildMonitorSnapshot(for: monitor),
            mode: controller.settings.tabRailModeUntracked
        )
        XCTAssertEqual(renderedCommands.count, 1)
        XCTAssertEqual(renderedCommands.first?.tileFrame, staleNiriFrame)
        XCTAssertEqual(renderedCommands.first?.visibleTileFrame, staleNiriFrame.intersection(screenFrame))

        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(otherWorkspaceId, on: monitor.id))
        XCTAssertTrue(controller.niriLayoutHandler.desiredTabRailInfos().isEmpty)
    }

    func testSelectTabInNiriRequestsFocusWithPointerSelectionOrigin() async throws {
        let controller = makeController()
        controller.niriLayoutHandler.enableNiriLayout()
        let niriEngine = try XCTUnwrap(controller.niriEngine)
        let monitor = Monitor(
            id: .init(displayId: 20_002), displayId: 20_002,
            frame: screenFrame, visibleFrame: screenFrame,
            hasNotch: false, name: "Rail Click"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try makeTransientWorkspace(named: "73", controller: controller)
        let firstToken = addManagedWindow(pid: 963, windowId: 1, to: workspaceId, controller: controller)
        let secondToken = addManagedWindow(pid: 963, windowId: 2, to: workspaceId, controller: controller)
        controller.workspaceManager.withEngineMutationScope {
            let firstNode = niriEngine.addWindow(token: firstToken, to: workspaceId, afterSelection: nil)
            let secondNode = niriEngine.addWindow(token: secondToken, to: workspaceId, afterSelection: firstNode.id)
            if let column = niriEngine.columns(in: workspaceId).first {
                var state = ViewportState(selectedNodeId: firstNode.id)
                _ = niriEngine.consumeWindow(
                    secondNode,
                    into: column,
                    enteringFrom: .right,
                    context: .init(
                        workspaceId: workspaceId,
                        motion: .disabled,
                        workingFrame: screenFrame,
                        gaps: 10,
                        orientation: .horizontal
                    ),
                    state: &state
                )
                column.displayMode = .tabbed
            }
        }
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspaceId, on: monitor.id))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        let column = try XCTUnwrap(niriEngine.columns(in: workspaceId).first)
        let info = TabRailInfo(
            workspaceId: workspaceId,
            owner: .niriColumn(column.id),
            plannedSeq: controller.workspaceManager.worldSeq,
            tileFrame: staleNiriFrame,
            tabCount: 2,
            activeVisualIndex: 0,
            activeWindowId: nil,
            tabs: []
        )

        controller.niriLayoutHandler.selectTabInNiri(info: info, visualIndex: 1, expectedToken: secondToken)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)

        let request = try XCTUnwrap(controller.intentLedger.activeManagedRequest)
        XCTAssertEqual(request.token, secondToken)
        XCTAssertEqual(request.origin, .pointerSelection)
        XCTAssertFalse(controller.intentLedger.allowsMouseToFocusedWarp(for: secondToken))
    }

    func testWindowQueriesReportNiriFullscreen() throws {
        let controller = makeController()
        controller.niriLayoutHandler.enableNiriLayout()
        let niriEngine = try XCTUnwrap(controller.niriEngine)
        let workspaceId = try makeTransientWorkspace(named: "76", controller: controller)
        let fullscreenToken = addManagedWindow(pid: 967, windowId: 1, to: workspaceId, controller: controller)
        let tiledToken = addManagedWindow(pid: 967, windowId: 2, to: workspaceId, controller: controller)

        controller.workspaceManager.withEngineMutationScope {
            let fullscreenNode = niriEngine.addWindow(token: fullscreenToken, to: workspaceId, afterSelection: nil)
            _ = niriEngine.addWindow(token: tiledToken, to: workspaceId, afterSelection: nil)
            fullscreenNode.sizingMode = .fullscreen
        }
        _ = controller.workspaceManager.setManagedFocus(fullscreenToken, in: workspaceId)
        let router = IPCQueryRouter(controller: controller, appVersion: nil, sessionToken: "fullscreen-query-tests")
        router.windowOrderedInProvider = { _ in true }

        let windows = router.windowsResult(IPCQueryRequest(name: .windows, fields: ["window-id", "is-fullscreen"]))
            .windows
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: windows.map { ($0.windowId, $0.isFullscreen) }),
            [1: true, 2: false]
        )
        XCTAssertNil(
            router.windowsResult(IPCQueryRequest(name: .windows, fields: ["window-id"])).windows.first?.isFullscreen
        )
        XCTAssertEqual(router.focusedWindowResult().window?.isFullscreen, true)
        XCTAssertTrue(IPCAutomationManifest.windowFieldCatalog.contains("is-fullscreen"))
    }

    private func makeTransientWorkspace(
        named name: String,
        controller: WMController
    ) throws -> WorkspaceDescriptor.ID {
        controller.settings.workspaces.configurations.append(WorkspaceConfiguration(name: name))
        controller.workspaceManager.applySettings()
        return try XCTUnwrap(controller.workspaceManager.workspaceId(named: name))
    }

    private func addManagedWindow(
        pid: pid_t,
        windowId: Int,
        to workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) -> WindowToken {
        controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
    }

    private func makeController() -> WMController {
        let root = TestTemporaryDirectory.make(prefix: "PomniActiveLayoutRoutingTests")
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
