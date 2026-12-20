// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

extension WorkspaceBarManager {
    func statsAnchor(on monitorId: Monitor.ID) -> CGPoint? {
        guard let view = barsByMonitor[monitorId]?.statsAnchorView,
              let window = view.window, window.isVisible else { return nil }
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    func isWorkspaceBarWindow(_ window: NSWindow) -> Bool {
        barsByMonitor.values.contains {
            $0.primary.panel === window || $0.secondary?.panel === window || $0.pomniIsland.panel === window
        }
    }

    func islandContext(
        for panel: WorkspaceBarPanel
    ) -> (instance: WorkspaceBarInstance, island: WorkspaceBarIslandPanel)? {
        for instance in barsByMonitor.values {
            if instance.primary.panel === panel {
                return (instance, instance.primary)
            }
            if let secondary = instance.secondary, secondary.panel === panel {
                return (instance, secondary)
            }
        }
        return nil
    }

    func islandContexts(
        on monitorId: Monitor.ID
    ) -> [(instance: WorkspaceBarInstance, island: WorkspaceBarIslandPanel)] {
        guard let instance = barsByMonitor[monitorId] else { return [] }
        return [(instance, instance.primary)] + (instance.secondary.map { [(instance, $0)] } ?? [])
    }
}
