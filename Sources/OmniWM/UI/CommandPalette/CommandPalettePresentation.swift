// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

enum CommandPalettePresentation {
    static let unavailableMenuStatusText =
        "Open the palette while another app is frontmost to search its menus."
    static let setMarkShortcut = "⌃⌥⇧M"
    static let removeMarkShortcut = "⌃⌥⇧R"

    struct InlineHint: Equatable {
        let title: String
        let shortcut: String
    }

    static func menuModeAvailable(hasMenuFocusTarget: Bool) -> Bool {
        hasMenuFocusTarget
    }

    static func searchPlaceholder(for mode: CommandPaletteMode) -> String {
        switch mode {
        case .windows: "Search windows..."
        case .menu: "Search menu items..."
        case .clipboard: "Search clipboard history..."
        case .commands: "Search OmniWM commands..."
        case .applications: "Search apps and saved entries..."
        case .files: "Search files..."
        }
    }

    static func availableMenuStatusText(for appName: String?) -> String {
        "Searching menus in \(appName ?? "Current App")"
    }

    static func modeHint(for mode: CommandPaletteMode, shortcuts: PresentationShortcuts = .defaults) -> InlineHint {
        InlineHint(title: mode.localizedDisplayName, shortcut: shortcuts.paletteLabel(for: .mode(mode)))
    }

    static func topHitShortcut(at index: Int) -> String {
        "⌘\(index + 1)"
    }

    static func accessibilityValue(_ value: String, topHitShortcut: String?) -> String {
        guard let topHitShortcut else { return value }
        return "\(value), top hit \(topHitShortcut)"
    }

    static func modeNavigationTarget(
        for shortcut: PaletteShortcut,
        currentMode: CommandPaletteMode,
        isMenuModeAvailable: @autoclosure () -> Bool,
        enabledModes: @autoclosure () -> [CommandPaletteMode] = CommandPaletteMode.allCases
    ) -> CommandPaletteMode? {
        if case let .mode(mode) = shortcut {
            return (mode != .menu || isMenuModeAvailable()) && enabledModes().contains(mode) ? mode : nil
        }
        guard shortcut == .nextGroup || shortcut == .previousGroup else { return nil }

        let modes = enabledModes()
        let menuAvailable = isMenuModeAvailable()
        guard currentMode != .menu || menuAvailable,
              let currentIndex = modes.firstIndex(of: currentMode)
        else {
            return modes.first { $0 != .menu || menuAvailable }
        }

        let offset = shortcut == .previousGroup ? -1 : 1
        let targetIndex = (currentIndex + offset + modes.count) % modes.count
        let target = modes[targetIndex]
        if target == .menu, !menuAvailable {
            return modes[(targetIndex + offset + modes.count) % modes.count]
        }
        return target
    }

    static func selectedWindowHint(
        isSummonRightAvailable: Bool, shortcuts: PresentationShortcuts = .defaults
    ) -> InlineHint? {
        guard isSummonRightAvailable else { return nil }
        let shortcut = shortcuts.paletteLabel(for: .alternate)
        guard !shortcut.isEmpty else { return nil }
        return InlineHint(title: "Summon Right", shortcut: shortcut)
    }

    static func allowsSummonRight(
        _ item: CommandPaletteWindowItem,
        isTiling: Bool,
        isCurrentWorkspaceEmpty: Bool
    ) -> Bool {
        !item.isAppHidden && (isCurrentWorkspaceEmpty || isTiling)
    }

    static func windowsStatusText(
        selectedItem: CommandPaletteWindowItem?,
        isSummonRightAvailable: Bool,
        isSelectedWindowEligibleForSummon: Bool = true,
        isCurrentWorkspaceEmpty: Bool = false
    ) -> String {
        if selectedItem?.isAppHidden == true {
            return "Return · Unhide & Focus"
        }

        let summonText = if isCurrentWorkspaceEmpty {
            "Shift-Enter moves here (empty workspace)."
        } else if !isSelectedWindowEligibleForSummon {
            "Shift-Enter unavailable for this window."
        } else if isSummonRightAvailable {
            "Shift-Enter summons right."
        } else {
            "Shift-Enter unavailable without an anchor."
        }
        return "Enter jumps. \(summonText)"
    }
}

extension CommandPaletteMode {
    var symbolName: String {
        switch self {
        case .windows: "macwindow.on.rectangle"
        case .menu: "menubar.rectangle"
        case .clipboard: "clipboard"
        case .commands: "command"
        case .applications: "square.grid.3x3"
        case .files: "folder"
        }
    }

    var localizedDisplayName: String {
        switch self {
        case .windows: "Windows"
        case .menu: "Menu"
        case .clipboard: "Clipboard"
        case .commands: "Commands"
        case .applications: "Launcher"
        case .files: "Files"
        }
    }
}
