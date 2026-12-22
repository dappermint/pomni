// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import XCTest

@MainActor
final class WorkspaceBarMenuModelTests: XCTestCase {
    private let mainMonitor = Monitor.ID(displayId: 1)
    private let sideMonitor = Monitor.ID(displayId: 2)
    private let ws1 = WorkspaceDescriptor.ID()
    private let ws2 = WorkspaceDescriptor.ID()
    private let ws3 = WorkspaceDescriptor.ID()
    private let windowA = WindowToken(pid: 10, windowId: 1)
    private let windowB = WindowToken(pid: 10, windowId: 2)

    private func facts(
        displays: Int = 2,
        focusedWorkspace: WorkspaceDescriptor.ID? = nil
    ) -> WorkspaceBarMenuFacts {
        var all = [
            WorkspaceBarMenuFacts.Display(
                id: mainMonitor,
                name: "Main",
                workspaces: [.init(id: ws1, name: "1"), .init(id: ws2, name: "2")]
            ),
            WorkspaceBarMenuFacts.Display(
                id: sideMonitor,
                name: "Side",
                workspaces: [.init(id: ws3, name: "3")]
            )
        ]
        all = Array(all.prefix(displays))
        return WorkspaceBarMenuFacts(
            displays: all,
            focusedWindowWorkspaceId: focusedWorkspace
        )
    }

    private func windowTarget(
        _ token: WindowToken,
        title: String = "Doc",
        workspace: WorkspaceDescriptor.ID? = nil,
        canMove: Bool = true
    ) -> WorkspaceBarWindowMenuTarget {
        WorkspaceBarWindowMenuTarget(
            token: token,
            title: title,
            workspaceId: workspace ?? ws1,
            monitorId: mainMonitor,
            isFloating: false,
            canMove: canMove
        )
    }

    private func action(_ items: [WorkspaceBarMenuItem], titled title: String) -> WorkspaceBarMenuItem? {
        items.first {
            switch $0 {
            case let .action(itemTitle, _, _),
                 let .submenu(itemTitle, _): itemTitle == title
            default: false
            }
        }
    }

    func testWorkspaceMenuOffersFocusMoveRenameLayoutAndMonitorMove() {
        let target = WorkspaceBarWorkspaceMenuTarget(id: ws2, monitorId: mainMonitor, isConfigured: true)
        let items = WorkspaceBarMenuBuilder.workspaceMenu(for: target, facts: facts(focusedWorkspace: ws1))

        XCTAssertEqual(items.first, .action("Focus Workspace", .focusWorkspace(ws2)))
        XCTAssertEqual(action(items, titled: "Move Focused Window Here"), .action(
            "Move Focused Window Here",
            .moveFocusedWindow(toWorkspace: ws2)
        ))
        XCTAssertEqual(action(items, titled: "Layout"), .submenu("Layout", [
            .action(LayoutType.niri.localizedDisplayName, .setLayout(ws2, .niri), isChecked: true)
        ]))
        XCTAssertEqual(action(items, titled: "Move Workspace to Display"), .submenu(
            "Move Workspace to Display",
            [.action("Side", .moveWorkspaceToMonitor(ws2, sideMonitor))]
        ))
    }

    func testWorkspaceMenuOmitsUnavailableActions() {
        let target = WorkspaceBarWorkspaceMenuTarget(
            id: ws1,
            monitorId: mainMonitor,
            isConfigured: false
        )
        let items = WorkspaceBarMenuBuilder.workspaceMenu(for: target, facts: facts(displays: 1, focusedWorkspace: ws1))

        XCTAssertEqual(items, [.action("Focus Workspace", .focusWorkspace(ws1))])
    }

    func testWindowMenuGroupsTargetsByMonitorAndExcludesOwnWorkspace() {
        let items = WorkspaceBarMenuBuilder.windowMenu(for: [windowTarget(windowA)], facts: facts())

        XCTAssertEqual(action(items, titled: "Move to Workspace"), .submenu("Move to Workspace", [
            .header("Main"),
            .action("2", .moveWindowsToWorkspace([windowA], ws2)),
            .header("Side"),
            .action("3", .moveWindowsToWorkspace([windowA], ws3))
        ]))
        XCTAssertEqual(action(items, titled: "Move to Display"), .submenu(
            "Move to Display",
            [.action("Side", .moveWindowsToMonitor([windowA], sideMonitor))]
        ))
        XCTAssertEqual(action(items, titled: "Float Window"), .action("Float Window", .toggleFloating(windowA)))
        XCTAssertEqual(items.last, .action("Close Window", .closeWindow(windowA)))
    }

    func testSingleMonitorWindowMenuOmitsSectionHeaders() {
        let items = WorkspaceBarMenuBuilder.windowMenu(for: [windowTarget(windowA)], facts: facts(displays: 1))

        XCTAssertEqual(action(items, titled: "Move to Workspace"), .submenu(
            "Move to Workspace",
            [.action("2", .moveWindowsToWorkspace([windowA], ws2))]
        ))
        XCTAssertNil(action(items, titled: "Move to Display"))
    }

    func testWindowMenuOmitsMovesForUnmovableWindows() {
        let items = WorkspaceBarMenuBuilder.windowMenu(
            for: [windowTarget(windowA, canMove: false)],
            facts: facts()
        )

        XCTAssertEqual(items, [
            .action("Create App Rule…", .createAppRule(windowA)),
            .separator,
            .action("Close Window", .closeWindow(windowA))
        ])
    }

    func testGroupedWindowMenuMovesAllAndOffersPerWindowSubmenus() {
        let items = WorkspaceBarMenuBuilder.windowMenu(
            for: [windowTarget(windowA, title: "First"), windowTarget(windowB, title: "Second")],
            facts: facts(displays: 1)
        )

        XCTAssertEqual(action(items, titled: "Move All to Workspace"), .submenu(
            "Move All to Workspace",
            [.action("2", .moveWindowsToWorkspace([windowA, windowB], ws2))]
        ))
        guard case let .submenu(_, firstItems)? = action(items, titled: "First"),
              case let .submenu(_, secondItems)? = action(items, titled: "Second")
        else {
            return XCTFail("missing per-window submenus")
        }
        XCTAssertEqual(firstItems.last, .action("Close Window", .closeWindow(windowA)))
        XCTAssertEqual(secondItems.last, .action("Close Window", .closeWindow(windowB)))
    }
}
