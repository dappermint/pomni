// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import SwiftUI

struct SavedDiagnosticsSection: View {
    let files: [DiagnosticsFile]
    let onRevealFolder: () -> Void
    let onRefresh: () -> Void
    let reviewSummary: (URL) -> Void

    @ViewBuilder
    var body: some View {
        Section("Saved Diagnostics") {
            if files.isEmpty {
                Text("No diagnostics files yet.")
                    .foregroundStyle(.secondary)
            } else {
                SettingsCaption(
                    "Original logs may contain private information. Review Summary shows only versions, counts and health or performance data. For problem recordings, it describes the start of the recording."
                )
                ForEach(files.prefix(10)) { file in
                    savedDiagnosticRow(file)
                }
            }
            HStack {
                Button("Refresh") {
                    onRefresh()
                }
                Button("Reveal Folder") {
                    onRevealFolder()
                }
            }
        }
    }

    @ViewBuilder
    private func savedDiagnosticRow(_ file: DiagnosticsFile) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Button("Review Summary…") {
                    reviewSummary(file.url)
                }
                .accessibilityLabel("Review summary for \(file.name)")
                Button("Reveal Original") {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                }
                .accessibilityLabel("Reveal \(file.name) in Finder")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        } label: {
            Text(artifactType(file))
                .font(.callout)
            Text(file.name)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(file.modified.formatted(date: .abbreviated, time: .shortened)) · \(byteCount(file.sizeBytes))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("Review Summary…") {
                reviewSummary(file.url)
            }
            Button("Reveal Original in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            }
        }
    }

    private func artifactType(_ file: DiagnosticsFile) -> String {
        let name = file.name
        if name.hasPrefix("pomni-trace-") {
            return name.hasSuffix(".partial.log")
                ? "Trace (incomplete)"
                : "Trace"
        }
        if name.hasPrefix("pomni-performance-") {
            return "Performance"
        }
        if name.hasPrefix("pomni-crash-") {
            return "Crash"
        }
        if name.hasPrefix("pomni-diagnostics-") {
            return "Diagnostics"
        }
        return name
    }

    private func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
