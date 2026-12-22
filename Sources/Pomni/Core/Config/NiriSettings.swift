// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import Foundation
import PomniIPC

@MainActor @Observable
final class NiriSettings {
    private nonisolated static let defaults = SettingsExport.Niri.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var resizeStepPercent = NiriSettings.defaults.resizeStepPercent ?? BuiltInSettingsDefaults.niriResizeStepPercent {
        didSet {
            let validated = min(100, max(1, resizeStepPercent))
            if validated != resizeStepPercent {
                resizeStepPercent = validated
                return
            }
            onChange?()
        }
    }

    var containerPrimarySpanPresets = NiriSettings.validatedContainerPrimarySpanPresets(
        NiriSettings.defaults.containerPrimarySpanPresets ?? BuiltInSettingsDefaults
            .niriContainerPrimarySpanPresets
    ) {
        didSet { onChange?() }
    }

    var defaultContainerPrimarySpan = NiriSettings.validatedDefaultContainerPrimarySpan(
        NiriSettings.defaults.defaultContainerPrimarySpan?.customSpan
    ) {
        didSet {
            let validated = NiriSettings.validatedDefaultContainerPrimarySpan(defaultContainerPrimarySpan)
            if validated != defaultContainerPrimarySpan {
                defaultContainerPrimarySpan = validated
                return
            }
            onChange?()
        }
    }

    var opensNewWindowsAtAppWidth = NiriSettings.defaults.defaultContainerPrimarySpan == .app {
        didSet { onChange?() }
    }

    var visibleContainerCount = NiriSettings.defaults.visibleContainerCount {
        didSet { onChange?() }
    }

    var fitToVisibleContainerCount = NiriSettings.defaults.fitToVisibleContainerCount ?? false {
        didSet { onChange?() }
    }

    var keepExistingWindowWidth = NiriSettings.defaults.keepExistingWindowWidth ?? false {
        didSet { onChange?() }
    }

    var readsObservedWindowWidths: Bool {
        keepExistingWindowWidth || opensNewWindowsAtAppWidth
            || monitorOverrides.contains { $0.defaultContainerPrimarySpan == .app }
    }

    var keepSizeOnUnstack = NiriSettings.defaults.keepSizeOnUnstack ?? false {
        didSet { onChange?() }
    }

    var keepSizesOnDisplayMove = NiriSettings.defaults.keepSizesOnDisplayMove ?? false {
        didSet { onChange?() }
    }

    var keepSizesOnSettingsChange = NiriSettings.defaults.keepSizesOnSettingsChange ?? false {
        didSet { onChange?() }
    }

    var keepStripEndsOnScreen = NiriSettings.defaults.keepStripEndsOnScreen ?? false {
        didSet { onChange?() }
    }

    var infiniteLoop = NiriSettings.defaults.infiniteLoop {
        didSet { onChange?() }
    }

    var centerFocusedColumn = NiriSettings.defaults.centerFocusedColumn {
        didSet { onChange?() }
    }

    var centerFocusedColumnUntracked: CenterFocusedColumn {
        _centerFocusedColumn
    }

    var alwaysCenterSingleColumn = NiriSettings.defaults.alwaysCenterSingleColumn {
        didSet { onChange?() }
    }

    var singleWindowFit = NiriSettings.defaults.singleWindowFit {
        didSet { onChange?() }
    }

    var edgeGaps = NiriSettings.defaults.edgeGaps ?? true {
        didSet { onChange?() }
    }

    @inline(__always)
    var layoutUsesEdgeGaps: Bool {
        _edgeGaps
    }

    var moveWindowStacksIntoColumn = NiriSettings.defaults.moveWindowStacksIntoColumn ?? true {
        didSet { onChange?() }
    }

    var allowOverscroll = NiriSettings.defaults.allowOverscroll ?? false {
        didSet { onChange?() }
    }

    var shrinkToFit = NiriSettings.defaults.shrinkToFit ?? false {
        didSet { onChange?() }
    }

    var overscrollVisibleStripPercent = NiriSettings.defaults.overscrollVisibleStripPercent ?? 5 {
        didSet {
            let validated = Self.validatedOverscrollVisibleStripPercent(overscrollVisibleStripPercent)
            if validated != overscrollVisibleStripPercent {
                overscrollVisibleStripPercent = validated
                return
            }
            onChange?()
        }
    }

    var edgeOverscroll: NiriEdgeOverscroll {
        NiriEdgeOverscroll(allowed: allowOverscroll, visibleStripPercent: overscrollVisibleStripPercent)
    }

    nonisolated static func validatedOverscrollVisibleStripPercent(_ percent: Int) -> Int {
        min(100, max(1, percent))
    }

    var monitorOverrides: [MonitorNiriSettings] = [] {
        didSet { onChange?() }
    }

    func export() -> SettingsExport.Niri {
        SettingsExport.Niri(
            visibleContainerCount: visibleContainerCount,
            infiniteLoop: infiniteLoop,
            centerFocusedColumn: centerFocusedColumn,
            alwaysCenterSingleColumn: alwaysCenterSingleColumn,
            singleWindowFit: singleWindowFit,
            containerPrimarySpanPresets: containerPrimarySpanPresets,
            defaultContainerPrimarySpan: defaultContainerPrimarySpan.map { .custom($0) }
                ?? (opensNewWindowsAtAppWidth ? .app : .auto),
            edgeGaps: edgeGaps,
            resizeStepPercent: resizeStepPercent,
            moveWindowStacksIntoColumn: moveWindowStacksIntoColumn,
            allowOverscroll: allowOverscroll,
            overscrollVisibleStripPercent: overscrollVisibleStripPercent,
            shrinkToFit: shrinkToFit,
            fitToVisibleContainerCount: fitToVisibleContainerCount,
            keepExistingWindowWidth: keepExistingWindowWidth,
            keepSizeOnUnstack: keepSizeOnUnstack,
            keepSizesOnDisplayMove: keepSizesOnDisplayMove,
            keepSizesOnSettingsChange: keepSizesOnSettingsChange,
            keepStripEndsOnScreen: keepStripEndsOnScreen
        )
    }

    func apply(_ niri: SettingsExport.Niri, baseline: SettingsExport.Niri) {
        visibleContainerCount = niri.visibleContainerCount
        infiniteLoop = niri.infiniteLoop
        centerFocusedColumn = niri.centerFocusedColumn
        alwaysCenterSingleColumn = niri.alwaysCenterSingleColumn
        singleWindowFit = niri.singleWindowFit
        allowOverscroll = niri.allowOverscroll ?? baseline.allowOverscroll ?? false
        overscrollVisibleStripPercent = niri.overscrollVisibleStripPercent
            ?? baseline.overscrollVisibleStripPercent ?? 5
        edgeGaps = niri.edgeGaps ?? baseline.edgeGaps ?? true
        moveWindowStacksIntoColumn = niri.moveWindowStacksIntoColumn ?? baseline.moveWindowStacksIntoColumn ?? true
        shrinkToFit = niri.shrinkToFit ?? baseline.shrinkToFit ?? false
        resizeStepPercent = niri.resizeStepPercent ?? baseline.resizeStepPercent ?? BuiltInSettingsDefaults
            .niriResizeStepPercent
        containerPrimarySpanPresets = NiriSettings.validatedContainerPrimarySpanPresets(
            niri.containerPrimarySpanPresets ?? baseline.containerPrimarySpanPresets ?? NiriSettings
                .defaultContainerPrimarySpanPresets
        )
        defaultContainerPrimarySpan = NiriSettings
            .validatedDefaultContainerPrimarySpan(niri.defaultContainerPrimarySpan?.customSpan)
        opensNewWindowsAtAppWidth = niri.defaultContainerPrimarySpan == .app
        fitToVisibleContainerCount = niri.fitToVisibleContainerCount ?? baseline.fitToVisibleContainerCount ?? false
        keepExistingWindowWidth = niri.keepExistingWindowWidth ?? baseline.keepExistingWindowWidth ?? false
        keepSizeOnUnstack = niri.keepSizeOnUnstack ?? baseline.keepSizeOnUnstack ?? false
        keepSizesOnDisplayMove = niri.keepSizesOnDisplayMove ?? baseline.keepSizesOnDisplayMove ?? false
        keepSizesOnSettingsChange = niri.keepSizesOnSettingsChange ?? baseline.keepSizesOnSettingsChange ?? false
        keepStripEndsOnScreen = niri.keepStripEndsOnScreen ?? baseline.keepStripEndsOnScreen ?? false
    }

    func settings(for monitor: Monitor) -> MonitorNiriSettings? {
        MonitorSettingsStore.get(for: monitor, in: monitorOverrides)
    }

    func visibleContainerCountUntracked(for monitor: Monitor) -> Int {
        let override = MonitorSettingsStore.get(for: monitor, in: _monitorOverrides)
        guard override?.fitToVisibleContainerCount ?? _fitToVisibleContainerCount else { return 0 }
        return override?.visibleContainerCount ?? _visibleContainerCount
    }

    func centerFocusedColumnUntracked(for monitor: Monitor) -> CenterFocusedColumn {
        MonitorSettingsStore.get(for: monitor, in: _monitorOverrides)?.centerFocusedColumn ?? _centerFocusedColumn
    }

    func update(_ settings: MonitorNiriSettings, for monitor: Monitor) {
        MonitorSettingsStore.update(settings, for: monitor, in: &monitorOverrides)
    }

    func remove(for monitor: Monitor) {
        MonitorSettingsStore.remove(for: monitor, from: &monitorOverrides)
    }

    func resolved(for monitor: Monitor) -> ResolvedNiriSettings {
        resolved(override: settings(for: monitor))
    }

    func resolved(override: MonitorNiriSettings?) -> ResolvedNiriSettings {
        let defaultSpan: Double? = if let spanOverride = override?.defaultContainerPrimarySpan {
            spanOverride.customSpan
        } else {
            defaultContainerPrimarySpan
        }
        return ResolvedNiriSettings(
            visibleContainerCount: override?.visibleContainerCount ?? visibleContainerCount,
            defaultContainerPrimarySpan: defaultSpan,
            centerFocusedColumn: override?.centerFocusedColumn ?? centerFocusedColumn,
            alwaysCenterSingleColumn: override?.alwaysCenterSingleColumn ?? alwaysCenterSingleColumn,
            singleWindowFit: override?.singleWindowFit ?? singleWindowFit,
            infiniteLoop: override?.infiniteLoop ?? infiniteLoop,
            edgeOverscroll: NiriEdgeOverscroll(
                allowed: override?.allowOverscroll ?? allowOverscroll,
                visibleStripPercent: override?.overscrollVisibleStripPercent ?? overscrollVisibleStripPercent
            ),
            fitsVisibleContainerCount: override?.fitToVisibleContainerCount ?? fitToVisibleContainerCount,
            opensNewWindowsAtAppWidth: override?.defaultContainerPrimarySpan.map { $0 == .app }
                ?? opensNewWindowsAtAppWidth
        )
    }

    nonisolated static let defaultContainerPrimarySpanPresets: [Double] = BuiltInSettingsDefaults
        .niriContainerPrimarySpanPresets

    static func validatedContainerPrimarySpanPresets(_ presets: [Double]) -> [Double] {
        let result = presets.map { min(1.0, max(0.05, $0)) }
        if result.count < 2 {
            return defaultContainerPrimarySpanPresets
        }
        return result
    }

    static func validatedDefaultContainerPrimarySpan(_ width: Double?) -> Double? {
        guard let width else { return nil }
        return min(1.0, max(0.05, width))
    }
}

enum NiriContainerPrimarySpanOverride: Codable, Equatable, ExpressibleByFloatLiteral {
    case auto
    case app
    case custom(Double)

    init(floatLiteral value: Double) {
        self = .custom(value)
    }

    var customSpan: Double? {
        if case let .custom(span) = self { return span }
        return nil
    }

    static let expectedValues = "Expected auto, app or a primary span between 0.05 and 1.0."

    var isValidOverride: Bool {
        guard case let .custom(span) = self else { return true }
        return span.isFinite && (0.05 ... 1.0).contains(span)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let span = try? container.decode(Double.self) {
            self = .custom(span)
            return
        }
        switch try container.decode(String.self) {
        case "auto": self = .auto
        case "app": self = .app
        default:
            throw DecodingError.dataCorruptedError(in: container, debugDescription: Self.expectedValues)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .auto: try container.encode("auto")
        case .app: try container.encode("app")
        case let .custom(span): try container.encode(span)
        }
    }
}

struct MonitorNiriSettings: MonitorSettingsType {
    let id: UUID
    var monitorName: String
    var monitorDisplayUUID: String?
    var monitorDisplayId: CGDirectDisplayID?

    var visibleContainerCount: Int?
    var fitToVisibleContainerCount: Bool?
    var defaultContainerPrimarySpan: NiriContainerPrimarySpanOverride?
    var centerFocusedColumn: CenterFocusedColumn?
    var alwaysCenterSingleColumn: Bool?
    var singleWindowFit: SingleWindowFit?
    var infiniteLoop: Bool?
    var allowOverscroll: Bool?
    var overscrollVisibleStripPercent: Int?

    var hasOverrides: Bool {
        var identity = Self(id: id, monitorName: monitorName)
        identity.monitorDisplayUUID = monitorDisplayUUID
        identity.monitorDisplayId = monitorDisplayId
        return self != identity
    }

    init(
        id: UUID = UUID(),
        monitorName: String,
        monitorDisplayUUID: String? = nil,
        monitorDisplayId: CGDirectDisplayID? = nil,
        visibleContainerCount: Int? = nil,
        fitToVisibleContainerCount: Bool? = nil,
        defaultContainerPrimarySpan: NiriContainerPrimarySpanOverride? = nil,
        centerFocusedColumn: CenterFocusedColumn? = nil,
        alwaysCenterSingleColumn: Bool? = nil,
        singleWindowFit: SingleWindowFit? = nil,
        infiniteLoop: Bool? = nil,
        allowOverscroll: Bool? = nil,
        overscrollVisibleStripPercent: Int? = nil
    ) {
        self.id = id
        self.monitorName = monitorName
        self.monitorDisplayUUID = DisplayUUID.canonical(monitorDisplayUUID)
        self.monitorDisplayId = monitorDisplayId
        self.visibleContainerCount = visibleContainerCount
        self.fitToVisibleContainerCount = fitToVisibleContainerCount
        self.defaultContainerPrimarySpan = defaultContainerPrimarySpan
        self.centerFocusedColumn = centerFocusedColumn
        self.alwaysCenterSingleColumn = alwaysCenterSingleColumn
        self.singleWindowFit = singleWindowFit
        self.infiniteLoop = infiniteLoop
        self.allowOverscroll = allowOverscroll
        self.overscrollVisibleStripPercent = overscrollVisibleStripPercent
            .map(NiriSettings.validatedOverscrollVisibleStripPercent)
    }

    private enum CodingKeys: String, CodingKey {
        case id, monitorName, monitorDisplayUUID, monitorDisplayId, visibleContainerCount
        case fitToVisibleContainerCount
        case defaultContainerPrimarySpan
        case centerFocusedColumn, alwaysCenterSingleColumn
        case singleWindowFit
        case infiniteLoop, allowOverscroll, overscrollVisibleStripPercent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        monitorName = try container.decode(String.self, forKey: .monitorName)
        monitorDisplayUUID = try DisplayUUID.decode(from: container, forKey: .monitorDisplayUUID)
        monitorDisplayId = try container.decodeIfPresent(CGDirectDisplayID.self, forKey: .monitorDisplayId)
        visibleContainerCount = try container.decodeIfPresent(Int.self, forKey: .visibleContainerCount)
        fitToVisibleContainerCount = try container.decodeIfPresent(Bool.self, forKey: .fitToVisibleContainerCount)
        defaultContainerPrimarySpan = try container.decodeIfPresent(
            NiriContainerPrimarySpanOverride.self,
            forKey: .defaultContainerPrimarySpan
        )
        guard defaultContainerPrimarySpan?.isValidOverride != false else {
            throw DecodingError.dataCorruptedError(
                forKey: .defaultContainerPrimarySpan,
                in: container,
                debugDescription: NiriContainerPrimarySpanOverride.expectedValues
            )
        }
        centerFocusedColumn = try container.decodeIfPresent(CenterFocusedColumn.self, forKey: .centerFocusedColumn)
        alwaysCenterSingleColumn = try container.decodeIfPresent(Bool.self, forKey: .alwaysCenterSingleColumn)
        singleWindowFit = try container.decodeIfPresent(SingleWindowFit.self, forKey: .singleWindowFit)
        infiniteLoop = try container.decodeIfPresent(Bool.self, forKey: .infiniteLoop)
        allowOverscroll = try container.decodeIfPresent(Bool.self, forKey: .allowOverscroll)
        overscrollVisibleStripPercent = try container.decodeIfPresent(Int.self, forKey: .overscrollVisibleStripPercent)
            .map(NiriSettings.validatedOverscrollVisibleStripPercent)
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
        try container.encodeIfPresent(visibleContainerCount, forKey: .visibleContainerCount)
        try container.encodeIfPresent(fitToVisibleContainerCount, forKey: .fitToVisibleContainerCount)
        try container.encodeIfPresent(defaultContainerPrimarySpan, forKey: .defaultContainerPrimarySpan)
        try container.encodeIfPresent(centerFocusedColumn, forKey: .centerFocusedColumn)
        try container.encodeIfPresent(alwaysCenterSingleColumn, forKey: .alwaysCenterSingleColumn)
        try container.encodeIfPresent(singleWindowFit, forKey: .singleWindowFit)
        try container.encodeIfPresent(infiniteLoop, forKey: .infiniteLoop)
        try container.encodeIfPresent(allowOverscroll, forKey: .allowOverscroll)
        try container.encodeIfPresent(overscrollVisibleStripPercent, forKey: .overscrollVisibleStripPercent)
    }
}

struct ResolvedNiriSettings: Equatable {
    let visibleContainerCount: Int
    let defaultContainerPrimarySpan: Double?
    var centerFocusedColumn: CenterFocusedColumn
    let alwaysCenterSingleColumn: Bool
    let singleWindowFit: SingleWindowFit
    let infiniteLoop: Bool
    var edgeOverscroll: NiriEdgeOverscroll = .disabled
    var fitsVisibleContainerCount = true
    var opensNewWindowsAtAppWidth = false
}

struct SingleWindowFit: Equatable {
    enum Mode: String, CaseIterable, Identifiable, Equatable {
        case fill
        case custom
        case containerPrimarySpan

        var id: String {
            rawValue
        }

        var displayName: String {
            switch self {
            case .fill: "Full Screen"
            case .custom: "Custom (W:H)"
            case .containerPrimarySpan: "Container Primary Span"
            }
        }
    }

    var mode: Mode
    var width: Double
    var height: Double

    init(
        mode: Mode = .fill,
        width: Double = SingleWindowFit.defaultWidth,
        height: Double = SingleWindowFit.defaultHeight
    ) {
        self.mode = mode
        self.width = width
        self.height = height
    }

    static let defaultWidth: Double = 1920
    static let defaultHeight: Double = 1080
    static let fullScreen = SingleWindowFit(mode: .fill)

    static let niriModes: [Mode] = [.fill, .custom, .containerPrimarySpan]

    var hasValidCustomSize: Bool {
        width > 0 && height > 0 && width.isFinite && height.isFinite
    }

    var usesFullscreenLayoutFrame: Bool {
        mode == .fill || (mode == .custom && !hasValidCustomSize)
    }

    func frame(in workingFrame: CGRect) -> CGRect {
        switch mode {
        case .fill,
             .containerPrimarySpan:
            return workingFrame
        case .custom:
            guard hasValidCustomSize else { return workingFrame }
            let fittedWidth = min(CGFloat(width), workingFrame.width)
            let fittedHeight = min(CGFloat(height), workingFrame.height)
            return CGRect(
                x: workingFrame.minX + (workingFrame.width - fittedWidth) / 2,
                y: workingFrame.minY + (workingFrame.height - fittedHeight) / 2,
                width: fittedWidth,
                height: fittedHeight
            )
        }
    }
}

extension SingleWindowFit {
    var serialized: String {
        switch mode {
        case .fill: "fill"
        case .containerPrimarySpan: "container_primary_span"
        case .custom: hasValidCustomSize ? "\(Self.format(width))x\(Self.format(height))" : "fill"
        }
    }

    init?(serialized raw: String) {
        let token = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch token {
        case "fill":
            self = .fullScreen
        case "container_primary_span":
            self = SingleWindowFit(mode: .containerPrimarySpan)
        default:
            guard token.contains("x"), let fit = Self.parseCustom(token) else { return nil }
            self = fit
        }
    }

    private static func parseCustom(_ token: String) -> SingleWindowFit? {
        let parts = token.split(separator: "x", maxSplits: 1)
        guard parts.count == 2,
              let width = Double(parts[0]), let height = Double(parts[1])
        else { return nil }
        let fit = SingleWindowFit(mode: .custom, width: width, height: height)
        return fit.hasValidCustomSize ? fit : nil
    }

    private static func format(_ value: Double) -> String {
        if let integer = Int(exactly: value) {
            return String(integer)
        }
        return String(value)
    }
}

extension SingleWindowFit: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let fit = SingleWindowFit(serialized: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported singleWindowFit value \"\(raw)\""
            )
        }
        self = fit
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(serialized)
    }
}

enum TabRailMode: String, Codable, CaseIterable, Equatable, Sendable {
    case reserved
    case overlay
    case hidden

    func reservedWidth(for style: TabRailStyle) -> CGFloat {
        self == .reserved ? style.reservedWidth : 0
    }
}
