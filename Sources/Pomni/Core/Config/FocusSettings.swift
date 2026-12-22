// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import Foundation
import PomniIPC

@MainActor @Observable
final class FocusSettings {
    private nonisolated static let defaults = SettingsExport.Focus.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var clickFocusWithoutScrolling = FocusSettings.defaults.clickFocusWithoutScrolling {
        didSet { onChange?() }
    }

    var raiseOnMouseFocus = FocusSettings.defaults.raiseOnMouseFocus {
        didSet { onChange?() }
    }

    var raiseOnMouseFocusUntracked: Bool {
        _raiseOnMouseFocus
    }

    var lockModifier = FocusSettings.defaults.lockModifier {
        didSet { onChange?() }
    }

    var moveMouseToFocusedWindow = FocusSettings.defaults.moveMouseToFocusedWindow {
        didSet { onChange?() }
    }

    var followsWindowToMonitor = FocusSettings.defaults.followsWindowToMonitor {
        didSet { onChange?() }
    }

    var crossesMonitorAtEdge = FocusSettings.defaults.crossesMonitorAtEdge {
        didSet { onChange?() }
    }

    var moveCrossesMonitorAtEdge = FocusSettings.defaults.moveCrossesMonitorAtEdge {
        didSet { onChange?() }
    }

    func export() -> SettingsExport.Focus {
        SettingsExport.Focus(
            clickFocusWithoutScrolling: clickFocusWithoutScrolling,
            raiseOnMouseFocus: raiseOnMouseFocus,
            lockModifier: lockModifier,
            moveMouseToFocusedWindow: moveMouseToFocusedWindow,
            followsWindowToMonitor: followsWindowToMonitor,
            crossesMonitorAtEdge: crossesMonitorAtEdge,
            moveCrossesMonitorAtEdge: moveCrossesMonitorAtEdge
        )
    }

    func apply(_ focus: SettingsExport.Focus) {
        clickFocusWithoutScrolling = focus.clickFocusWithoutScrolling
        raiseOnMouseFocus = focus.raiseOnMouseFocus
        lockModifier = focus.lockModifier
        moveMouseToFocusedWindow = focus.moveMouseToFocusedWindow
        followsWindowToMonitor = focus.followsWindowToMonitor
        crossesMonitorAtEdge = focus.crossesMonitorAtEdge
        moveCrossesMonitorAtEdge = focus.moveCrossesMonitorAtEdge
    }
}

enum FocusLockModifier: String, CaseIterable, Codable {
    case off
    case option
    case leftOption
    case rightOption
    case command
    case leftCommand
    case rightCommand
    case control
    case leftControl
    case rightControl
    case shift
    case leftShift
    case rightShift

    var displayName: String {
        switch self {
        case .off: "Off"
        case .option: "Option"
        case .leftOption: "Left Option"
        case .rightOption: "Right Option"
        case .command: "Command"
        case .leftCommand: "Left Command"
        case .rightCommand: "Right Command"
        case .control: "Control"
        case .leftControl: "Left Control"
        case .rightControl: "Right Control"
        case .shift: "Shift"
        case .leftShift: "Left Shift"
        case .rightShift: "Right Shift"
        }
    }

    func isHeld(inRawFlags rawFlags: UInt64) -> Bool {
        guard let mask = modifierMask, rawFlags & mask.independent != 0 else { return false }
        switch side {
        case .either: return true
        case .left: return rawFlags & mask.left != 0 && rawFlags & mask.right == 0
        case .right: return rawFlags & mask.right != 0 && rawFlags & mask.left == 0
        case .both: return rawFlags & mask.left != 0 && rawFlags & mask.right != 0
        }
    }

    private var side: ModifierSide {
        switch self {
        case .leftOption,
             .leftCommand,
             .leftControl,
             .leftShift:
            .left
        case .rightOption,
             .rightCommand,
             .rightControl,
             .rightShift:
            .right
        default:
            .either
        }
    }

    private var carbonKey: UInt32? {
        switch self {
        case .off: nil
        case .option,
             .leftOption,
             .rightOption:
            UInt32(optionKey)
        case .command,
             .leftCommand,
             .rightCommand:
            UInt32(cmdKey)
        case .control,
             .leftControl,
             .rightControl:
            UInt32(controlKey)
        case .shift,
             .leftShift,
             .rightShift:
            UInt32(shiftKey)
        }
    }

    private var modifierMask: ModifierFlagMask? {
        guard let carbonKey else { return nil }
        return ModifierFlagMask.all.first { $0.carbon == carbonKey }
    }
}

enum MouseWarpAlignment: String, Codable, CaseIterable {
    case proportional
    case start
    case center
    case end

    var title: String {
        switch self {
        case .proportional: "Proportionally"
        case .start: "At Top or Left Edges"
        case .center: "At Centers"
        case .end: "At Bottom or Right Edges"
        }
    }
}

@MainActor @Observable
final class PointerSettings {
    private nonisolated static let defaults = SettingsExport.MouseWarp.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var margin = PointerSettings.defaults.margin {
        didSet { onChange?() }
    }

    var enabled = PointerSettings.defaults.enabled {
        didSet { onChange?() }
    }

    var constrainToArrangement = PointerSettings.defaults.constrainToArrangement {
        didSet { onChange?() }
    }

    var crossingAlignment = PointerSettings.defaults.crossingAlignment {
        didSet { onChange?() }
    }

    var crossingAlignmentUntracked: MouseWarpAlignment {
        _crossingAlignment
    }

    func apply(_ values: SettingsExport.MouseWarp) {
        margin = values.margin
        enabled = values.enabled
        constrainToArrangement = values.constrainToArrangement
        crossingAlignment = values.crossingAlignment
    }

    func export() -> SettingsExport.MouseWarp {
        SettingsExport.MouseWarp(
            margin: margin,
            enabled: enabled,
            constrainToArrangement: constrainToArrangement,
            crossingAlignment: crossingAlignment
        )
    }
}

enum ModifierChord: String, CaseIterable, Codable, Sendable {
    case off
    case option
    case control
    case command
    case shift
    case controlOption
    case optionCommand
    case optionShift
    case controlCommand
    case controlShift
    case commandShift
    case controlOptionCommand
    case controlOptionShift
    case optionCommandShift
    case controlCommandShift
    case controlOptionCommandShift

    var displayName: String {
        switch self {
        case .off: "Off"
        case .option: "Option"
        case .control: "Control"
        case .command: "Command"
        case .shift: "Shift"
        case .controlOption: "Control+Option"
        case .optionCommand: "Option+Command"
        case .optionShift: "Option+Shift"
        case .controlCommand: "Control+Command"
        case .controlShift: "Control+Shift"
        case .commandShift: "Command+Shift"
        case .controlOptionCommand: "Control+Option+Command"
        case .controlOptionShift: "Control+Option+Shift"
        case .optionCommandShift: "Option+Command+Shift"
        case .controlCommandShift: "Control+Command+Shift"
        case .controlOptionCommandShift: "Control+Option+Command+Shift"
        }
    }

    func isHeld(inRawFlags rawFlags: UInt64) -> Bool {
        let required = cgEventFlags.rawValue
        return required != 0 && rawFlags & required == required
    }

    nonisolated var cgEventFlags: CGEventFlags {
        switch self {
        case .off: []
        case .option: .maskAlternate
        case .control: .maskControl
        case .command: .maskCommand
        case .shift: .maskShift
        case .controlOption: [.maskControl, .maskAlternate]
        case .optionCommand: [.maskAlternate, .maskCommand]
        case .optionShift: [.maskAlternate, .maskShift]
        case .controlCommand: [.maskControl, .maskCommand]
        case .controlShift: [.maskControl, .maskShift]
        case .commandShift: [.maskCommand, .maskShift]
        case .controlOptionCommand: [.maskControl, .maskAlternate, .maskCommand]
        case .controlOptionShift: [.maskControl, .maskAlternate, .maskShift]
        case .optionCommandShift: [.maskAlternate, .maskCommand, .maskShift]
        case .controlCommandShift: [.maskControl, .maskCommand, .maskShift]
        case .controlOptionCommandShift: [.maskControl, .maskAlternate, .maskCommand, .maskShift]
        }
    }
}

enum ScrollModifierKey: String, CaseIterable, Codable {
    case optionShift
    case controlShift
    case commandShift
    case controlOptionShift
    case optionCommandShift
    case controlCommandShift
    case controlOptionCommandShift

    var displayName: String {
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
