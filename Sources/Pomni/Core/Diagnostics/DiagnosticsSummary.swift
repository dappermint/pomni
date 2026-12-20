// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// Only numeric and Boolean fields cross the boundary from private logs to a public summary.
struct DiagnosticsSummary: Codable, Sendable {
    private struct Health: Codable, Sendable {
        let displays: Int
        let workspaces: Int
        let windows: Int
        let warnings: Int
        let critical: Int
        let accessibility: Bool
        let enabled: Bool
    }

    private struct Performance: Codable, Sendable {
        let seconds: Double
        let cpuSeconds: Double
        let energyJoules: Double?
        let wakeups: UInt64
        let memoryBytes: UInt64
    }

    private enum Report: Codable, Sendable {
        case health(Health)
        case performance(Performance?)
        case crash
    }

    private static let marker = "summaryV1="
    private let app: [UInt16]
    private let system: [Int]
    private let report: Report

    private init(_ report: Report) {
        self.report = report
        let components = PomniBuildInfo.version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = components.compactMap { UInt16($0) }
        app = numbers.count == components.count && numbers.count <= 3 ? numbers : []
        let os = ProcessInfo.processInfo.operatingSystemVersion
        system = [os.majorVersion, os.minorVersion, os.patchVersion]
    }

    @MainActor
    static func health(_ controller: WMController, issues: [DiagnosticsIssue]) -> Self {
        let manager = controller.workspaceManager
        return Self(.health(Health(
            displays: manager.monitors.count,
            workspaces: manager.workspaces.count,
            windows: manager.allEntries().count,
            warnings: issues.count { $0.severity == .warning },
            critical: issues.count { $0.severity == .critical },
            accessibility: controller.accessibilityPermissionGranted,
            enabled: controller.isEnabled
        )))
    }

    static func performance(_ delta: ProcessResourceDelta?) -> Self {
        Self(.performance(delta.map {
            Performance(
                seconds: $0.elapsedSeconds,
                cpuSeconds: $0.userSeconds + $0.systemSeconds,
                energyJoules: $0.energyJoules,
                wakeups: $0.packageIdleWakeups,
                memoryBytes: $0.physicalFootprintEnd
            )
        }))
    }

    static var crash: Self {
        Self(.crash)
    }

    var header: String {
        guard let data = try? JSONEncoder().encode(self) else { return "summary=unavailable" }
        return Self.marker + String(decoding: data, as: UTF8.self)
    }

    static func read(from url: URL) throws -> Self? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return decodeHeader(try file.read(upToCount: 4096) ?? Data())
    }

    static func decodeHeader(_ data: Data) -> Self? {
        let lines = String(decoding: data, as: UTF8.self).split(
            separator: "\n", maxSplits: 7, omittingEmptySubsequences: false
        )
        let index: Int
        switch lines.first {
        case "== Pomni Trace Capture ==":
            guard lines.count >= 8, lines[4] == "== State At Start ==", lines[5] == "== Pomni Diagnostics ==" else {
                return nil
            }
            index = 6
        case "== Pomni Diagnostics ==",
             "== Pomni Performance Capture ==",
             "== Pomni Crash ==":
            guard lines.count >= 3 else { return nil }
            index = 1
        default:
            return nil
        }
        let line = lines[index]
        guard line.hasPrefix(marker) else { return nil }
        guard let summary = try? JSONDecoder().decode(Self.self, from: Data(line.dropFirst(marker.count).utf8)),
              summary.app.count <= 3, summary.system.count == 3,
              summary.system.allSatisfy({ (0 ... 65535).contains($0) })
        else { return nil }
        return summary
    }

    var text: String {
        let version = app.isEmpty ? "unknown" : app.map(String.init).joined(separator: ".")
        var lines = ["Pomni \(version)", "macOS \(system.map(String.init).joined(separator: "."))"]
        switch report {
        case let .health(health):
            lines += [
                "Displays: \(health.displays)",
                "Workspaces: \(health.workspaces)",
                "Tracked windows: \(health.windows)",
                "Window management enabled: \(health.enabled)",
                "Accessibility granted: \(health.accessibility)",
                "Warnings: \(health.warnings)",
                "Critical issues: \(health.critical)"
            ]
        case let .performance(sample?):
            lines += [
                String(format: "Elapsed time: %.3f s", sample.seconds),
                String(format: "CPU time: %.3f s", sample.cpuSeconds),
                "Package idle wakeups: \(sample.wakeups)",
                "Final memory footprint: \(sample.memoryBytes / 1_048_576) MiB"
            ]
            if let energy = sample.energyJoules {
                lines.append(String(format: "CPU energy: %.3f J", energy))
            }
        case .performance(nil):
            lines.append("Performance measurements unavailable")
        case .crash:
            lines.append("Fatal error")
        }
        return lines.joined(separator: "\n")
    }
}
