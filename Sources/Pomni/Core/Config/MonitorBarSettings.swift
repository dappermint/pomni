// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import Foundation
import PomniIPC

struct MonitorBarSettings: MonitorSettingsType {
    let id: UUID
    var monitorName: String
    var monitorDisplayUUID: String?
    var monitorDisplayId: CGDirectDisplayID?

    var enabled: Bool?
    var showLabels: Bool?
    var showFloatingWindows: Bool?
    var deduplicateAppIcons: Bool?
    var hideEmptyWorkspaces: Bool?
    var reserveLayoutSpace: Bool?
    var autoHide: Bool?
    var notchMode: WorkspaceBarNotchMode?
    var notchActiveZoneWidth: Double?
    var fillLeftOfNotchWidth: WorkspaceBarFillWidth?
    var fullWidth: Bool?
    var fullWidthNotchMode: WorkspaceBarFullWidthNotchMode?
    var fullWidthIgnoresDock: Bool?
    var position: WorkspaceBarPosition?
    var windowLevel: WorkspaceBarWindowLevel?
    var height: Double?
    var backgroundOpacity: Double?
    var inactiveIconOpacity: Double?
    var transparentBackground: Bool?
    var solidBlackBackground: Bool?
    var showItemBackgrounds: Bool?
    var showAccentHighlights: Bool?
    var xOffset: Double?
    var yOffset: Double?

    init(
        id: UUID = UUID(),
        monitorName: String,
        monitorDisplayUUID: String? = nil,
        monitorDisplayId: CGDirectDisplayID? = nil,
        enabled: Bool? = nil,
        showLabels: Bool? = nil,
        showFloatingWindows: Bool? = nil,
        deduplicateAppIcons: Bool? = nil,
        hideEmptyWorkspaces: Bool? = nil,
        reserveLayoutSpace: Bool? = nil,
        autoHide: Bool? = nil,
        notchMode: WorkspaceBarNotchMode? = nil,
        notchActiveZoneWidth: Double? = nil,
        fillLeftOfNotchWidth: WorkspaceBarFillWidth? = nil,
        fullWidth: Bool? = nil,
        fullWidthNotchMode: WorkspaceBarFullWidthNotchMode? = nil,
        fullWidthIgnoresDock: Bool? = nil,
        position: WorkspaceBarPosition? = nil,
        windowLevel: WorkspaceBarWindowLevel? = nil,
        height: Double? = nil,
        backgroundOpacity: Double? = nil,
        inactiveIconOpacity: Double? = nil,
        transparentBackground: Bool? = nil,
        solidBlackBackground: Bool? = nil,
        showItemBackgrounds: Bool? = nil,
        showAccentHighlights: Bool? = nil,
        xOffset: Double? = nil,
        yOffset: Double? = nil
    ) {
        self.id = id
        self.monitorName = monitorName
        self.monitorDisplayUUID = DisplayUUID.canonical(monitorDisplayUUID)
        self.monitorDisplayId = monitorDisplayId
        self.enabled = enabled
        self.showLabels = showLabels
        self.showFloatingWindows = showFloatingWindows
        self.deduplicateAppIcons = deduplicateAppIcons
        self.hideEmptyWorkspaces = hideEmptyWorkspaces
        self.reserveLayoutSpace = reserveLayoutSpace
        self.autoHide = autoHide
        self.notchMode = notchMode
        self.notchActiveZoneWidth = notchActiveZoneWidth
        self.fillLeftOfNotchWidth = fillLeftOfNotchWidth
        self.fullWidth = fullWidth
        self.fullWidthNotchMode = fullWidthNotchMode
        self.fullWidthIgnoresDock = fullWidthIgnoresDock
        self.position = position
        self.windowLevel = windowLevel
        self.height = height
        self.backgroundOpacity = backgroundOpacity
        self.inactiveIconOpacity = inactiveIconOpacity
        self.transparentBackground = transparentBackground
        self.solidBlackBackground = solidBlackBackground
        self.showItemBackgrounds = showItemBackgrounds
        self.showAccentHighlights = showAccentHighlights
        self.xOffset = xOffset
        self.yOffset = yOffset
    }

    private enum CodingKeys: String, CodingKey {
        case id, monitorName, monitorDisplayUUID, monitorDisplayId
        case enabled, showLabels, showFloatingWindows, deduplicateAppIcons
        case autoHide
        case hideEmptyWorkspaces, reserveLayoutSpace, notchMode, notchActiveZoneWidth, fillLeftOfNotchWidth, position
        case windowLevel
        case fullWidth, fullWidthNotchMode, fullWidthIgnoresDock
        case height, backgroundOpacity, inactiveIconOpacity, transparentBackground, solidBlackBackground,
             showItemBackgrounds, showAccentHighlights, xOffset, yOffset
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        monitorName = try container.decode(String.self, forKey: .monitorName)
        monitorDisplayUUID = try DisplayUUID.decode(from: container, forKey: .monitorDisplayUUID)
        monitorDisplayId = try container.decodeIfPresent(CGDirectDisplayID.self, forKey: .monitorDisplayId)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        showLabels = try container.decodeIfPresent(Bool.self, forKey: .showLabels)
        showFloatingWindows = try container.decodeIfPresent(Bool.self, forKey: .showFloatingWindows)
        deduplicateAppIcons = try container.decodeIfPresent(Bool.self, forKey: .deduplicateAppIcons)
        hideEmptyWorkspaces = try container.decodeIfPresent(Bool.self, forKey: .hideEmptyWorkspaces)
        reserveLayoutSpace = try container.decodeIfPresent(Bool.self, forKey: .reserveLayoutSpace)
        autoHide = try container.decodeIfPresent(Bool.self, forKey: .autoHide)
        notchMode = try container.decodeIfPresent(WorkspaceBarNotchMode.self, forKey: .notchMode)
        notchActiveZoneWidth = try container.decodeIfPresent(Double.self, forKey: .notchActiveZoneWidth)
        fillLeftOfNotchWidth = try container.decodeIfPresent(WorkspaceBarFillWidth.self, forKey: .fillLeftOfNotchWidth)
        fullWidth = try container.decodeIfPresent(Bool.self, forKey: .fullWidth)
        fullWidthNotchMode = try container.decodeIfPresent(
            WorkspaceBarFullWidthNotchMode.self,
            forKey: .fullWidthNotchMode
        )
        fullWidthIgnoresDock = try container.decodeIfPresent(Bool.self, forKey: .fullWidthIgnoresDock)
        position = try container.decodeIfPresent(WorkspaceBarPosition.self, forKey: .position)
        windowLevel = try container.decodeIfPresent(WorkspaceBarWindowLevel.self, forKey: .windowLevel)
        height = try container.decodeIfPresent(Double.self, forKey: .height)
        backgroundOpacity = try container.decodeIfPresent(Double.self, forKey: .backgroundOpacity)
        inactiveIconOpacity = try container.decodeIfPresent(Double.self, forKey: .inactiveIconOpacity)
        transparentBackground = try container.decodeIfPresent(Bool.self, forKey: .transparentBackground)
        solidBlackBackground = try container.decodeIfPresent(Bool.self, forKey: .solidBlackBackground)
        showItemBackgrounds = try container.decodeIfPresent(Bool.self, forKey: .showItemBackgrounds)
        showAccentHighlights = try container.decodeIfPresent(Bool.self, forKey: .showAccentHighlights)
        xOffset = try container.decodeIfPresent(Double.self, forKey: .xOffset)
        yOffset = try container.decodeIfPresent(Double.self, forKey: .yOffset)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(monitorName, forKey: .monitorName)
        try DisplayUUID.encode(
            monitorDisplayUUID,
            displayId: monitorDisplayId,
            to: &container,
            uuidKey: .monitorDisplayUUID,
            displayIdKey: .monitorDisplayId
        )
        try container.encodeIfPresent(enabled, forKey: .enabled)
        try container.encodeIfPresent(showLabels, forKey: .showLabels)
        try container.encodeIfPresent(showFloatingWindows, forKey: .showFloatingWindows)
        try container.encodeIfPresent(deduplicateAppIcons, forKey: .deduplicateAppIcons)
        try container.encodeIfPresent(hideEmptyWorkspaces, forKey: .hideEmptyWorkspaces)
        try container.encodeIfPresent(reserveLayoutSpace, forKey: .reserveLayoutSpace)
        try container.encodeIfPresent(autoHide, forKey: .autoHide)
        try container.encodeIfPresent(notchMode, forKey: .notchMode)
        try container.encodeIfPresent(notchActiveZoneWidth, forKey: .notchActiveZoneWidth)
        try container.encodeIfPresent(fillLeftOfNotchWidth, forKey: .fillLeftOfNotchWidth)
        try container.encodeIfPresent(fullWidth, forKey: .fullWidth)
        try container.encodeIfPresent(fullWidthNotchMode, forKey: .fullWidthNotchMode)
        try container.encodeIfPresent(fullWidthIgnoresDock, forKey: .fullWidthIgnoresDock)
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(windowLevel, forKey: .windowLevel)
        try container.encodeIfPresent(height, forKey: .height)
        try container.encodeIfPresent(backgroundOpacity, forKey: .backgroundOpacity)
        try container.encodeIfPresent(inactiveIconOpacity, forKey: .inactiveIconOpacity)
        try container.encodeIfPresent(transparentBackground, forKey: .transparentBackground)
        try container.encodeIfPresent(solidBlackBackground, forKey: .solidBlackBackground)
        try container.encodeIfPresent(showItemBackgrounds, forKey: .showItemBackgrounds)
        try container.encodeIfPresent(showAccentHighlights, forKey: .showAccentHighlights)
        try container.encodeIfPresent(xOffset, forKey: .xOffset)
        try container.encodeIfPresent(yOffset, forKey: .yOffset)
    }
}

struct ResolvedBarSettings: Equatable {
    let enabled: Bool
    let showLabels: Bool
    let showFloatingWindows: Bool
    let deduplicateAppIcons: Bool
    let hideEmptyWorkspaces: Bool
    let excludedBundleIDs: Set<String>
    let reserveLayoutSpace: Bool
    var autoHide = false
    var edgeReveal = true
    let notchMode: WorkspaceBarNotchMode
    let notchActiveZoneWidth: Double
    var fillLeftOfNotchWidth: WorkspaceBarFillWidth?
    var fullWidth = false
    var fullWidthNotchMode = WorkspaceBarFullWidthNotchMode.rightOfNotch
    var fullWidthIgnoresDock = false
    let systemStatsButton: Bool
    let position: WorkspaceBarPosition
    let windowLevel: WorkspaceBarWindowLevel
    let height: Double
    let backgroundOpacity: Double
    let inactiveIconOpacity: Double?
    let transparentBackground: Bool
    let solidBlackBackground: Bool
    let showItemBackgrounds: Bool
    let showAccentHighlights: Bool
    let xOffset: Double
    let yOffset: Double
    let accentColor: SettingsColor?
    let textColor: SettingsColor?
}

extension MonitorBarSettings {
    static let flagKeys: [(key: String, path: WritableKeyPath<MonitorBarSettings, Bool?> & Sendable)] = [
        ("enabled", \.enabled),
        ("showLabels", \.showLabels),
        ("showFloatingWindows", \.showFloatingWindows),
        ("deduplicateAppIcons", \.deduplicateAppIcons),
        ("hideEmptyWorkspaces", \.hideEmptyWorkspaces),
        ("reserveLayoutSpace", \.reserveLayoutSpace),
        ("autoHide", \.autoHide),
        ("fullWidth", \.fullWidth),
        ("fullWidthIgnoresDock", \.fullWidthIgnoresDock),
        ("transparentBackground", \.transparentBackground),
        ("solidBlackBackground", \.solidBlackBackground),
        ("showItemBackgrounds", \.showItemBackgrounds),
        ("showAccentHighlights", \.showAccentHighlights)
    ]

    static let numberKeys: [BarNumberKey<MonitorBarSettings>] = [
        BarNumberKey("notchActiveZoneWidth", \.notchActiveZoneWidth, 100 ... 400),
        BarNumberKey("height", \.height, 1 ... 200),
        BarNumberKey("backgroundOpacity", \.backgroundOpacity, 0 ... 1),
        BarNumberKey("inactiveIconOpacity", \.inactiveIconOpacity, 0 ... 1),
        BarNumberKey("xOffset", \.xOffset, -10000 ... 10000),
        BarNumberKey("yOffset", \.yOffset, -10000 ... 10000)
    ]

    var overriddenKeys: [String] {
        var keys = Self.flagKeys.filter { self[keyPath: $0.path] != nil }.map(\.key)
            + Self.numberKeys.filter { self[keyPath: $0.path] != nil }.map(\.key)
        for (key, isSet) in [
            ("notchMode", notchMode != nil),
            ("fillLeftOfNotchWidth", fillLeftOfNotchWidth != nil),
            ("fullWidthNotchMode", fullWidthNotchMode != nil),
            ("position", position != nil),
            ("windowLevel", windowLevel != nil)
        ]
            where isSet
        {
            keys.append(key)
        }
        return keys.sorted()
    }

    func overlaid(by top: MonitorBarSettings) -> MonitorBarSettings {
        var result = self
        for (_, path) in Self.flagKeys where top[keyPath: path] != nil {
            result[keyPath: path] = top[keyPath: path]
        }
        for entry in Self.numberKeys where top[keyPath: entry.path] != nil {
            result[keyPath: entry.path] = top[keyPath: entry.path]
        }
        result.notchMode = top.notchMode ?? notchMode
        result.fillLeftOfNotchWidth = top.fillLeftOfNotchWidth ?? fillLeftOfNotchWidth
        result.fullWidthNotchMode = top.fullWidthNotchMode ?? fullWidthNotchMode
        result.position = top.position ?? position
        result.windowLevel = top.windowLevel ?? windowLevel
        return result
    }
}

struct BarNumberKey<Root>: Sendable {
    let key: String
    let path: WritableKeyPath<Root, Double?> & Sendable
    let range: ClosedRange<Double>

    init(_ key: String, _ path: WritableKeyPath<Root, Double?> & Sendable, _ range: ClosedRange<Double>) {
        self.key = key
        self.path = path
        self.range = range
    }
}

@MainActor @Observable
final class MonitorConfigurationSettings {
    private nonisolated static let defaults = SettingsExport.Routing.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var routingMode = MonitorConfigurationSettings.defaults.mode {
        didSet { onChange?() }
    }

    var arrangements = MonitorConfigurationSettings.defaults.arrangements {
        didSet { onChange?() }
    }

    var ranking: [OutputId] = [] {
        didSet {
            let normalized = MonitorRanking.normalized(ranking)
            if normalized != ranking {
                ranking = normalized
                return
            }
            onChange?()
        }
    }

    func export() -> SettingsExport.Routing {
        SettingsExport.Routing(
            mode: routingMode,
            arrangements: arrangements
        )
    }

    func effectiveOrientation(for _: Monitor) -> Monitor.Orientation {
        .horizontal
    }

    func storeRoutingLayout(_ layout: [MonitorRoutingSettings], for monitors: [Monitor]) {
        MonitorRouting.store(layout, for: monitors, in: &arrangements)
    }
}

extension SettingsStore {
    func applyMonitorSetup(
        routingSettings: [MonitorRoutingSettings],
        monitors: [Monitor],
        mouseWarpEnabled: Bool,
        workspaceConfigurations: [WorkspaceConfiguration]
    ) {
        self.monitors.storeRoutingLayout(routingSettings, for: monitors)
        self.monitors.routingMode = .custom
        self.pointer.enabled = mouseWarpEnabled
        if workspaces.configurations != workspaceConfigurations {
            workspaces.configurations = workspaceConfigurations
        }
    }
}

enum MonitorRoutingMode: String, Codable, CaseIterable {
    case macOS
    case custom
}

struct MonitorArrangement: Codable, Equatable, Identifiable {
    var id: UUID
    var monitors: [MonitorRoutingSettings]

    init(id: UUID = UUID(), monitors: [MonitorRoutingSettings]) {
        self.id = id
        self.monitors = monitors
    }
}

struct MonitorRoutingSettings: MonitorSettingsType {
    var id: String {
        DisplayUUID.canonical(monitorDisplayUUID) ??
            monitorDisplayId.map(String.init) ??
            monitorName
    }

    var monitorName: String
    var monitorDisplayUUID: String?
    var monitorDisplayId: CGDirectDisplayID?
    var gridColumn: Int
    var gridRow: Int

    init(
        monitorName: String,
        monitorDisplayUUID: String? = nil,
        monitorDisplayId: CGDirectDisplayID? = nil,
        gridColumn: Int,
        gridRow: Int
    ) {
        self.monitorName = monitorName
        self.monitorDisplayUUID = DisplayUUID.canonical(monitorDisplayUUID)
        self.monitorDisplayId = monitorDisplayId
        self.gridColumn = gridColumn
        self.gridRow = gridRow
    }

    private enum CodingKeys: String, CodingKey {
        case monitorName, monitorDisplayUUID, monitorDisplayId, gridColumn, gridRow
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        monitorName = try container.decode(String.self, forKey: .monitorName)
        monitorDisplayUUID = try DisplayUUID.decode(from: container, forKey: .monitorDisplayUUID)
        monitorDisplayId = try container.decodeIfPresent(CGDirectDisplayID.self, forKey: .monitorDisplayId)
        gridColumn = try container.decode(Int.self, forKey: .gridColumn)
        gridRow = try container.decode(Int.self, forKey: .gridRow)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(monitorName, forKey: .monitorName)
        try DisplayUUID.encode(
            monitorDisplayUUID,
            displayId: monitorDisplayId,
            to: &container,
            uuidKey: .monitorDisplayUUID,
            displayIdKey: .monitorDisplayId
        )
        try container.encode(gridColumn, forKey: .gridColumn)
        try container.encode(gridRow, forKey: .gridRow)
    }
}

enum MonitorOverrideTarget: Identifiable {
    enum ID: Hashable {
        case output(OutputId)
        case row(UUID)
    }

    case connected(Monitor)
    case saved(OutputId, ID)

    var id: ID {
        switch self {
        case let .connected(monitor): .output(OutputId(from: monitor).selectionIdentity)
        case let .saved(_, id): id
        }
    }

    var monitor: Monitor? {
        if case let .connected(monitor) = self { return monitor }
        return nil
    }

    var name: String {
        switch self {
        case let .connected(monitor): monitor.name
        case let .saved(output, _): output.name
        }
    }

    var savedIdentifier: String? {
        guard case let .saved(output, id) = self else { return nil }
        if case let .row(uuid) = id { return uuid.uuidString }
        return output.displayUUID ?? output.displayId.map(String.init)
    }

    static func choices<Row: MonitorSettingsType>(monitors: [Monitor], layers: [[Row]]) -> [Self] where Row.ID == UUID {
        var choices = monitors.map(Self.connected)
        var seen = Set(choices.map(\.id))
        for rows in layers {
            let connected = Set(monitors.compactMap { MonitorSettingsStore.get(for: $0, in: rows)?.id })
            let groups = Dictionary(grouping: rows) { OutputId(override: $0).selectionIdentity }
            for row in rows {
                guard !connected.contains(row.id) else { continue }
                let output = OutputId(override: row)
                let identity = output.selectionIdentity
                let id: ID = groups[identity]?.count == 1 && (output.displayUUID != nil || output.displayId != nil)
                    ? .output(identity) : .row(row.id)
                if seen.insert(id).inserted { choices.append(.saved(output, id)) }
            }
        }
        return choices
    }

    func settings<Row: MonitorSettingsType>(in rows: [Row]) -> Row? where Row.ID == UUID {
        switch self {
        case let .connected(monitor): return MonitorSettingsStore.get(for: monitor, in: rows)
        case let .saved(output, .row(id)): return rows.first { $0.id == id && OutputId(override: $0) == output }
        case let .saved(_, .output(identity)):
            let matches = rows.filter { OutputId(override: $0).selectionIdentity == identity }
            return matches.count == 1 ? matches[0] : nil
        }
    }

    func store<Row: MonitorSettingsType>(_ value: Row?, in rows: inout [Row]) where Row.ID == UUID {
        if let monitor {
            if let value { MonitorSettingsStore.update(value, for: monitor, in: &rows) }
            else { MonitorSettingsStore.remove(for: monitor, from: &rows) }
        } else if let existing = settings(in: rows), let index = rows.firstIndex(of: existing) {
            if let value { rows[index] = value }
            else { rows.remove(at: index) }
        }
    }
}

extension OutputId {
    init(override: some MonitorSettingsType) {
        self.init(
            displayUUID: override.monitorDisplayUUID,
            displayId: override.monitorDisplayId,
            name: override.monitorName
        )
    }

    fileprivate var selectionIdentity: Self {
        guard displayUUID == nil else { return self }
        return Self(displayId: displayId, name: name.folding(options: .caseInsensitive, locale: nil))
    }
}

protocol MonitorSettingsType: Codable, Identifiable, Equatable {
    var monitorName: String { get set }
    var monitorDisplayUUID: String? { get set }
    var monitorDisplayId: CGDirectDisplayID? { get set }
}

enum MonitorSettingsStore {
    static func get<T: MonitorSettingsType>(for monitor: Monitor, in settings: [T]) -> T? {
        if let monitorUUID = monitor.displayUUID {
            return uniqueMatch(in: settings) {
                $0.monitorDisplayUUID == monitorUUID
            }
        }

        return uniqueMatch(in: settings) {
            $0.monitorDisplayUUID == nil &&
                $0.monitorDisplayId == monitor.displayId &&
                Monitor.namesMatch($0.monitorName, monitor.name)
        }
    }

    static func update<T: MonitorSettingsType>(
        _ item: T,
        for monitor: Monitor,
        in settings: inout [T]
    ) {
        var stampedItem = item
        stampedItem.monitorName = monitor.name
        stampedItem.monitorDisplayUUID = monitor.displayUUID
        stampedItem.monitorDisplayId = monitor.displayId

        if let uuid = monitor.displayUUID {
            if replaceMatches(with: stampedItem, in: &settings, where: {
                $0.monitorDisplayUUID == uuid ||
                    ($0.monitorDisplayUUID == nil &&
                        $0.monitorDisplayId == monitor.displayId &&
                        Monitor.namesMatch($0.monitorName, monitor.name))
            }) {
                return
            }
        } else if replaceMatches(with: stampedItem, in: &settings, where: {
            $0.monitorDisplayUUID == nil &&
                $0.monitorDisplayId == monitor.displayId &&
                Monitor.namesMatch($0.monitorName, monitor.name)
        }) {
            return
        }

        settings.append(stampedItem)
    }

    static func remove<T: MonitorSettingsType>(for monitor: Monitor, from settings: inout [T]) {
        if let monitorUUID = monitor.displayUUID {
            settings.removeAll {
                $0.monitorDisplayUUID == monitorUUID ||
                    ($0.monitorDisplayUUID == nil &&
                        $0.monitorDisplayId == monitor.displayId &&
                        Monitor.namesMatch($0.monitorName, monitor.name))
            }
            return
        }

        settings.removeAll {
            $0.monitorDisplayUUID == nil &&
                $0.monitorDisplayId == monitor.displayId &&
                Monitor.namesMatch($0.monitorName, monitor.name)
        }
    }

    private static func uniqueMatch<T>(
        in settings: [T],
        where predicate: (T) -> Bool
    ) -> T? {
        var match: T?
        for setting in settings where predicate(setting) {
            guard match == nil else { return nil }
            match = setting
        }
        return match
    }

    private static func replaceMatches<T>(
        with item: T,
        in settings: inout [T],
        where predicate: (T) -> Bool
    ) -> Bool {
        let matches = settings.indices.filter {
            predicate(settings[$0])
        }
        guard let first = matches.first else { return false }
        settings[first] = item
        for index in matches.dropFirst().reversed() {
            settings.remove(at: index)
        }
        return true
    }
}
