// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

extension WorkspaceBarManager {
    @discardableResult
    func focusBar() -> Bool {
        let preferred = controller?.interactionWorkspaceProjection().monitor?.id
        let available = barsByMonitor.values.filter {
            $0.primary.panel.isVisible || autoHideState.isVisible(on: $0.monitorId) != nil
        }
        guard let instance = available.first(where: { $0.monitorId == preferred }) ?? available.first else {
            return false
        }

        let panel = instance.primary.panel
        if panel.isKeyWindow { return true }
        guard !panel.hasPresentedSheet else { return false }
        let previous = NSApp.keyWindow
        let responder = previous?.firstResponder
        let hidden = !panel.isVisible
        if hidden {
            autoHideDelays.cancel(instance.monitorId)
            autoHideState.setRevealed(true, for: instance.monitorId)
            applyVisibility(true, on: instance.monitorId)
        }

        focus(panel, in: instance) { [weak previous, weak responder] in
            guard let previous, previous.isVisible else { return }
            previous.makeKey()
            if let responder { previous.makeFirstResponder(responder) }
        }
        if hidden { controller?.requestWorkspaceBarRefresh() }
        return panel.isKeyWindow
    }

    private func focus(_ panel: WorkspaceBarPanel, in instance: WorkspaceBarInstance, restore: @escaping () -> Void) {
        panel.acceptsDeclaredFocus = true
        SurfaceCoordinator.shared.setManagedFocusRecoverySuppressed(true, for: panel)
        panel.onBlur = { [weak self, weak panel] in
            guard let panel else { return }
            panel.navigationHandler = nil
            panel.onBlur = nil
            panel.acceptsDeclaredFocus = false
            panel.makeFirstResponder(nil)
            SurfaceCoordinator.shared.setManagedFocusRecoverySuppressed(false, for: panel)
            self?.refreshAutoHide()
        }
        panel.navigationHandler = { [weak self, weak panel, weak instance] command in
            guard let self, let panel, let instance else { return }
            switch command {
            case .next:
                panel.selectNextKeyView(nil)
            case .previous:
                panel.selectPreviousKeyView(nil)
            case let .section(backwards):
                let panels = [instance.primary.panel, instance.secondary?.panel, instance.pomniIsland.panel]
                    .compactMap { $0 }.filter(\.isVisible)
                guard panels.count > 1, let index = panels.firstIndex(of: panel) else {
                    if backwards { panel.selectPreviousKeyView(nil) } else { panel.selectNextKeyView(nil) }
                    return
                }
                let next = (index + (backwards ? -1 : 1) + panels.count) % panels.count
                focus(panels[next], in: instance, restore: restore)
            case .escape:
                panel.resignKey()
                restore()
            }
        }
        panel.makeKey()
        guard panel.isKeyWindow else {
            panel.onBlur?()
            return
        }
        panel.recalculateKeyViewLoop()
        if let first = panel.contentView?.nextValidKeyView {
            panel.makeFirstResponder(first)
        }
        refreshAutoHide()
    }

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
