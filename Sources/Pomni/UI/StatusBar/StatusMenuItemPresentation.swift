// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

extension StatusMenuItem {
    var title: String {
        switch self {
        case .hiddenIcons: "Show Hidden Icons"
        case .focusWorkspaceBar: "Focus Workspace Bar"
        case .settings: "Settings"
        case .appRules: "App Rules"
        case .checkForUpdates: "Check for Updates..."
        case .advanced: "Advanced"
        case .diagnostics: "Diagnostics"
        case .helpLinks: "Help & Links"
        }
    }

    var icon: String {
        switch self {
        case .hiddenIcons: "eye"
        case .focusWorkspaceBar: "menubar.rectangle"
        case .settings: "gearshape"
        case .appRules: "slider.horizontal.3"
        case .checkForUpdates: "arrow.down.circle"
        case .advanced: "slider.horizontal.3"
        case .diagnostics: "stethoscope"
        case .helpLinks: "questionmark.circle"
        }
    }
}
