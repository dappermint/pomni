// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct WorkspaceBarActionButton: View {
    let item: WorkspaceBarLayout.Item
    let itemHeight: CGFloat
    let textColor: Color?
    let bundleID: String?
    let onLaunch: () -> Void

    var body: some View {
        Button(action: activate) {
            switch item {
            case .appleMenu: Image(systemName: "apple.logo")
            case .appMenu: Image(systemName: "menubar.rectangle")
            default: Image(systemName: "square.grid.2x2")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(textColor ?? .primary)
        .frame(width: itemHeight, height: itemHeight)
        .accessibilityLabel(label)
        .help(label)
    }

    private var label: LocalizedStringKey {
        switch item {
        case .appleMenu: "Apple menu"
        case .appMenu: "Application menu"
        default: "Launcher"
        }
    }

    private func activate() {
        let workspace = NSWorkspace.shared
        if item == .launcher {
            if let bundleID, let url = workspace.urlForApplication(withBundleIdentifier: bundleID),
               workspace.open(url) { return }
            onLaunch()
            return
        }
        guard let app = workspace.frontmostApplication else { return }
        MenuAnywhereController.shared.showNativeMenu(for: app, content: item == .appleMenu ? .apple : .application)
    }
}
