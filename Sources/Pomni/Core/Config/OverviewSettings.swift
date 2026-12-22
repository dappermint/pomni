// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import Observation

@MainActor @Observable
final class OverviewSettings {
    private nonisolated static let defaults = SettingsExport.Overview.defaults()
    @ObservationIgnored var onChange: (() -> Void)?

    var enabled = OverviewSettings.defaults.enabled ?? true {
        didSet { onChange?() }
    }

    var zoom = OverviewSettings.defaults.zoom {
        didSet { onChange?() }
    }

    var invertScrollDirection = false {
        didSet { onChange?() }
    }

    var mouseScrollSpeed = 1.0 {
        didSet { onChange?() }
    }

    var mouseButton: Int64? {
        didSet { onChange?() }
    }

    var backdropColor = OverviewSettings.defaults.backdrop {
        didSet { onChange?() }
    }

    var normalBorderColor = OverviewSettings.defaults.windowBorders.normal {
        didSet { onChange?() }
    }

    var hoveredBorderColor = OverviewSettings.defaults.windowBorders.hovered {
        didSet { onChange?() }
    }

    var selectedBorderColor = OverviewSettings.defaults.windowBorders.selected {
        didSet { onChange?() }
    }

    func export() -> SettingsExport.Overview {
        SettingsExport.Overview(
            enabled: enabled,
            zoom: zoom,
            backdrop: backdropColor,
            windowBorders: SettingsExport.OverviewWindowBorders(
                normal: normalBorderColor,
                hovered: hoveredBorderColor,
                selected: selectedBorderColor
            ),
            invertScrollDirection: invertScrollDirection,
            mouseScrollSpeed: mouseScrollSpeed,
            mouseButton: mouseButton
        )
    }

    func apply(_ values: SettingsExport.Overview, baseline: SettingsExport.Overview) {
        enabled = values.enabled ?? baseline.enabled ?? true
        zoom = Self.validatedZoom(values.zoom)
        invertScrollDirection = values.invertScrollDirection ?? false
        mouseScrollSpeed = Self.validatedMouseScrollSpeed(values.mouseScrollSpeed ?? 1)
        mouseButton = values.mouseButton
        backdropColor = Self.validatedColor(values.backdrop, default: baseline.backdrop)
        normalBorderColor = Self.validatedColor(
            values.windowBorders.normal,
            default: baseline.windowBorders.normal
        )
        hoveredBorderColor = Self.validatedColor(
            values.windowBorders.hovered,
            default: baseline.windowBorders.hovered
        )
        selectedBorderColor = Self.validatedColor(
            values.windowBorders.selected,
            default: baseline.windowBorders.selected
        )
    }

    private static func validatedZoom(_ value: Double) -> Double {
        guard value.isFinite else { return defaults.zoom }
        return min(1.5, max(0.5, value))
    }

    nonisolated static func validatedMouseScrollSpeed(_ value: Double) -> Double {
        value.isFinite ? min(2, max(0.05, value)) : 1
    }

    private static func validatedColor(_ color: SettingsColor, default defaultColor: SettingsColor) -> SettingsColor {
        SettingsColor(
            red: validatedColorComponent(color.red, default: defaultColor.red),
            green: validatedColorComponent(color.green, default: defaultColor.green),
            blue: validatedColorComponent(color.blue, default: defaultColor.blue),
            alpha: validatedColorComponent(color.alpha, default: defaultColor.alpha)
        )
    }

    private static func validatedColorComponent(_ value: Double, default defaultValue: Double) -> Double {
        guard value.isFinite else { return defaultValue }
        return min(1.0, max(0.0, value))
    }
}

enum OverviewInputSettingsError: Error, LocalizedError {
    case unsupportedButton
    case usedByHotkey
    case usedByOverview

    var errorDescription: String? {
        switch self {
        case .unsupportedButton:
            "Overview supports the middle button and mouse buttons 3–5."
        case .usedByHotkey:
            "This mouse button is assigned to a hotkey. Clear that hotkey or choose another button."
        case .usedByOverview:
            "This mouse button toggles Overview. Unassign it in Overview settings first or choose another button."
        }
    }
}

enum OverviewInputSettingsValidation {
    static let mouseButtons: ClosedRange<Int64> = 2 ... 5

    static func validate(
        mouseButton: Int64?,
        hotkeyBindings: [HotkeyBinding]
    ) throws {
        guard let mouseButton else { return }
        guard mouseButtons.contains(mouseButton) else { throw OverviewInputSettingsError.unsupportedButton }
        guard !hotkeyMouseButtons(hotkeyBindings).contains(mouseButton) else {
            throw OverviewInputSettingsError.usedByHotkey
        }
    }

    static func validate(
        hotkeyTrigger: HotkeyTrigger,
        overviewMouseButton: Int64?
    ) throws {
        guard let button = hotkeyTrigger.mouseButtonBinding?.button else { return }
        guard overviewMouseButton != button else { throw OverviewInputSettingsError.usedByOverview }
    }

    static func hotkeyMouseButtons(_ bindings: [HotkeyBinding]) -> Set<Int64> {
        Set(bindings.compactMap { $0.binding.mouseButtonBinding?.button })
    }

    static func buttonLabel(_ button: Int64) -> String {
        button == 2 ? "Middle Button" : "Mouse Button \(button)"
    }
}

extension SettingsStore {
    func setOverviewMouseButton(_ button: Int64?) throws {
        try OverviewInputSettingsValidation.validate(
            mouseButton: button,
            hotkeyBindings: hotkeyBindings
        )
        overview.mouseButton = button
    }

    func validateHotkeyTrigger(_ trigger: HotkeyTrigger) throws {
        try OverviewInputSettingsValidation.validate(
            hotkeyTrigger: trigger,
            overviewMouseButton: overview.mouseButton
        )
    }
}
