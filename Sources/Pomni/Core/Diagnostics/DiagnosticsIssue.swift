// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum DiagnosticsIssueSeverity: Equatable {
    case warning
    case critical
}

struct DiagnosticsIssue: Identifiable, Equatable {
    enum Kind: Equatable {
        case inputTapUnavailable(InputTapFailure)
        case settingsPersistenceBlocked(reason: String)
        case settingsInvalidRejected(reason: String)
    }

    let kind: Kind
    let configFileURL: URL?

    init(kind: Kind, configFileURL: URL? = nil) {
        self.kind = kind
        self.configFileURL = configFileURL
    }

    var opensConfigFileDirectly: Bool {
        configFileURL?.lastPathComponent == "defaults.yaml"
    }

    var id: String {
        switch kind {
        case .inputTapUnavailable: "input-tap"
        case .settingsPersistenceBlocked: "settings-persistence-blocked"
        case .settingsInvalidRejected: "settings-invalid-rejected"
        }
    }

    var severity: DiagnosticsIssueSeverity {
        switch kind {
        case .settingsPersistenceBlocked:
            .critical
        case .inputTapUnavailable,
             .settingsInvalidRejected:
            .warning
        }
    }

    var title: String {
        switch kind {
        case .inputTapUnavailable: "Some input features are unavailable"
        case .settingsPersistenceBlocked: "Settings writes blocked"
        case .settingsInvalidRejected: "Invalid settings left untouched"
        }
    }

    var message: String {
        switch kind {
        case let .inputTapUnavailable(failure):
            "\(failure.message) \(failure.details) \(failure.remediation)"
        case let .settingsPersistenceBlocked(reason):
            "Pomni left \(configPath) untouched and blocked configuration writes: \(reason)"
        case let .settingsInvalidRejected(reason):
            "Pomni could not decode \(configPath) and left the file untouched: \(reason) The active settings were not changed."
        }
    }

    var remediation: String {
        if opensConfigFileDirectly {
            return "Correct defaults.yaml. If Nix generates it, edit the Nix configuration and rebuild."
        }
        return switch kind {
        case let .inputTapUnavailable(failure):
            failure.remediation
        case .settingsPersistenceBlocked:
            "Resolve the reported file problem at \(configPath), then reload or restart Pomni."
        case .settingsInvalidRejected:
            "Correct the reported value in \(configPath) and save the file to apply your settings."
        }
    }

    var localizedTitle: String {
        title
    }

    var localizedMessage: String {
        switch kind {
        case let .inputTapUnavailable(failure):
            "\(failure.message) \(failure.details)"
        case let .settingsPersistenceBlocked(reason):
            "Pomni left \(configPath) untouched and blocked configuration writes: \(reason)"
        case let .settingsInvalidRejected(reason):
            "Pomni could not decode \(configPath) and left the file untouched: \(reason) The active settings were not changed."
        }
    }

    var localizedRemediation: String {
        remediation
    }

    private var configPath: String {
        (configFileURL ?? SettingsFilePersistence.fileURL).path
    }
}
