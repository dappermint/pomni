// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Pomni
import SwiftUI

@main
struct PomniApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var bootstrap: AppBootstrapState

    init() {
        FormattingLocale.pinEnglish()
        if CommandLine.arguments.dropFirst().first == "--check-config" {
            do {
                try SettingsCheck.run(paths: Array(CommandLine.arguments.dropFirst(2)))
                print("Configuration is valid.")
                exit(EXIT_SUCCESS)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(EXIT_FAILURE)
            }
        }
        AppRelaunch.awaitPredecessor()
        let bootstrap = AppBootstrapState()
        _bootstrap = State(wrappedValue: bootstrap)
        AppDelegate.sharedBootstrap = bootstrap
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { bootstrap.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(!bootstrap.isReady)
            }
            CommandGroup(after: .windowArrangement) {
                Button("Focus Workspace Bar") { bootstrap.focusWorkspaceBar() }
                    .disabled(!bootstrap.isReady)
            }
        }
    }
}
