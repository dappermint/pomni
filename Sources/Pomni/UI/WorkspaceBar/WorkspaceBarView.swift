// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
struct WorkspaceBarView: View {
    let model: WorkspaceBarModel
    var slice: WorkspaceBarIslandSlice = .all
    var showsSystemStatsButton = false
    @Bindable var motionPolicy: MotionPolicy
    let onFocusWorkspace: (WorkspaceBarItem) -> Void
    let onFocusWindow: (WindowHandle) -> Void
    let onActivateScratchpad: (Int) -> Void
    var onPomniClick: (NSView, NSEvent?) -> Void = { _, _ in }
    var onLaunch: () -> Void = {}
    var onToggleSystemStats: () -> Void = {}
    var onSystemStatsAnchorChange: (NSView?) -> Void = { _ in }
    var interaction: WorkspaceBarIslandInteraction?
    var dragPresentation: WorkspaceBarDragPresentation?
    var notificationBadges: WorkspaceBarBadgeService?
    var shellRuntime: PomniShellRuntime?
    var shellMonitor: Monitor.ID?

    var body: some View {
        if model.snapshot.orientation.isVertical {
            ScrollView(.vertical) {
                content.fixedSize(horizontal: false, vertical: true)
            }
            .scrollIndicators(.hidden)
            .frame(width: model.snapshot.barHeight)
        } else {
            content
        }
    }

    private var content: some View {
        WorkspaceBarContentView(
            snapshot: model.snapshot,
            slice: slice,
            showsSystemStatsButton: showsSystemStatsButton,
            hiddenBarJoinEdge: slice == .secondary ? nil : model.hiddenBarJoinEdge,
            animationsEnabled: motionPolicy.animationsEnabled,
            onFocusWorkspace: onFocusWorkspace,
            onFocusWindow: onFocusWindow,
            onActivateScratchpad: onActivateScratchpad,
            onPomniClick: onPomniClick,
            onLaunch: onLaunch,
            onToggleSystemStats: onToggleSystemStats,
            onSystemStatsAnchorChange: onSystemStatsAnchorChange
        )
        .environment(\.workspaceBarInteraction, interaction)
        .environment(model)
        .environment(dragPresentation)
        .environment(notificationBadges)
        .environment(shellRuntime)
        .environment(\.pomniMonitor, shellMonitor)
    }
}

extension WorkspaceBarView {
    static func barShape(joinedAt edge: PopupAttachment.Edge?) -> UnevenRoundedRectangle {
        let radius = WorkspaceBarGeometry.cornerRadius
        return UnevenRoundedRectangle(
            topLeadingRadius: edge == .above || edge == .left ? 0 : radius,
            bottomLeadingRadius: edge == .below || edge == .left ? 0 : radius,
            bottomTrailingRadius: edge == .below || edge == .right ? 0 : radius,
            topTrailingRadius: edge == .above || edge == .right ? 0 : radius,
            style: .continuous
        )
    }
}

@MainActor
struct WorkspaceBarMeasurementView: View {
    let snapshot: WorkspaceBarSnapshot
    var slice: WorkspaceBarIslandSlice = .all
    var showsSystemStatsButton = false

    var body: some View {
        WorkspaceBarContentView(
            snapshot: snapshot,
            slice: slice,
            showsSystemStatsButton: showsSystemStatsButton,
            animationsEnabled: false,
            onFocusWorkspace: { _ in },
            onFocusWindow: { _ in },
            onActivateScratchpad: { _ in },
            onPomniClick: { _, _ in },
            onLaunch: {},
            onToggleSystemStats: {},
            onSystemStatsAnchorChange: { _ in }
        )
        .fixedSize(horizontal: !snapshot.orientation.isVertical, vertical: snapshot.orientation.isVertical)
    }
}

@MainActor
private struct WorkspaceBarContentView: View {
    let snapshot: WorkspaceBarSnapshot
    var slice: WorkspaceBarIslandSlice = .all
    var showsSystemStatsButton = false
    var hiddenBarJoinEdge: PopupAttachment.Edge?
    let animationsEnabled: Bool
    let onFocusWorkspace: (WorkspaceBarItem) -> Void
    let onFocusWindow: (WindowHandle) -> Void
    let onActivateScratchpad: (Int) -> Void
    let onPomniClick: (NSView, NSEvent?) -> Void
    let onLaunch: () -> Void
    let onToggleSystemStats: () -> Void
    let onSystemStatsAnchorChange: (NSView?) -> Void

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var itemHeight: CGFloat {
        max(20, snapshot.barHeight - 4)
    }

    private var icons: WorkspaceBarIconMetrics {
        WorkspaceBarIconMetrics(itemHeight: itemHeight)
    }

    private var workspaceSpacing: CGFloat {
        snapshot.layout?.spacing ?? 8
    }

    private let windowSpacing: CGFloat = 2
    private let cornerRadius: CGFloat = 6

    private var accentColor: Color? {
        snapshot.accentColor?.swiftUIColor ?? paletteColor("accent")
    }

    private var textColor: Color? {
        snapshot.textColor?.swiftUIColor ?? paletteColor("foreground")
    }

    private func paletteColor(_ key: String) -> Color? {
        guard let value = snapshot.layout?.palette?[key], let color = NSColor(hex: value) else { return nil }
        return Color(nsColor: color)
    }

    private var barShape: UnevenRoundedRectangle {
        WorkspaceBarView.barShape(joinedAt: hiddenBarJoinEdge)
    }

    var body: some View {
        snapshot.orientation.stack(spacing: workspaceSpacing) {
            if let layout = snapshot.layout {
                region(layout.leading)
                if !layout.center.isEmpty || !layout.trailing.isEmpty { Spacer(minLength: 0) }
                region(layout.center)
                if !layout.center.isEmpty { Spacer(minLength: 0) }
                region(layout.trailing)
            } else {
                region([.pomni, .workspaces, .scratchpads, .stats])
            }
        }
        .environment(\.workspaceBarOrientation, snapshot.orientation)
        .padding(snapshot.orientation.isVertical ? .vertical : .horizontal, 4)
        .frame(maxWidth: snapshot.backgroundStyle == .solidBlack ? .infinity : nil, alignment: .leading)
        .frame(
            width: snapshot.orientation.isVertical ? snapshot.barHeight : nil,
            height: snapshot.orientation.isVertical ? nil : snapshot.barHeight
        )
        .background {
            if snapshot.backgroundStyle == .solidBlack {
                WorkspaceBarSurfaceFill(
                    shape: Rectangle(),
                    backgroundStyle: snapshot.backgroundStyle,
                    backgroundOpacity: snapshot.backgroundOpacity
                )
            } else if snapshot.backgroundStyle == .material {
                if let background = paletteColor("background") {
                    barShape.fill(background)
                } else {
                    WorkspaceBarSurfaceFill(
                        shape: barShape,
                        backgroundStyle: snapshot.backgroundStyle,
                        backgroundOpacity: snapshot.backgroundOpacity
                    )
                }

                barShape.strokeBorder(
                    colorSchemeContrast == .increased
                        ? Color.primary.opacity(0.45)
                        : Color.secondary.opacity(0.18),
                    lineWidth: colorSchemeContrast == .increased ? 1 : 0.5
                )
            }
        }
        .animation(
            animationsEnabled && hiddenBarJoinEdge == nil ? .easeOut(duration: 0.12) : nil,
            value: hiddenBarJoinEdge
        )
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder
    private func region(_ items: [WorkspaceBarLayout.Item]) -> some View {
        ForEach(items, id: \.self) { item in
            switch item {
            case .pomni:
                if slice.showsPomniButton {
                    WorkspaceBarMenuButton(
                        iconSize: icons.menu,
                        textColor: textColor,
                        isSecureInputActive: snapshot.secureInputActive,
                        onClick: onPomniClick
                    )
                    .frame(width: itemHeight, height: itemHeight)
                }

            case .workspaces:
                workspaces

            case .scratchpads:
                scratchpads

            case .stats:
                if showsSystemStatsButton {
                    SystemStatsButtonView(
                        itemHeight: itemHeight,
                        showItemBackgrounds: snapshot.showItemBackgrounds,
                        textColor: textColor,
                        onToggle: onToggleSystemStats,
                        onAnchorChange: onSystemStatsAnchorChange
                    )
                }

            case .appleMenu,
                 .appMenu,
                 .launcher:
                if slice != .secondary {
                    WorkspaceBarActionButton(
                        item: item,
                        itemHeight: itemHeight,
                        textColor: textColor,
                        bundleID: snapshot.layout?.launcherBundleID,
                        onLaunch: onLaunch
                    )
                }

            default:
                if slice != .secondary, let layout = snapshot.layout, let widget = layout.widget(item.rawValue) {
                    PomniWidgetView(
                        widget: widget, layout: layout, focus: snapshot.focus, foreground: textColor, height: itemHeight
                    )
                }
            }
        }
    }

    private var workspaces: some View {
        ForEach(slice.items(in: snapshot), id: \.id) { item in
            WorkspaceItemView(
                item: item,
                iconSize: icons.window,
                itemHeight: itemHeight,
                windowSpacing: windowSpacing,
                cornerRadius: cornerRadius,
                animationsEnabled: animationsEnabled,
                showLabels: snapshot.showLabels,
                showItemBackgrounds: snapshot.showItemBackgrounds,
                showAccentHighlights: snapshot.showAccentHighlights,
                inactiveIconOpacity: snapshot.inactiveIconOpacity,
                accentColor: accentColor,
                textColor: textColor,
                onFocusWorkspace: { onFocusWorkspace(item) },
                onFocusWindow: onFocusWindow
            )
        }
    }

    private var scratchpads: some View {
        ForEach(slice.scratchpads(in: snapshot)) { scratchpad in
            ScratchpadPillView(
                item: scratchpad,
                iconSize: icons.window,
                itemHeight: itemHeight,
                animationsEnabled: animationsEnabled,
                showItemBackgrounds: snapshot.showItemBackgrounds,
                showAccentHighlights: snapshot.showAccentHighlights,
                inactiveIconOpacity: snapshot.inactiveIconOpacity,
                accentColor: accentColor,
                textColor: textColor,
                onActivateScratchpad: onActivateScratchpad
            )
        }
    }
}
