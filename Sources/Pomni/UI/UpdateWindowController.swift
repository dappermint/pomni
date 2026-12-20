// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
final class UpdateWindowController: NSObject, UpdateWindowControlling, NSWindowDelegate {
    static let shared = UpdateWindowController()

    private let presenter = HostedWindowPresenter()
    private weak var progress: UpdateProgress?

    func show(configuration: UpdatePopupConfiguration) {
        progress = configuration.progress
        let popup = UpdatePopupView(configuration: configuration) { [weak self] busy in
            self?.presenter.window?.standardWindowButton(.closeButton)?.isEnabled = !busy
        }
        if let window = presenter.window,
           let hosting = window.contentViewController as? NSHostingController<UpdatePopupView>
        {
            hosting.rootView = popup
            centerOnMouseScreen(window)
        }

        presenter.present(
            title: "Pomni Update",
            styleMask: [.titled, .closable, .fullSizeContentView],
            contentSize: UpdatePopupView.size,
            minSize: NSSize(width: 620, height: 460),
            center: centerOnMouseScreen,
            configure: { window in
                window.delegate = self
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.collectionBehavior = [.moveToActiveSpace]
            },
            content: { popup }
        )
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        progress?.isBusy != true
    }

    func close() {
        guard progress?.isBusy != true else { return }
        presenter.close()
    }

    private func centerOnMouseScreen(_ window: NSWindow) {
        let mouseLocation = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) else {
            window.center()
            return
        }

        let origin = CGPoint(
            x: screen.frame.midX - window.frame.width / 2,
            y: screen.frame.midY - window.frame.height / 2
        )
        window.setFrameOrigin(origin)
    }
}

struct UpdatePopupView: View {
    static let size = NSSize(width: 720, height: 560)
    static let contentPadding: CGFloat = 28

    let configuration: UpdatePopupConfiguration

    var onBusyChanged: (Bool) -> Void = { _ in }
    @State private var copiedCommand = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            versionStrip
            releaseNotesSection
            footer
        }
        .padding(Self.contentPadding)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.ultraThinMaterial)
        .onChange(of: configuration.progress.isBusy) { _, busy in onBusyChanged(busy) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(
                    systemName: configuration.progress
                        .phase == .installed ? "checkmark.circle.fill" : "arrow.down.circle.fill"
                )
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.tint)
                Text(configuration.progress.phase == .installed ? "Pomni Update Installed" : "Pomni Update Available")
                    .font(.system(size: 28, weight: .bold))
            }

            Text(configuration.releaseTitle)
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(2)
                .help(configuration.releaseTitle)

            if let publishedDateText = configuration.publishedDateText {
                Text("Published \(publishedDateText)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var versionStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                versionCard(label: "Current", value: configuration.currentVersion)
                versionCard(label: "Latest", value: configuration.latestVersion)
            }
            if configuration.progress.phase == .available { commandChip }
        }
    }

    private func versionCard(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var commandChip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Homebrew command")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Text(configuration.homebrewUpdateCommand)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.primary.opacity(0.08))
                    .clipShape(Capsule())

                Button(copiedCommand ? "Copied" : "Copy Command") {
                    configuration.copyCommand()
                    copiedCommand = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedCommand = false
                    }
                }
                .buttonStyle(.omniGlass)
            }
        }
    }

    private var releaseNotesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Release Notes")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)

            ScrollView {
                Text(configuration.releaseNotes)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
            }
            .padding(16)
            .background(.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(maxHeight: .infinity)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                switch configuration.progress.phase {
                case .available:
                    if configuration.installUpdate == nil {
                        Text("Open the release page or copy the Homebrew command to update Pomni.")
                    } else {
                        Text("Pomni will verify and install this release. You can choose when to restart.")
                    }
                case .downloading: Text("Downloading update…")
                case .cancelling: Text("Cancelling download…")
                case .installing: Text("Verifying and installing update…")
                case .installed: Text("Restart Pomni to use the new version.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            UpdatePopupActions(configuration: configuration)
        }
    }
}

struct UpdatePopupActions: View {
    let configuration: UpdatePopupConfiguration

    var body: some View {
        HStack(spacing: 10) {
            switch configuration.progress.phase {
            case .available:
                Button("Skip This Version", action: configuration.skipThisVersion)
                Button("Not Now", action: configuration.notNow)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open Release Page", action: configuration.openReleasePage)
                    .buttonStyle(configuration.installUpdate == nil ? .omniGlassProminent : .omniGlass)
                if let installUpdate = configuration.installUpdate {
                    Button("Install Update", action: installUpdate)
                        .buttonStyle(.omniGlassProminent)
                }
            case .downloading:
                if let download = configuration.progress.download {
                    ProgressView(download)
                        .accessibilityLabel("Downloading update")
                } else {
                    ProgressView().accessibilityLabel("Starting download")
                }
                Button("Cancel Download", action: configuration.cancelDownload)
                    .keyboardShortcut(.cancelAction)
            case .cancelling,
                 .installing:
                ProgressView().accessibilityLabel(
                    configuration.progress.phase == .cancelling
                        ? "Cancelling download" : "Verifying and installing update"
                )
            case .installed:
                Spacer()
                Button("Later", action: configuration.notNow)
                    .keyboardShortcut(.cancelAction)
                Button("Restart Now", action: configuration.restartNow)
                    .buttonStyle(.omniGlassProminent)
            }
        }
        .buttonStyle(.omniGlass)
        .progressViewStyle(.linear)
    }
}
