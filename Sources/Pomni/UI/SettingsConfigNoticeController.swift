// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Accessibility
import AppKit
import SwiftUI

@MainActor
final class SettingsConfigNoticeController {
    static let surfaceId = "settings-config-notice"

    private let settings: SettingsStore
    private let ownedWindowRegistry: OwnedWindowRegistry
    private let openFile: (URL) -> Bool
    private var surface: (panel: NSPanel, hostingView: NSHostingView<SettingsConfigNoticeView>)?
    private(set) var issue: DiagnosticsIssue?
    private(set) var fileStatus: SettingsFileStatus?

    init(
        settings: SettingsStore,
        ownedWindowRegistry: OwnedWindowRegistry = .shared,
        openFile: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.settings = settings
        self.ownedWindowRegistry = ownedWindowRegistry
        self.openFile = openFile
    }

    isolated deinit {
        close()
    }

    func refresh() {
        let nextIssue = SettingsConfigDiagnostics.issues(
            directoryURL: settings.settingsFileURL.deletingLastPathComponent(),
            notice: settings.configNotice
        ).first
        guard nextIssue != issue else { return }
        issue = nextIssue
        fileStatus = nil
        guard let issue else {
            close()
            return
        }
        let (panel, _) = surface ?? makeSurface(issue: issue)
        render(issue)
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main {
            panel.setFrameOrigin(CGPoint(
                x: screen.visibleFrame.maxX - panel.frame.width - 20,
                y: screen.visibleFrame.maxY - panel.frame.height - 20
            ))
        }
        panel.orderFrontRegardless()
        AccessibilityNotification.Announcement(
            "\(issue.localizedTitle). Open Troubleshooting in Pomni Settings for details."
        ).post()
    }

    func dismiss() {
        surface?.panel.orderOut(nil)
    }

    func close() {
        guard let surface else { return }
        ownedWindowRegistry.unregister(surfaceId: Self.surfaceId)
        surface.panel.close()
        self.surface = nil
    }

    func openIssueFile() {
        guard let issue else { return }
        fileStatus = SettingsFileWorkflow.openIssueFile(issue, settings: settings, openFile: openFile)
        render(issue)
    }

    private func content(_ issue: DiagnosticsIssue) -> SettingsConfigNoticeView {
        SettingsConfigNoticeView(
            issue: issue,
            fileStatus: fileStatus,
            openFile: { [weak self] in self?.openIssueFile() },
            dismiss: { [weak self] in self?.dismiss() }
        )
    }

    private func render(_ issue: DiagnosticsIssue) {
        guard let surface else { return }
        surface.panel.identifier = NSUserInterfaceItemIdentifier(issue.id)
        surface.panel.title = issue.localizedTitle
        surface.hostingView.rootView = content(issue)
    }

    private func makeSurface(
        issue: DiagnosticsIssue
    ) -> (panel: NSPanel, hostingView: NSHostingView<SettingsConfigNoticeView>) {
        let panel = NoticePanel(
            contentRect: CGRect(x: 0, y: 0, width: 440, height: 240),
            registry: ownedWindowRegistry,
            surfaceID: Self.surfaceId
        )
        let hostingView = NSHostingView(rootView: content(issue))
        panel.contentView = hostingView
        surface = (panel, hostingView)
        return (panel, hostingView)
    }
}

private struct SettingsConfigNoticeView: View {
    let issue: DiagnosticsIssue
    let fileStatus: SettingsFileStatus?
    let openFile: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(issue.localizedTitle, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(issue.localizedMessage)
                    Text(issue.localizedRemediation).foregroundStyle(.secondary)
                }
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let fileStatus {
                Label(fileStatus.message, systemImage: fileStatus.icon)
                    .font(.caption)
                    .foregroundStyle(fileStatus.color)
                    .lineLimit(2)
            }
            HStack {
                if issue.opensConfigFileDirectly, let name = issue.configFileURL?.lastPathComponent {
                    Button("Open \(name)", action: openFile)
                } else {
                    Button("Edit Settings File", action: openFile)
                }
                Spacer()
                Button("Dismiss", action: dismiss)
            }
            .buttonStyle(.bordered)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
