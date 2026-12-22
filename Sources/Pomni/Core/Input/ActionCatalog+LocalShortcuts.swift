// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation

enum OverviewShortcut: Hashable, CaseIterable {
    case nextDisplay, previousDisplay, nextSelection, previousSelection, closeSelection
}

extension ActionCatalog {
    static func appendLocalShortcutBindings(_ specs: inout [ActionSpec]) {
        let command = UInt32(cmdKey)
        let control = UInt32(controlKey)
        let shift = UInt32(shiftKey)
        appendOverview(.nextDisplay, "nextDisplay", key: kVK_Tab, modifiers: control)
        appendOverview(.previousDisplay, "previousDisplay", key: kVK_Tab, modifiers: control | shift)
        appendOverview(.nextSelection, "nextSelection", key: kVK_Tab)
        appendOverview(.previousSelection, "previousSelection", key: kVK_Tab, modifiers: shift)
        appendOverview(.closeSelection, "closeSelection", key: kVK_ANSI_W, modifiers: command)

        func appendOverview(_ shortcut: OverviewShortcut, _ id: String, key: Int, modifiers: UInt32 = 0) {
            specs.append(action(
                id: "overview.\(id)", command: .overviewShortcut(shortcut), category: .overview,
                binding: KeyBinding(keyCode: UInt32(key), modifiers: modifiers)
            ))
        }
    }
}

extension OverviewShortcut {
    var title: String {
        switch self {
        case .nextDisplay: "Next display"
        case .previousDisplay: "Previous display"
        case .nextSelection: "Next selection"
        case .previousSelection: "Previous selection"
        case .closeSelection: "Close selected window"
        }
    }
}
