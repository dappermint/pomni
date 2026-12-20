// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct CommandPaletteMarkActionsView: View {
    let controller: CommandPaletteController

    var body: some View {
        HStack(spacing: 10) {
            markButton(String(localized: "Mark selected window…"), symbol: "tag", shortcut: .setMark) {
                controller.setMarkOnSelectedWindow()
            }
            markButton(String(localized: "Remove mark…"), symbol: "tag.slash", shortcut: .removeMark) {
                controller.removeMarkFromSelectedWindow()
            }
            .accessibilityHint("Choose a mark to remove from the selected window")
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func markButton(
        _ title: String, symbol: String, shortcut: PaletteShortcut, action: @escaping () -> Void
    ) -> some View {
        let label = controller.shortcuts.paletteLabel(for: shortcut)
        return Button(action: action) {
            HStack(spacing: 6) {
                Label(title, systemImage: symbol)
                if !label.isEmpty {
                    CommandPaletteShortcutBadge(text: label)
                }
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(label)
        .help(label.isEmpty ? title : "\(title) (\(label))")
    }
}
