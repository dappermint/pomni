// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import SwiftUI

enum DiagnosticsActionStatus: Equatable {
    case idle
    case success(String)
    case failure(String)
}

func diagnosticsRecordingStartStatus(for outcome: TraceCaptureOutcome) -> DiagnosticsActionStatus {
    switch outcome {
    case .started:
        .success("Recording started")
    case .noChange:
        .failure("A recording is already running")
    case .stopped:
        .failure("Unexpected recording state")
    case let .writeFailed(reason):
        .failure(reason)
    }
}

func privateAPIProbePresentationStatus(for report: PrivateAPIProbeReport) -> DiagnosticsActionStatus {
    let failures = report.selfTests.filter { $0.outcome == .failed }.count
    let checks = "\(report.selfTests.count) checks, \(failures) failures"
    guard let foreign = report.foreign else {
        return .failure(
            failures == 0
                ? "Inconclusive: \(checks) · no unmanaged foreign window probed"
                : "\(checks) · no unmanaged foreign window probed"
        )
    }
    let moved = foreign.skylightMoved ? "yes" : "no"
    let restored = foreign.restored ? "yes" : "no"
    let foreignResult = "foreign transaction move=\(moved), restored=\(restored)"
    guard failures == 0 else {
        return .failure("\(checks) · \(foreignResult)")
    }
    switch foreign.outcome {
    case .works where foreign.skylightMoved && foreign.restored:
        return .success("\(checks) · \(foreignResult)")
    case .inconclusive:
        return .failure("Inconclusive: \(checks) · \(foreignResult)")
    case .works,
         .failed:
        return .failure("\(checks) · \(foreignResult)")
    }
}

struct DiagnosticsSettingsTab: View {
    @Bindable var controller: WMController

    @State private var traceStatus: DiagnosticsActionStatus = .idle
    @State private var probeStatus: DiagnosticsActionStatus = .idle
    @State private var isPrivateAPIProbeRunning = false
    @State private var recentFiles: [DiagnosticsFile] = []
    @State private var reloadToken = 0
    @State private var review: DiagnosticsSummaryReview.Request?

    private var directory: URL {
        controller.diagnosticsDirectory
    }

    var body: some View {
        Form {
            crashBannerSection
            DiagnosticsHealthSection(
                issues: controller.diagnosticsIssues, retryInputTaps: controller.retryInputTaps, controller: controller
            )
            privateAPICapabilitySection
            recordingSection
            performanceRecordingSection
            SavedDiagnosticsSection(
                files: recentFiles,
                onRevealFolder: revealFolder,
                onRefresh: { reloadToken += 1 },
                reviewSummary: { review = .init(url: $0) }
            )
            .id("Saved Diagnostics")
        }
        .formStyle(.grouped)
        .sheet(item: $review) { DiagnosticsSummaryReview(request: $0) }
        .task(id: reloadToken) {
            let directory = directory
            recentFiles = await Task.detached { DiagnosticsFileScanner.scan(directory) }.value
            controller.refreshDiagnosticsIssues()
        }
        .onChange(of: controller.traceCaptureStatus.lastArtifact) { _, artifact in
            guard let artifact else { return }
            traceStatus = .success(
                artifact.profile == .performance
                    ? "Performance capture saved. Review the summary below before sharing."
                    : "Recording saved. Review the summary below before sharing."
            )
            reloadToken += 1
        }
    }

    @ViewBuilder
    private var crashBannerSection: some View {
        if let crash = controller.pendingCrashReport {
            Section {
                Label("Pomni recovered from a crash", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(crash.reason)
                    .font(.callout)
                HStack(spacing: 8) {
                    Button("Review Summary…") {
                        review = .init(url: crash.url)
                    }
                    .accessibilityLabel("Review crash summary")
                    Button("Reveal Original") {
                        NSWorkspace.shared.activateFileViewerSelecting([crash.url])
                    }
                    .accessibilityLabel("Reveal crash log in Finder")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var privateAPICapabilitySection: some View {
        Section("Private-API Capability") {
            Button("Run Private-API Probe") {
                runPrivateAPIProbe()
            }
            .id("Run Private-API Probe")
            .disabled(isPrivateAPIProbeRunning)
            DiagnosticsStatusLabel(status: probeStatus)
            SettingsCaption(
                "On-demand check of every private window-server API on this Mac, confirming each actually works. It briefly nudges one unmanaged open window a few pixels and restores its verified starting position, so you may see a window jump for an instant. The full result is written into the Private API Capability section of your next diagnostics report."
            )
        }
        .id("Private-API Capability")
    }

    @ViewBuilder
    private var recordingSection: some View {
        Section("Record a Problem") {
            SettingsCaption(
                "The private log can include window titles, file paths, app names and settings, including launcher commands and arguments. It stays on this Mac. Share only a reviewed summary from Saved Diagnostics."
            )
            switch controller.traceCaptureStatus.phase {
            case .idle:
                Button("Start Recording") {
                    startRecording()
                }
                .id("Start Recording")
            case .starting:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(
                        controller.traceCaptureStatus.profile == .problem
                            ? "Starting diagnostics…"
                            : "A performance capture is starting."
                    )
                }
            case .recording:
                if controller.traceCaptureStatus.profile == .problem {
                    DiagnosticsRecordingProgress(startedAt: controller.traceCaptureStatus.startedAt)
                    Button("Stop & Save Recording") {
                        stopRecording()
                    }
                    .id("Stop & Save Recording")
                } else {
                    Text("A performance capture is running.")
                        .foregroundStyle(.secondary)
                }
            case .finalizing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Finalizing diagnostics…")
                }
            }
            DiagnosticsStatusLabel(status: traceStatus)
            SettingsCaption(
                "Reproduce one problem and stop recording. A new recording replaces the previous problem log. To compare energy use, choose Measure Performance instead."
            )
        }
        .id("Record a Problem")
    }

    @ViewBuilder
    private var performanceRecordingSection: some View {
        Section("Measure Performance") {
            switch controller.traceCaptureStatus.phase {
            case .idle:
                Button("Start Performance Capture") {
                    startPerformanceCapture()
                }
                .id("Start Performance Capture")
            case .starting:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(
                        controller.traceCaptureStatus.profile == .performance
                            ? "Starting performance capture…"
                            : "A detailed problem recording is starting."
                    )
                }
            case .recording:
                if controller.traceCaptureStatus.profile == .performance {
                    Label("Performance capture in progress", systemImage: "gauge.with.dots.needle.67percent")
                    Button("Stop & Save Performance Capture") {
                        stopPerformanceCapture()
                    }
                    .id("Stop & Save Performance Capture")
                } else {
                    Text("A detailed problem recording is running.")
                        .foregroundStyle(.secondary)
                }
            case .finalizing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Finalizing capture…")
                }
            }
            SettingsCaption(
                "Records aggregate operation counts, CPU energy, CPU time, wakeups and memory with one final write. It does not enable detailed event traces. Use Instruments or powermetrics separately to measure WindowServer and GPU energy."
            )
        }
        .id("Measure Performance")
    }

    private func runPrivateAPIProbe() {
        guard !isPrivateAPIProbeRunning else { return }
        isPrivateAPIProbeRunning = true
        Task {
            defer { isPrivateAPIProbeRunning = false }
            let report = await controller.runPrivateAPIProbe()
            probeStatus = privateAPIProbePresentationStatus(for: report)
        }
    }

    private func startRecording() {
        Task {
            let outcome = await controller.toggleTraceCapture(desiredState: .active)
            traceStatus = diagnosticsRecordingStartStatus(for: outcome)
        }
    }

    private func stopRecording() {
        Task {
            switch await controller.toggleTraceCapture(desiredState: .inactive) {
            case .stopped:
                break
            case let .writeFailed(reason):
                traceStatus = .failure("Failed to write the recording: \(reason)")
            case .noChange:
                traceStatus = .failure("No recording is running")
            case .started:
                traceStatus = .failure("Unexpected recording state")
            }
        }
    }

    private func startPerformanceCapture() {
        Task {
            let outcome = await controller.toggleTraceCapture(
                desiredState: .active,
                profile: .performance
            )
            traceStatus = diagnosticsRecordingStartStatus(for: outcome)
        }
    }

    private func stopPerformanceCapture() {
        Task {
            switch await controller.toggleTraceCapture(
                desiredState: .inactive,
                profile: .performance
            ) {
            case .stopped:
                break
            case let .writeFailed(reason):
                traceStatus = .failure("Failed to write the performance capture: \(reason)")
            case .noChange:
                traceStatus = .failure("No performance capture is running")
            case .started:
                traceStatus = .failure("Unexpected capture state")
            }
        }
    }

    private func revealFolder() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }
}
