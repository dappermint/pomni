// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct AdvancedSettingsPage: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @State private var fileStatus: SettingsFileStatus?
    @State private var showsSources = false
    @State private var cliStatus: AppCLIExposureStatus?

    private var cliManager: AppCLIManager? {
        controller.statusBarController?.cliManager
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
            if cliManager != nil {
                Section("Automation") {
                    Toggle("Enable IPC", isOn: $settings.ipcEnabled)
                    SettingsCaption("Allows local commands and scripts to control Pomni.")
                }
                .id("Automation")
                Section("Command-Line Tools") {
                    if let status = cliStatus {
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
                            Button("Remove CLI from PATH…") { removeCLI() }
                        case let .notInstalled(url, _):
                            LabeledContent("CLI Location", value: url.path)
                            Button("Install CLI to PATH…") { installCLI() }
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
        .task { cliStatus = cliManager?.exposureStatus() }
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

    private func installCLI() {
        guard let cliManager else { return }
        let status = cliManager.exposureStatus()
        guard case let .notInstalled(linkURL, directoryOnPath) = status else {
            cliStatus = status
            return
        }
        var message = "Pomni will create a symlink at \(linkURL.path) pointing to its bundled pomnictl binary."
        if !directoryOnPath {
            let dir = linkURL.deletingLastPathComponent().path
            message += "\n\n\(dir) is not currently in your PATH."
        }
        guard confirm(title: "Install CLI to PATH?", message: message, action: "Install") else { return }
        do {
            let result = try cliManager.installCLIToPATH()
            cliStatus = cliManager.exposureStatus()
            info(title: "CLI Installed", message: cliResultMessage(result))
        } catch {
            info(title: "CLI Install Failed", message: error.localizedDescription)
        }
    }

    private func removeCLI() {
        guard let cliManager,
              confirm(
                  title: "Remove CLI from PATH?",
                  message: "Pomni will remove the symlink it created for `pomnictl`.",
                  action: "Remove"
              )
        else { return }
        do {
            let result = try cliManager.removeInstalledCLI()
            cliStatus = cliManager.exposureStatus()
            info(title: "CLI Link Updated", message: cliResultMessage(result))
        } catch {
            info(title: "CLI Removal Failed", message: error.localizedDescription)
        }
    }

    private func cliResultMessage(_ result: AppCLIInstallResult) -> String {
        switch result {
        case let .installed(url, onPath),
             let .alreadyInstalled(url, onPath):
            let hint = onPath
                ? "You can now run `pomnictl` from Terminal."
                : "Add \(url.deletingLastPathComponent().path) to PATH before using `pomnictl`."
            return "\(url.path)\n\n\(hint)"
        case let .homebrewManaged(url):
            return "Homebrew already manages `pomnictl` at \(url.path)."
        case let .notInstalled(url):
            return "No Pomni-managed CLI symlink was found at \(url.path)."
        case let .removed(url):
            return "Removed Pomni's CLI symlink at \(url.path)."
        }
    }

    private func confirm(title: String, message: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        NSApplication.shared.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func info(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApplication.shared.activate(ignoringOtherApps: true)
        _ = alert.runModal()
    }
}
