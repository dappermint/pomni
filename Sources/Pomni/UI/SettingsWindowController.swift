// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private let presenter: HostedWindowPresenter
    private let navigation = SettingsNavigationModel()
    private weak var editingController: WMController?

    init(presenter: HostedWindowPresenter = HostedWindowPresenter()) {
        self.presenter = presenter
    }

    var window: NSWindow? {
        presenter.window
    }

    func show(
        settings: SettingsStore,
        controller: WMController,
        section: SettingsSection? = nil,
        anchor: String? = nil,
        appRuleDraft: AppRuleDraft? = nil
    ) {
        editingController = controller
        if let section {
            navigation.request(SettingsRoute(section: section, anchor: anchor))
        }
        if let appRuleDraft { navigation.presentRuleDraft(appRuleDraft) }

        if let window = presenter.window,
           controller.hostedWindowManager.showSettingsWindow(window, shouldClose: closeGuard(for: window))
        {
            return
        }

        presenter.present(
            title: "Pomni Settings",
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            contentSize: NSSize(width: 1040, height: 792),
            minSize: NSSize(width: 760, height: 560),
            configure: { [weak self] window in
                window.delegate = self
                self?.navigation.closeWindow = { [weak window] in window?.close() }
            },
            onWillClose: { [weak self] in
                self?.navigation.ruleEditorState.edit = nil
            },
            onPresented: { [weak self] window in
                guard let self else { return }
                controller.hostedWindowManager.showSettingsWindow(window, shouldClose: closeGuard(for: window))
            },
            content: {
                SettingsView(
                    settings: settings,
                    controller: controller,
                    navigation: navigation
                )
            }
        )
    }

    private func closeGuard(for window: NSWindow) -> () -> Bool {
        { [weak self, weak window] in
            guard let self, let window else { return true }
            return windowShouldClose(window)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if navigation.leaveGuard?(nil) == true { return false }
        guard navigation.ruleEditorState.isDirty else { return true }
        guard let editingController else { return false }
        return navigation.ruleEditorState.confirmClosing(controller: editingController)
    }
}
