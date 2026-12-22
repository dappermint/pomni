// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniIPC

struct SettingsExport: Equatable {
    var hotkeysEnabled: Bool
    var focus: Focus
    var mouseWarp: MouseWarp
    var routing: Routing
    var monitorRanking: [OutputId]
    var gaps: Gaps

    var niri: Niri

    var workspaceConfigurations: [WorkspaceConfiguration]

    var overview: Overview
    var workspaceAutoBackAndForth = false
    var workspaceSwitchWrapAround = true
    var restoreReopenedAppWindows = false

    var hotkeyBindings: [HotkeyBinding]
    var hyperKeyModifiers: HyperKeyModifiers

    var workspaceBar: WorkspaceBar
    var pomniShell: PomniShell?
    var monitorBarSettings: [MonitorBarSettings]

    var appRules: [AppRule]
    var monitorNiriSettings: [MonitorNiriSettings]

    var monitorGapSettings: [MonitorGapSettings]

    var preventSleepEnabled: Bool
    var tileSettingsWindow = false
    var ipcEnabled: Bool
    var gestures: Gestures
    var statusBar: StatusBar
    var hiddenBar: HiddenBar
    var animationsEnabled: Bool
    var animationSpeed: Double
    var slideWorkspaceSwitches = false
    var workspaceSlideDirection = WorkspaceSlideDirection.swipe
    var showSecureInputExplanation = true

    var tabRailAppIcons = false
    var tabRailMode = TabRailMode.reserved

    struct Focus: Codable, Equatable {
        var clickFocusWithoutScrolling: Bool = false
        var raiseOnMouseFocus: Bool
        var lockModifier: FocusLockModifier
        var moveMouseToFocusedWindow: Bool
        var followsWindowToMonitor: Bool
        var crossesMonitorAtEdge: Bool
        var moveCrossesMonitorAtEdge: Bool
    }

    struct MouseWarp: Codable, Equatable {
        var margin: Int
        var enabled: Bool
        var constrainToArrangement: Bool
        var crossingAlignment: MouseWarpAlignment
    }

    struct Routing: Codable, Equatable {
        var mode: MonitorRoutingMode
        var arrangements: [MonitorArrangement]
    }

    struct Gaps: Codable, Equatable {
        var size: Double
        var fullscreenUsesOuterGaps: Bool
        var outer: OuterGaps
    }

    struct OuterGaps: Codable, Equatable {
        var left: Double
        var right: Double
        var top: Double
        var bottom: Double
    }

    struct Niri: Codable, Equatable {
        var visibleContainerCount: Int
        var infiniteLoop: Bool
        var centerFocusedColumn: CenterFocusedColumn
        var alwaysCenterSingleColumn: Bool
        var singleWindowFit: SingleWindowFit
        var containerPrimarySpanPresets: [Double]?
        var defaultContainerPrimarySpan: NiriContainerPrimarySpanOverride?
        var edgeGaps: Bool?
        var resizeStepPercent: Int?
        var moveWindowStacksIntoColumn: Bool?
        var allowOverscroll: Bool?
        var overscrollVisibleStripPercent: Int?
        var shrinkToFit: Bool?
        var fitToVisibleContainerCount: Bool?
        var keepExistingWindowWidth: Bool?
        var keepSizeOnUnstack: Bool?
        var keepSizesOnDisplayMove: Bool?
        var keepSizesOnSettingsChange: Bool?
        var keepStripEndsOnScreen: Bool?
    }

    struct Overview: Codable, Equatable {
        var enabled: Bool?
        var zoom: Double
        var backdrop: SettingsColor
        var windowBorders: OverviewWindowBorders
        var invertScrollDirection: Bool?
        var mouseScrollSpeed: Double?
        var mouseButton: Int64?
    }

    struct OverviewWindowBorders: Codable, Equatable {
        var normal: SettingsColor
        var hovered: SettingsColor
        var selected: SettingsColor
    }

    struct Gestures: Codable, Equatable {
        static let defaultMoveSensitivity = 2.0
        static let defaultResizeSensitivity = 1.0
        static let defaultWorkspaceSwipeSensitivity = 1.0

        var scrollEnabled: Bool
        var scrollSensitivity: Double
        var scrollModifierKey: ScrollModifierKey
        var fingerCount: ThreeOrFourFingerCount
        var invertDirection: Bool
        var trackpadScrollStyle: TrackpadScrollStyle
        var workspaceSwipeEnabled: Bool
        var workspaceSwipeFingerCount: GestureFingerCount
        var workspaceSwipeAxis: WorkspaceSwipeAxis
        var workspaceSwipeEdgeBehavior: WorkspaceSwipeEdgeBehavior? = .cycle
        var workspaceSwipeSensitivity: Double? = defaultWorkspaceSwipeSensitivity
        var overviewGestureEnabled: Bool? = false
        var overviewGestureFingerCount: ThreeOrFourFingerCount? = .four
        var windowMoveEnabled: Bool? = false
        var windowMoveFingerCount: GestureFingerCount? = .four
        var windowResizeEnabled: Bool? = false
        var windowResizeFingerCount: GestureFingerCount? = .three
        var windowMoveSensitivity: Double? = defaultMoveSensitivity
        var windowGestureSensitivity: Double? = defaultResizeSensitivity
        var mouseMoveModifier: ModifierChord? = .off
        var mouseResizeModifier: ModifierChord? = .off
        var mouseWheelSensitivity: Double? = 1.0
    }

    struct StatusBar: Codable, Equatable {
        var showWorkspaceName: Bool
        var showAppNames: Bool
        var useWorkspaceId: Bool
        var showIcon: Bool? = true
        var showLayout: Bool? = false
        var enabled: Bool? = true
    }

    struct HiddenBar: Codable, Equatable {
        var enabled: Bool
        var hiddenBundleIDs: [String]
        var nativeMenuBundleIDs: [String]
        var rehideIntervalSeconds: Double
    }
}

extension SettingsExport.MouseWarp {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        margin = try container.decode(Int.self, forKey: .margin)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        constrainToArrangement = try container.decode(Bool.self, forKey: .constrainToArrangement)
        crossingAlignment = try container.decodeIfPresent(MouseWarpAlignment.self, forKey: .crossingAlignment)
            ?? Self.defaults().crossingAlignment
    }
}

extension SettingsExport.Focus {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clickFocusWithoutScrolling = try container.decodeIfPresent(Bool.self, forKey: .clickFocusWithoutScrolling)
            ?? Self.defaults().clickFocusWithoutScrolling
        raiseOnMouseFocus = try container.decode(Bool.self, forKey: .raiseOnMouseFocus)
        lockModifier = try container.decode(FocusLockModifier.self, forKey: .lockModifier)
        moveMouseToFocusedWindow = try container.decode(Bool.self, forKey: .moveMouseToFocusedWindow)
        followsWindowToMonitor = try container.decode(Bool.self, forKey: .followsWindowToMonitor)
        crossesMonitorAtEdge = try container.decode(Bool.self, forKey: .crossesMonitorAtEdge)
        moveCrossesMonitorAtEdge = try container.decode(Bool.self, forKey: .moveCrossesMonitorAtEdge)
    }
}

extension SettingsExport {
    static func defaults() -> SettingsExport {
        SettingsExport(
            hotkeysEnabled: true,
            focus: Focus.defaults(),
            mouseWarp: MouseWarp.defaults(),
            routing: Routing.defaults(),
            monitorRanking: [],
            gaps: Gaps.defaults(),
            niri: Niri.defaults(),
            workspaceConfigurations: BuiltInSettingsDefaults.workspaceConfigurations,
            overview: Overview.defaults(),
            hotkeyBindings: HotkeyBindingRegistry.defaults(),
            hyperKeyModifiers: .default,
            workspaceBar: WorkspaceBar.defaults(),
            monitorBarSettings: [],
            appRules: BuiltInSettingsDefaults.appRules,
            monitorNiriSettings: [],
            monitorGapSettings: [],
            preventSleepEnabled: false,
            ipcEnabled: false,
            gestures: Gestures.defaults(),
            statusBar: StatusBar.defaults(),
            hiddenBar: HiddenBar.defaults(),
            animationsEnabled: true,
            animationSpeed: 1,
            tabRailAppIcons: false,
            tabRailMode: .reserved
        )
    }
}

extension SettingsExport.Focus {
    static func defaults() -> Self {
        Self(
            raiseOnMouseFocus: false,
            lockModifier: .off,
            moveMouseToFocusedWindow: false,
            followsWindowToMonitor: false,
            crossesMonitorAtEdge: false,
            moveCrossesMonitorAtEdge: false
        )
    }
}

extension SettingsExport.MouseWarp {
    static func defaults() -> Self {
        Self(
            margin: 1,
            enabled: true,
            constrainToArrangement: false,
            crossingAlignment: .proportional
        )
    }
}

extension SettingsExport.Routing {
    static func defaults() -> Self {
        Self(
            mode: .macOS,
            arrangements: []
        )
    }
}

extension SettingsExport.Gaps {
    static func defaults() -> Self {
        Self(
            size: 16,
            fullscreenUsesOuterGaps: false,
            outer: SettingsExport.OuterGaps(left: 0, right: 0, top: 0, bottom: 0)
        )
    }
}

extension SettingsExport.Niri {
    static func defaults() -> Self {
        Self(
            visibleContainerCount: 2,
            infiniteLoop: false,
            centerFocusedColumn: .never,
            alwaysCenterSingleColumn: false,
            singleWindowFit: .fullScreen,
            containerPrimarySpanPresets: BuiltInSettingsDefaults.niriContainerPrimarySpanPresets,
            defaultContainerPrimarySpan: 0.5,
            edgeGaps: true,
            resizeStepPercent: BuiltInSettingsDefaults.niriResizeStepPercent,
            moveWindowStacksIntoColumn: true,
            allowOverscroll: false,
            overscrollVisibleStripPercent: 5,
            shrinkToFit: false,
            fitToVisibleContainerCount: false,
            keepExistingWindowWidth: false,
            keepSizeOnUnstack: false,
            keepSizesOnDisplayMove: false,
            keepSizesOnSettingsChange: false,
            keepStripEndsOnScreen: false
        )
    }
}

extension SettingsExport.Overview {
    static func defaults() -> Self {
        Self(
            enabled: true,
            zoom: 1.0,
            backdrop: SettingsColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 0),
            windowBorders: SettingsExport.OverviewWindowBorders(
                normal: SettingsColor(red: 0.3, green: 0.3, blue: 0.35, alpha: 0.5),
                hovered: SettingsColor(red: 0.4, green: 0.6, blue: 1.0, alpha: 1.0),
                selected: SettingsColor(red: 0.3, green: 0.8, blue: 0.4, alpha: 1.0)
            ),
            invertScrollDirection: false,
            mouseScrollSpeed: 1.0
        )
    }
}

extension SettingsExport.Gestures {
    static func defaults() -> Self {
        Self(
            scrollEnabled: true,
            scrollSensitivity: 5.0,
            scrollModifierKey: .optionShift,
            fingerCount: .three,
            invertDirection: true,
            trackpadScrollStyle: .snap,
            workspaceSwipeEnabled: false,
            workspaceSwipeFingerCount: .three,
            workspaceSwipeAxis: .vertical,
            mouseWheelSensitivity: 1.0
        )
    }
}

extension SettingsExport.StatusBar {
    static func defaults() -> Self {
        Self(
            showWorkspaceName: false,
            showAppNames: false,
            useWorkspaceId: false
        )
    }
}

extension SettingsExport.HiddenBar {
    static func defaults() -> Self {
        Self(
            enabled: true,
            hiddenBundleIDs: [],
            nativeMenuBundleIDs: [],
            rehideIntervalSeconds: 5
        )
    }
}

extension SettingsExport {
    struct WorkspaceBar: Codable, Equatable {
        var enabled: Bool
        var showLabels: Bool
        var showFloatingWindows: Bool
        var windowLevel: WorkspaceBarWindowLevel
        var position: WorkspaceBarPosition
        var notchMode: WorkspaceBarNotchMode
        var notchActiveZoneWidth: Double
        var fillLeftOfNotchWidth: WorkspaceBarFillWidth?
        var fullWidth: Bool = false
        var fullWidthNotchMode: WorkspaceBarFullWidthNotchMode = .rightOfNotch
        var fullWidthIgnoresDock = false
        var layout: WorkspaceBarLayout?
        var systemStatsButton: Bool
        var deduplicateAppIcons: Bool
        var hideEmptyWorkspaces: Bool
        var excludedBundleIDs: [String]
        var reserveLayoutSpace: Bool
        var autoHide: Bool = false
        var edgeReveal = true
        var autoHideRevealDelayMilliseconds: Double = 0
        var autoHideHideDelayMilliseconds: Double = 0
        var revealModifier: ModifierChord
        var revealHoldMilliseconds: Double
        var hideInNativeFullscreen: Bool
        var height: Double
        var backgroundOpacity: Double
        var inactiveIconOpacity: Double?
        var transparentBackground: Bool
        var solidBlackBackground: Bool
        var showItemBackgrounds: Bool
        var showAccentHighlights: Bool
        var xOffset: Double
        var yOffset: Double
        var accentColor: SettingsColor?
        var textColor: SettingsColor?
    }
}

extension SettingsExport.WorkspaceBar {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.defaults()
        enabled = try container.decode(Bool.self, forKey: .enabled)
        showLabels = try container.decode(Bool.self, forKey: .showLabels)
        showFloatingWindows = try container.decode(Bool.self, forKey: .showFloatingWindows)
        windowLevel = try container.decode(WorkspaceBarWindowLevel.self, forKey: .windowLevel)
        position = try container.decode(WorkspaceBarPosition.self, forKey: .position)
        notchMode = try container.decode(WorkspaceBarNotchMode.self, forKey: .notchMode)
        notchActiveZoneWidth = try container.decode(Double.self, forKey: .notchActiveZoneWidth)
        fillLeftOfNotchWidth = try container.decodeIfPresent(WorkspaceBarFillWidth.self, forKey: .fillLeftOfNotchWidth)
        fullWidth = try container.decode(.fullWidth, or: defaults.fullWidth)
        fullWidthNotchMode = try container.decode(.fullWidthNotchMode, or: defaults.fullWidthNotchMode)
        fullWidthIgnoresDock = try container.decode(.fullWidthIgnoresDock, or: defaults.fullWidthIgnoresDock)
        layout = try Self.decodeLayout(from: container)
        systemStatsButton = try container.decode(Bool.self, forKey: .systemStatsButton)
        deduplicateAppIcons = try container.decode(Bool.self, forKey: .deduplicateAppIcons)
        hideEmptyWorkspaces = try container.decode(Bool.self, forKey: .hideEmptyWorkspaces)
        excludedBundleIDs = try container.decode([String].self, forKey: .excludedBundleIDs)
        reserveLayoutSpace = try container.decode(Bool.self, forKey: .reserveLayoutSpace)
        autoHide = try container.decode(.autoHide, or: defaults.autoHide)
        edgeReveal = try container.decode(.edgeReveal, or: defaults.edgeReveal)
        autoHideRevealDelayMilliseconds = try container.decode(
            .autoHideRevealDelayMilliseconds,
            or: defaults.autoHideRevealDelayMilliseconds
        )
        autoHideHideDelayMilliseconds = try container.decode(
            .autoHideHideDelayMilliseconds,
            or: defaults.autoHideHideDelayMilliseconds
        )
        revealModifier = try container.decode(ModifierChord.self, forKey: .revealModifier)
        revealHoldMilliseconds = try container.decode(Double.self, forKey: .revealHoldMilliseconds)
        hideInNativeFullscreen = try container.decode(Bool.self, forKey: .hideInNativeFullscreen)
        height = try container.decode(Double.self, forKey: .height)
        backgroundOpacity = try container.decode(Double.self, forKey: .backgroundOpacity)
        inactiveIconOpacity = try container.decodeIfPresent(Double.self, forKey: .inactiveIconOpacity)
        transparentBackground = try container.decode(.transparentBackground, or: defaults.transparentBackground)
        solidBlackBackground = try container.decode(.solidBlackBackground, or: defaults.solidBlackBackground)
        showItemBackgrounds = try container.decode(.showItemBackgrounds, or: defaults.showItemBackgrounds)
        showAccentHighlights = try container.decode(.showAccentHighlights, or: defaults.showAccentHighlights)
        xOffset = try container.decode(Double.self, forKey: .xOffset)
        yOffset = try container.decode(Double.self, forKey: .yOffset)
        accentColor = try container.decodeIfPresent(SettingsColor.self, forKey: .accentColor)
        textColor = try container.decodeIfPresent(SettingsColor.self, forKey: .textColor)
    }

    private static func decodeLayout(from container: KeyedDecodingContainer<CodingKeys>) throws -> WorkspaceBarLayout? {
        let layout = try container.decodeIfPresent(WorkspaceBarLayout.self, forKey: .layout)
        if layout?.theme != nil {
            throw DecodingError.dataCorruptedError(
                forKey: .layout, in: container, debugDescription: "Named themes belong in pomniShell.profiles."
            )
        }
        return layout
    }

    static func defaults() -> Self {
        Self(
            enabled: true,
            showLabels: true,
            showFloatingWindows: false,
            windowLevel: .popup,
            position: .overlappingMenuBar,
            notchMode: .moveBelowMenuBar,
            notchActiveZoneWidth: 180,
            systemStatsButton: false,
            deduplicateAppIcons: false,
            hideEmptyWorkspaces: false,
            excludedBundleIDs: [],
            reserveLayoutSpace: false,
            autoHide: false,
            revealModifier: .off,
            revealHoldMilliseconds: 200,
            hideInNativeFullscreen: false,
            height: 24.0,
            backgroundOpacity: 0.1,
            inactiveIconOpacity: nil,
            transparentBackground: false,
            solidBlackBackground: false,
            showItemBackgrounds: true,
            showAccentHighlights: true,
            xOffset: 0.0,
            yOffset: 0.0,
            accentColor: nil,
            textColor: nil
        )
    }
}

@MainActor
extension SettingsExport.WorkspaceBar {
    static func normalizedExcludedBundleIDs(_ bundleIDs: [String]) -> Set<String> {
        var normalized: Set<String> = []
        normalized.reserveCapacity(bundleIDs.count)
        for rawBundleID in bundleIDs {
            let bundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundleID.isEmpty,
                  !normalized.contains(where: {
                      $0.caseInsensitiveCompare(bundleID) == .orderedSame
                  })
            else {
                continue
            }
            normalized.insert(bundleID)
        }
        return normalized
    }

    static func sortedExcludedBundleIDs(_ bundleIDs: Set<String>) -> [String] {
        bundleIDs.sorted { lhs, rhs in
            let order = lhs.caseInsensitiveCompare(rhs)
            return order == .orderedSame ? lhs < rhs : order == .orderedAscending
        }
    }
}

extension KeyedDecodingContainer {
    fileprivate func decode<Value: Decodable>(_ key: Key, or fallback: Value) throws -> Value {
        try decodeIfPresent(Value.self, forKey: key) ?? fallback
    }
}

enum BuiltInSettingsDefaults {
    static let niriResizeStepPercent = 5

    static let niriContainerPrimarySpanPresets: [Double] = [
        0.33333333333333331,
        0.5,
        0.66666666666666663
    ]

    static let workspaceConfigurations: [WorkspaceConfiguration] = [
        WorkspaceConfiguration(
            id: uuid("AD36F001-C57E-41A5-AC1D-DF5249D007F0"),
            name: "1",
            monitorAssignment: .main
        ),
        WorkspaceConfiguration(
            id: uuid("454CECD4-5E9D-4ED1-95D7-979D48817F5F"),
            name: "2",
            monitorAssignment: .main
        ),
        WorkspaceConfiguration(
            id: uuid("BEB842B5-E894-4791-9FD1-397C3CDD3538"),
            name: "3",
            monitorAssignment: .main
        ),
        WorkspaceConfiguration(
            id: uuid("248AA883-2261-4D45-943C-79C0E46A232B"),
            name: "4",
            monitorAssignment: .main
        ),
        WorkspaceConfiguration(
            id: uuid("8B8C45D6-CE9E-41D9-BD50-BE4989D5E3DE"),
            name: "5",
            monitorAssignment: .main
        ),
        WorkspaceConfiguration(
            id: uuid("5953F2BF-A378-4266-91B2-287174C4FA4D"),
            name: "6",
            displayName: "\u{2764}\u{FE0F}",
            monitorAssignment: .secondary
        ),
        WorkspaceConfiguration(
            id: uuid("A7D5E104-6985-4516-8ED5-07F144F2A33D"),
            name: "7",
            displayName: "\u{1F680}",
            monitorAssignment: .secondary
        ),
        WorkspaceConfiguration(
            id: uuid("0E18F6B0-345A-4078-8B21-33641F07A861"),
            name: "8",
            monitorAssignment: .main
        ),
        WorkspaceConfiguration(
            id: uuid("8D4D711C-2B2F-4FEC-86BF-FA952037738A"),
            name: "9",
            monitorAssignment: .main
        )
    ]

    static let appRules: [AppRule] = [
        AppRule(
            id: uuid("6A31F08A-4051-4354-B439-42F4C71894A3"),
            bundleId: "com.openai.codex",
            minWidth: 800,
            minHeight: 600
        ),
        AppRule(
            id: uuid("4BA546DA-2875-4BEF-B13F-1539E833B1A0"),
            bundleId: "com.eltima.cmd1.pro.mas",
            minWidth: 950,
            minHeight: 550
        ),
        AppRule(
            id: uuid("486CEFA6-69AA-4A3C-AF27-BCD38F4F138B"),
            bundleId: "com.google.Chrome",
            minWidth: 500,
            minHeight: 375
        ),
        AppRule(
            id: uuid("979F05F4-FFA2-4EDD-B23F-08A9944C759F"),
            bundleId: "dev.zed.Zed",
            minWidth: 360,
            minHeight: 240
        ),
        AppRule(
            id: uuid("81426D13-C1A5-475E-AFBC-00BBA05042D0"),
            bundleId: "com.apple.Safari",
            minWidth: 574,
            minHeight: 220
        ),
        AppRule(
            id: uuid("1CF39647-F30D-4E76-9686-79B551F1B094"),
            bundleId: "app.zen-browser.zen",
            minWidth: 500,
            minHeight: 495
        ),
        AppRule(
            id: uuid("005C00D3-F665-47F8-BDAE-D80790E9E46B"),
            bundleId: "org.mozilla.firefox",
            minWidth: 500,
            minHeight: 120
        ),
        AppRule(
            id: uuid("C21156B1-0224-4998-97E3-8F4FA65B9F3B"),
            bundleId: "company.thebrowser.dia",
            minWidth: 500,
            minHeight: 420
        ),
        AppRule(
            id: uuid("2DE9390B-0DB4-4D0C-9ABA-06F76F1D4EA9"),
            bundleId: "com.spotify.client",
            minWidth: 800,
            minHeight: 600
        ),
        AppRule(
            id: uuid("AF752D95-8497-4844-BE20-4C93E73BAEF2"),
            bundleId: "com.hnc.Discord",
            minWidth: 800,
            minHeight: 500
        ),
        AppRule(
            id: uuid("7876C9EF-437E-4D4F-9C27-B1B02F4AABCE"),
            bundleId: "com.mitchellh.ghostty",
            minWidth: 90,
            minHeight: 48
        ),
        AppRule(
            id: uuid("8ECAB78B-BCDD-4245-BC25-1609A49B1C86"),
            bundleId: "com.microsoft.Outlook",
            minWidth: 930,
            minHeight: 650
        ),
        AppRule(
            id: uuid("552FB77D-BF0E-4737-90A6-B5BC6986C579"),
            bundleId: "com.apple.MobileSMS",
            minWidth: 660,
            minHeight: 320
        )
    ]

    private static func uuid(_ value: String) -> UUID {
        guard let uuid = UUID(uuidString: value) else {
            fatalOffMain("Invalid built-in settings UUID: \(value)")
        }
        return uuid
    }
}
