// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import Foundation
import PomniIPC

@MainActor @Observable
final class GapSettings {
    private nonisolated static let defaults = SettingsExport.Gaps.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var size = GapSettings.defaults.size {
        didSet { onChange?() }
    }

    var outerGapLeft = GapSettings.defaults.outer.left {
        didSet { onChange?() }
    }

    var outerGapRight = GapSettings.defaults.outer.right {
        didSet { onChange?() }
    }

    var outerGapTop = GapSettings.defaults.outer.top {
        didSet { onChange?() }
    }

    var outerGapBottom = GapSettings.defaults.outer.bottom {
        didSet { onChange?() }
    }

    var fullscreenUsesOuterGaps = GapSettings.defaults.fullscreenUsesOuterGaps {
        didSet { onChange?() }
    }

    var monitorOverrides: [MonitorGapSettings] = [] {
        didSet { onChange?() }
    }

    func export() -> SettingsExport.Gaps {
        let size = self.size
        let outer = SettingsExport.OuterGaps(
            left: outerGapLeft,
            right: outerGapRight,
            top: outerGapTop,
            bottom: outerGapBottom
        )
        return SettingsExport.Gaps(
            size: size,
            fullscreenUsesOuterGaps: fullscreenUsesOuterGaps,
            outer: outer
        )
    }

    func apply(_ gaps: SettingsExport.Gaps) {
        size = gaps.size
        outerGapLeft = gaps.outer.left
        outerGapRight = gaps.outer.right
        outerGapTop = gaps.outer.top
        outerGapBottom = gaps.outer.bottom
        fullscreenUsesOuterGaps = gaps.fullscreenUsesOuterGaps
    }

    func settings(for monitor: Monitor) -> MonitorGapSettings? {
        MonitorSettingsStore.get(for: monitor, in: monitorOverrides)
    }

    func update(_ settings: MonitorGapSettings, for monitor: Monitor) {
        if settings.hasOverrides {
            MonitorSettingsStore.update(settings, for: monitor, in: &monitorOverrides)
        } else {
            MonitorSettingsStore.remove(for: monitor, from: &monitorOverrides)
        }
    }

    func remove(for monitor: Monitor) {
        MonitorSettingsStore.remove(for: monitor, from: &monitorOverrides)
    }

    func resolved(for monitor: Monitor) -> ResolvedGapSettings {
        let override = settings(for: monitor)
        return ResolvedGapSettings(
            innerGap: resolvedInnerGap(override?.innerGap),
            outerGapLeft: CGFloat(override?.outerGapLeft ?? outerGapLeft),
            outerGapRight: CGFloat(override?.outerGapRight ?? outerGapRight),
            outerGapTop: CGFloat(override?.outerGapTop ?? outerGapTop),
            outerGapBottom: CGFloat(override?.outerGapBottom ?? outerGapBottom),
            fullscreenUsesOuterGaps: override?.fullscreenUsesOuterGaps ?? fullscreenUsesOuterGaps
        )
    }

    func resolvedFullscreenUsesOuterGaps(for monitor: Monitor) -> Bool {
        settings(for: monitor)?.fullscreenUsesOuterGaps ?? fullscreenUsesOuterGaps
    }

    func resolvedInnerGap(_ override: Double?) -> CGFloat {
        CGFloat(min(64, max(0, override ?? size)))
    }
}

struct MonitorGapSettings: MonitorSettingsType {
    let id: UUID
    var monitorName: String
    var monitorDisplayUUID: String?
    var monitorDisplayId: CGDirectDisplayID?

    var innerGap: Double?
    var outerGapLeft: Double?
    var outerGapRight: Double?
    var outerGapTop: Double?
    var outerGapBottom: Double?
    var fullscreenUsesOuterGaps: Bool?

    var hasOverrides: Bool {
        innerGap != nil || outerGapLeft != nil || outerGapRight != nil ||
            outerGapTop != nil || outerGapBottom != nil || fullscreenUsesOuterGaps != nil
    }

    init(
        id: UUID = UUID(),
        monitorName: String,
        monitorDisplayUUID: String? = nil,
        monitorDisplayId: CGDirectDisplayID? = nil,
        innerGap: Double? = nil,
        outerGapLeft: Double? = nil,
        outerGapRight: Double? = nil,
        outerGapTop: Double? = nil,
        outerGapBottom: Double? = nil,
        fullscreenUsesOuterGaps: Bool? = nil
    ) {
        self.id = id
        self.monitorName = monitorName
        self.monitorDisplayUUID = DisplayUUID.canonical(monitorDisplayUUID)
        self.monitorDisplayId = monitorDisplayId
        self.innerGap = innerGap
        self.outerGapLeft = outerGapLeft
        self.outerGapRight = outerGapRight
        self.outerGapTop = outerGapTop
        self.outerGapBottom = outerGapBottom
        self.fullscreenUsesOuterGaps = fullscreenUsesOuterGaps
    }

    private enum CodingKeys: String, CodingKey {
        case id, monitorName, monitorDisplayUUID, monitorDisplayId
        case innerGap, outerGapLeft, outerGapRight, outerGapTop, outerGapBottom, fullscreenUsesOuterGaps
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        monitorName = try container.decode(String.self, forKey: .monitorName)
        monitorDisplayUUID = try DisplayUUID.decode(from: container, forKey: .monitorDisplayUUID)
        monitorDisplayId = try container.decodeIfPresent(CGDirectDisplayID.self, forKey: .monitorDisplayId)
        innerGap = try container.decodeIfPresent(Double.self, forKey: .innerGap)
        outerGapLeft = try container.decodeIfPresent(Double.self, forKey: .outerGapLeft)
        outerGapRight = try container.decodeIfPresent(Double.self, forKey: .outerGapRight)
        outerGapTop = try container.decodeIfPresent(Double.self, forKey: .outerGapTop)
        outerGapBottom = try container.decodeIfPresent(Double.self, forKey: .outerGapBottom)
        fullscreenUsesOuterGaps = try container.decodeIfPresent(Bool.self, forKey: .fullscreenUsesOuterGaps)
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
        try container.encodeIfPresent(innerGap, forKey: .innerGap)
        try container.encodeIfPresent(outerGapLeft, forKey: .outerGapLeft)
        try container.encodeIfPresent(outerGapRight, forKey: .outerGapRight)
        try container.encodeIfPresent(outerGapTop, forKey: .outerGapTop)
        try container.encodeIfPresent(outerGapBottom, forKey: .outerGapBottom)
        try container.encodeIfPresent(fullscreenUsesOuterGaps, forKey: .fullscreenUsesOuterGaps)
    }
}

struct ResolvedGapSettings: Equatable {
    let innerGap: CGFloat
    let outerGapLeft: CGFloat
    let outerGapRight: CGFloat
    let outerGapTop: CGFloat
    let outerGapBottom: CGFloat
    let fullscreenUsesOuterGaps: Bool
}
