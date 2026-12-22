// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
final class WorkspaceBarInstance {
    let monitorId: Monitor.ID
    private let measurementView: NSHostingView<WorkspaceBarMeasurementView>
    let model: WorkspaceBarModel

    let pomniIsland = PomniIslandHost()
    var primary: WorkspaceBarIslandPanel
    var secondary: WorkspaceBarIslandPanel?
    var monitor: Monitor
    private var measuredLengths: [WorkspaceBarMeasurementKey: CGFloat] = [:]
    weak var statsAnchorView: NSView?
    var screenDisplayId: CGDirectDisplayID?

    init(
        monitor: Monitor,
        primary: WorkspaceBarIslandPanel,
        measurementView: NSHostingView<WorkspaceBarMeasurementView>,
        model: WorkspaceBarModel,
        screenDisplayId: CGDirectDisplayID?
    ) {
        monitorId = monitor.id
        self.monitor = monitor
        self.primary = primary
        self.measurementView = measurementView
        self.model = model
        self.screenDisplayId = screenDisplayId
    }

    private struct WorkspaceBarMeasurementKey: Hashable {
        let slice: WorkspaceBarIslandSlice
        let showsSystemStatsButton: Bool
    }

    struct SplitLayoutResult {
        let layout: WorkspaceBarSplitLayout
        let primaryShowsSystemStatsButton: Bool
        let secondaryShowsSystemStatsButton: Bool
    }

    func splitLayout(
        geometry: WorkspaceBarGeometry,
        snapshot: WorkspaceBarSnapshot,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> SplitLayoutResult? {
        guard resolved.notchMode.isSplit,
              snapshot.items.contains(where: \.isFocused)
        else {
            return nil
        }
        let hasSecondaryContent = !WorkspaceBarIslandSlice.secondary.items(in: snapshot).isEmpty
        let activeShowsSystemStatsButton = snapshot.showSystemStatsButton && !hasSecondaryContent
        let secondaryShowsSystemStatsButton = snapshot.showSystemStatsButton && hasSecondaryContent
        guard let layout = geometry.splitFrame(
            activeWidth: measuredLength(
                for: snapshot,
                slice: .active,
                showsSystemStatsButton: activeShowsSystemStatsButton
            ),
            secondaryWidth: hasSecondaryContent
                ? measuredLength(
                    for: snapshot,
                    slice: .secondary,
                    showsSystemStatsButton: secondaryShowsSystemStatsButton
                )
                : nil,
            monitor: monitor,
            resolved: resolved
        ) else {
            return nil
        }
        return SplitLayoutResult(
            layout: layout,
            primaryShowsSystemStatsButton: activeShowsSystemStatsButton,
            secondaryShowsSystemStatsButton: secondaryShowsSystemStatsButton
        )
    }

    func measuredLength(
        for snapshot: WorkspaceBarSnapshot,
        slice: WorkspaceBarIslandSlice,
        showsSystemStatsButton: Bool
    ) -> CGFloat {
        let key = WorkspaceBarMeasurementKey(
            slice: slice,
            showsSystemStatsButton: showsSystemStatsButton
        )
        if let cached = measuredLengths[key] {
            return cached
        }
        let length = uncachedMeasuredLength(
            for: snapshot,
            slice: slice,
            showsSystemStatsButton: showsSystemStatsButton
        )
        measuredLengths[key] = length
        return length
    }

    private func uncachedMeasuredLength(
        for snapshot: WorkspaceBarSnapshot,
        slice: WorkspaceBarIslandSlice,
        showsSystemStatsButton: Bool
    ) -> CGFloat {
        measurementView.rootView = WorkspaceBarMeasurementView(
            snapshot: snapshot,
            slice: slice,
            showsSystemStatsButton: showsSystemStatsButton
        )
        measurementView.layoutSubtreeIfNeeded()
        return snapshot.orientation.isVertical ? measurementView.fittingSize.height : measurementView.fittingSize.width
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        primary.panel.appearance = appearance
        primary.hostingView.appearance = appearance
        secondary?.panel.appearance = appearance
        secondary?.hostingView.appearance = appearance
        measurementView.appearance = appearance
    }

    func updateSnapshot(_ snapshot: WorkspaceBarSnapshot) {
        if model.snapshot != snapshot {
            model.snapshot = snapshot
            measuredLengths = [:]
        }
        if let presented = model.presentedWindowList,
           !snapshot.items.contains(where: { item in
               item.windows.contains { $0.id == presented && $0.windowCount > 1 }
           })
        {
            model.presentedWindowList = nil
        }
    }

    func refreshAppearance(resolved: ResolvedBarSettings) {
        let current = model.snapshot
        let snapshot = WorkspaceBarSnapshot(
            projection: current.projection,
            showLabels: current.showLabels,
            layout: current.layout,
            focus: current.focus,
            showSystemStatsButton: current.showSystemStatsButton,
            backgroundOpacity: current.backgroundOpacity,
            inactiveIconOpacity: current.inactiveIconOpacity,
            transparentBackground: current.transparentBackground,
            solidBlackBackground: current.solidBlackBackground,
            showItemBackgrounds: current.showItemBackgrounds,
            showAccentHighlights: current.showAccentHighlights,
            barHeight: current.barHeight,
            accentColor: resolved.accentColor,
            textColor: resolved.textColor,
            orientation: current.orientation,
            secureInputActive: current.secureInputActive
        )

        if snapshot != current {
            model.snapshot = snapshot
        }
    }

    func updateMonitor(_ monitor: Monitor, screen: NSScreen?) -> Bool {
        let nextScreenDisplayId = screen?.displayId

        if let currentScreenDisplayId = screenDisplayId,
           nextScreenDisplayId != currentScreenDisplayId
        {
            return false
        }

        if nextScreenDisplayId == nil, screenDisplayId != nil {
            return false
        }

        self.monitor = monitor
        screenDisplayId = nextScreenDisplayId
        primary.panel.targetScreen = screen
        secondary?.panel.targetScreen = screen

        return true
    }

    func applyPanelSettings(resolved: ResolvedBarSettings) {
        primary.applySettings(resolved: resolved, monitor: monitor)
        secondary?.applySettings(resolved: resolved, monitor: monitor)
    }

    func surfaceId() -> String {
        "workspace-bar-\(String(describing: monitorId))"
    }

    func secondarySurfaceId() -> String {
        "workspace-bar-secondary-\(String(describing: monitorId))"
    }

    static let surfacePolicy = SurfacePolicy(
        kind: .workspaceBar,
        hitTestPolicy: .interactive,
        capturePolicy: .included,
        suppressesManagedFocusRecovery: false
    )
}
