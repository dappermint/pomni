// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

enum ThemeRole: Int, CaseIterable {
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

    init?(name: some StringProtocol) {
        guard let role = Self.allCases.first(where: { "\($0)" == name }) else { return nil }
        self = role
    }
}

struct Theme: Equatable {
    var light: [NSColor]
    var dark: [NSColor]
    var derivedLight = Theme.derivedRoles
    var derivedDark = Theme.derivedRoles

    static var native: Theme {
        let colors: [NSColor] = [
            .windowBackgroundColor,
            .controlBackgroundColor,
            .underPageBackgroundColor,
            .labelColor,
            .secondaryLabelColor,
            .tertiaryLabelColor,
            .separatorColor,
            .controlAccentColor,
            .alternateSelectedControlTextColor,
            .systemGreen,
            .systemOrange,
            .systemRed,
            .keyboardFocusIndicatorColor,
            .shadowColor,
            NSColor.black.withAlphaComponent(0.4),
            .systemRed,
            .systemRed,
            .systemOrange,
            .systemYellow,
            .systemGreen,
            .systemMint,
            .systemTeal,
            .systemCyan,
            .systemBlue,
            .systemIndigo,
            .systemPurple,
            .systemPink,
            .systemBrown,
            .systemGray
        ] + Array(repeating: NSColor.clear, count: derivedRoles.count)
        return Theme(light: colors, dark: colors)
    }

    init(light: [NSColor], dark: [NSColor]) {
        self.light = light
        self.dark = dark
    }

    init(light: [String: String], dark: [String: String], name: String, problems: inout [String]) {
        self = .native
        for (appearance, entries, colors, derived) in [
            ("light", light, \Theme.light, \Theme.derivedLight),
            ("dark", dark, \Theme.dark, \Theme.derivedDark)
        ] {
            for (key, text) in entries.sorted(by: { $0.key < $1.key }) {
                guard let role = ThemeRole(name: key), let color = NSColor(hex: text) else {
                    problems
                        .append(
                            "Theme \(name): \(appearance).\(key) must be a role name set to \"#RRGGBB\" or \"#RRGGBBAA\""
                        )
                    continue
                }
                self[keyPath: colors][role.rawValue] = color
                self[keyPath: derived].remove(role)
            }
        }
    }
}

struct ThemeColor: Equatable {
    let light: NSColor
    let dark: NSColor

    init?(_ text: String, theme: Theme) {
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let role = ThemeRole(name: parts[0]),
              let alpha = parts.count == 2 ? Double(parts[1]) : 1, (0 ... 1).contains(alpha)
        else {
            return nil
        }
        let faded = { (color: NSColor) in color.withAlphaComponent(color.alphaComponent * alpha) }
        light = faded(theme.resolvedColor(role, dark: false))
        dark = faded(theme.resolvedColor(role, dark: true))
    }

    func color(dark isDark: Bool) -> NSColor {
        isDark ? dark : light
    }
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
