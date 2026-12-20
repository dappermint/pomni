// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

extension EnvironmentValues {
    @Entry var pomniMonitor: Monitor.ID?
}

private struct PomniPopover<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let readings: PomniReadings.Demand
    @ViewBuilder let panel: () -> Panel
    @Environment(PomniShellRuntime.self) private var runtime: PomniShellRuntime?
    @Environment(\.pomniMonitor) private var monitor
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .popover(isPresented: $isPresented, content: panel)
            .onChange(of: isPresented) { _, open in
                runtime?.setPopup(id, on: open ? monitor : nil, readings: readings)
            }
            .onDisappear { runtime?.setPopup(id, on: nil) }
    }
}

extension View {
    func pomniPopover(
        isPresented: Binding<Bool>, readings: PomniReadings.Demand = .init(),
        @ViewBuilder panel: @escaping () -> some View
    ) -> some View {
        modifier(PomniPopover(isPresented: isPresented, readings: readings, panel: panel))
    }
}
