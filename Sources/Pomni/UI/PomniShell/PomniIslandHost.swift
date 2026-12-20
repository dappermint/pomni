// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
final class PomniIslandHost {
    private(set) var panel: WorkspaceBarPanel?
    private var hosting: NSHostingView<PomniIslandView>?
    private var lastLayout: WorkspaceBarLayout?
    private var lastFocus: PomniFocus?

    static func frame(size: CGSize, visible: CGRect, topBarBottom: CGFloat?) -> CGRect {
        let width = min(size.width.rounded(.up), max(0, visible.width - 16))
        let top = min(visible.maxY, topBarBottom ?? visible.maxY) - 6
        return CGRect(
            x: (visible.midX - width / 2).rounded(),
            y: max(visible.minY, top - size.height.rounded(.up)),
            width: width,
            height: size.height.rounded(.up)
        )
    }

    func apply(_ bar: DesiredBarSurface, topBarBottom: CGFloat?, runtime: PomniShellRuntime) {
        guard bar.visible, let layout = bar.snapshot.layout, let island = layout.island else {
            close()
            return
        }
        let panel = panel ?? makePanel(for: bar.monitor)
        panel.targetScreen = NSScreen.screens.first { $0.displayId == bar.monitor.displayId }
        let focus = bar.snapshot.focus
        if lastLayout != layout || lastFocus != focus {
            let root = PomniIslandView(
                island: island,
                layout: layout,
                focus: focus,
                runtime: runtime,
                monitor: bar.monitor.id
            )
            if let hosting {
                hosting.rootView = root
            } else {
                let view = NSHostingView(rootView: root)
                panel.contentView = view
                hosting = view
            }
            lastLayout = layout
            lastFocus = focus
        }
        guard let hosting else { return }
        let frame = Self.frame(size: hosting.fittingSize, visible: bar.monitor.visibleFrame, topBarBottom: topBarBottom)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func close() {
        guard let panel else { return }
        SurfaceCoordinator.shared.unregister(window: panel)
        panel.orderOut(nil)
        panel.close()
        self.panel = nil
        hosting = nil
        lastLayout = nil
        lastFocus = nil
    }

    private func makePanel(for monitor: Monitor) -> WorkspaceBarPanel {
        let window = WorkspaceBarPanel.defaultPanel()
        window.level = .statusBar
        window.hasShadow = true
        SurfaceCoordinator.shared.register(
            window: window, id: "pomni-island-\(monitor.id.displayIdentifier)",
            policy: WorkspaceBarInstance.surfacePolicy
        )
        panel = window
        return window
    }
}

@MainActor
struct PomniIslandView: View {
    let island: PomniIsland
    let layout: WorkspaceBarLayout
    let focus: PomniFocus
    let runtime: PomniShellRuntime
    let monitor: Monitor.ID
    @State private var expanded = false

    var body: some View {
        HStack(spacing: layout.spacing ?? 8) {
            ForEach(island.items, id: \.self) { name in
                if let widget = layout.widget(name) {
                    PomniWidgetView(
                        widget: widget,
                        layout: layout,
                        focus: focus,
                        foreground: layout.color("foreground") ?? .white,
                        height: 22
                    )
                }
            }
            if let items = island.expanded {
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                        .foregroundStyle(layout.color("accent") ?? .white)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceBarButtonStyle())
                .accessibilityLabel(expanded ? "Collapse island" : "Expand island")
                .help(expanded ? "Collapse island" : "Expand island")
                .pomniPopover(isPresented: $expanded, readings: .init(items: items, layout: layout)) {
                    PomniDrawer(items: items, layout: layout, focus: focus)
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 5)
        .background(layout.color("background") ?? .black, in: Capsule())
        .environment(runtime)
        .environment(\.pomniMonitor, monitor)
        .onChange(of: layout) { expanded = false }
    }
}
