// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon

extension HotkeyCenter {
    func dispatchCommandKeyDown(
        keyCode: UInt32, rawFlags: @autoclosure () -> UInt64, isRepeat: @autoclosure () -> Bool = false
    ) -> Bool {
        switch heldTapKeys.keyDown(keyCode, isRepeat: isRepeat) {
        case .suppress:
            return true
        case .ignore:
            return false
        case let .repeatInvocation(invocation):
            onCommand?(invocation)
            return true
        case .resolve:
            break
        }
        if keyCode == UInt32(kVK_Escape), let onWindowGestureEscape {
            heldTapKeys.suppressed.insert(keyCode)
            onWindowGestureEscape()
            return true
        }
        let rawFlags = rawFlags()
        if let entry = CommandHotkeyTapMatcher.firstMatch(
            keyCode: keyCode,
            rawFlags: rawFlags,
            entries: sideSpecificDispatch
        ) {
            if entry.onRelease || entry.repeatWhileHeld {
                heldTapKeys.record(entry.binding, command: entry.command, onRelease: entry.onRelease)
            } else {
                heldTapKeys.suppressed.insert(keyCode)
            }
            guard !entry.onRelease else { return true }
            onCommand?(
                HotkeyInvocation(
                    command: entry.command,
                    trigger: PhysicalHotkeyTrigger(
                        keyCode: entry.binding.keyCode,
                        modifiers: entry.binding.modifiers,
                        isRepeat: false
                    )
                )
            )
            return true
        }
        return false
    }
}
