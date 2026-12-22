// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CryptoKit
import Foundation
import Yams

struct SettingsFileError: LocalizedError {
    var line: Int?
    let message: String
    var errorDescription: String? {
        line.map { "\(SettingsFilePersistence.fileName):\($0): \(message)" } ?? message
    }
}

struct SettingsDocument {
    static let header = "# Pomni settings. Keys left out use their defaults.\n"

    let value: SettingsValue
    let export: SettingsExport
    private let inherited: SettingsValue?

    init(_ data: Data, inherited: SettingsValue? = nil) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw SettingsFileError(message: "\(SettingsFilePersistence.fileName) is not UTF-8 text.")
        }
        var lines: [[String]: Int] = [:]
        let root: Node?
        do { root = try Yams.compose(yaml: text) } catch {
            throw SettingsFileError(message: "\(SettingsFilePersistence.fileName): \(error)")
        }
        let value = try root.map { try SettingsValue(yaml: $0, lines: &lines) } ?? .record([:])
        try self.init(value, lines: lines, inherited: inherited)
    }

    init(_ value: SettingsValue, lines: [[String]: Int] = [:], inherited: SettingsValue? = nil) throws {
        self.value = value
        self.inherited = inherited
        export = try Self.decode(Self.overlay(value, on: inherited), lines: lines)
    }

    // A local sequence replaces the whole sequence. Only mapping keys are merged.
    private static func overlay(_ value: SettingsValue, on base: SettingsValue?) -> SettingsValue {
        guard case let .record(local) = value, case let .record(defaults)? = base else { return value }
        return .record(defaults.merging(local) { overlay($1, on: $0) })
    }

    struct KeySources {
        var local: [String] = []
        var inherited: [String] = []
    }

    static func isRetiredKey(path: [String]) -> Bool {
        let normalized = path.filter { Int($0) == nil }
        return retiredKeyPaths.contains(normalized)
    }

    private static let retiredKeyPaths: Set<[String]> = [
        ["appTheming"],
        ["dwindle"],
        ["monitorDwindleOverrides"],
        ["general", "defaultLayoutType"],
        ["niri", "firstPairRatio"],
        ["gestures", "dwindleGroupDragAcrossDisplays"],
        ["workspaces", "layoutType"],
        ["borders"],
        ["monitorBorderOverrides"],
        ["inactiveWindowDimming"],
        ["general", "focusBorderFadeIn"],
        ["general", "focusBorderFadeInDuration"],
        ["overview", "matchFocusBorder"],
        ["appRules", "borderPlacement"],
        ["appRules", "exemptFromInactiveDimming"],
        ["quakeTerminal"],
        ["general", "updateChecksEnabled"],
        ["focus", "followsMouse"],
        ["focus", "followsMouseOnlyFullyVisible"],
        ["launcher"],
        ["clipboard"],
        ["windowSwitcher"],
        ["scratchpads"],
        ["scratchpad"],
        ["appRules", "scratchpad"],
        ["general", "pausePalettePasteDuringSecureInput"],
        ["commandPalette"],
        ["commandPalette", "unifiedSearch"],
        ["commandPalette", "searchedModes"],
        ["keyboardModes"],
        ["keyboardMode"],
        ["statusMenu"],
        ["statusBar", "pillStyle"],
        ["statusBar", "showAllMonitors"],
        ["statusBar", "showStateBadges"],
        ["workspaceBar", "hoverPreviewsEnabled"],
        ["workspaceBar", "notificationBadges"],
        ["workspaceBar", "notificationBadgeRefreshIntervalSeconds"],
        ["workspaceBar", "iconOverrides"],
        ["niri", "showSharedEdgePreviews"],
        ["niri", "edgePeekPercent"],
        ["monitorNiriOverrides", "edgePeekPercent"],
        ["focus", "parkingEdgeMasksEnabled"],
        ["focus", "edgeNavigationEnabled"],
        ["focus", "edgeNavigationInterval"],
        ["general", "systemHyperTrigger"],
        ["monitorOrientationOverrides"]
    ]

    // Inspect only the keys from accepted files. Lists and explicit nulls replace their inherited value.
    var keySources: KeySources {
        var sources = KeySources()
        func collect(_ merged: SettingsValue, local: SettingsValue?, path: [String]) {
            if case let .record(fields) = merged {
                for key in fields.keys.sorted() where !Self.isRetiredKey(path: path + [key]) {
                    guard let field = fields[key] else { continue }
                    collect(field, local: local?[key], path: path + [key])
                }
            } else if local != nil {
                sources.local.append(path.joined(separator: "."))
            } else {
                sources.inherited.append(path.joined(separator: "."))
            }
        }
        collect(Self.overlay(value, on: inherited), local: value, path: [])
        return sources
    }

    var data: Data {
        get throws {
            let body = try Yams.serialize(node: value.yaml, indent: 2, width: -1, allowUnicode: true)
            return Data((Self.header + body).utf8)
        }
    }

    func updating(from old: SettingsExport, to new: SettingsExport) throws -> SettingsDocument {
        let local = try Self.patch(value, from: .fields(of: old), to: .fields(of: new), inherited: inherited)
        return try SettingsDocument(local, inherited: inherited)
    }

    private static func patch(
        _ file: SettingsValue?, from old: SettingsValue?, to new: SettingsValue, inherited: SettingsValue?
    ) -> SettingsValue {
        guard case let .record(newFields) = new, case let .record(oldFields)? = old else { return new }
        var fields: [String: SettingsValue] = if case let .record(existing)? = file { existing } else { [:] }
        for (key, value) in newFields where oldFields[key] != value {
            fields[key] = patch(fields[key], from: oldFields[key], to: value, inherited: inherited?[key])
        }
        for key in oldFields.keys where newFields[key] == nil {
            fields[key] = inherited?[key] == nil ? nil : .null
        }
        return .record(fields)
    }

    static func decode(_ tree: SettingsValue, lines: [[String]: Int] = [:]) throws -> SettingsExport {
        do {
            return try decodeExport(tree)
        } catch {
            var path = SettingsFileError.codingPath(of: error).map(\.stringValue)
            while !path.isEmpty, lines[path] == nil { path.removeLast() }
            throw SettingsFileError(line: lines[path], message: SettingsFileError.diagnosticDescription(for: error))
        }
    }

    private static let defaultFields = Result { try SettingsValue.fields(of: .defaults()) }

    static func decodeExport(
        _ tree: SettingsValue, reportUnknown: (([any CodingKey]) -> Void)? = nil
    ) throws -> SettingsExport {
        let active = HyperKeyModifiers(carbonMask: KeySymbolMapper.hyperModifiers) ?? .default
        defer { KeySymbolMapper.setHyperKeyModifiers(active) }
        let defaults = try defaultFields.get()
        return try SettingsFileModel(from: SettingsDecoder(
            value: tree, defaults: defaults, reportUnknown: reportUnknown
        )).toSettingsExport()
    }
}

extension SettingsFileError {
    static func codingPath(of error: Error) -> [any CodingKey] {
        switch error {
        case let DecodingError.keyNotFound(key, context): context.codingPath + [key]
        case let DecodingError.typeMismatch(_, context),
             let DecodingError.valueNotFound(_, context),
             let DecodingError.dataCorrupted(context): context.codingPath
        default: []
        }
    }

    static func diagnosticDescription(
        for error: Error, root: String = SettingsFilePersistence.fileName,
        displayPath: (([any CodingKey]) -> String)? = nil
    ) -> String {
        let message: String
        switch error {
        case let DecodingError.keyNotFound(_, context),
             let DecodingError.typeMismatch(_, context),
             let DecodingError.valueNotFound(_, context),
             let DecodingError.dataCorrupted(context):
            message = context.debugDescription
        default:
            return error.localizedDescription
        }
        let path = codingPath(of: error)
        let location = path.isEmpty ? root : (displayPath?(path) ?? diagnosticPath(path, root: root))
        return "\(location): \(message)"
    }

    private static func diagnosticPath(_ codingPath: [CodingKey], root: String) -> String {
        var result = ""
        for key in codingPath {
            if let index = key.intValue {
                result += "[\(index)]"
            } else {
                result += result.isEmpty ? key.stringValue : ".\(key.stringValue)"
            }
        }
        return result.isEmpty ? root : result
    }
}

struct SettingsDecoder: Decoder, SingleValueDecodingContainer {
    let value: SettingsValue
    var defaults: SettingsValue?
    var validatesSettings = true
    var codingPath: [any CodingKey] = []
    var reportUnknown: (([any CodingKey]) -> Void)?
    var userInfo: [CodingUserInfoKey: Any] {
        [:]
    }

    private func mismatch(_ type: Any.Type, expected: String) -> DecodingError {
        .typeMismatch(type, .init(codingPath: codingPath, debugDescription: "Expected \(expected)."))
    }

    func container<Key: CodingKey>(keyedBy _: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard case let .record(fields) = value else { throw mismatch(
            [String: SettingsValue].self,
            expected: "a mapping"
        ) }
        let prefix = codingPath.map(\.stringValue)
        if let reportUnknown {
            for key in fields.keys.sorted()
                where Key(stringValue: key) == nil && !SettingsDocument.isRetiredKey(path: prefix + [key])
            {
                reportUnknown(codingPath + [DynamicCodingKey(key)])
            }
        } else if validatesSettings,
                  let unknown = fields.keys.first(where: {
                      Key(stringValue: $0) == nil && !SettingsDocument.isRetiredKey(path: prefix + [$0])
                  })
        {
            throw DecodingError.dataCorrupted(.init(
                codingPath: codingPath + [DynamicCodingKey(unknown)],
                debugDescription: "Unknown setting."
            ))
        }
        // A local null masks an inherited value and restores the built-in default.
        return KeyedDecodingContainer(Fields<Key>(decoder: self, fields: fields.filter { $0.value != .null }))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        switch value {
        case let .list(elements):
            return Elements(decoder: self, elements: validatesSettings ? SettingsListIdentity.sourceRows(
                path: codingPath.map(\.stringValue), rows: elements
            ) : elements)
        case .record(let fields) where fields.isEmpty: return Elements(decoder: self, elements: [])
        default: throw mismatch([SettingsValue].self, expected: "a list")
        }
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        self
    }

    func decodeNil() -> Bool {
        false
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        do {
            return try T(from: self)
        } catch let DecodingError.dataCorrupted(context) where T.self is any RawRepresentable.Type {
            var message = "Unsupported choice \(value.text)."
            if let choices = T.self as? any(RawRepresentable & CaseIterable).Type {
                message += " Expected one of \(Self.choiceNames(choices))."
            }
            throw DecodingError.dataCorrupted(.init(codingPath: context.codingPath, debugDescription: message))
        }
    }

    private static func choiceNames<Choice: RawRepresentable & CaseIterable>(_: Choice.Type) -> String {
        Choice.allCases.map { choice in
            if let text = choice.rawValue as? String { return SettingsValue.string(text).text }
            return String(describing: choice.rawValue)
        }.joined(separator: ", ")
    }

    func decode(_ type: Bool.Type) throws -> Bool {
        guard case let .boolean(decoded) = value else { throw mismatch(type, expected: "a boolean") }
        return decoded
    }

    func decode(_ type: String.Type) throws -> String {
        guard case let .string(decoded) = value else { throw mismatch(type, expected: "a string") }
        return decoded
    }

    func decode(_ type: Double.Type) throws -> Double {
        switch value {
        case let .integer(decoded): return Double(decoded)
        case let .number(decoded): return decoded
        default: throw mismatch(type, expected: "a number")
        }
    }

    func decode(_: Float.Type) throws -> Float {
        try Float(decode(Double.self))
    }

    private func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        guard case let .integer(decoded) = value, let result = T(exactly: decoded) else { throw mismatch(
            type,
            expected: "an integer"
        ) }
        return result
    }

    func decode(_ type: Int.Type) throws -> Int {
        try integer(type)
    }

    func decode(_ type: Int8.Type) throws -> Int8 {
        try integer(type)
    }

    func decode(_ type: Int16.Type) throws -> Int16 {
        try integer(type)
    }

    func decode(_ type: Int32.Type) throws -> Int32 {
        try integer(type)
    }

    func decode(_ type: Int64.Type) throws -> Int64 {
        try integer(type)
    }

    func decode(_ type: UInt.Type) throws -> UInt {
        try integer(type)
    }

    func decode(_ type: UInt8.Type) throws -> UInt8 {
        try integer(type)
    }

    func decode(_ type: UInt16.Type) throws -> UInt16 {
        try integer(type)
    }

    func decode(_ type: UInt32.Type) throws -> UInt32 {
        try integer(type)
    }

    func decode(_ type: UInt64.Type) throws -> UInt64 {
        try integer(type)
    }

    private struct Fields<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let decoder: SettingsDecoder
        let fields: [String: SettingsValue]
        var codingPath: [any CodingKey] {
            decoder.codingPath
        }

        var allKeys: [Key] {
            fields.keys.compactMap(Key.init(stringValue:))
        }

        private func child(_ key: Key) throws -> SettingsDecoder {
            let fallback = decoder.defaults?[key.stringValue]
            guard let value = fields[key.stringValue] ?? fallback else {
                throw DecodingError.keyNotFound(
                    key,
                    .init(codingPath: codingPath, debugDescription: "Missing setting.")
                )
            }
            return SettingsDecoder(
                value: value,
                defaults: fallback,
                validatesSettings: decoder.validatesSettings,
                codingPath: codingPath + [key],
                reportUnknown: decoder.reportUnknown
            )
        }

        func contains(_ key: Key) -> Bool {
            fields[key.stringValue] != nil || decoder.defaults?[key.stringValue] != nil
        }

        func decodeNil(forKey _: Key) throws -> Bool {
            false
        }

        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
            try child(key).decode(type)
        }

        func nestedContainer<NestedKey: CodingKey>(
            keyedBy type: NestedKey.Type,
            forKey key: Key
        ) throws -> KeyedDecodingContainer<NestedKey> {
            try child(key).container(keyedBy: type)
        }

        func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
            try child(key)
                .unkeyedContainer()
        }

        func superDecoder() throws -> any Decoder {
            decoder
        }

        func superDecoder(forKey key: Key) throws -> any Decoder {
            try child(key)
        }
    }

    private struct Elements: UnkeyedDecodingContainer {
        let decoder: SettingsDecoder
        let elements: [SettingsValue]
        var currentIndex = 0
        var codingPath: [any CodingKey] {
            decoder.codingPath
        }

        var count: Int? {
            elements.count
        }

        var isAtEnd: Bool {
            currentIndex >= elements.count
        }

        private mutating func next() throws -> SettingsDecoder {
            guard !isAtEnd else { throw DecodingError.dataCorrupted(.init(
                codingPath: codingPath,
                debugDescription: "End of list."
            )) }
            defer { currentIndex += 1 }
            return SettingsDecoder(
                value: elements[currentIndex], validatesSettings: decoder.validatesSettings,
                codingPath: codingPath + [DynamicCodingKey(intValue: currentIndex)!],
                reportUnknown: decoder.reportUnknown
            )
        }

        mutating func decodeNil() throws -> Bool {
            false
        }

        mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
            try next().decode(type)
        }

        mutating func nestedContainer<Key: CodingKey>(
            keyedBy type: Key
                .Type
        ) throws -> KeyedDecodingContainer<Key> {
            try next().container(keyedBy: type)
        }

        mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
            try next().unkeyedContainer()
        }

        mutating func superDecoder() throws -> any Decoder {
            try next()
        }
    }
}

struct DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init(_ stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

struct SettingsFileModel: Codable, Equatable {
    var general: General
    var focus: SettingsExport.Focus
    var mouseWarp: SettingsExport.MouseWarp
    var routing: SettingsExport.Routing
    var monitors: Monitors?
    var gaps: SettingsExport.Gaps
    var niri: SettingsExport.Niri
    var overview: SettingsExport.Overview
    var workspaceBar: SettingsExport.WorkspaceBar
    var pomniShell: PomniShell?
    var gestures: SettingsExport.Gestures
    var statusBar: SettingsExport.StatusBar
    var hiddenBar: SettingsExport.HiddenBar
    // Accept this retired key without decoding it. SettingsDocument preserves the original mapping on save.
    private var appTheming: SettingsValue?
    var appearance: Appearance
    var hotkeys: [HotkeyBinding]
    var workspaces: [WorkspaceConfiguration]
    var appRules: [AppRule]
    var monitorBarOverrides: [MonitorBarSettings]
    var monitorNiriOverrides: [MonitorNiriSettings]
    var monitorGapOverrides: [MonitorGapSettings]

    struct General: Codable, Equatable {
        var hotkeysEnabled: Bool
        var hyperKeyModifiers: HyperKeyModifiers
        var preventSleepEnabled: Bool
        var tileSettingsWindow: Bool?
        var ipcEnabled: Bool
        var animationsEnabled: Bool
        var animationSpeed: Double?
        var slideWorkspaceSwitches: Bool?
        var workspaceSlideDirection: WorkspaceSlideDirection?
        var showSecureInputExplanation: Bool?
        var workspaceAutoBackAndForth: Bool?
        var workspaceSwitchWrapAround: Bool?
        var restoreReopenedAppWindows: Bool?
    }

    struct Monitors: Codable, Equatable {
        var ranking: [OutputId]
    }

    struct Appearance: Codable, Equatable {
        var tabRailAppIcons: Bool
        var tabRailMode: TabRailMode
    }
}

extension SettingsFileModel.General {
    fileprivate init(export: SettingsExport) {
        self.init(
            hotkeysEnabled: export.hotkeysEnabled,
            hyperKeyModifiers: export.hyperKeyModifiers,
            preventSleepEnabled: export.preventSleepEnabled,
            tileSettingsWindow: export.tileSettingsWindow,
            ipcEnabled: export.ipcEnabled,
            animationsEnabled: export.animationsEnabled,
            animationSpeed: AnimationSpeed.normalized(export.animationSpeed),
            slideWorkspaceSwitches: export.slideWorkspaceSwitches,
            workspaceSlideDirection: export.workspaceSlideDirection,
            showSecureInputExplanation: export.showSecureInputExplanation,
            workspaceAutoBackAndForth: export.workspaceAutoBackAndForth,
            workspaceSwitchWrapAround: export.workspaceSwitchWrapAround,
            restoreReopenedAppWindows: export.restoreReopenedAppWindows
        )
    }

    func applyWorkspaceBehavior(to export: inout SettingsExport) {
        export.tileSettingsWindow = tileSettingsWindow ?? false
        export.workspaceSlideDirection = workspaceSlideDirection ?? .swipe
        export.workspaceAutoBackAndForth = workspaceAutoBackAndForth ?? false
        export.workspaceSwitchWrapAround = workspaceSwitchWrapAround ?? true
        export.restoreReopenedAppWindows = restoreReopenedAppWindows ?? false
    }
}

extension SettingsFileModel.Appearance {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tabRailAppIcons = try container.decodeIfPresent(Bool.self, forKey: .tabRailAppIcons) ?? false
        tabRailMode = try container.decodeIfPresent(TabRailMode.self, forKey: .tabRailMode) ?? .reserved
    }

    func apply(to export: inout SettingsExport) {
        export.tabRailAppIcons = tabRailAppIcons
        export.tabRailMode = tabRailMode
    }
}

extension SettingsFileModel {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        general = try container.decode(General.self, forKey: .general)
        KeySymbolMapper.setHyperKeyModifiers(general.hyperKeyModifiers)
        focus = try container.decode(SettingsExport.Focus.self, forKey: .focus)
        mouseWarp = try container.decode(SettingsExport.MouseWarp.self, forKey: .mouseWarp)
        routing = try container.decode(SettingsExport.Routing.self, forKey: .routing)
        monitors = try container.decodeIfPresent(Monitors.self, forKey: .monitors)
        gaps = try container.decode(SettingsExport.Gaps.self, forKey: .gaps)
        niri = try Self.decodeNiri(from: container)
        overview = try container.decode(SettingsExport.Overview.self, forKey: .overview)
        workspaceBar = try container.decode(SettingsExport.WorkspaceBar.self, forKey: .workspaceBar)
        pomniShell = try container.decodeIfPresent(PomniShell.self, forKey: .pomniShell)
        gestures = try container.decode(SettingsExport.Gestures.self, forKey: .gestures)
        statusBar = try container.decode(SettingsExport.StatusBar.self, forKey: .statusBar)
        hiddenBar = try container.decode(SettingsExport.HiddenBar.self, forKey: .hiddenBar)
        appearance = try container.decode(Appearance.self, forKey: .appearance)
        hotkeys = try Self.decodeHotkeys(from: container)
        workspaces = try container.decode([WorkspaceConfiguration].self, forKey: .workspaces)
        appRules = try container.decode([AppRule].self, forKey: .appRules)
        monitorBarOverrides = try container
            .decodeIfPresent([MonitorBarSettings].self, forKey: .monitorBarOverrides) ?? []
        monitorNiriOverrides = try container
            .decodeIfPresent([MonitorNiriSettings].self, forKey: .monitorNiriOverrides) ?? []
        monitorGapOverrides = try container
            .decodeIfPresent([MonitorGapSettings].self, forKey: .monitorGapOverrides) ?? []
    }
}

extension SettingsFileModel {
    init(export: SettingsExport) {
        general = General(export: export)
        focus = export.focus
        mouseWarp = export.mouseWarp
        routing = export.routing
        monitors = export.monitorRanking.isEmpty ? nil : Monitors(ranking: export.monitorRanking)
        gaps = export.gaps
        niri = export.niri
        overview = export.overview
        workspaceBar = export.workspaceBar
        pomniShell = export.pomniShell
        gestures = export.gestures
        statusBar = export.statusBar
        hiddenBar = export.hiddenBar
        appearance = Appearance(
            tabRailAppIcons: export.tabRailAppIcons,
            tabRailMode: export.tabRailMode
        )
        hotkeys = export.hotkeyBindings
        workspaces = export.workspaceConfigurations
        appRules = export.appRules
        monitorBarOverrides = export.monitorBarSettings
        monitorNiriOverrides = export.monitorNiriSettings
        monitorGapOverrides = export.monitorGapSettings
    }

    func toSettingsExport() -> SettingsExport {
        var export = SettingsExport(
            hotkeysEnabled: general.hotkeysEnabled,
            focus: focus,
            mouseWarp: mouseWarp,
            routing: routing,
            monitorRanking: monitors?.ranking ?? [],
            gaps: gaps,
            niri: niri,
            workspaceConfigurations: workspaces,
            overview: overviewForExport(),
            hotkeyBindings: hotkeys,
            hyperKeyModifiers: general.hyperKeyModifiers,
            workspaceBar: workspaceBar,
            pomniShell: pomniShell,
            monitorBarSettings: monitorBarOverrides,
            appRules: appRules,
            monitorNiriSettings: monitorNiriOverrides,
            monitorGapSettings: monitorGapOverrides,
            preventSleepEnabled: general.preventSleepEnabled,
            ipcEnabled: general.ipcEnabled,
            gestures: gesturesForExport(),
            statusBar: statusBarForExport(),
            hiddenBar: hiddenBar,
            animationsEnabled: general.animationsEnabled,
            animationSpeed: AnimationSpeed.normalized(general.animationSpeed ?? 1),
            slideWorkspaceSwitches: general.slideWorkspaceSwitches ?? false,
            showSecureInputExplanation: general.showSecureInputExplanation ?? true
        )
        general.applyWorkspaceBehavior(to: &export)
        appearance.apply(to: &export)
        return export
    }

    private func overviewForExport() -> SettingsExport.Overview {
        var overview = overview
        overview.enabled = overview.enabled ?? true
        overview.invertScrollDirection = overview.invertScrollDirection ?? false
        overview.mouseScrollSpeed = overview.mouseScrollSpeed ?? 1
        return overview
    }

    private static func decodeNiri(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> SettingsExport.Niri {
        var niri = try container.decode(SettingsExport.Niri.self, forKey: .niri)
        niri.edgeGaps = niri.edgeGaps ?? true
        niri.moveWindowStacksIntoColumn = niri.moveWindowStacksIntoColumn ?? true
        return niri
    }

    private static func decodeHotkeys(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> [HotkeyBinding] {
        let persisted = try container.decode([PersistedHotkeyBinding].self, forKey: .hotkeys)
        return try HotkeyBindingRegistry.resolve(persisted)
    }

    private func statusBarForExport() -> SettingsExport.StatusBar {
        var statusBar = statusBar
        statusBar.showIcon = statusBar.showIcon ?? true
        statusBar.showLayout = statusBar.showLayout ?? false
        statusBar.enabled = statusBar.enabled ?? true
        return statusBar
    }

    private func gesturesForExport() -> SettingsExport.Gestures {
        var gestures = gestures
        gestures.workspaceSwipeEdgeBehavior = gestures.workspaceSwipeEdgeBehavior ?? .cycle
        gestures.workspaceSwipeSensitivity = gestures.workspaceSwipeSensitivity ?? SettingsExport.Gestures
            .defaultWorkspaceSwipeSensitivity
        gestures.overviewGestureEnabled = gestures.overviewGestureEnabled ?? false
        gestures.overviewGestureFingerCount = gestures.overviewGestureFingerCount ?? .four
        gestures.windowMoveEnabled = gestures.windowMoveEnabled ?? false
        gestures.windowMoveFingerCount = gestures.windowMoveFingerCount ?? .four
        gestures.windowResizeEnabled = gestures.windowResizeEnabled ?? false
        gestures.windowResizeFingerCount = gestures.windowResizeFingerCount ?? .three
        gestures.windowMoveSensitivity = gestures.windowMoveSensitivity ?? SettingsExport.Gestures
            .defaultMoveSensitivity
        gestures.windowGestureSensitivity = gestures.windowGestureSensitivity ?? SettingsExport.Gestures
            .defaultResizeSensitivity
        gestures.mouseMoveModifier = gestures.mouseMoveModifier ?? .off
        gestures.mouseResizeModifier = gestures.mouseResizeModifier ?? .off
        return gestures
    }
}

enum SettingsValue: Hashable, Codable, Sendable {
    case record([String: Self])
    case list([Self])
    case string(String)
    case integer(Int64)
    case number(Double)
    case boolean(Bool)
    case null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let fields = try? value.decode([String: Self].self) { self = .record(fields) }
        else if let rows = try? value.decode([Self].self) { self = .list(rows) }
        else if let bool = try? value.decode(Bool.self) { self = .boolean(bool) }
        else if let text = try? value.decode(String.self) { self = .string(text) }
        else if let integer = try? value.decode(Int64.self) { self = .integer(integer) }
        else { self = try .number(value.decode(Double.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .record(fields): try container.encode(fields)
        case let .list(rows): try container.encode(rows)
        case let .string(text): try container.encode(text)
        case let .integer(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .boolean(value): try container.encode(value)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case let (.record(left), .record(right)): left == right
        case let (.list(left), .list(right)): left == right
        case let (.string(left), .string(right)): left == right
        case let (.integer(left), .integer(right)): left == right
        case let (.number(left), .number(right)): left == right || left.bitPattern == right.bitPattern
        case let (.boolean(left), .boolean(right)): left == right
        default: false
        }
    }

    subscript(key: String) -> Self? {
        guard case let .record(values) = self else { return nil }
        return values[key]
    }

    static func fields(of export: SettingsExport) throws -> Self {
        let active = HyperKeyModifiers(carbonMask: KeySymbolMapper.hyperModifiers) ?? .default
        KeySymbolMapper.setHyperKeyModifiers(export.hyperKeyModifiers)
        defer { KeySymbolMapper.setHyperKeyModifiers(active) }
        return try encoding(SettingsFileModel(export: export))
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: ".inf", negativeInfinity: "-.inf", nan: ".nan"
        )
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }
}

extension SettingsValue {
    init(yaml node: Node, at path: [String] = [], lines: inout [[String]: Int]) throws {
        guard path.count < 64, lines.count < 100_000 else {
            throw SettingsFileError(
                line: node.mark?.line,
                message: "Settings are nested too deeply or contain too many entries."
            )
        }
        if let mark = node.mark { lines[path] = mark.line }
        switch node {
        case let .mapping(mapping):
            var fields: [String: Self] = [:]
            var seen = Set<String>()
            for (key, value) in mapping {
                guard let name = key.string, key.scalar != nil else {
                    throw SettingsFileError(line: key.mark?.line, message: "Setting names must be plain text.")
                }
                guard seen.insert(name).inserted else {
                    throw SettingsFileError(line: key.mark?.line, message: "\(name) is set twice.")
                }
                fields[name] = value.tag == Tag(.null) ? .null : try Self(yaml: value, at: path + [name], lines: &lines)
            }
            self = .record(fields)
        case let .sequence(sequence):
            self = try .list(sequence.enumerated().map { index, element in
                try Self(yaml: element, at: path + [String(index)], lines: &lines)
            })
        case .scalar:
            try self.init(scalar: node, path: path)
        case .alias:
            throw SettingsFileError(line: node.mark?.line, message: "Unresolved alias.")
        }
    }

    private init(scalar node: Node, path: [String]) throws {
        let tag = node.tag
        if tag == Tag(.bool), let value = node.bool { self = .boolean(value) }
        else if tag == Tag(.int), let value = node.int { self = .integer(Int64(value)) }
        else if tag == Tag(.float), let value = node.float {
            guard value.isFinite else {
                throw SettingsFileError(
                    line: node.mark?.line,
                    message: "\(path.joined(separator: ".")): numbers must be finite."
                )
            }
            self = .number(value)
        } else if tag == Tag(.null) {
            throw SettingsFileError(line: node.mark?.line, message: "Lists cannot contain empty values.")
        } else { self = .string(node.string ?? "") }
    }

    var yaml: Node {
        switch self {
        case let .record(fields):
            return Node(fields.sorted { $0.key < $1.key }.map { (Node($0.key), $0.value.yaml) })
        case .null: return Node("null")
        case let .list(rows): return Node(rows.map(\.yaml))
        case let .boolean(value): return Node(value ? "true" : "false")
        case let .integer(value): return Node(String(value))
        case let .number(value):
            if value.isNaN { return Node(".nan") }
            if value.isInfinite { return Node(value < 0 ? "-.inf" : ".inf") }
            return Node(String(value))
        case let .string(text):
            let plain = Node(text)
            return plain.tag == Tag(.str) ? plain : Node(text, Tag(.str), .doubleQuoted)
        }
    }
}

extension SettingsValue {
    static func encoding(_ value: some Encodable) throws -> Self {
        try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
    }

    func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        try Value(from: SettingsDecoder(value: self, validatesSettings: false))
    }
}

enum SettingsListIdentity {
    static func sourceRows(path: [String], rows: [SettingsValue]) -> [SettingsValue] {
        let namespace: UInt8
        switch path {
        case ["appRules"]: namespace = 1
        case ["launcher", "entries"]: namespace = 2
        default: return rows
        }
        guard rows.contains(where: { $0["id"] == nil }) else { return rows }
        var occupied = Set(rows.compactMap { row -> UUID? in
            guard case let .string(text) = row["id"] else { return nil }
            return UUID(uuidString: text)
        })
        var occurrences: [SettingsValue: Int] = [:]
        return rows.map { row in
            guard case var .record(fields) = row, fields["id"] == nil else { return row }
            var occurrence = occurrences[row, default: 0]
            var id: UUID
            repeat {
                id = implicitID(namespace: namespace, row: row, occurrence: occurrence)
                occurrence += 1
            } while !occupied.insert(id).inserted
            occurrences[row] = occurrence
            fields["id"] = .string(id.uuidString)
            return .record(fields)
        }
    }

    private static func implicitID(namespace: UInt8, row: SettingsValue, occurrence: Int) -> UUID {
        let digest = SHA256.hash(data: Data("\(occurrence):\(row.text)".utf8))
        let bytes = Array(digest.prefix(16))
        return UUID(uuid: (
            namespace, bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
            bytes[6] & 0x0F | 0x80, bytes[7], bytes[8] & 0x3F | 0x80, bytes[9], bytes[10],
            bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

struct ConfigPlacementPolicy: Sendable {
    enum NiriPlacement: Equatable, Sendable {
        case `default`
        case ownColumn(tabbed: Bool)
        case focusedTab
    }

    struct NiriPolicy: Equatable, Sendable {
        let otherwise: NiriPlacement
        let atColumnCount: Int32
        let atCountAction: NiriPlacement

        var canUseFocusedTab: Bool {
            otherwise == .focusedTab || atCountAction == .focusedTab
        }

        func action(columnCount: Int) -> NiriPlacement {
            atColumnCount > 0 && columnCount >= Int(atColumnCount) ? atCountAction : otherwise
        }
    }

    fileprivate let bundleMatch: [UInt8]
    fileprivate let workspaceMatch: String?
    fileprivate let displayMatch: [UInt8]
    let workspace: String?
    let niri: NiriPolicy?

    init(
        bundleId: String? = nil, workspaceMatch: String? = nil, displayMatch: String? = nil,
        workspace: String? = nil, niri: NiriPolicy? = nil
    ) {
        bundleMatch = Array((bundleId ?? "").utf8)
        self.workspaceMatch = workspaceMatch
        self.displayMatch = Array((displayMatch ?? "").utf8)
        self.workspace = workspace
        self.niri = niri
    }

    borrowing func matchesBundle(_ bundleId: borrowing String?) -> Bool {
        Self.matches(bundleId, bytes: bundleMatch)
    }

    fileprivate static func matchesWorkspace(
        _ name: borrowing String?, rawName: borrowing String?, configurations: Span<WorkspaceConfiguration>
    ) -> Bool {
        if name == nil { return true }
        guard rawName != nil else { return false }
        return matchesWorkspaceName(name!, rawName: rawName!, configurations: configurations)
    }

    private static func matchesWorkspaceName(
        _ name: borrowing String, rawName: borrowing String, configurations: Span<WorkspaceConfiguration>
    ) -> Bool {
        if rawName.utf8.elementsEqual(name.utf8) { return true }
        for index in configurations.indices {
            guard configurations[index].name.utf8.elementsEqual(rawName.utf8),
                  configurations[index].displayName != nil
            else { continue }
            if configurations[index].displayName!.utf8.elementsEqual(name.utf8) { return true }
        }
        return false
    }

    fileprivate borrowing func matchesMonitor(_ monitors: Span<Monitor>, at index: Int?) -> Bool {
        if displayMatch.isEmpty { return true }
        guard let index else { return false }
        return Self.matchesBytes(monitors[index].name, bytes: displayMatch)
    }

    private static func matches(_ name: borrowing String?, bytes: borrowing [UInt8]) -> Bool {
        if bytes.isEmpty { return true }
        guard name != nil else { return false }
        return matchesBytes(name!, bytes: bytes)
    }

    private static func matchesBytes(_ name: borrowing String, bytes: borrowing [UInt8]) -> Bool {
        name.utf8.elementsEqual(bytes)
    }
}

struct ConfigPlacementPolicies: ~Copyable {
    struct Decision {
        let workspace: String?
        let niri: ConfigPlacementPolicy.NiriPolicy?
    }

    private let values: [ConfigPlacementPolicy]
    let needsWorkspaceName: Bool
    let needsDisplayName: Bool
    let canUseFocusedTab: Bool

    init(_ values: [ConfigPlacementPolicy] = []) {
        self.values = values
        needsWorkspaceName = values.contains { $0.workspaceMatch != nil }
        needsDisplayName = values.contains { !$0.displayMatch.isEmpty }
        canUseFocusedTab = values.contains { $0.niri?.canUseFocusedTab == true }
    }

    var isEmpty: Bool {
        values.isEmpty
    }

    @inline(never)
    borrowing func firstBundleIndex(bundleId: borrowing String?) -> Int? {
        let policies = values.span
        for index in policies.indices where policies[index].matchesBundle(bundleId) { return index }
        return nil
    }

    @inline(never)
    borrowing func firstDestinationIndex(
        bundleId: borrowing String?, workspaceName: borrowing String?, monitorId: Monitor.ID?,
        monitors: Span<Monitor>, configurations: Span<WorkspaceConfiguration>
    ) -> Int? {
        var monitorIndex: Int?
        if let monitorId {
            for index in monitors.indices where monitors[index].id == monitorId {
                monitorIndex = index
                break
            }
        }
        let policies = values.span
        for index in policies.indices {
            guard policies[index].matchesBundle(bundleId),
                  policies[index].matchesMonitor(monitors, at: monitorIndex),
                  ConfigPlacementPolicy.matchesWorkspace(
                      policies[index].workspaceMatch, rawName: workspaceName, configurations: configurations
                  )
            else { continue }
            return index
        }
        return nil
    }

    borrowing func decision(at index: Int) -> Decision {
        let policies = values.span
        return Decision(workspace: policies[index].workspace, niri: policies[index].niri)
    }
}

struct SettingsColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double
}
