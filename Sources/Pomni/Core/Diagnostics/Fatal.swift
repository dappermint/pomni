// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
enum FatalCapture {
    struct PendingCrashReport: Equatable, Sendable {
        let url: URL
        let reason: String
        let detectedAt: Date
    }

    nonisolated(unsafe) static var directory = PomniStoragePaths.live.diagnosticsDirectory
    nonisolated(unsafe) static var controllerProvider: (@MainActor () -> WMController?)?

    static func install(
        directory: URL = PomniStoragePaths.live.diagnosticsDirectory,
        controllerProvider: @escaping @MainActor () -> WMController?
    ) {
        Self.directory = directory
        Self.controllerProvider = controllerProvider
    }

    static func consumePending(directory: URL = PomniStoragePaths.live.diagnosticsDirectory) -> PendingCrashReport? {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let crashLogs = urls
            .filter { $0.lastPathComponent.hasPrefix("pomni-crash-") && $0.pathExtension == "log" }
            .map { url in
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                return (url: url, modified: modified)
            }
            .sorted { $0.modified > $1.modified }
        guard let newest = crashLogs.first else { return nil }
        for stale in crashLogs.dropFirst(retentionLimit) {
            try? fm.removeItem(at: stale.url)
        }
        return PendingCrashReport(
            url: newest.url,
            reason: reason(in: newest.url),
            detectedAt: newest.modified
        )
    }

    private static let retentionLimit = 5

    private static func reason(in url: URL) -> String {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return "unknown" }
        let line = contents
            .split(separator: "\n")
            .first { $0.hasPrefix("reason=") }
        return line.map { String($0.dropFirst("reason=".count)) } ?? "unknown"
    }
}

enum CrashReportBody {
    static func fatal(reason: String, coordinate: String, stack: String, report: String?) -> String {
        var sections = [
            [
                "== Pomni Crash ==",
                "kind=fatal",
                "reason=\(reason)",
                "coordinate=\(coordinate)",
                "appVersion=\(PomniBuildInfo.version)",
                "build=\(PomniBuildInfo.build)",
                "gitHash=\(PomniBuildInfo.gitHash)",
                "os=\(ProcessInfo.processInfo.operatingSystemVersionString)",
                "pid=\(ProcessInfo.processInfo.processIdentifier)"
            ].joined(separator: "\n")
        ]
        if let report { sections.append(report) }
        sections.append("== Stacktrace ==\n\(stack)")
        return sections.joined(separator: "\n\n")
    }
}

@MainActor
func fatal(
    _ reason: String = "",
    file: StaticString = #fileID,
    line: UInt = #line,
    function: StaticString = #function
) -> Never {
    let coordinate = "\(file):\(line) \(function)"
    let url = crashReportURL()
    writeCrashReport(reason: reason, coordinate: coordinate, report: LogErrorTap.shared.dump(), to: url)
    Log.diagnostics.fault("FATAL \(reason) @ \(coordinate)")
    fatalError("Pomni fatal: \(reason) @ \(coordinate)")
}

func fatalOffMain(
    _ reason: String = "",
    file: StaticString = #fileID,
    line: UInt = #line,
    function: StaticString = #function
) -> Never {
    let coordinate = "\(file):\(line) \(function)"
    writeCrashReport(reason: reason, coordinate: coordinate, report: nil, to: crashReportURL())
    Log.diagnostics.fault("FATAL \(reason) @ \(coordinate)")
    fatalError("Pomni fatal: \(reason) @ \(coordinate)")
}

private func crashReportURL() -> URL {
    let directory = FatalCapture.directory
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent(
        "pomni-crash-\(Int(Date().timeIntervalSince1970 * 1000)).log",
        isDirectory: false
    )
}

private func writeCrashReport(reason: String, coordinate: String, report: String?, to url: URL) {
    let stack = Thread.callStackSymbols.joined(separator: "\n")
    let body = CrashReportBody.fatal(reason: reason, coordinate: coordinate, stack: stack, report: report)
    try? body.write(to: url, atomically: true, encoding: .utf8)
}
