// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import SwiftUI
import XCTest

private struct NarrowWidthLayout: Layout {
    let width: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        subviews.first?.sizeThatFits(
            ProposedViewSize(width: width, height: proposal.height)
        ) ?? .zero
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        subviews.first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: bounds.height)
        )
    }
}

@MainActor
final class WorkspaceBarViewLayoutTests: XCTestCase {
    func testConfiguredAndDefaultInactiveIconOpacity() {
        let window = makeWindowItem(appName: "Notes", windowCount: 1, hiddenWindowCount: 0)

        XCTAssertEqual(
            WorkspaceBarWindowPresentation(
                window: window,
                context: .tiled,
                isFocused: false,
                isInFocusedWorkspace: true,
                inactiveIconOpacity: 0.27
            ).iconOpacity,
            0.27
        )
        XCTAssertEqual(
            WorkspaceBarIconOpacity.standard(isFocused: false, isInFocusedWorkspace: true, configured: nil),
            0.4
        )
        XCTAssertEqual(
            WorkspaceBarIconOpacity.standard(isFocused: false, isInFocusedWorkspace: false, configured: nil),
            0.5
        )
        XCTAssertEqual(
            WorkspaceBarIconOpacity.standard(isFocused: true, isInFocusedWorkspace: false, configured: 0.27),
            1
        )
    }

    func testConfiguredInactiveOpacityPreservesHiddenAppStatus() {
        let window = makeWindowItem(appName: "Mail", windowCount: 2, hiddenWindowCount: 2)
        let presentation = WorkspaceBarWindowPresentation(
            window: window,
            context: .floating,
            isFocused: false,
            isInFocusedWorkspace: false,
            inactiveIconOpacity: 0.2
        )

        XCTAssertEqual(presentation.iconOpacity, 0.9)
        XCTAssertEqual(presentation.hiddenIndicatorStyle, .appHidden)
        XCTAssertTrue(presentation.appliesHiddenTint)
    }

    func testWindowPresentationDistinguishesAppHiddenAndPartialGroups() {
        let hiddenWindow = makeWindowItem(
            appName: "Mail",
            windowCount: 1,
            hiddenWindowCount: 1,
            isFocused: true
        )
        let hiddenPresentation = WorkspaceBarWindowPresentation(
            window: hiddenWindow,
            context: .tiled,
            isFocused: true,
            isInFocusedWorkspace: true
        )

        XCTAssertEqual(hiddenPresentation.hiddenIndicatorStyle, .appHidden)
        XCTAssertTrue(hiddenPresentation.appliesHiddenTint)
        XCTAssertEqual(hiddenPresentation.iconOpacity, 0.9)
        XCTAssertEqual(hiddenPresentation.accessibilityLabel, "Mail window, Window 1")
        XCTAssertEqual(hiddenPresentation.accessibilityValue, "Focused, App hidden")
        XCTAssertEqual(hiddenPresentation.accessibilityHint, "Unhides the app and focuses this window")

        let partialGroup = makeWindowItem(
            appName: "Browser",
            windowCount: 3,
            hiddenWindowCount: 1
        )
        let partialPresentation = WorkspaceBarWindowPresentation(
            window: partialGroup,
            context: .floating,
            isFocused: false,
            isInFocusedWorkspace: true
        )

        XCTAssertEqual(partialPresentation.hiddenIndicatorStyle, .partiallyHidden)
        XCTAssertFalse(partialPresentation.appliesHiddenTint)
        XCTAssertEqual(partialPresentation.iconOpacity, 0.4)
        XCTAssertEqual(partialPresentation.accessibilityLabel, "Browser, 3 floating windows")
        XCTAssertEqual(partialPresentation.accessibilityValue, "1 of 3 windows hidden")
        XCTAssertEqual(partialPresentation.accessibilityHint, "Opens the window list")
    }

    func testWindowPresentationUsesExactVisibleAndAllHiddenGroupActions() {
        let visibleWindow = makeWindowItem(appName: "Notes", windowCount: 1, hiddenWindowCount: 0)
        let visiblePresentation = WorkspaceBarWindowPresentation(
            window: visibleWindow,
            context: .tiled,
            isFocused: false,
            isInFocusedWorkspace: false
        )

        XCTAssertNil(visiblePresentation.hiddenIndicatorStyle)
        XCTAssertFalse(visiblePresentation.appliesHiddenTint)
        XCTAssertEqual(visiblePresentation.iconOpacity, 0.5)
        XCTAssertEqual(visiblePresentation.accessibilityValue, "")
        XCTAssertEqual(visiblePresentation.accessibilityHint, "Focuses this window")

        let hiddenGroup = makeWindowItem(appName: "Terminal", windowCount: 2, hiddenWindowCount: 2)
        let hiddenGroupPresentation = WorkspaceBarWindowPresentation(
            window: hiddenGroup,
            context: .tiled,
            isFocused: false,
            isInFocusedWorkspace: false
        )

        XCTAssertEqual(hiddenGroupPresentation.accessibilityValue, "All 2 windows hidden")
    }

    func testWindowListRowPresentationDescribesRevealAction() {
        let token = WindowToken(pid: 42, windowId: 1)
        let hiddenInfo = WorkspaceBarWindowInfo(
            id: token,
            handle: WindowHandle(id: token),
            windowId: token.windowId,
            title: "Compose",
            isFocused: true,
            isAppHidden: true
        )
        let hiddenPresentation = WorkspaceBarWindowListRowPresentation(window: hiddenInfo)

        XCTAssertEqual(hiddenPresentation.accessibilityValue, "Focused, App hidden")
        XCTAssertEqual(hiddenPresentation.accessibilityHint, "Unhides the app and focuses this window")
        XCTAssertEqual(hiddenPresentation.help, "Unhide and focus Compose")

        let visibleToken = WindowToken(pid: 42, windowId: 2)
        let visibleInfo = WorkspaceBarWindowInfo(
            id: visibleToken,
            handle: WindowHandle(id: visibleToken),
            windowId: visibleToken.windowId,
            title: "Inbox",
            isFocused: false,
            isAppHidden: false
        )
        let visiblePresentation = WorkspaceBarWindowListRowPresentation(window: visibleInfo)

        XCTAssertEqual(visiblePresentation.accessibilityValue, "")
        XCTAssertEqual(visiblePresentation.accessibilityHint, "Focuses this window")
        XCTAssertEqual(visiblePresentation.help, "Focus Inbox")
    }

    func testHiddenIndicatorsPreserveWorkspaceBarMeasurement() {
        let widths = [
            makeWindowItem(appName: "Browser", windowCount: 3, hiddenWindowCount: 0),
            makeWindowItem(appName: "Browser", windowCount: 3, hiddenWindowCount: 1),
            makeWindowItem(appName: "Browser", windowCount: 3, hiddenWindowCount: 3)
        ].map { window in
            let snapshot = makeSnapshot(windows: [window], barHeight: 24)
            let hostingView = NSHostingView(
                rootView: WorkspaceBarMeasurementView(snapshot: snapshot)
            )
            hostingView.layoutSubtreeIfNeeded()
            return hostingView.fittingSize
        }

        XCTAssertEqual(widths[1].width, widths[0].width, accuracy: 0.5)
        XCTAssertEqual(widths[2].width, widths[0].width, accuracy: 0.5)
        XCTAssertEqual(widths[1].height, widths[0].height, accuracy: 0.5)
        XCTAssertEqual(widths[2].height, widths[0].height, accuracy: 0.5)
    }

    func testWorkspaceLabelsKeepIntrinsicWidthUnderNarrowProposal() {
        let proposalWidth: CGFloat = 40
        let barHeight: CGFloat = 24

        for (name, windowCount) in [
            ("Sync", 1),
            ("Ship", 5),
            ("Lab", 0),
            ("Sandbox", 0),
            ("Chill", 3)
        ] {
            let windows = (0 ..< windowCount).map { index in
                let token = WindowToken(pid: 1, windowId: index + 1)
                let handle = WindowHandle(id: token)
                return WorkspaceBarWindowItem(
                    id: token,
                    handle: handle,
                    windowId: token.windowId,
                    appName: "App \(index + 1)",
                    bundleId: nil,
                    icon: nil,
                    isFocused: false,
                    windowCount: 1,
                    hiddenWindowCount: 0,
                    allWindows: [
                        WorkspaceBarWindowInfo(
                            id: token,
                            handle: handle,
                            windowId: token.windowId,
                            title: "Window \(index + 1)",
                            isFocused: false,
                            isAppHidden: false
                        )
                    ]
                )
            }
            let item = WorkspaceBarItem(
                id: UUID(),
                name: name,
                rawName: name,
                isFocused: false,
                tiledWindows: windows,
                floatingWindows: []
            )
            let snapshot = WorkspaceBarSnapshot(
                projection: WorkspaceBarProjection(items: [item]),
                showLabels: true,
                showSystemStatsButton: false,
                backgroundOpacity: 0.6,
                barHeight: barHeight,
                accentColor: nil,
                textColor: nil
            )
            let measurementView = NSHostingView(
                rootView: WorkspaceBarMeasurementView(snapshot: snapshot)
            )
            let hostingView = NSHostingView(
                rootView: NarrowWidthLayout(width: proposalWidth) {
                    WorkspaceBarView(
                        model: WorkspaceBarModel(snapshot: snapshot),
                        motionPolicy: MotionPolicy(animationsEnabled: false),
                        onFocusWorkspace: { _ in },
                        onFocusWindow: { _ in }
                    )
                }
            )

            measurementView.layoutSubtreeIfNeeded()
            hostingView.layoutSubtreeIfNeeded()

            XCTAssertGreaterThan(hostingView.fittingSize.width, proposalWidth, name)
            XCTAssertEqual(
                hostingView.fittingSize.width,
                measurementView.fittingSize.width,
                accuracy: 0.5,
                name
            )
            XCTAssertEqual(hostingView.fittingSize.height, barHeight, name)
        }
    }

    func testVerticalMeasurementStacksWindowsAndStatsWithinThickness() {
        let windows = (0 ..< 4).map {
            makeWindowItem(appName: "App \($0)", windowCount: 1, hiddenWindowCount: 0, tokenOffset: $0)
        }
        let item = WorkspaceBarItem(
            id: UUID(), name: "Long workspace label", rawName: "1", isFocused: true,
            tiledWindows: Array(windows.prefix(2)), floatingWindows: Array(windows.suffix(2))
        )
        let snapshot = WorkspaceBarSnapshot(
            projection: WorkspaceBarProjection(items: [item]),
            showLabels: true, showSystemStatsButton: true, backgroundOpacity: 0.6,
            barHeight: 32, accentColor: nil, textColor: nil, orientation: .vertical
        )
        let plain = NSHostingView(rootView: WorkspaceBarMeasurementView(snapshot: snapshot))
        plain.layoutSubtreeIfNeeded()
        XCTAssertEqual(plain.fittingSize.width, 32, accuracy: 0.5)
        XCTAssertGreaterThan(plain.fittingSize.height, 100)
    }

    private func makeWindowItem(
        appName: String,
        windowCount: Int,
        hiddenWindowCount: Int,
        isFocused: Bool = false,
        tokenOffset: Int = 0
    ) -> WorkspaceBarWindowItem {
        let infos = (0 ..< windowCount).map { index in
            let token = WindowToken(
                pid: 42 + Int32(tokenOffset + index),
                windowId: tokenOffset + index + 1
            )
            return WorkspaceBarWindowInfo(
                id: token,
                handle: WindowHandle(id: token),
                windowId: token.windowId,
                title: "Window \(index + 1)",
                isFocused: isFocused && index == 0,
                isAppHidden: index < hiddenWindowCount
            )
        }
        let first = infos[0]
        return WorkspaceBarWindowItem(
            id: first.id,
            handle: first.handle,
            windowId: first.windowId,
            appName: appName,
            bundleId: nil,
            icon: nil,
            isFocused: isFocused,
            windowCount: windowCount,
            hiddenWindowCount: hiddenWindowCount,
            allWindows: infos
        )
    }

    private func makeSnapshot(
        windows: [WorkspaceBarWindowItem],
        barHeight: CGFloat
    ) -> WorkspaceBarSnapshot {
        let item = WorkspaceBarItem(
            id: UUID(),
            name: "Workspace",
            rawName: "Workspace",
            isFocused: true,
            tiledWindows: windows,
            floatingWindows: []
        )
        return WorkspaceBarSnapshot(
            projection: WorkspaceBarProjection(items: [item]),
            showLabels: true,
            showSystemStatsButton: false,
            backgroundOpacity: 0.6,
            barHeight: barHeight,
            accentColor: nil,
            textColor: nil
        )
    }
}
