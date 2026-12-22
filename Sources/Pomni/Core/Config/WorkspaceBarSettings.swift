// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Foundation
import Observation
import PomniIPC

@MainActor @Observable
final class WorkspaceBarSettings {
    private nonisolated static let defaults = SettingsExport.WorkspaceBar.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var enabled = WorkspaceBarSettings.defaults.enabled {
        didSet { onChange?() }
    }

    var showLabels = WorkspaceBarSettings.defaults.showLabels {
        didSet { onChange?() }
    }

    var showFloatingWindows = WorkspaceBarSettings.defaults.showFloatingWindows {
        didSet { onChange?() }
    }

    var windowLevel = WorkspaceBarSettings.defaults.windowLevel {
        didSet { onChange?() }
    }

    var position = WorkspaceBarSettings.defaults.position {
        didSet { onChange?() }
    }

    var notchMode = WorkspaceBarSettings.defaults.notchMode {
        didSet { onChange?() }
    }

    var notchActiveZoneWidth = WorkspaceBarSettings.defaults.notchActiveZoneWidth {
        didSet { onChange?() }
    }

    var fillLeftOfNotchWidth = WorkspaceBarSettings.defaults.fillLeftOfNotchWidth {
        didSet { onChange?() }
    }

    var fullWidth = WorkspaceBarSettings.defaults.fullWidth {
        didSet { onChange?() }
    }

    var fullWidthNotchMode = WorkspaceBarSettings.defaults.fullWidthNotchMode {
        didSet { onChange?() }
    }

    var fullWidthIgnoresDock = WorkspaceBarSettings.defaults.fullWidthIgnoresDock {
        didSet { onChange?() }
    }

    var pomniShell: PomniShell? {
        didSet { onChange?() }
    }

    var activeLayout: WorkspaceBarLayout? {
        pomniShell?.activeLayout ?? layout
    }

    var layout: WorkspaceBarLayout? {
        didSet { onChange?() }
    }

    var systemStatsButton = WorkspaceBarSettings.defaults.systemStatsButton {
        didSet { onChange?() }
    }

    var deduplicateAppIcons = WorkspaceBarSettings.defaults.deduplicateAppIcons {
        didSet { onChange?() }
    }

    var hideEmptyWorkspaces = WorkspaceBarSettings.defaults.hideEmptyWorkspaces {
        didSet { onChange?() }
    }

    private(set) var excludedBundleIDs = SettingsExport.WorkspaceBar.normalizedExcludedBundleIDs(
        WorkspaceBarSettings.defaults.excludedBundleIDs
    ) {
        didSet { onChange?() }
    }

    var reserveLayoutSpace = WorkspaceBarSettings.defaults.reserveLayoutSpace {
        didSet { onChange?() }
    }

    var autoHide = WorkspaceBarSettings.defaults.autoHide {
        didSet { onChange?() }
    }

    var edgeReveal = WorkspaceBarSettings.defaults.edgeReveal {
        didSet { onChange?() }
    }

    var autoHideRevealDelayMilliseconds = WorkspaceBarSettings.defaults.autoHideRevealDelayMilliseconds {
        didSet { onChange?() }
    }

    var autoHideHideDelayMilliseconds = WorkspaceBarSettings.defaults.autoHideHideDelayMilliseconds {
        didSet { onChange?() }
    }

    var revealModifier = WorkspaceBarSettings.defaults.revealModifier {
        didSet { onChange?() }
    }

    var revealHoldMilliseconds = WorkspaceBarSettings.defaults.revealHoldMilliseconds {
        didSet { onChange?() }
    }

    var hideInNativeFullscreen = WorkspaceBarSettings.defaults.hideInNativeFullscreen {
        didSet { onChange?() }
    }

    var height = WorkspaceBarSettings.defaults.height {
        didSet { onChange?() }
    }

    var backgroundOpacity = WorkspaceBarSettings.defaults.backgroundOpacity {
        didSet { onChange?() }
    }

    var inactiveIconOpacity = WorkspaceBarSettings.defaults.inactiveIconOpacity {
        didSet {
            let normalized = Self.normalizedInactiveIconOpacity(inactiveIconOpacity)
            guard normalized == inactiveIconOpacity else {
                inactiveIconOpacity = normalized
                return
            }
            onChange?()
        }
    }

    var transparentBackground = WorkspaceBarSettings.defaults.transparentBackground {
        didSet { onChange?() }
    }

    var solidBlackBackground = WorkspaceBarSettings.defaults.solidBlackBackground {
        didSet { onChange?() }
    }

    var showItemBackgrounds = WorkspaceBarSettings.defaults.showItemBackgrounds {
        didSet { onChange?() }
    }

    var showAccentHighlights = WorkspaceBarSettings.defaults.showAccentHighlights {
        didSet { onChange?() }
    }

    var xOffset = WorkspaceBarSettings.defaults.xOffset {
        didSet { onChange?() }
    }

    var yOffset = WorkspaceBarSettings.defaults.yOffset {
        didSet { onChange?() }
    }

    var accentColor = WorkspaceBarSettings.defaults.accentColor {
        didSet { onChange?() }
    }

    var textColor = WorkspaceBarSettings.defaults.textColor {
        didSet { onChange?() }
    }

    var monitorOverrides: [MonitorBarSettings] = [] {
        didSet {
            var normalized = monitorOverrides
            var changed = false
            for index in normalized.indices {
                let opacity = Self.normalizedInactiveIconOpacity(normalized[index].inactiveIconOpacity)
                if normalized[index].inactiveIconOpacity != opacity {
                    normalized[index].inactiveIconOpacity = opacity
                    changed = true
                }
            }
            if changed {
                monitorOverrides = normalized
                return
            }
            onChange?()
        }
    }
}

extension WorkspaceBarSettings {
    func applyIdentity(_ bar: SettingsExport.WorkspaceBar) {
        enabled = bar.enabled
        showLabels = bar.showLabels
        showFloatingWindows = bar.showFloatingWindows
        windowLevel = bar.windowLevel
        position = bar.position
        notchMode = bar.notchMode
        notchActiveZoneWidth = min(max(bar.notchActiveZoneWidth, 100), 400)
        fillLeftOfNotchWidth = bar.fillLeftOfNotchWidth
        fullWidth = bar.fullWidth
        fullWidthNotchMode = bar.fullWidthNotchMode
        fullWidthIgnoresDock = bar.fullWidthIgnoresDock
        layout = bar.layout
        systemStatsButton = bar.systemStatsButton
        deduplicateAppIcons = bar.deduplicateAppIcons
        hideEmptyWorkspaces = bar.hideEmptyWorkspaces
        excludedBundleIDs = SettingsExport.WorkspaceBar.normalizedExcludedBundleIDs(
            bar.excludedBundleIDs
        )
    }

    func applyAppearance(_ bar: SettingsExport.WorkspaceBar, monitorOverrides: [MonitorBarSettings]) {
        reserveLayoutSpace = bar.reserveLayoutSpace
        autoHide = bar.autoHide
        edgeReveal = bar.edgeReveal
        autoHideRevealDelayMilliseconds = WorkspaceBarSettings.validatedAutoHideDelayMilliseconds(
            bar.autoHideRevealDelayMilliseconds
        )
        autoHideHideDelayMilliseconds = WorkspaceBarSettings.validatedAutoHideDelayMilliseconds(
            bar.autoHideHideDelayMilliseconds
        )
        revealModifier = bar.revealModifier
        revealHoldMilliseconds = WorkspaceBarSettings.validatedRevealHoldMilliseconds(
            bar.revealHoldMilliseconds
        )
        hideInNativeFullscreen = bar.hideInNativeFullscreen
        height = bar.height
        backgroundOpacity = bar.backgroundOpacity
        inactiveIconOpacity = bar.inactiveIconOpacity
        transparentBackground = bar.transparentBackground
        solidBlackBackground = bar.solidBlackBackground
        showItemBackgrounds = bar.showItemBackgrounds
        showAccentHighlights = bar.showAccentHighlights
        xOffset = bar.xOffset
        yOffset = bar.yOffset
        accentColor = bar.accentColor
        textColor = bar.textColor
        self.monitorOverrides = monitorOverrides
    }

    func settings(for monitor: Monitor) -> MonitorBarSettings? {
        MonitorSettingsStore.get(for: monitor, in: monitorOverrides)
    }

    func update(_ settings: MonitorBarSettings, for monitor: Monitor) {
        MonitorSettingsStore.update(settings, for: monitor, in: &monitorOverrides)
    }

    func remove(for monitor: Monitor) {
        MonitorSettingsStore.remove(for: monitor, from: &monitorOverrides)
    }

    func resolved(for monitor: Monitor) -> ResolvedBarSettings {
        resolved(override: settings(for: monitor))
    }

    private func resolved(override: MonitorBarSettings?) -> ResolvedBarSettings {
        let position = override?.position ?? self.position
        let fullWidth = override?.fullWidth ?? self.fullWidth
        let fullWidthNotchMode = override?.fullWidthNotchMode ?? self.fullWidthNotchMode
        let notchMode = WorkspaceBarNotchMode.effective(
            override?.notchMode ?? self.notchMode,
            position: position,
            fullWidth: fullWidth,
            fullWidthNotchMode: fullWidthNotchMode
        )
        return ResolvedBarSettings(
            enabled: enabled && (override?.enabled ?? true),
            showLabels: override?.showLabels ?? showLabels,
            showFloatingWindows: override?.showFloatingWindows ?? showFloatingWindows,
            deduplicateAppIcons: override?.deduplicateAppIcons ?? deduplicateAppIcons,
            hideEmptyWorkspaces: override?.hideEmptyWorkspaces ?? hideEmptyWorkspaces,
            excludedBundleIDs: excludedBundleIDs,
            reserveLayoutSpace: override?.reserveLayoutSpace ?? reserveLayoutSpace,
            autoHide: override?.autoHide ?? autoHide,
            edgeReveal: edgeReveal,
            notchMode: notchMode,
            notchActiveZoneWidth: override?.notchActiveZoneWidth ?? notchActiveZoneWidth,
            fillLeftOfNotchWidth: override?.fillLeftOfNotchWidth ?? _fillLeftOfNotchWidth,
            fullWidth: fullWidth,
            fullWidthNotchMode: fullWidthNotchMode,
            fullWidthIgnoresDock: override?.fullWidthIgnoresDock ?? fullWidthIgnoresDock,
            systemStatsButton: systemStatsButton,
            position: position,
            windowLevel: override?.windowLevel ?? windowLevel,
            height: override?.height ?? height,
            backgroundOpacity: override?.backgroundOpacity ?? backgroundOpacity,
            inactiveIconOpacity: override?.inactiveIconOpacity ?? inactiveIconOpacity,
            transparentBackground: override?.transparentBackground ?? transparentBackground,
            solidBlackBackground: override?.solidBlackBackground ?? solidBlackBackground,
            showItemBackgrounds: override?.showItemBackgrounds ?? showItemBackgrounds,
            showAccentHighlights: override?.showAccentHighlights ?? showAccentHighlights,
            xOffset: override?.xOffset ?? xOffset,
            yOffset: override?.yOffset ?? yOffset,
            accentColor: accentColor,
            textColor: textColor
        )
    }

    @discardableResult
    func addExcludedBundleID(_ rawBundleID: String) -> Bool {
        let bundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty,
              !excludedBundleIDs.contains(where: {
                  $0.caseInsensitiveCompare(bundleID) == .orderedSame
              })
        else {
            return false
        }
        excludedBundleIDs.insert(bundleID)
        return true
    }

    @discardableResult
    func removeExcludedBundleID(_ rawBundleID: String) -> Bool {
        let bundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { return false }
        guard let storedBundleID = excludedBundleIDs.first(where: {
            $0.caseInsensitiveCompare(bundleID) == .orderedSame
        }) else {
            return false
        }
        excludedBundleIDs.remove(storedBundleID)
        return true
    }

    static func validatedAutoHideDelayMilliseconds(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1000)
    }

    static func validatedRevealHoldMilliseconds(_ value: Double) -> Double {
        guard value.isFinite else { return defaults.revealHoldMilliseconds }
        return min(max(value, 0), 1000)
    }

    private static func normalizedInactiveIconOpacity(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }
}

extension WorkspaceBarSettings {
    func export() -> SettingsExport.WorkspaceBar {
        SettingsExport.WorkspaceBar(
            enabled: enabled,
            showLabels: showLabels,
            showFloatingWindows: showFloatingWindows,
            windowLevel: windowLevel,
            position: position,
            notchMode: notchMode,
            notchActiveZoneWidth: notchActiveZoneWidth,
            fillLeftOfNotchWidth: fillLeftOfNotchWidth,
            fullWidth: fullWidth,
            fullWidthNotchMode: fullWidthNotchMode,
            fullWidthIgnoresDock: fullWidthIgnoresDock,
            layout: layout,
            systemStatsButton: systemStatsButton,
            deduplicateAppIcons: deduplicateAppIcons,
            hideEmptyWorkspaces: hideEmptyWorkspaces,
            excludedBundleIDs: SettingsExport.WorkspaceBar.sortedExcludedBundleIDs(
                excludedBundleIDs
            ),
            reserveLayoutSpace: reserveLayoutSpace,
            autoHide: autoHide,
            edgeReveal: edgeReveal,
            autoHideRevealDelayMilliseconds: autoHideRevealDelayMilliseconds,
            autoHideHideDelayMilliseconds: autoHideHideDelayMilliseconds,
            revealModifier: revealModifier,
            revealHoldMilliseconds: revealHoldMilliseconds,
            hideInNativeFullscreen: hideInNativeFullscreen,
            height: height,
            backgroundOpacity: backgroundOpacity,
            inactiveIconOpacity: inactiveIconOpacity,
            transparentBackground: transparentBackground,
            solidBlackBackground: solidBlackBackground,
            showItemBackgrounds: showItemBackgrounds,
            showAccentHighlights: showAccentHighlights,
            xOffset: xOffset,
            yOffset: yOffset,
            accentColor: accentColor,
            textColor: textColor
        )
    }
}

struct WorkspaceBarLayout: Codable, Equatable {
    struct Item: RawRepresentable, Codable, Hashable {
        let rawValue: String

        static let pomni = Self(rawValue: "pomni")
        static let appleMenu = Self(rawValue: "apple-menu")
        static let appMenu = Self(rawValue: "app-menu")
        static let workspaces = Self(rawValue: "workspaces")
        static let stats = Self(rawValue: "stats")
        static let launcher = Self(rawValue: "launcher")
        static let native: Set<Self> = [.pomni, .appleMenu, .appMenu, .workspaces, .stats, .launcher]
    }

    let leading: [Item]
    let center: [Item]
    let trailing: [Item]
    let launcherBundleID: String?
    var palette: [String: String]?
    let theme: String?
    let widgets: [String: PomniWidget]?
    let island: PomniIsland?
    let spacing: Double?

    func widget(_ name: String) -> PomniWidget? {
        widgets?[name] ?? PomniWidget.builtins[name]
    }

    var items: [Item] {
        leading + center + trailing
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        leading = try container.decodeIfPresent([Item].self, forKey: .leading) ?? []
        center = try container.decodeIfPresent([Item].self, forKey: .center) ?? []
        trailing = try container.decodeIfPresent([Item].self, forKey: .trailing) ?? []
        launcherBundleID = try container.decodeIfPresent(String.self, forKey: .launcherBundleID)
        palette = try container.decodeIfPresent([String: String].self, forKey: .palette)
        theme = try container.decodeIfPresent(String.self, forKey: .theme)
        widgets = try container.decodeIfPresent([String: PomniWidget].self, forKey: .widgets)
        island = try container.decodeIfPresent(PomniIsland.self, forKey: .island)
        spacing = try container.decodeIfPresent(Double.self, forKey: .spacing)
        try PomniShell.validate(palette ?? [:], path: decoder.codingPath + [CodingKeys.palette])
        try validate(path: decoder.codingPath)
    }

    private func validate(path: [any CodingKey]) throws {
        func reject(_ message: String, under key: String? = nil) -> DecodingError {
            .dataCorrupted(.init(
                codingPath: key.map { path + [DynamicCodingKey($0)] } ?? path,
                debugDescription: message
            ))
        }
        func validateGroup(_ names: [String], in parent: String) throws {
            guard !names.isEmpty, Set(names).count == names.count else {
                throw reject("Choose at least one widget and use each only once in \(parent).")
            }
            for name in names {
                guard let child = widget(name), child.type != .drawer else {
                    throw reject("Expected a non-drawer widget for '\(name)' in \(parent).")
                }
            }
        }
        if let spacing, !(0 ... 48).contains(spacing) { throw reject("Spacing must be 0 to 48.", under: "spacing") }
        guard !items.isEmpty, Set(items).count == items.count else {
            throw reject("Choose at least one bar item and list each item only once.")
        }
        for item in items where !Item.native.contains(item) && widget(item.rawValue) == nil {
            throw reject("Unknown widget '\(item.rawValue)'.")
        }
        for (name, widget) in widgets ?? [:] {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !Item.native.contains(Item(rawValue: name))
            else {
                throw reject("Invalid or reserved widget name '\(name)'.", under: "widgets")
            }
            if widget.type == .drawer { try validateGroup(widget.items ?? [], in: name) }
        }
        if let island {
            try validateGroup(island.items, in: "island.items")
            if let expanded = island.expanded { try validateGroup(expanded, in: "island.expanded") }
        }
    }
}

struct PomniShell: Codable, Equatable {
    private(set) var profile: String
    let profiles: [String: WorkspaceBarLayout]
    let palettes: [String: [String: String]]?

    var activeLayout: WorkspaceBarLayout? {
        guard var layout = profiles[profile] else { return nil }
        if let theme = layout.theme, let colors = palettes?[theme] {
            layout.palette = colors.merging(layout.palette ?? [:]) { _, local in local }
        }
        return layout
    }

    mutating func select(_ name: String) {
        if profiles[name] != nil { profile = name }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        profile = try values.decodeIfPresent(String.self, forKey: .profile) ?? "default"
        profiles = try values.decode([String: WorkspaceBarLayout].self, forKey: .profiles)
        palettes = try values.decodeIfPresent([String: [String: String]].self, forKey: .palettes)
        guard profiles[profile] != nil else {
            throw DecodingError.dataCorruptedError(
                forKey: .profile, in: values, debugDescription: "No profile named '\(profile)' in pomniShell.profiles."
            )
        }
        for (name, colors) in palettes ?? [:] {
            try Self.validate(colors, path: values.codingPath + [CodingKeys.palettes, DynamicCodingKey(name)])
        }
        for (name, layout) in profiles {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .profiles, in: values, debugDescription: "Profile names cannot be empty."
                )
            }
            if let theme = layout.theme, palettes?[theme] == nil {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: values.codingPath + [
                        CodingKeys.profiles,
                        DynamicCodingKey(name),
                        DynamicCodingKey("theme")
                    ],
                    debugDescription: "No palette named '\(theme)' in pomniShell.palettes."
                ))
            }
        }
    }

    static func validate(_ colors: [String: String], path: [any CodingKey]) throws {
        for (role, hex) in colors {
            guard ThemeRole(rawValue: role) != nil, NSColor(hex: hex) != nil else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: path + [DynamicCodingKey(role)],
                    debugDescription: "Expected a colour role and a quoted #RRGGBB or #RRGGBBAA value."
                ))
            }
        }
    }
}

struct PomniWidget: Codable, Equatable {
    enum Kind: String, Codable {
        case monitor, clock, battery, focus, label, button, drawer, separator
    }

    enum Metric: String, Codable, CaseIterable {
        case cpu, memory, network
    }

    enum Look: String, Codable {
        case trace, text
    }

    enum Action: String, Codable {
        case launcher, settings, overview, palette
    }

    let type: Kind
    var text: String?
    var symbol: String?
    var color: String?
    var width: Int?
    var format: String?
    var timeZone: String?
    var metrics: [Metric]?
    var look: Look?
    var action: Action?
    var app: String?
    var items: [String]?

    static let builtins: [String: Self] = [
        "monitor": Self(type: .monitor), "clock": Self(type: .clock), "battery": Self(type: .battery),
        "focus": Self(type: .focus), "separator": Self(type: .separator)
    ]

    private enum CodingKeys: String, CodingKey {
        case type, text, symbol, color, width, format, timeZone, metrics, look, action, app, items
    }

    private var allowedKeys: Set<CodingKeys> {
        var result: Set<CodingKeys> = [.type, .color]
        switch type {
        case .monitor: result.formUnion([.metrics, .look])
        case .clock: result.formUnion([.format, .timeZone, .width])
        case .focus,
             .label: result.formUnion([.text, .width, .symbol])
        case .button: result.formUnion([.text, .symbol, .action, .app])
        case .drawer: result.formUnion([.text, .symbol, .items])
        case .battery,
             .separator: break
        }
        return result
    }

    func validate(path: [any CodingKey]) throws {
        func reject(_ message: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: path, debugDescription: message))
        }
        if let width, !(24 ... 600).contains(width) { throw reject("Width must be between 24 and 600 points.") }
        if let timeZone, TimeZone(identifier: timeZone) == nil { throw reject("Unknown time zone '\(timeZone)'.") }
        if let metrics, metrics.isEmpty || Set(metrics).count != metrics.count {
            throw reject("Choose each monitor metric at most once and include at least one.")
        }
        if let color, ThemeRole(rawValue: color) == nil, NSColor(hex: color) == nil {
            throw reject("Expected a palette role or a quoted hex colour.")
        }
        if type == .label, text == nil { throw reject("A label needs text.") }
        if type == .button {
            guard (app != nil) != (action != nil) else { throw reject("Choose either an action or an app bundle ID.") }
            if let app, app.contains("/") || !app.contains(".") || app.contains(where: \.isWhitespace) {
                throw reject("Expected an application bundle ID.")
            }
        }
        if type == .button || type == .drawer, symbol == nil && text == nil {
            throw reject("Supply a symbol or text.")
        }
        for value in [text, symbol, format].compactMap({ $0 }) where value.isEmpty || value.count > 256 {
            throw reject("Widget strings must contain 1 to 256 characters.")
        }
    }

    init(type: Kind) {
        self.type = type
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(type: try values.decode(Kind.self, forKey: .type))
        for key in values.allKeys where !allowedKeys.contains(key) {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: values, debugDescription: "'\(key.stringValue)' is not a \(type.rawValue) option."
            )
        }
        text = try values.decodeIfPresent(String.self, forKey: .text)
        symbol = try values.decodeIfPresent(String.self, forKey: .symbol)
        color = try values.decodeIfPresent(String.self, forKey: .color)
        width = try values.decodeIfPresent(Int.self, forKey: .width)
        format = try values.decodeIfPresent(String.self, forKey: .format)
        timeZone = try values.decodeIfPresent(String.self, forKey: .timeZone)
        metrics = try values.decodeIfPresent([Metric].self, forKey: .metrics)
        look = try values.decodeIfPresent(Look.self, forKey: .look)
        action = try values.decodeIfPresent(Action.self, forKey: .action)
        app = try values.decodeIfPresent(String.self, forKey: .app)
        items = try values.decodeIfPresent([String].self, forKey: .items)
        try validate(path: decoder.codingPath)
    }
}

struct PomniIsland: Codable, Equatable {
    let items: [String]
    var expanded: [String]?
}

@MainActor @Observable
final class StatusBarSettings {
    private nonisolated static let defaults = SettingsExport.StatusBar.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var showWorkspaceName = StatusBarSettings.defaults.showWorkspaceName {
        didSet { onChange?() }
    }

    var showAppNames = StatusBarSettings.defaults.showAppNames {
        didSet { onChange?() }
    }

    var useWorkspaceId = StatusBarSettings.defaults.useWorkspaceId {
        didSet { onChange?() }
    }

    var showIcon = StatusBarSettings.defaults.showIcon ?? true {
        didSet { onChange?() }
    }

    var showLayout = StatusBarSettings.defaults.showLayout ?? false {
        didSet { onChange?() }
    }

    var enabled = StatusBarSettings.defaults.enabled ?? true {
        didSet { onChange?() }
    }

    var showsWorkspace: Bool {
        showWorkspaceName
    }

    func export() -> SettingsExport.StatusBar {
        SettingsExport.StatusBar(
            showWorkspaceName: showWorkspaceName,
            showAppNames: showAppNames,
            useWorkspaceId: useWorkspaceId,
            showIcon: showIcon,
            showLayout: showLayout,
            enabled: enabled
        )
    }

    func apply(_ values: SettingsExport.StatusBar) {
        showWorkspaceName = values.showWorkspaceName
        showAppNames = values.showAppNames
        useWorkspaceId = values.useWorkspaceId
        showIcon = values.showIcon ?? true
        showLayout = values.showLayout ?? false
        enabled = values.enabled ?? true
    }
}

@MainActor @Observable
final class HiddenBarSettings {
    private nonisolated static let defaults = SettingsExport.HiddenBar.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var enabled = HiddenBarSettings.defaults.enabled {
        didSet { onChange?() }
    }

    var hiddenBundleIDs = HiddenBarSettings.defaults.hiddenBundleIDs {
        didSet { onChange?() }
    }

    var nativeMenuBundleIDs = HiddenBarSettings.defaults.nativeMenuBundleIDs {
        didSet { onChange?() }
    }

    var rehideIntervalSeconds = HiddenBarSettings.defaults.rehideIntervalSeconds {
        didSet { onChange?() }
    }

    func export() -> SettingsExport.HiddenBar {
        SettingsExport.HiddenBar(
            enabled: enabled,
            hiddenBundleIDs: hiddenBundleIDs,
            nativeMenuBundleIDs: nativeMenuBundleIDs,
            rehideIntervalSeconds: rehideIntervalSeconds
        )
    }

    func apply(_ values: SettingsExport.HiddenBar) {
        enabled = values.enabled
        hiddenBundleIDs = HiddenBarSettingsPolicy.normalizedBundleIDs(values.hiddenBundleIDs)
        nativeMenuBundleIDs = HiddenBarSettingsPolicy.normalizedBundleIDs(values.nativeMenuBundleIDs)
        rehideIntervalSeconds = HiddenBarSettingsPolicy.validatedRehideIntervalSeconds(values.rehideIntervalSeconds)
    }
}

extension SettingsStore {
    var effectiveHiddenBarEnabled: Bool {
        hiddenBar.enabled && workspaceBar.enabled
    }
}

enum HiddenBarSettingsPolicy {
    static let protectedSystemHostBundleIDs: Set<String> = [
        "com.apple.MenuBarAgent",
        "com.apple.controlcenter",
        "com.apple.systemuiserver"
    ]

    static func normalizedBundleIDs(
        _ bundleIDs: [String],
        additionalProtectedBundleIDs: Set<String> = []
    ) -> [String] {
        var seen: Set<String> = []
        var normalized: [String] = []
        normalized.reserveCapacity(bundleIDs.count)
        for rawBundleID in bundleIDs {
            let bundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundleID.isEmpty,
                  !protectedSystemHostBundleIDs.contains(bundleID),
                  !additionalProtectedBundleIDs.contains(bundleID),
                  seen.insert(bundleID).inserted
            else { continue }
            normalized.append(bundleID)
        }
        return normalized
    }

    static func validatedRehideIntervalSeconds(_ value: Double) -> Double {
        guard value.isFinite else { return SettingsExport.HiddenBar.defaults().rehideIntervalSeconds }
        return min(max(value, 2), 30)
    }
}
