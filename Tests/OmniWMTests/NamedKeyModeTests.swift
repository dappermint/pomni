// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NamedKeyModeTests: XCTestCase {
    private let keyH = UInt32(kVK_ANSI_H)
    private let keyL = UInt32(kVK_ANSI_L)
    private let keyX = UInt32(kVK_ANSI_X)
    private let keyEscape = UInt32(kVK_Escape)
    private let shift = CGEventFlags.maskShift.rawValue

    private func key(_ code: UInt32, modifiers: Int = 0) -> KeyBinding {
        KeyBinding(keyCode: code, modifiers: UInt32(modifiers))
    }

    private func modes() -> NamedKeyModes {
        NamedKeyModes([
            NamedKeyModes.Mode(id: 1, name: "resize", entries: [
                KeyboardModeTable.Entry(binding: key(keyH), command: .focus(.left)),
                KeyboardModeTable.Entry(binding: key(keyH, modifiers: shiftKey), command: .focus(.up))
            ]),
            NamedKeyModes.Mode(id: 2, name: "move", entries: [
                KeyboardModeTable.Entry(binding: key(keyH), command: .move(.left))
            ])
        ])
    }

    func testEachModeGivesTheSameKeyItsOwnCommand() {
        let modes = modes()
        for (index, expected) in [(0, HotkeyCommand.focus(.left)), (1, .move(.left))] {
            var input = KeyboardModeInput(state: .named(index))
            let decision = input.handleNamedKeyDown(keyCode: keyH, rawFlags: 0, mode: index, in: modes)
            XCTAssertEqual(decision, KeyboardModeInput.Decision(consumed: true, command: expected))
            XCTAssertEqual(input.state, .named(index))
        }
        var input = KeyboardModeInput(state: .named(0))
        XCTAssertEqual(
            input.handleNamedKeyDown(keyCode: keyH, rawFlags: shift, mode: 0, in: modes),
            KeyboardModeInput.Decision(consumed: true, command: .focus(.up))
        )
        XCTAssertEqual(
            input.handleNamedKeyDown(keyCode: keyH, rawFlags: CGEventFlags.maskAlphaShift.rawValue, mode: 0, in: modes),
            KeyboardModeInput.Decision(consumed: true, command: .focus(.left))
        )
    }

    func testUnboundKeysAndCommandChordsPassThroughAndEscapeLeaves() {
        let modes = modes()
        var input = KeyboardModeInput(state: .named(1))
        XCTAssertEqual(input.handleNamedKeyDown(keyCode: keyX, rawFlags: 0, mode: 1, in: modes), .init())
        XCTAssertEqual(input.handleNamedKeyDown(keyCode: keyH, rawFlags: shift, mode: 1, in: modes), .init())
        for flag in [CGEventFlags.maskCommand, .maskControl, .maskAlternate] {
            XCTAssertEqual(
                input.handleNamedKeyDown(keyCode: keyH, rawFlags: flag.rawValue, mode: 1, in: modes),
                .init()
            )
        }
        XCTAssertEqual(input.state, .named(1))
        XCTAssertTrue(input.capturesKeys)
        XCTAssertEqual(input.kind, .named)
        XCTAssertEqual(
            input.handleNamedKeyDown(keyCode: keyEscape, rawFlags: shift, mode: 1, in: modes),
            KeyboardModeInput.Decision(consumed: true)
        )
        XCTAssertEqual(input.state, .normal)
    }

    func testTheTableAcceptsUnsidedModifierChordsAndValidNames() {
        for modifiers in [0, shiftKey, controlKey, optionKey, cmdKey, shiftKey | controlKey | optionKey | cmdKey] {
            XCTAssertNotNil(NamedKeyModes.slot(for: key(keyH, modifiers: modifiers)))
        }
        let control = UInt32(controlKey)
        XCTAssertNil(NamedKeyModes.slot(for: KeyBinding(
            keyCode: keyH, modifiers: control, sidedModifiers: SidedModifiers(left: control)
        )))
        XCTAssertNil(NamedKeyModes.slot(for: key(keyEscape)))
        for modifier in [kVK_Shift, kVK_RightShift, kVK_Control, kVK_Option, kVK_Command, kVK_CapsLock, kVK_Function] {
            XCTAssertNil(NamedKeyModes.slot(for: key(UInt32(modifier))), "\(modifier)")
        }
        XCTAssertNil(modes().command(in: 0, keyCode: UInt32(UInt8.max), rawFlags: 0))
        for name in ["resize", "a", "move-2", "x_y", String(repeating: "m", count: NamedKeyModes.nameLimit)] {
            XCTAssertTrue(NamedKeyModes.isValidName(name), name)
        }
        for name in [
            "",
            "Resize",
            "2fast",
            "a b",
            "window",
            "normal",
            "paused",
            "prefix",
            String(repeating: "m", count: NamedKeyModes.nameLimit + 1)
        ] {
            XCTAssertFalse(NamedKeyModes.isValidName(name), name)
        }
    }

    func testEnteringNeedsACurrentModeAndCaptureAndANewTableLeavesIt() {
        let center = HotkeyCenter()
        center.start()
        defer { center.stop() }
        center.updateNamedKeyModes(modes())
        XCTAssertEqual(center.enterNamedKeyMode(Int.max), .refused)
        center.isKeyboardModeArmingBlocked = { true }
        XCTAssertEqual(center.enterNamedKeyMode(2), .refused)
        center.isKeyboardModeArmingBlocked = { false }
        let captureAvailable = center.hyperTriggerTap != nil
        XCTAssertEqual(center.enterNamedKeyMode(2), captureAvailable ? .entered : .refused)
        XCTAssertEqual(center.enterNamedKeyMode(2), captureAvailable ? .alreadyActive : .refused)
        center.keyboardModeInput.state = .named(1)
        XCTAssertEqual(center.activeNamedKeyMode?.name, "move")
        XCTAssertEqual(center.keyboardModeKind, .named)
        center.updateNamedKeyModes(NamedKeyModes())
        XCTAssertEqual(center.keyboardModeKind, .normal)
        XCTAssertNil(center.activeNamedKeyMode)
    }

    func testAnExitKeyInAModeLeavesBeforeTheNextKeyArrives() {
        let keyQ = UInt32(kVK_ANSI_Q)
        let center = HotkeyCenter()
        var routed: [HotkeyCommand] = []
        center.onCommand = { routed.append($0.command) }
        center.updateNamedKeyModes(NamedKeyModes([NamedKeyModes.Mode(id: 1, name: "move", entries: [
            KeyboardModeTable.Entry(binding: key(keyQ), command: .keyboardMode(.exit)),
            KeyboardModeTable.Entry(binding: key(keyH), command: .move(.left))
        ])]))
        center.keyboardModeInput.state = .named(0)
        XCTAssertTrue(center.dispatchCommandKeyDown(keyCode: keyQ, rawFlags: 0))
        XCTAssertEqual(center.keyboardModeKind, .normal)
        XCTAssertFalse(center.dispatchCommandKeyDown(keyCode: keyH, rawFlags: 0))
        XCTAssertEqual(routed, [])
    }

    func testAnEntryShortcutRoutesInsideTheHotkeyOwner() {
        let center = HotkeyCenter()
        var routed: [HotkeyCommand] = []
        center.onCommand = { routed.append($0.command) }
        center.updateNamedKeyModes(modes())
        center.routeHotkeyInvocation(HotkeyInvocation(command: .namedKeyMode(1)))
        center.routeHotkeyInvocation(HotkeyInvocation(command: .focus(.left)))
        XCTAssertEqual(routed, [.focus(.left)])
    }
}
