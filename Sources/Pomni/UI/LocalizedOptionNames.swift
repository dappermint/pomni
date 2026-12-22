// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension LayoutType {
    var localizedDisplayName: String {
        switch self {
        case .defaultLayout: "Default"
        case .niri: "Niri (Scrolling)"
        }
    }
}

extension WindowRuleLayoutAction {
    var localizedDisplayName: String {
        switch self {
        case .auto: "Automatic"
        case .tile: "Tile"
        case .float: "Float"
        }
    }
}

extension SingleWindowFit.Mode {
    var localizedDisplayName: String {
        switch self {
        case .fill: "Full Screen"
        case .custom: "Custom (W:H)"
        case .containerPrimarySpan: "Container Primary Span"
        }
    }
}

extension CenterFocusedColumn {
    var localizedDisplayName: String {
        switch self {
        case .never: "Never"
        case .always: "Always"
        case .onOverflow: "On Overflow"
        }
    }
}

extension TrackpadScrollStyle {
    var localizedDisplayName: String {
        switch self {
        case .snap: "Snap to Columns"
        case .momentum: "Momentum"
        }
    }
}

extension ScrollModifierKey {
    var localizedDisplayName: String {
        switch self {
        case .optionShift: "Option+Shift (⌥⇧)"
        case .controlShift: "Control+Shift (⌃⇧)"
        case .commandShift: "Command+Shift (⌘⇧)"
        case .controlOptionShift: "Control+Option+Shift (⌃⌥⇧)"
        case .optionCommandShift: "Option+Command+Shift (⌥⌘⇧)"
        case .controlCommandShift: "Control+Command+Shift (⌃⌘⇧)"
        case .controlOptionCommandShift: "Control+Option+Command+Shift (⌃⌥⌘⇧)"
        }
    }
}

extension FocusLockModifier {
    var localizedDisplayName: String {
        displayName
    }
}

extension ModifierChord {
    var localizedDisplayName: String {
        displayName
    }
}
