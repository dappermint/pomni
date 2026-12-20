// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

extension WorkspaceBarManager {
    func updateNotificationBadgeTargets(_ bars: [DesiredBarSurface]) {
        guard let controller else { return }
        let settings = controller.settings.workspaceBar
        guard settings.notificationBadges != .off, controller.hasStartedServices, settings.enabled else {
            if notificationBadges.mode != .off {
                notificationBadges.configure(
                    mode: .off, interval: settings.notificationBadgeRefreshIntervalSeconds, bundleIDs: []
                )
            }
            return
        }

        var targets: Set<String> = []
        for monitor in controller.workspaceManager.monitors where settings.resolved(for: monitor).enabled {
            guard let bar = bars.first(where: { $0.monitor.id == monitor.id }) else { continue }
            let snapshot = bar.visible ? barsByMonitor[monitor.id]?.model.snapshot ?? bar.snapshot : bar.snapshot
            for item in snapshot.items {
                targets.formUnion(item.tiledWindows.lazy.compactMap(\.bundleId))
                targets.formUnion(item.floatingWindows.lazy.compactMap(\.bundleId))
            }
            for scratchpad in snapshot.scratchpads where scratchpad.presentation == .expanded {
                let icons = scratchpad.windows.prefix(WorkspaceBarScratchpadLayout.maximumVisibleAppIcons)
                targets.formUnion(icons.lazy.compactMap(\.bundleId))
            }
        }
        notificationBadges.configure(
            mode: settings.notificationBadges,
            interval: settings.notificationBadgeRefreshIntervalSeconds,
            bundleIDs: targets
        )
    }
}
