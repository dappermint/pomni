// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Observation

struct WorkspaceBarItem: Identifiable, Equatable {
    let id: WorkspaceDescriptor.ID
    let name: String
    let rawName: String
    let isFocused: Bool
    let tiledWindows: [WorkspaceBarWindowItem]
    let floatingWindows: [WorkspaceBarWindowItem]

    var windows: [WorkspaceBarWindowItem] {
        tiledWindows + floatingWindows
    }
}

struct WorkspaceBarProjection: Equatable {
    let items: [WorkspaceBarItem]
    var layoutWindowTargets = false
}

struct WorkspaceBarColumnMembership: Equatable, Sendable {
    let index: Int
    let isActiveTab: Bool
}

struct WorkspaceBarWindowItem: Identifiable, Equatable, @unchecked Sendable {
    let id: WindowToken
    let handle: WindowHandle
    let windowId: Int
    let appName: String
    let bundleId: String?
    let icon: NSImage?
    let isFocused: Bool
    let windowCount: Int
    let hiddenWindowCount: Int
    let allWindows: [WorkspaceBarWindowInfo]
    var column: WorkspaceBarColumnMembership?

    var isAppHidden: Bool {
        hiddenWindowCount == windowCount
    }

    var hasHiddenWindows: Bool {
        hiddenWindowCount > 0
    }

    static func == (lhs: WorkspaceBarWindowItem, rhs: WorkspaceBarWindowItem) -> Bool {
        lhs.id == rhs.id
            && lhs.handle === rhs.handle
            && lhs.windowId == rhs.windowId
            && lhs.appName == rhs.appName
            && lhs.bundleId == rhs.bundleId
            && lhs.icon === rhs.icon
            && lhs.isFocused == rhs.isFocused
            && lhs.windowCount == rhs.windowCount
            && lhs.hiddenWindowCount == rhs.hiddenWindowCount
            && lhs.allWindows == rhs.allWindows
            && lhs.column == rhs.column
    }
}

struct WorkspaceBarWindowInfo: Identifiable, Equatable, @unchecked Sendable {
    let id: WindowToken
    let handle: WindowHandle
    let windowId: Int
    let title: String
    let isFocused: Bool
    let isAppHidden: Bool
}

struct WorkspaceBarSnapshot: Equatable {
    let projection: WorkspaceBarProjection
    let showLabels: Bool
    let layout: WorkspaceBarLayout?
    let focus: PomniFocus
    let showSystemStatsButton: Bool
    let backgroundOpacity: Double
    let inactiveIconOpacity: Double?
    let transparentBackground: Bool
    let solidBlackBackground: Bool
    let showItemBackgrounds: Bool
    let showAccentHighlights: Bool
    let barHeight: CGFloat
    let orientation: WorkspaceBarOrientation
    let accentColor: SettingsColor?
    let textColor: SettingsColor?
    let secureInputActive: Bool

    init(
        projection: WorkspaceBarProjection,
        showLabels: Bool,
        layout: WorkspaceBarLayout? = nil,
        focus: PomniFocus? = nil,
        showSystemStatsButton: Bool,
        backgroundOpacity: Double,
        inactiveIconOpacity: Double? = nil,
        transparentBackground: Bool = false,
        solidBlackBackground: Bool = false,
        showItemBackgrounds: Bool = true,
        showAccentHighlights: Bool = true,
        barHeight: CGFloat,
        accentColor: SettingsColor?,
        textColor: SettingsColor?,
        orientation: WorkspaceBarOrientation = .horizontal,
        secureInputActive: Bool = false
    ) {
        self.focus = focus ?? PomniFocus(projection: projection)
        if let items = layout?.items {
            self.projection = WorkspaceBarProjection(
                items: items.contains(.workspaces) ? projection.items : [],
                layoutWindowTargets: projection.layoutWindowTargets
            )
            self.showSystemStatsButton = items.contains(.stats)
        } else {
            self.projection = projection
            self.showSystemStatsButton = showSystemStatsButton
        }
        self.showLabels = showLabels
        self.layout = layout
        self.backgroundOpacity = backgroundOpacity
        self.inactiveIconOpacity = inactiveIconOpacity
        self.transparentBackground = transparentBackground
        self.solidBlackBackground = solidBlackBackground
        self.showItemBackgrounds = showItemBackgrounds
        self.showAccentHighlights = showAccentHighlights
        self.barHeight = barHeight
        self.orientation = orientation
        self.accentColor = accentColor
        self.textColor = textColor
        self.secureInputActive = secureInputActive
    }

    var items: [WorkspaceBarItem] {
        projection.items
    }

    enum BackgroundStyle: Equatable {
        case transparent
        case solidBlack
        case material
    }

    var backgroundStyle: BackgroundStyle {
        if transparentBackground { return .transparent }
        if solidBlackBackground { return .solidBlack }
        return .material
    }

    var showsBackground: Bool {
        backgroundStyle != .transparent
    }
}

enum WorkspaceBarIslandSlice: Hashable {
    case all
    case active
    case secondary

    var showsPomniButton: Bool {
        self != .secondary
    }

    func items(in snapshot: WorkspaceBarSnapshot) -> [WorkspaceBarItem] {
        switch self {
        case .all: snapshot.items
        case .active: snapshot.items.filter(\.isFocused)
        case .secondary: snapshot.items.filter { !$0.isFocused }
        }
    }
}

@MainActor @Observable
final class WorkspaceBarModel {
    var snapshot: WorkspaceBarSnapshot
    var presentedWindowList: WindowToken?
    var hiddenBarJoinEdge: PopupAttachment.Edge?

    init(snapshot: WorkspaceBarSnapshot) {
        self.snapshot = snapshot
    }
}
