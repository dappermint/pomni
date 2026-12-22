// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Foundation
import PomniIPC

@MainActor @Observable
final class GestureSettings {
    private nonisolated static let defaults = SettingsExport.Gestures.defaults()
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onWorkspaceSwipeEnabledChange: (() -> Void)?

    @ObservationIgnored private var isApplying = false

    nonisolated static let windowGestureSensitivityRange = 0.1 ... 5.0
    nonisolated static let mouseWheelSensitivityRange = 0.1 ... 10.0
    nonisolated static let workspaceSwipeSensitivityRange = 0.5 ... 5.0

    private nonisolated static let scrollSensitivityRange = 0.1 ... 100.0

    private nonisolated static func normalizedWindowSensitivity(_ value: Double, defaultValue: Double) -> Double {
        guard value.isFinite else { return defaultValue }
        return min(max(value, windowGestureSensitivityRange.lowerBound), windowGestureSensitivityRange.upperBound)
    }

    private nonisolated static func normalizedWorkspaceSwipeSensitivity(_ value: Double) -> Double {
        guard value.isFinite else { return SettingsExport.Gestures.defaultWorkspaceSwipeSensitivity }
        return value.clamped(to: workspaceSwipeSensitivityRange)
    }

    private nonisolated static func normalizedScrollSensitivity(_ value: Double) -> Double {
        guard value.isFinite else { return defaults.scrollSensitivity }
        return min(max(value, scrollSensitivityRange.lowerBound), scrollSensitivityRange.upperBound)
    }

    nonisolated static func normalizedMouseWheelSensitivity(_ value: Double) -> Double {
        guard value.isFinite else { return defaults.mouseWheelSensitivity ?? 1.0 }
        return min(max(value, mouseWheelSensitivityRange.lowerBound), mouseWheelSensitivityRange.upperBound)
    }

    var scrollEnabled = GestureSettings.defaults.scrollEnabled {
        didSet {
            guard oldValue != scrollEnabled else { return }
            notifyChange()
        }
    }

    var scrollSensitivity = GestureSettings.defaults.scrollSensitivity {
        didSet {
            let normalized = GestureSettings.normalizedScrollSensitivity(scrollSensitivity)
            guard normalized == scrollSensitivity else {
                scrollSensitivity = normalized
                return
            }
            notifyChange()
        }
    }

    var scrollModifierKey = GestureSettings.defaults.scrollModifierKey {
        didSet { notifyChange() }
    }

    var mouseWheelSensitivity = GestureSettings.defaults.mouseWheelSensitivity ?? 1.0 {
        didSet {
            let normalized = GestureSettings.normalizedMouseWheelSensitivity(mouseWheelSensitivity)
            guard normalized == mouseWheelSensitivity else {
                mouseWheelSensitivity = normalized
                return
            }
            notifyChange()
        }
    }

    var fingerCount = GestureSettings.defaults.fingerCount {
        didSet { notifyChange() }
    }

    var invertDirection = GestureSettings.defaults.invertDirection {
        didSet { notifyChange() }
    }

    var trackpadScrollStyle = GestureSettings.defaults.trackpadScrollStyle {
        didSet { notifyChange() }
    }

    var workspaceSwipeEnabled = GestureSettings.defaults.workspaceSwipeEnabled {
        didSet {
            guard oldValue != workspaceSwipeEnabled else { return }
            onWorkspaceSwipeEnabledChange?()
            notifyChange()
        }
    }

    var workspaceSwipeFingerCount = GestureSettings.defaults.workspaceSwipeFingerCount {
        didSet { notifyChange() }
    }

    var workspaceSwipeAxis = GestureSettings.defaults.workspaceSwipeAxis {
        didSet { notifyChange() }
    }

    var workspaceSwipeEdgeBehavior = GestureSettings.defaults.workspaceSwipeEdgeBehavior ?? .cycle {
        didSet { notifyChange() }
    }

    var workspaceSwipeSensitivity = SettingsExport.Gestures.defaultWorkspaceSwipeSensitivity {
        didSet {
            let normalized = GestureSettings.normalizedWorkspaceSwipeSensitivity(workspaceSwipeSensitivity)
            guard normalized == workspaceSwipeSensitivity else {
                workspaceSwipeSensitivity = normalized
                return
            }
            notifyChange()
        }
    }

    var workspaceSwipeSensitivityUntracked: Double {
        _workspaceSwipeSensitivity
    }

    var overviewGestureEnabled = GestureSettings.defaults.overviewGestureEnabled ?? false {
        didSet {
            guard oldValue != overviewGestureEnabled else { return }
            notifyChange()
        }
    }

    var overviewGestureFingerCount = GestureSettings.defaults.overviewGestureFingerCount ?? .four {
        didSet { notifyChange() }
    }

    var windowMoveEnabled = GestureSettings.defaults.windowMoveEnabled ?? false {
        didSet {
            guard oldValue != windowMoveEnabled else { return }
            notifyChange()
        }
    }

    var windowMoveFingerCount = GestureSettings.defaults.windowMoveFingerCount ?? .four {
        didSet { notifyChange() }
    }

    var windowResizeEnabled = GestureSettings.defaults.windowResizeEnabled ?? false {
        didSet {
            guard oldValue != windowResizeEnabled else { return }
            notifyChange()
        }
    }

    var windowResizeFingerCount = GestureSettings.defaults.windowResizeFingerCount ?? .three {
        didSet { notifyChange() }
    }

    var windowMoveSensitivity = SettingsExport.Gestures.defaultMoveSensitivity {
        didSet {
            let normalized = GestureSettings.normalizedWindowSensitivity(
                windowMoveSensitivity, defaultValue: SettingsExport.Gestures.defaultMoveSensitivity
            )
            guard normalized == windowMoveSensitivity else {
                windowMoveSensitivity = normalized
                return
            }
            notifyChange()
        }
    }

    var windowResizeSensitivity = SettingsExport.Gestures.defaultResizeSensitivity {
        didSet {
            let normalized = GestureSettings.normalizedWindowSensitivity(
                windowResizeSensitivity, defaultValue: SettingsExport.Gestures.defaultResizeSensitivity
            )
            guard normalized == windowResizeSensitivity else {
                windowResizeSensitivity = normalized
                return
            }
            notifyChange()
        }
    }

    var mouseMoveModifier = GestureSettings.defaults.mouseMoveModifier ?? .off {
        didSet {
            guard oldValue != mouseMoveModifier else { return }
            notifyChange()
        }
    }

    var mouseResizeModifier = GestureSettings.defaults.mouseResizeModifier ?? .off {
        didSet {
            guard oldValue != mouseResizeModifier else { return }
            notifyChange()
        }
    }

    var workspaceSwipeAxisLockedToVertical: Bool {
        scrollEnabled && workspaceSwipeFingerCount.rawValue == fingerCount.rawValue
    }

    var effectiveWorkspaceSwipeAxis: WorkspaceSwipeAxis {
        workspaceSwipeAxisLockedToVertical ? .vertical : workspaceSwipeAxis
    }

    func export() -> SettingsExport.Gestures {
        SettingsExport.Gestures(
            scrollEnabled: scrollEnabled,
            scrollSensitivity: scrollSensitivity,
            scrollModifierKey: scrollModifierKey,
            fingerCount: fingerCount,
            invertDirection: invertDirection,
            trackpadScrollStyle: trackpadScrollStyle,
            workspaceSwipeEnabled: workspaceSwipeEnabled,
            workspaceSwipeFingerCount: workspaceSwipeFingerCount,
            workspaceSwipeAxis: workspaceSwipeAxis,
            workspaceSwipeEdgeBehavior: workspaceSwipeEdgeBehavior,
            workspaceSwipeSensitivity: workspaceSwipeSensitivity,
            overviewGestureEnabled: overviewGestureEnabled,
            overviewGestureFingerCount: overviewGestureFingerCount,
            windowMoveEnabled: windowMoveEnabled,
            windowMoveFingerCount: windowMoveFingerCount,
            windowResizeEnabled: windowResizeEnabled,
            windowResizeFingerCount: windowResizeFingerCount,
            windowMoveSensitivity: windowMoveSensitivity,
            windowGestureSensitivity: windowResizeSensitivity,
            mouseMoveModifier: mouseMoveModifier,
            mouseResizeModifier: mouseResizeModifier,
            mouseWheelSensitivity: mouseWheelSensitivity
        )
    }

    private func notifyChange() {
        guard !isApplying else { return }
        onChange?()
    }

    func apply(_ gestures: SettingsExport.Gestures) {
        let previous = export()
        isApplying = true
        scrollEnabled = gestures.scrollEnabled
        scrollSensitivity = gestures.scrollSensitivity
        mouseWheelSensitivity = gestures.mouseWheelSensitivity ?? 1.0
        scrollModifierKey = gestures.scrollModifierKey
        fingerCount = gestures.fingerCount
        invertDirection = gestures.invertDirection
        trackpadScrollStyle = gestures.trackpadScrollStyle
        workspaceSwipeEnabled = gestures.workspaceSwipeEnabled
        workspaceSwipeFingerCount = gestures.workspaceSwipeFingerCount
        workspaceSwipeAxis = gestures.workspaceSwipeAxis
        workspaceSwipeEdgeBehavior = gestures.workspaceSwipeEdgeBehavior ?? .cycle
        workspaceSwipeSensitivity = gestures.workspaceSwipeSensitivity ?? SettingsExport.Gestures
            .defaultWorkspaceSwipeSensitivity
        overviewGestureEnabled = gestures.overviewGestureEnabled ?? false
        overviewGestureFingerCount = gestures.overviewGestureFingerCount ?? .four
        windowMoveEnabled = gestures.windowMoveEnabled ?? false
        windowMoveFingerCount = gestures.windowMoveFingerCount ?? .four
        windowResizeEnabled = gestures.windowResizeEnabled ?? false
        windowResizeFingerCount = gestures.windowResizeFingerCount ?? .three
        windowMoveSensitivity = gestures.windowMoveSensitivity ?? SettingsExport.Gestures.defaultMoveSensitivity
        windowResizeSensitivity = gestures.windowGestureSensitivity ?? SettingsExport.Gestures.defaultResizeSensitivity
        mouseMoveModifier = gestures.mouseMoveModifier ?? .off
        mouseResizeModifier = gestures.mouseResizeModifier ?? .off
        isApplying = false
        if export() != previous {
            notifyChange()
        }
    }
}

struct TrackpadGestureConflict: Error, Equatable, LocalizedError {
    let fingerCount: Int
    let gesture: TrackpadGestureMode
    let otherGesture: TrackpadGestureMode

    var errorDescription: String? {
        let first = Self.name(for: gesture)
        let second = Self.name(for: otherGesture)
        if gesture == .overview(.open) {
            return "\(first) and \(second) both use a \(fingerCount)-finger upward swipe. Choose different fingers or disable one gesture."
        }
        return "\(first) and \(second) both use a \(fingerCount)-finger gesture. Choose different fingers or disable one gesture."
    }

    private static func name(for gesture: TrackpadGestureMode) -> String {
        switch gesture {
        case .columnScroll: "Niri column scrolling"
        case .workspaceSwitch: "workspace switching"
        case .overview: "Overview"
        case .windowMove: "window moving"
        case .windowResize: "window resizing"
        }
    }
}

enum GestureSettingsValidation {
    static func validate(_ export: SettingsExport, monitorProvider: () -> [Monitor]) throws {
        guard export.gestures.overviewGestureEnabled == true || export.gestures.windowMoveEnabled == true
            || export.gestures.windowResizeEnabled == true else { return }
        if let conflict = conflict(
            gestures: export.gestures,
            monitors: export.gestures.overviewGestureEnabled == true ? monitorProvider() : []
        ) {
            throw conflict
        }
    }

    static func conflict(
        gestures: SettingsExport.Gestures,
        monitors: [Monitor]
    ) -> TrackpadGestureConflict? {
        let config = TrackpadGestureIntent.Config(
            columnScrollEnabled: gestures.scrollEnabled,
            columnScrollFingerCount: gestures.fingerCount.rawValue,
            workspaceSwipeEnabled: gestures.workspaceSwipeEnabled,
            workspaceSwipeFingerCount: gestures.workspaceSwipeFingerCount.rawValue,
            workspaceSwipeAxis: gestures.workspaceSwipeAxis,
            overviewAction: gestures.overviewGestureEnabled == true ? .open : nil,
            overviewFingerCount: (gestures.overviewGestureFingerCount ?? .four).rawValue,
            windowMoveEnabled: gestures.windowMoveEnabled ?? false,
            windowMoveFingerCount: (gestures.windowMoveFingerCount ?? .four).rawValue,
            windowResizeEnabled: gestures.windowResizeEnabled ?? false,
            windowResizeFingerCount: (gestures.windowResizeFingerCount ?? .three).rawValue
        )
        for (enabled, mode, fingers) in [
            (config.windowMoveEnabled, TrackpadGestureMode.windowMove, config.windowMoveFingerCount),
            (config.windowResizeEnabled, .windowResize, config.windowResizeFingerCount)
        ] where enabled {
            if let other = TrackpadGestureIntent.windowGestureConflict(config, mode: mode) {
                return TrackpadGestureConflict(fingerCount: fingers, gesture: mode, otherGesture: other)
            }
        }
        guard gestures.overviewGestureEnabled == true else { return nil }
        if let other = TrackpadGestureIntent.overviewConflict(config, columnScrollAxis: nil) {
            return TrackpadGestureConflict(
                fingerCount: config.overviewFingerCount,
                gesture: .overview(.open),
                otherGesture: other
            )
        }
        for _ in monitors {
            if let other = TrackpadGestureIntent.overviewConflict(
                config,
                columnScrollAxis: .horizontal
            ) {
                return TrackpadGestureConflict(
                    fingerCount: config.overviewFingerCount,
                    gesture: .overview(.open),
                    otherGesture: other
                )
            }
        }
        return nil
    }
}

enum GestureFingerCount: Int, CaseIterable, Codable {
    case two = 2
    case three = 3
    case four = 4

    var displayName: String {
        switch self {
        case .two: "2 Fingers"
        case .three: "3 Fingers"
        case .four: "4 Fingers"
        }
    }
}

enum ThreeOrFourFingerCount: Int, Codable, CaseIterable {
    case three = 3
    case four = 4
}

enum TrackpadScrollStyle: String, CaseIterable, Codable, Identifiable {
    case snap
    case momentum

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .snap: "Snap to Columns"
        case .momentum: "Momentum"
        }
    }
}

enum WorkspaceSwipeAxis: String, CaseIterable, Codable, Identifiable {
    case horizontal
    case vertical

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .horizontal: "Horizontal"
        case .vertical: "Vertical"
        }
    }
}

enum WorkspaceSwipeEdgeBehavior: String, CaseIterable, Codable, Identifiable {
    case cycle
    case none
    case onePast

    var id: String {
        rawValue
    }
}

enum WorkspaceSlideDirection: String, CaseIterable, Codable, Identifiable {
    case swipe
    case horizontal
    case vertical

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .swipe: "Match Trackpad Swipe"
        case .horizontal: "Horizontal"
        case .vertical: "Vertical"
        }
    }

    var fixedAxis: WorkspaceSwipeAxis? {
        switch self {
        case .swipe: nil
        case .horizontal: .horizontal
        case .vertical: .vertical
        }
    }
}
