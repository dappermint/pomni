// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

enum ThemeRole: String {
    case background
    case surface
    case elevatedSurface
    case foreground
    case secondaryForeground
    case mutedForeground
    case border
    case accent
    case accentForeground
    case success
    case warning
    case error
    case focus
    case shadow
    case scrim
    case badge
    case red
    case orange
    case yellow
    case green
    case mint
    case teal
    case cyan
    case blue
    case indigo
    case purple
    case pink
    case brown
    case gray
    case highestSurface
    case accentContainer
    case accentContainerForeground
    case secondaryAccent
    case secondaryContainer
    case secondaryContainerForeground
    case tertiaryAccent
    case tertiaryContainer
    case tertiaryContainerForeground
}

extension NSColor {
    convenience init?(hex text: String) {
        let digits = text.dropFirst()
        guard text.hasPrefix("#"), digits.count == 6 || digits.count == 8,
              let value = UInt32(digits, radix: 16)
        else {
            return nil
        }
        let rgba = digits.count == 6 ? (value << 8) | 0xFF : value
        self.init(
            srgbRed: CGFloat((rgba >> 24) & 0xFF) / 255,
            green: CGFloat((rgba >> 16) & 0xFF) / 255,
            blue: CGFloat((rgba >> 8) & 0xFF) / 255,
            alpha: CGFloat(rgba & 0xFF) / 255
        )
    }
}
