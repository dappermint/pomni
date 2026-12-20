// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import XCTest

final class DiagnosticsRetentionTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("retention-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ name: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name, isDirectory: false)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func names(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .map(\.lastPathComponent)
            .sorted()
    }

    private func setModified(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    func testWipeRemovesAllDiagnosticsFilesAndKeepsOthers() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try write("pomni-trace-1.log", in: dir)
        _ = try write("pomni-diagnostics-1.log", in: dir)
        _ = try write("pomni-crash-1.log", in: dir)
        _ = try write("pomni-performance-1.log", in: dir)
        _ = try write("keep.txt", in: dir)

        DiagnosticsRetention.wipe(directory: dir)

        XCTAssertEqual(names(in: dir), ["keep.txt"])
    }

    func testWipeWithPrefixesKeepsTraces() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try write("pomni-trace-1.log", in: dir)
        _ = try write("pomni-diagnostics-1.log", in: dir)
        _ = try write("pomni-crash-1.log", in: dir)

        DiagnosticsRetention.wipe(directory: dir, prefixes: ["pomni-diagnostics-", "pomni-crash-"])

        XCTAssertEqual(names(in: dir), ["pomni-trace-1.log"])
    }

    func testWipeKeepingNewestRetainsMostRecentCaptures() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var urls: [URL] = []
        for index in 0 ..< 8 {
            let url = try write("pomni-performance-\(index).log", in: dir)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1000 + Double(index))],
                ofItemAtPath: url.path
            )
            urls.append(url)
        }

        DiagnosticsRetention.wipe(
            directory: dir,
            prefixes: ["pomni-performance-"],
            keepingNewest: 3
        )

        XCTAssertEqual(
            names(in: dir),
            ["pomni-performance-5.log", "pomni-performance-6.log", "pomni-performance-7.log"]
        )
    }

    func testWipeExceptPreservesExcludedURL() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try write("pomni-diagnostics-old.log", in: dir)
        let keep = try write("pomni-diagnostics-new.log", in: dir)

        DiagnosticsRetention.wipe(directory: dir, prefixes: ["pomni-diagnostics-"], except: [keep])

        XCTAssertEqual(names(in: dir), ["pomni-diagnostics-new.log"])
    }

    func testStaleTemporaryCleanupIsNarrowAndAgeBounded() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let lifetime = DiagnosticsRetention.temporaryLifetime
        let staleTrace = try write(".pomni-trace-old.tmp", in: dir)
        let stalePerformance = try write(".pomni-performance-old.tmp", in: dir)
        let recentTrace = try write(".pomni-trace-recent.tmp", in: dir)
        let unrelatedHidden = try write(".pomni-other-old.tmp", in: dir)
        let visibleTemporary = try write("pomni-trace-old.tmp", in: dir)
        for url in [staleTrace, stalePerformance, unrelatedHidden, visibleTemporary] {
            try setModified(now.addingTimeInterval(-2 * lifetime), for: url)
        }
        try setModified(now.addingTimeInterval(-lifetime / 2), for: recentTrace)

        DiagnosticsRetention.removeStaleTemporaryFiles(directory: dir, now: now)

        XCTAssertEqual(
            names(in: dir),
            [
                ".pomni-other-old.tmp",
                ".pomni-trace-recent.tmp",
                "pomni-trace-old.tmp"
            ]
        )
    }
}
