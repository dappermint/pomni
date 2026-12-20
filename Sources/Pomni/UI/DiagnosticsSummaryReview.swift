// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticsSummaryReview: View {
    struct Request: Identifiable {
        let url: URL
        var id: URL {
            url
        }
    }

    let request: Request
    @Environment(\.dismiss) private var dismiss
    @State private var preview: String?
    @State private var status: DiagnosticsActionStatus = .idle
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review Diagnostics Summary")
                .font(.title2.bold())
            if let preview {
                Text("Only the text below will be copied or saved. The detailed log stays on this Mac.")
                ScrollView {
                    Text(verbatim: preview)
                        .font(.body.monospacedDigit())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(height: 200)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            } else if status == .idle {
                ProgressView("Preparing summary…")
            }
            DiagnosticsStatusLabel(status: status)
            HStack {
                if let preview {
                    Button("Copy Summary") {
                        NSPasteboard.general.clearContents()
                        status = NSPasteboard.general.setString(preview, forType: .string)
                            ? .success("Summary copied")
                            : .failure("Couldn’t copy the summary. Try saving it instead.")
                    }
                    Button("Save Summary…") { saving = true }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onExitCommand { dismiss() }
        .task(id: request.id) { await loadSummary() }
        .fileExporter(
            isPresented: $saving, item: preview, contentTypes: [.plainText], defaultFilename: "Pomni Summary"
        ) { result in
            switch result {
            case .success: status = .success("Summary saved")
            case let .failure(error): status = .failure(error.localizedDescription)
            }
        }
    }

    private func loadSummary() async {
        let url = request.url
        do {
            if let summary = try await Task.detached(priority: .userInitiated, operation: {
                try DiagnosticsSummary.read(from: url)
            }).value {
                preview = summary.text
            } else {
                status = .failure("This log has no usable summary. Make a new recording to create one.")
            }
        } catch {
            status = .failure("Couldn’t read this log. Refresh Saved Diagnostics and try again.")
        }
    }
}
