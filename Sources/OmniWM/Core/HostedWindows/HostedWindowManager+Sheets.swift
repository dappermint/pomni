// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension HostedWindowManager {
    func childTokens(of parent: WindowToken) -> [WindowToken] {
        Array(controller.workspaceManager.hostedFamilyTokens(for: parent).dropFirst())
    }

    func activeSheet(for token: WindowToken) -> WindowToken? {
        let parent = controller.workspaceManager.entry(for: token)?.target.hostedMetadata?.role.parent ?? token
        return childTokens(of: parent).first {
            controller.workspaceManager.entry(for: $0)?.target.hostedMetadata?.role.isSheet == true
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let token = WindowToken(pid: getpid(), windowId: sender.windowNumber)
        if controller.workspaceManager.entry(for: token)?.target.hostedMetadata?.role == .main,
           let child = activeSheet(for: token)
        {
            closeChild(child)
            return false
        }
        if controller.workspaceManager.entry(for: token)?.target.hostedMetadata?.role.parent != nil {
            closeChild(token)
            return false
        }
        return closeGuards[token]?() ?? true
    }

    func closeChild(_ token: WindowToken, recoverFocus: Bool = true) {
        guard let window = windows[token],
              let metadata = controller.workspaceManager.entry(for: token)?.target.hostedMetadata,
              let parent = metadata.role.parent else { return }
        if let sheetParent = window.sheetParent { sheetParent.endSheet(window, returnCode: .cancel) }
        guard windows[token] === window else { return }
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
        window.close()
        if recoverFocus, !isShuttingDown, windows[parent] != nil { _ = controller.focusWindow(parent) }
    }
}
