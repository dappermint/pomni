// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
public enum SettingsCheck {
    public static func run(paths: [String]) throws {
        guard paths.count <= 1 else {
            throw SettingsFileError(message: "Usage: OmniWM --check-config [path]")
        }
        let url = paths.first.map { URL(fileURLWithPath: $0) } ?? SettingsFilePersistence.fileURL
        let defaults = url.deletingLastPathComponent().appendingPathComponent("defaults.yaml")
        let inherited = url == defaults ? nil : try SettingsFilePersistence.defaults(at: defaults)
        let source = try SettingsFileAccess.readContents(at: url, maximumBytes: SettingsFilePersistence.sizeLimit)
        let document = try SettingsDocument(source.data, inherited: inherited)
        try SettingsFilePersistence.validate(document.export, monitorProvider: Monitor.current)
    }
}
