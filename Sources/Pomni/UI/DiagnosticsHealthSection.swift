// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct DiagnosticsHealthSection: View {
    let issues: [DiagnosticsIssue]
    var retryInputTaps: () -> Void
    let controller: WMController

    @ViewBuilder
    var body: some View {
        Section("Health") {
            if issues.isEmpty {
                Label("No issues detected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                ForEach(issues) { issue in
                    DiagnosticsHealthIssueRow(issue: issue, controller: controller, retryInputTaps: retryInputTaps)
                }
            }
        }
    }
}

private struct DiagnosticsHealthIssueRow: View {
    let issue: DiagnosticsIssue
    let controller: WMController
    let retryInputTaps: () -> Void
    @State private var feedback: String?

    var body: some View {
        let isCritical = issue.severity == .critical
        VStack(alignment: .leading, spacing: 6) {
            Label(
                issue.localizedTitle,
                systemImage: isCritical ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
            )
            .foregroundStyle(isCritical ? .red : .orange)
            Text(issue.localizedMessage)
                .font(.callout)
                .textSelection(.enabled)
            SettingsCaption(issue.localizedRemediation)
            HStack(spacing: 8) {
                if case let .inputTapUnavailable(failure) = issue.kind {
                    Button("Try Again", action: retryInputTaps)
                    if failure.missingPermission?.settingsURL == nil {
                        Button("Restart Pomni") {
                            do { try AppSelfUpdater().relaunch() }
                            catch { feedback = "Quit Pomni and open it again." }
                        }
                    }
                }
                if let urlString = issue.systemSettingsURLString, let url = URL(string: urlString) {
                    Button("Open System Settings") {
                        if !NSWorkspace.shared.open(url) { feedback = "Couldn’t open System Settings." }
                    }
                    .accessibilityLabel("Open System Settings for \(issue.localizedTitle)")
                }
                if issue.revealsConfigFolder {
                    let file = issue.configFileURL ?? controller.settings.settingsFileURL
                    Button("Open \(file.lastPathComponent)") {
                        feedback = SettingsFileWorkflow.openIssueFile(issue, settings: controller.settings).message
                    }
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        .accessibilityLabel("Reveal \(file.lastPathComponent) in Finder")
                }
                if let panel = NoticePanel.visible(for: issue, in: controller.ownedWindowRegistry) {
                    Button("Dismiss Notice") {
                        panel.orderOut(nil)
                        feedback = "Notice dismissed."
                    }
                    .accessibilityLabel("Dismiss notice for \(issue.localizedTitle)")
                }
            }
            .controlSize(.small)
            if let feedback { SettingsCaption(feedback) }
        }
        .onChange(of: issue) { feedback = nil }
    }
}
