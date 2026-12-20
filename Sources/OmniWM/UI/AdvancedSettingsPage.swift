// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct AdvancedSettingsPage: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @State private var fileStatus: SettingsFileStatus?

    private var menu: StatusMenuModel? {
        controller.statusBarController?.settingsMenuModel
    }

    var body: some View {
        Form {
            Section("Configuration Files") {
                HStack {
                    Button("Reveal Settings File") { fileAction(.reveal) }
                    Button("Edit Settings File…") { fileAction(.open) }
                }
                if let fileStatus {
                    Label(fileStatus.message, systemImage: fileStatus.icon).foregroundStyle(fileStatus.color)
                }
            }
            .id("Configuration Files")
            if let menu, menu.ipcMenuEnabled {
                Section("Automation") {
                    Toggle("Enable IPC", isOn: $settings.ipcEnabled)
                    SettingsCaption("Allows local commands and scripts to control OmniWM.")
                }
                .id("Automation")
                Section("Command-Line Tools") {
                    if let status = menu.cliStatus {
                        switch status {
                        case let .homebrewManaged(url):
                            LabeledContent("Managed by Homebrew", value: url.path)
                        case let .appManaged(url, onPath):
                            LabeledContent("Installed CLI", value: url.path)
                            if !onPath {
                                SettingsCaption(
                                    "Add the CLI directory to your PATH to use omniwmctl in Terminal."
                                )
                            }
                            Button("Remove CLI from PATH…") { menu.removeCLI() }
                        case let .notInstalled(url, _):
                            LabeledContent("CLI Location", value: url.path)
                            Button("Install CLI to PATH…") { menu.installCLI() }
                        case let .conflict(url):
                            Label(
                                "Another file occupies \(url.path).",
                                systemImage: "exclamationmark.triangle"
                            )
                        }
                    }
                }
                .id("Command-Line Tools")
            }
        }
        .formStyle(.grouped)
        .task { menu?.refreshCLIStatus() }
    }

    private func fileAction(_ action: SettingsFileAction) {
        do { fileStatus = try SettingsFileWorkflow.perform(action, settings: settings) }
        catch { fileStatus = .error(error.localizedDescription) }
    }
}
