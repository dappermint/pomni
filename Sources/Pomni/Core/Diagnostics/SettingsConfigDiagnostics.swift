// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum SettingsConfigDiagnostics {
    static func issues(
        directoryURL: URL = SettingsFilePersistence.defaultDirectoryURL,
        notice: SettingsConfigNotice? = nil
    ) -> [DiagnosticsIssue] {
        guard let notice else { return [] }
        let kind: DiagnosticsIssue.Kind
        let reason: String
        switch notice {
        case let .persistenceWriteBlocked(detail):
            reason = detail
            kind = .settingsPersistenceBlocked(reason: detail)
        case let .invalidRejected(detail):
            reason = detail
            kind = .settingsInvalidRejected(reason: detail)
        }
        let file = directoryURL.appendingPathComponent(
            reason.hasPrefix("defaults.yaml:") ? "defaults.yaml" : SettingsFilePersistence.fileName
        )
        return [DiagnosticsIssue(kind: kind, configFileURL: file)]
    }
}
