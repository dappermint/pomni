// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

enum DiagnosticsIssueSeverity: Equatable {
    case warning
    case critical
}

enum DockEdge: String, Equatable {
    case left
    case right
    case bottom

    var displayName: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .bottom: "Bottom"
        }
    }

    var localizedName: String {
        switch self {
        case .left:
            "left"
        case .right:
            "right"
        case .bottom:
            "bottom"
        }
    }
}

struct DiagnosticsIssue: Identifiable, Equatable {
    enum Kind: Equatable {
        case accessibilityNotGranted
        case inputTapUnavailable(InputTapFailure)
        case hotkeyRegistration(command: String, reason: HotkeyRegistrationFailureReason)
        case hotkeyCoFireAdvisory(actionID: String, command: String, chord: String, advisory: String)
        case hotkeySidedHyper(actionID: String, command: String, chord: String, side: String)
        case fixedDock(monitorName: String, edge: DockEdge, inset: CGFloat, displayId: CGDirectDisplayID)
        case horizontalDisplayArrangement(
            firstName: String,
            secondName: String,
            firstDisplayId: CGDirectDisplayID,
            secondDisplayId: CGDirectDisplayID
        )
        case settingsPersistenceBlocked(reason: String)
        case settingsInvalidRejected(reason: String)
    }

    let kind: Kind
    let configFileURL: URL?

    init(kind: Kind, configFileURL: URL? = nil) {
        self.kind = kind
        self.configFileURL = configFileURL
    }

    var opensConfigFileDirectly: Bool {
        configFileURL?.lastPathComponent == "defaults.yaml"
    }

    var id: String {
        switch kind {
        case .accessibilityNotGranted: "accessibility"
        case .inputTapUnavailable: "input-tap"
        case let .hotkeyRegistration(command, _): "hotkey:\(command)"
        case let .hotkeyCoFireAdvisory(actionID, _, _, _): "hotkey-advisory:\(actionID)"
        case let .hotkeySidedHyper(actionID, _, _, _): "hotkey-sided-hyper:\(actionID)"
        case let .fixedDock(_, edge, _, displayId): "fixedDock:\(displayId):\(edge.rawValue)"
        case let .horizontalDisplayArrangement(_, _, first, second): "displayArrangement:\(first):\(second)"
        case .settingsPersistenceBlocked: "settings-persistence-blocked"
        case .settingsInvalidRejected: "settings-invalid-rejected"
        }
    }

    var severity: DiagnosticsIssueSeverity {
        switch kind {
        case .accessibilityNotGranted,
             .settingsPersistenceBlocked:
            .critical
        case .inputTapUnavailable,
             .hotkeyRegistration,
             .hotkeyCoFireAdvisory,
             .hotkeySidedHyper,
             .fixedDock,
             .horizontalDisplayArrangement,
             .settingsInvalidRejected:
            .warning
        }
    }

    var title: String {
        switch kind {
        case .accessibilityNotGranted: "Accessibility access required"
        case .inputTapUnavailable: "Some input features are unavailable"
        case let .hotkeyRegistration(command, _): "Hotkey unavailable: \(command)"
        case let .hotkeyCoFireAdvisory(_, command, _, _): "Hotkey may conflict: \(command)"
        case let .hotkeySidedHyper(_, command, _, _): "Hyper shortcut may not fire: \(command)"
        case let .fixedDock(monitorName, _, _, _): "Fixed Dock detected on \(monitorName)"
        case .horizontalDisplayArrangement: "Unsupported vertical display overlap detected"
        case .settingsPersistenceBlocked: "Settings writes blocked"
        case .settingsInvalidRejected: "Invalid settings left untouched"
        }
    }

    var message: String {
        switch kind {
        case .accessibilityNotGranted:
            "Pomni needs Accessibility access to observe and manage windows."
        case let .inputTapUnavailable(failure):
            "\(failure.message) \(failure.details) \(failure.remediation)"
        case let .hotkeyRegistration(_, reason):
            switch reason {
            case .duplicateBinding: "Two Pomni commands are bound to this shortcut."
            case .systemReserved: "macOS or another app already uses this shortcut."
            case .eventTapUnavailable: "Pomni could not capture input for this shortcut."
            }
        case let .hotkeyCoFireAdvisory(_, _, _, advisory):
            advisory
        case let .hotkeySidedHyper(_, command, chord, side):
            "\(command) is restricted to \(side)-side modifiers (\(chord)). The Hyper key sends generic modifiers, "
                + "not specific left/right keys, so this shortcut won't trigger from Hyper "
                + "(only from physically holding all four \(side) modifier keys at once)."
        case let .fixedDock(_, edge, inset, _):
            "The Dock appears to reserve \(Int(inset.rounded())) px on the \(edge.displayName.lowercased()) edge. "
                + "Parked windows can be clamped to the Dock boundary and leave a visible strip."
        case let .horizontalDisplayArrangement(firstName, secondName, _, _):
            "\(firstName) and \(secondName) overlap vertically in the display arrangement. "
                + "Horizontally parked windows can bleed onto the neighboring display."
        case let .settingsPersistenceBlocked(reason):
            "Pomni left \(configPath) untouched and blocked configuration writes: \(reason)"
        case let .settingsInvalidRejected(reason):
            "Pomni could not decode \(configPath) and left the file untouched: \(reason) The active settings were not changed."
        }
    }

    var remediation: String {
        if opensConfigFileDirectly {
            return "Correct defaults.yaml. If Nix generates it, edit the Nix configuration and rebuild."
        }
        return switch kind {
        case .accessibilityNotGranted:
            "Open System Settings → Privacy & Security → Accessibility and enable Pomni."
        case let .inputTapUnavailable(failure):
            failure.remediation
        case let .hotkeyRegistration(_, reason):
            switch reason {
            case .duplicateBinding: "Assign a unique chord to one of the commands in Hotkeys."
            case .systemReserved: "Reassign this command to a free chord in Hotkeys."
            case .eventTapUnavailable: "Open Diagnostics to retry input capture."
            }
        case .hotkeyCoFireAdvisory:
            "Reassign this command in Hotkeys, or clear the conflicting shortcut in System Settings → Keyboard."
        case .hotkeySidedHyper:
            "In Hotkeys, set this shortcut's modifier side to “Either”, or re-record it without a side restriction. "
                + "A single Hyper key emits generic modifier flags, so a left- or right-restricted binding cannot match it."
        case .fixedDock:
            "Enable Dock auto-hide in System Settings → Desktop & Dock, or move the Dock off the parking edge."
        case .horizontalDisplayArrangement:
            "Arrange displays vertically or diagonally in System Settings → Displays so frames do not overlap."
        case .settingsPersistenceBlocked:
            "Resolve the reported file problem at \(configPath), then reload or restart Pomni."
        case .settingsInvalidRejected:
            "Correct the reported value in \(configPath) and save the file to apply your settings."
        }
    }

    var systemSettingsURLString: String? {
        switch kind {
        case .accessibilityNotGranted:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case let .inputTapUnavailable(failure):
            failure.missingPermission?.settingsURL?.absoluteString
        case .fixedDock:
            "x-apple.systempreferences:com.apple.preference.dock"
        case .horizontalDisplayArrangement:
            "x-apple.systempreferences:com.apple.preference.displays"
        case .hotkeyRegistration,
             .hotkeyCoFireAdvisory:
            "x-apple.systempreferences:com.apple.preference.keyboard"
        case .hotkeySidedHyper,
             .settingsPersistenceBlocked,
             .settingsInvalidRejected:
            nil
        }
    }

    var revealsConfigFolder: Bool {
        switch kind {
        case .settingsPersistenceBlocked,
             .settingsInvalidRejected:
            true
        default:
            false
        }
    }

    private var configPath: String {
        (configFileURL ?? SettingsFilePersistence.fileURL).path
    }
}

extension DiagnosticsIssue {
    var localizedTitle: String {
        switch kind {
        case .accessibilityNotGranted: "Accessibility access required"
        case .inputTapUnavailable: title
        case let .hotkeyRegistration(command, _):
            "Hotkey unavailable: \(localizedCommand(command))"
        case let .hotkeyCoFireAdvisory(actionID, command, _, _):
            "Hotkey may conflict: \(localizedCommand(command, actionID: actionID))"
        case let .hotkeySidedHyper(actionID, command, _, _):
            "Hyper shortcut may not fire: \(localizedCommand(command, actionID: actionID))"
        case let .fixedDock(monitorName, _, _, _):
            "Fixed Dock detected on \(monitorName)"
        case .horizontalDisplayArrangement:
            "Unsupported vertical display overlap detected"
        case .settingsPersistenceBlocked: "Settings writes blocked"
        case .settingsInvalidRejected: "Invalid settings left untouched"
        }
    }

    var localizedMessage: String {
        switch kind {
        case .accessibilityNotGranted:
            return "Pomni needs Accessibility access to observe and manage windows."
        case let .inputTapUnavailable(failure):
            return "\(failure.message) \(failure.details)"
        case let .hotkeyRegistration(_, reason):
            switch reason {
            case .duplicateBinding:
                return "Two Pomni commands are bound to this shortcut."
            case .systemReserved:
                return "macOS or another app already uses this shortcut."
            case .eventTapUnavailable:
                return "Pomni could not capture input for this shortcut."
            }
        case let .hotkeyCoFireAdvisory(actionID, _, _, advisory):
            if actionID == "openCommandPalette" {
                return "The Command Palette shortcut (Control+Option+Space) matches an enabled macOS system shortcut. macOS documents this chord for “Select next source in Input menu,” so both can fire together. Reassign this hotkey or clear the matching macOS shortcut in System Settings → Keyboard → Keyboard Shortcuts → Input Sources."
            } else {
                return advisory
            }
        case let .hotkeySidedHyper(actionID, command, chord, side):
            let localizedSide = side == "Left"
                ? "left"
                : "right"
            return "\(localizedCommand(command, actionID: actionID)) is restricted to \(localizedSide)-side modifiers (\(chord)). The Hyper key sends generic modifiers, not specific left/right keys, so this shortcut won't trigger from Hyper (only from physically holding all four \(localizedSide) modifier keys at once)."
        case let .fixedDock(_, edge, inset, _):
            return "The Dock appears to reserve \(Int(inset.rounded())) px on the \(edge.localizedName) edge. Parked windows can be clamped to the Dock boundary and leave a visible strip."
        case let .horizontalDisplayArrangement(firstName, secondName, _, _):
            return "\(firstName) and \(secondName) overlap vertically in the display arrangement. Horizontally parked windows can bleed onto the neighboring display."
        case let .settingsPersistenceBlocked(reason):
            return "Pomni left \(configPath) untouched and blocked configuration writes: \(reason)"
        case let .settingsInvalidRejected(reason):
            return "Pomni could not decode \(configPath) and left the file untouched: \(reason) The active settings were not changed."
        }
    }

    private func localizedCommand(_ title: String, actionID: String? = nil) -> String {
        if let actionID, let specTitle = ActionCatalog.spec(for: actionID)?.title {
            return specTitle
        }
        return title
    }

    var localizedRemediation: String {
        if opensConfigFileDirectly { return remediation }
        return switch kind {
        case .inputTapUnavailable: remediation
        case .accessibilityNotGranted:
            "Open System Settings → Privacy & Security → Accessibility and enable Pomni."
        case let .hotkeyRegistration(_, reason):
            switch reason {
            case .duplicateBinding:
                "Assign a unique chord to one of the commands in Keyboard Shortcuts."
            case .systemReserved:
                "Reassign this command to a free chord in Keyboard Shortcuts."
            case .eventTapUnavailable:
                "Open Troubleshooting to retry input capture."
            }
        case .hotkeyCoFireAdvisory:
            "Reassign this command in Keyboard Shortcuts, or clear the conflicting shortcut in System Settings → Keyboard."
        case .hotkeySidedHyper:
            "In Keyboard Shortcuts, set this shortcut's modifier side to “Either”, or re-record it without a side restriction. A single Hyper key emits generic modifier flags, so a left- or right-restricted binding cannot match it."
        case .fixedDock:
            "Enable Dock auto-hide in System Settings → Desktop & Dock, or move the Dock off the parking edge."
        case .horizontalDisplayArrangement:
            "Arrange displays vertically or diagonally in System Settings → Displays so frames do not overlap."
        case .settingsPersistenceBlocked:
            "Resolve the reported file problem at \(configPath), then reload or restart Pomni."
        case .settingsInvalidRejected:
            "Correct the reported value in \(configPath) and save the file to apply your settings."
        }
    }
}
