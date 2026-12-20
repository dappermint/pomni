// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct AdvancedSettingsPage: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @State private var fileStatus: SettingsFileStatus?
    @State private var showsSources = false

    private var menu: StatusMenuModel? {
        controller.statusBarController?.settingsMenuModel
    }

    var body: some View {
        Form {
            Section("Configuration Files") {
                SettingsCaption(
                    "settings.yaml overrides defaults.yaml. Remove a key from settings.yaml to inherit it again. "
                        + "Lists are replaced in full. If Nix generates a file, edit your Nix configuration and rebuild."
                )
                HStack {
                    Button("Reveal Settings File") { fileAction(.reveal) }
                    Button("Edit Settings File…") { fileAction(.open) }
                }
                if let fileStatus {
                    Label(fileStatus.message, systemImage: fileStatus.icon).foregroundStyle(fileStatus.color)
                }
                DisclosureGroup("Setting Sources", isExpanded: $showsSources) {
                    if showsSources { settingSources }
                }
            }
            .id("Configuration Files")
            if let menu, menu.ipcMenuEnabled {
                Section("Automation") {
                    Toggle("Enable IPC", isOn: $settings.ipcEnabled)
                    SettingsCaption("Allows local commands and scripts to control Pomni.")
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
                                    "Add the CLI directory to your PATH to use pomnictl in Terminal."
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

    @ViewBuilder
    private var settingSources: some View {
        if let sources = settings.settingKeySources {
            if settings.configNotice != nil {
                SettingsCaption("Showing the last accepted files. Open Troubleshooting to review the error.")
            }
            sourceKeys("Overrides in settings.yaml", keys: sources.local)
            sourceKeys("Inherited from defaults.yaml", keys: sources.inherited)
            SettingsCaption("Other settings use Pomni’s built-in defaults.")
        } else {
            SettingsCaption("Pomni couldn’t load the configuration files. Open Troubleshooting for details.")
        }
    }

    private func sourceKeys(_ title: String, keys: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(verbatim: keys.isEmpty ? "None" : keys.joined(separator: "\n"))
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fileAction(_ action: SettingsFileAction) {
        do { fileStatus = try SettingsFileWorkflow.perform(action, settings: settings) }
        catch { fileStatus = .error(error.localizedDescription) }
    }
}
