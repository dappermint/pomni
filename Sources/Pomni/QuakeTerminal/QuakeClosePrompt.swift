// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import GhosttyKit

@MainActor
final class QuakeClosePrompt {
    private var active: NSAlert?

    var requiresConfirmation: (GhosttySurfaceView) -> Bool = { view in
        guard let surface = view.ghosttySurface else { return false }
        return !ghostty_surface_process_exited(surface) && ghostty_surface_needs_confirm_quit(surface)
    }

    var present: (NSAlert, NSWindow, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void = {
        alert, window, reply in
        guard window.isVisible else {
            reply(.cancel)
            return
        }
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { reply(response) }
        }
    }

    func request(
        for views: [GhosttySurfaceView],
        tabCount: Int?,
        on window: NSWindow?,
        close: @escaping @MainActor () -> Void
    ) {
        guard active == nil, let window, window.attachedSheet == nil else { return }
        guard views.contains(where: requiresConfirmation) else {
            close()
            return
        }

        let alert = NSAlert()
        let action: String
        if let tabCount {
            action = tabCount == 1 ? "Close Tab" : "Close \(tabCount) Tabs"
        } else {
            action = "Close Pane"
        }
        alert.alertStyle = .warning
        alert.messageText = "\(action)?"
        alert.informativeText = views.count == 1
            ? "Closing this terminal stops any processes running in it."
            : "Closing these \(views.count) panes stops any processes running in them."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let destructive = alert.addButton(withTitle: action)
        destructive.hasDestructiveAction = true
        destructive.keyEquivalent = ""
        active = alert
        present(alert, window) { [weak self, weak alert] response in
            guard let self, let alert, self.active === alert else { return }
            active = nil
            if response == .alertSecondButtonReturn { close() }
        }
    }

    func cancel() {
        guard let alert = active else { return }
        active = nil
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
    }
}
