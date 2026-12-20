// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension AppDelegate {
    func prepareForQuit(
        controller: WMController,
        confirmDiscard: (Error) -> Bool
    ) async -> Bool {
        do {
            try await controller.clipboardHistoryService.flushForQuit()
        } catch {
            guard confirmDiscard(error) else {
                controller.clipboardHistoryService.resumeAfterCanceledQuit()
                return false
            }
        }
        guard !controller.needsTerminalQuitConfirmation || Self.confirmTerminalQuit(),
              controller.hostedWindowManager.shutdown()
        else {
            controller.clipboardHistoryService.resumeAfterCanceledQuit()
            return false
        }
        return true
    }

    private static func confirmTerminalQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Quit Pomni and close running terminal sessions?"
        alert.informativeText = "Quitting will stop processes running in Quake Terminal. You may lose unsaved work."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let quit = alert.addButton(withTitle: "Quit Pomni")
        quit.hasDestructiveAction = true
        quit.keyEquivalent = ""
        return alert.runModal() == .alertSecondButtonReturn
    }
}
