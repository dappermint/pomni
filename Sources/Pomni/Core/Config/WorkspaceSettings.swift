// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniAutomation
import PomniIPC

@MainActor @Observable
final class WorkspaceSettings {
    private nonisolated static let defaults = SettingsExport.defaults()
    @ObservationIgnored var onChange: ((_ configuredNamesChanged: Bool) -> Void)?

    var configurations = WorkspaceSettings.defaults.workspaceConfigurations {
        didSet {
            onChange?(Self.configuredNamesChanged(from: oldValue, to: _configurations))
        }
    }

    var autoBackAndForth = WorkspaceSettings.defaults.workspaceAutoBackAndForth {
        didSet { onChange?(false) }
    }

    var switchWrapAround = WorkspaceSettings.defaults.workspaceSwitchWrapAround {
        didSet { onChange?(false) }
    }

    var switchWrapAroundUntracked: Bool {
        _switchWrapAround
    }

    var restoreReopenedAppWindows = WorkspaceSettings.defaults.restoreReopenedAppWindows {
        didSet { onChange?(false) }
    }

    var restoreReopenedAppWindowsUntracked: Bool {
        _restoreReopenedAppWindows
    }

    func exportBehavior(into export: inout SettingsExport) {
        export.workspaceAutoBackAndForth = autoBackAndForth
        export.workspaceSwitchWrapAround = switchWrapAround
        export.restoreReopenedAppWindows = restoreReopenedAppWindows
    }

    func applyBehavior(from export: SettingsExport) {
        autoBackAndForth = export.workspaceAutoBackAndForth
        switchWrapAround = export.workspaceSwitchWrapAround
        restoreReopenedAppWindows = export.restoreReopenedAppWindows
    }

    func configuredNames() -> [String] {
        configurations.map(\.name)
    }

    private static func configuredNamesChanged(
        from previous: borrowing [WorkspaceConfiguration],
        to current: borrowing [WorkspaceConfiguration]
    ) -> Bool {
        let left = previous.span
        let right = current.span
        return left.count != right.count || left.indices.contains { left[$0].name != right[$0].name }
    }

    nonisolated static func insert<Row>(_ row: Row, into rows: inout [Row], name: (Row) -> String) {
        let newName = name(row)
        let index = rows.firstIndex { WorkspaceIDPolicy.sortsBefore(newName, name($0)) } ?? rows.endIndex
        rows.insert(row, at: index)
    }

    func layoutType(for _: String) -> LayoutType {
        .niri
    }

    func displayName(for workspaceName: String) -> String {
        Self.displayName(for: workspaceName, in: configurations)
    }

    private static func displayName(
        for workspaceName: String,
        in configurations: borrowing [WorkspaceConfiguration]
    ) -> String {
        let span = configurations.span
        for index in span.indices where span[index].name == workspaceName {
            return span[index].effectiveDisplayName
        }
        return workspaceName
    }

    @inline(__always)
    func firstInitialPlacementIndex(
        in policies: borrowing ConfigPlacementPolicies, bundleId: borrowing String?, workspaceName: borrowing String?,
        monitorId: Monitor.ID?, monitors: Span<Monitor>
    ) -> Int? {
        policies.firstDestinationIndex(
            bundleId: bundleId, workspaceName: workspaceName, monitorId: monitorId,
            monitors: monitors, configurations: _configurations.span
        )
    }

    func rawName(matchingPlacementDisplayName displayName: borrowing String) -> String? {
        let configurations = _configurations.span
        let requested = displayName.utf8
        var matchingIndex: Int?
        for index in configurations.indices
            where configurations[index].effectiveDisplayName.utf8.elementsEqual(requested)
        {
            if matchingIndex != nil { return nil }
            matchingIndex = index
        }
        guard let matchingIndex else { return nil }
        return configurations[matchingIndex].name
    }

    static func normalizedConfigurations(_ configs: [WorkspaceConfiguration]) -> [WorkspaceConfiguration] {
        var seen: Set<String> = []
        let normalized = configs
            .filter { WorkspaceIDPolicy.normalizeRawID($0.name) != nil }
            .filter { seen.insert($0.name).inserted }
            .sorted { WorkspaceIDPolicy.sortsBefore($0.name, $1.name) }

        if normalized.isEmpty {
            return BuiltInSettingsDefaults.workspaceConfigurations
        }

        return normalized
    }
}

enum LayoutType: String, Codable, CaseIterable, Identifiable {
    case defaultLayout = "default"
    case niri

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .defaultLayout: "Default"
        case .niri: "Niri (Scrolling)"
        }
    }
}

enum MonitorAssignment: Equatable, Hashable {
    case main
    case secondary
    case tertiary
    case specificDisplay(OutputId)

    var displayName: String {
        switch self {
        case .main: "Main"
        case .secondary: "Secondary"
        case .tertiary: "Tertiary"
        case let .specificDisplay(output): output.name
        }
    }

    func toMonitorDescription() -> MonitorDescription {
        switch self {
        case .main: return .main
        case .secondary: return .secondary
        case .tertiary: return .tertiary
        case let .specificDisplay(output): return .output(output)
        }
    }
}

extension MonitorAssignment: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, output
    }

    private enum AssignmentType: String, Codable, CaseIterable {
        case main, secondary, tertiary, specificDisplay
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(AssignmentType.self, forKey: .type)
        switch type {
        case .main: self = .main
        case .secondary: self = .secondary
        case .tertiary: self = .tertiary
        case .specificDisplay:
            let output = try container.decode(OutputId.self, forKey: .output)
            self = .specificDisplay(output)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .main:
            try container.encode(AssignmentType.main, forKey: .type)
        case .secondary:
            try container.encode(AssignmentType.secondary, forKey: .type)
        case .tertiary:
            try container.encode(AssignmentType.tertiary, forKey: .type)
        case let .specificDisplay(output):
            try container.encode(AssignmentType.specificDisplay, forKey: .type)
            try container.encode(output, forKey: .output)
        }
    }
}

struct WorkspaceConfiguration: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var displayName: String?
    var monitorAssignment: MonitorAssignment

    var effectiveDisplayName: String {
        displayName.flatMap { $0.isEmpty ? nil : $0 } ?? name
    }

    init(
        id: UUID = UUID(),
        name: String,
        displayName: String? = nil,
        monitorAssignment: MonitorAssignment = .main
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.monitorAssignment = monitorAssignment
    }

    var sortOrder: Int {
        WorkspaceIDPolicy.workspaceNumber(from: name) ?? .max
    }
}
