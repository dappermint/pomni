// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
struct WorkspaceItemView: View {
    let item: WorkspaceBarItem
    let iconSize: CGFloat
    let itemHeight: CGFloat
    let windowSpacing: CGFloat
    let cornerRadius: CGFloat
    let animationsEnabled: Bool
    let showLabels: Bool
    let showItemBackgrounds: Bool
    let showAccentHighlights: Bool
    let inactiveIconOpacity: Double?
    let accentColor: Color?
    let textColor: Color?
    let onFocusWorkspace: () -> Void
    let onFocusWindow: (WindowHandle) -> Void

    @State private var isHovered = false
    @Environment(\.workspaceBarOrientation) private var orientation
    @Environment(\.workspaceBarInteraction) private var interaction
    @Environment(WorkspaceBarDragPresentation.self) private var drag: WorkspaceBarDragPresentation?

    private var isDropTarget: Bool {
        drag?.highlights.contains(.workspace(item.id)) == true
    }

    private var dropGapIndex: Int? {
        drag?.highlights.lazy.compactMap { highlight -> Int? in
            guard case let .gap(workspaceId, index) = highlight, workspaceId == item.id else { return nil }
            return index
        }.first
    }

    private func reflowOffset(forIconAt index: Int) -> CGFloat {
        guard let gap = dropGapIndex else { return 0 }
        let halfGap = min(8, iconSize * 0.4) / 2
        return index < gap ? -halfGap : halfGap
    }

    var body: some View {
        orientation.stack(spacing: windowSpacing) {
            if showLabels {
                WorkspaceLabelButton(
                    item: item,
                    itemHeight: itemHeight,
                    showAccentHighlights: showAccentHighlights,
                    accentColor: accentColor,
                    textColor: textColor,
                    onFocusWorkspace: onFocusWorkspace
                )

                if !item.windows.isEmpty {
                    separator
                }
            } else if item.windows.isEmpty {
                WorkspaceLabelButton(
                    item: item,
                    itemHeight: itemHeight,
                    showAccentHighlights: showAccentHighlights,
                    accentColor: accentColor,
                    textColor: textColor,
                    onFocusWorkspace: onFocusWorkspace
                )
            }

            ForEach(Array(item.tiledWindows.enumerated()), id: \.element.id) { index, window in
                WindowIconView(
                    window: window,
                    workspaceId: item.id,
                    icons: WorkspaceBarIconMetrics(itemHeight: itemHeight),
                    isFocused: window.isFocused,
                    isInFocusedWorkspace: item.isFocused,
                    context: .tiled,
                    animationsEnabled: animationsEnabled,
                    showAccentHighlights: showAccentHighlights,
                    inactiveIconOpacity: inactiveIconOpacity,
                    accentColor: accentColor,
                    textColor: textColor,
                    onFocusWindow: onFocusWindow
                )
                .offset(
                    x: orientation.isVertical ? 0 : reflowOffset(forIconAt: index),
                    y: orientation.isVertical ? reflowOffset(forIconAt: index) : 0
                )
                .animation(animationsEnabled ? .spring(duration: 0.2) : nil, value: dropGapIndex)
                .workspaceBarHitRegion(.window(item.id, window.id))
            }

            if !item.tiledWindows.isEmpty && !item.floatingWindows.isEmpty {
                separator
            }

            if !item.floatingWindows.isEmpty {
                FloatingWindowsGroupView(
                    windows: item.floatingWindows,
                    workspaceId: item.id,
                    iconSize: iconSize,
                    itemHeight: itemHeight,
                    isInFocusedWorkspace: item.isFocused,
                    animationsEnabled: animationsEnabled,
                    showItemBackgrounds: showItemBackgrounds,
                    showAccentHighlights: showAccentHighlights,
                    inactiveIconOpacity: inactiveIconOpacity,
                    accentColor: accentColor,
                    textColor: textColor,
                    onFocusWindow: onFocusWindow
                )
            }
        }
        .padding(orientation.isVertical ? .vertical : .horizontal, 8)
        .padding(orientation.isVertical ? .horizontal : .vertical, 2)
        .frame(width: orientation.isVertical ? itemHeight : nil, height: orientation.isVertical ? nil : itemHeight)
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
        .workspaceBarHitRegion(.workspace(item.id))
        .onTapGesture(perform: onFocusWorkspace)
        .background {
            ZStack {
                if showItemBackgrounds, item.isFocused || isHovered {
                    RoundedRectangle(cornerRadius: cornerRadius).fill(.regularMaterial)
                }
                if (showAccentHighlights && item.isFocused) || isDropTarget {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(accentColor ?? .accentColor, lineWidth: isDropTarget ? 1.5 : 1)
                }
            }
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.showMenu) {
            interaction?.onShowMenu(.workspace(item.id))
        }
    }

    private var separator: some View {
        Rectangle().fill(.separator)
            .frame(width: orientation.isVertical ? iconSize : 1, height: orientation.isVertical ? 1 : iconSize)
            .padding(orientation.isVertical ? .vertical : .horizontal, 2)
            .accessibilityHidden(true)
    }
}

@MainActor
private struct WorkspaceLabelButton: View {
    let item: WorkspaceBarItem
    let itemHeight: CGFloat
    let showAccentHighlights: Bool
    let accentColor: Color?
    let textColor: Color?
    let onFocusWorkspace: () -> Void

    @Environment(\.workspaceBarOrientation) private var orientation

    private var resolvedAccentColor: Color {
        accentColor ?? .accentColor
    }

    private var resolvedLabelColor: Color {
        if let textColor {
            return textColor
        }
        return item.isFocused && showAccentHighlights ? resolvedAccentColor : .secondary
    }

    var body: some View {
        Button(action: onFocusWorkspace) {
            Text(item.name)
                .font(.system(
                    size: min(13, max(10, (itemHeight * 0.4).rounded())),
                    weight: .medium,
                    design: .monospaced
                ))
                .foregroundColor(resolvedLabelColor)
                .lineLimit(1)
                .frame(minWidth: min(28, itemHeight), minHeight: itemHeight)
                .fixedSize(horizontal: !orientation.isVertical, vertical: false)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceBarButtonStyle())
        .workspaceBarLabelRegion(item.id)
        .accessibilityLabel("Workspace \(item.name)")
        .accessibilityValue(item.isFocused ? String(localized: "Focused") : "")
        .help("Focus workspace \(item.name)")
    }
}

@MainActor
private struct FloatingWindowsGroupView: View {
    let windows: [WorkspaceBarWindowItem]
    let workspaceId: WorkspaceDescriptor.ID
    let iconSize: CGFloat
    let itemHeight: CGFloat
    let isInFocusedWorkspace: Bool
    let animationsEnabled: Bool
    let showItemBackgrounds: Bool
    let showAccentHighlights: Bool
    let inactiveIconOpacity: Double?
    let accentColor: Color?
    let textColor: Color?
    let onFocusWindow: (WindowHandle) -> Void

    @Environment(\.workspaceBarOrientation) private var orientation

    private var resolvedSecondaryTextColor: Color {
        textColor ?? .secondary
    }

    var body: some View {
        orientation.stack(spacing: 3) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: max(10, iconSize * 0.58), weight: .medium))
                .foregroundStyle(resolvedSecondaryTextColor)
                .accessibilityHidden(true)

            ForEach(windows, id: \.id) { window in
                WindowIconView(
                    window: window,
                    workspaceId: workspaceId,
                    icons: WorkspaceBarIconMetrics(itemHeight: itemHeight),
                    isFocused: window.isFocused,
                    isInFocusedWorkspace: isInFocusedWorkspace,
                    context: .floating,
                    animationsEnabled: animationsEnabled,
                    showAccentHighlights: showAccentHighlights,
                    inactiveIconOpacity: inactiveIconOpacity,
                    accentColor: accentColor,
                    textColor: textColor,
                    onFocusWindow: onFocusWindow
                )
                .workspaceBarHitRegion(.window(workspaceId, window.id))
            }
        }
        .padding(orientation.isVertical ? .vertical : .horizontal, 5)
        .frame(
            width: orientation.isVertical ? max(20, itemHeight - 2) : nil,
            height: orientation.isVertical ? nil : max(20, itemHeight - 2)
        )
        .background {
            if showItemBackgrounds {
                Capsule(style: .continuous)
                    .fill(.thinMaterial)
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.24), lineWidth: 0.75)
                    }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Floating windows")
    }
}
