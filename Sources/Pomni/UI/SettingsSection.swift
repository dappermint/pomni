// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, bar, menuBar
    case workspaces, layouts, monitors, appRules, overview
    case hotkeys, mouseTrackpad, advanced

    var id: String {
        rawValue
    }

    var displayName: String {
        presentation.title
    }

    var icon: String {
        presentation.icon
    }

    var subtitle: String {
        presentation.subtitle
    }

    private struct Presentation {
        let title: String
        let icon: String
        let subtitle: String

        init(_ title: String, _ icon: String, _ subtitle: String) {
            self.title = title
            self.icon = icon
            self.subtitle = subtitle
        }
    }

    private var presentation: Presentation {
        switch self {
        case .general:
            Presentation(
                "General",
                "gearshape",
                "Startup and system integration."
            )
        case .appearance:
            Presentation(
                "Appearance",
                "paintpalette",
                "Choose how Pomni looks and moves."
            )
        case .bar:
            Presentation(
                "Workspace Bar",
                "menubar.rectangle",
                "Choose where the workspace bar sits, what it shows and how it looks."
            )
        case .menuBar:
            Presentation(
                "Menu Bar",
                "menubar.arrow.up.rectangle",
                "Manage Pomni’s menu bar item and hidden apps."
            )
        case .workspaces:
            Presentation(
                "Workspaces",
                "rectangle.3.group",
                "Organize workspaces and choose their layouts and home displays."
            )
        case .layouts:
            Presentation(
                "Layouts",
                "rectangle.split.3x1",
                "Tune window spacing, scrolling columns, and split layouts."
            )
        case .monitors:
            Presentation(
                "Displays",
                "display.2",
                "Set display arrangement, routing, and cross-display behavior."
            )
        case .appRules:
            Presentation(
                "App Rules",
                "app.badge.checkmark",
                "Choose how particular apps and windows are managed."
            )
        case .overview:
            Presentation(
                "Overview",
                "rectangle.grid.2x2",
                "Customize the workspace overview and its controls."
            )
        case .hotkeys:
            Presentation(
                "Keyboard Shortcuts",
                "keyboard",
                "Find commands and assign keyboard or mouse shortcuts."
            )
        case .mouseTrackpad:
            Presentation(
                "Mouse & Trackpad",
                "computermouse",
                "Configure gestures, window manipulation, and pointer focus."
            )
        case .advanced:
            Presentation(
                "Advanced",
                "slider.horizontal.3",
                "Configuration files and command-line tools."
            )
        }
    }
}

enum SettingsSectionGroup: String, CaseIterable, Identifiable {
    case app, desktop, windows, input, tools, support
    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .app: "App"
        case .desktop: "Desktop"
        case .windows: "Windows"
        case .input: "Input"
        case .tools: "Tools"
        case .support: "Support"
        }
    }

    var sections: [SettingsSection] {
        switch self {
        case .app: [.general, .appearance]
        case .desktop: [.bar, .menuBar]
        case .windows: [.workspaces, .layouts, .monitors, .appRules, .overview]
        case .input: [.hotkeys, .mouseTrackpad]
        case .tools: []
        case .support: [.advanced]
        }
    }
}
