// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct MonitorSettingsTab: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    let navigation: SettingsNavigationModel

    @State private var selectedMonitor: Monitor.ID?
    @State private var connectedMonitors: [Monitor] = []

    private var sortedMonitors: [Monitor] {
        MonitorSettingsTabModel.sortedMonitors(connectedMonitors)
    }

    private var displayLabels: [Monitor.ID: MonitorDisplayLabel] {
        MonitorSettingsTabModel.displayLabels(for: sortedMonitors)
    }

    private var effectiveSelectedMonitorID: Monitor.ID? {
        MonitorSettingsTabModel.normalizedSelection(selectedMonitor, monitors: sortedMonitors)
    }

    private var selectedConnectedMonitor: Monitor? {
        guard let monitorID = effectiveSelectedMonitorID else { return nil }
        return sortedMonitors.first(where: { $0.id == monitorID })
    }

    private var routingEditorLayout: MonitorSettingsTabModel.RoutingEditorLayout {
        MonitorSettingsTabModel.routingEditorLayout(
            arrangements: settings.monitors.arrangements,
            monitors: sortedMonitors
        )
    }

    private var routingModeSelection: Binding<MonitorRoutingMode> {
        Binding(
            get: { settings.monitors.routingMode },
            set: { mode in
                settings.monitors.routingMode = mode
                guard mode == .custom else { return }
                ensureRoutingSeeded()
            }
        )
    }

    var body: some View {
        SettingsTabs(
            selection: Binding(get: { navigation.route.tab ?? "arrangement" }, set: { navigation.selectTab($0) }),
            tabs: [("Arrangement", "arrangement"), ("Behavior", "behavior")]
        ) { tab in
            if tab != "behavior" {
                Form { arrangementSections }
                    .formStyle(.grouped)
            } else {
                Form {
                    Section("Display") {
                        let labels = displayLabels
                        Picker("Configure Display", selection: $selectedMonitor) {
                            ForEach(sortedMonitors, id: \.id) { monitor in
                                Text(labels[monitor.id]?.numberedName ?? monitor.name).tag(Optional(monitor.id))
                            }
                        }
                        .id("Configure Display")
                    }
                    .id("Display")
                    behaviorSections
                }
                .formStyle(.grouped)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .onAppear(perform: refreshConnectedMonitors)
        .onReceive(
            NotificationCenter.default
                .publisher(for: NSApplication.didChangeScreenParametersNotification)
        ) { _ in
            refreshConnectedMonitors()
        }
    }

    @ViewBuilder
    private var arrangementSections: some View {
        let labels = displayLabels

        Section("macOS Arrangement") {
            if sortedMonitors.isEmpty {
                Text("No displays detected.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sortedMonitors, id: \.id) { monitor in
                    LabeledContent(labels[monitor.id]?.numberedName ?? monitor.name) {
                        HStack(spacing: 8) {
                            Text("\(Int(monitor.frame.width))×\(Int(monitor.frame.height))")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            if monitor.isMain {
                                MonitorBadge(text: "Main")
                            }
                        }
                    }
                }
            }
        }
        .id("macOS Arrangement")

        Section("Pomni Routing Arrangement") {
            Picker("Arrangement", selection: routingModeSelection) {
                Text("Use macOS Arrangement").tag(MonitorRoutingMode.macOS)
                Text("Custom Arrangement").tag(MonitorRoutingMode.custom)
            }
            .id("Arrangement")
            .pickerStyle(.segmented)

            if settings.monitors.routingMode == .custom {
                let layout = routingEditorLayout
                if sortedMonitors.isEmpty {
                    Text("No displays detected.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(zip(sortedMonitors, layout.settings)), id: \.0.id) { monitor, entry in
                        let name = labels[monitor.id]?.accessibilityName ?? monitor.name
                        LabeledContent(
                            "\(labels[monitor.id]?.numberedName ?? monitor.name) (\(entry.gridColumn), \(entry.gridRow))"
                        ) {
                            HStack(spacing: 6) {
                                routingMoveButton(monitor.id, .left, symbol: "arrow.left", label: "Move \(name) left")
                                routingMoveButton(monitor.id, .up, symbol: "arrow.up", label: "Move \(name) up")
                                routingMoveButton(monitor.id, .down, symbol: "arrow.down", label: "Move \(name) down")
                                routingMoveButton(
                                    monitor.id,
                                    .right,
                                    symbol: "arrow.right",
                                    label: "Move \(name) right"
                                )
                            }
                            .environment(\.layoutDirection, .leftToRight)
                        }
                    }

                    let neighbors = layout.neighborPreview(
                        from: effectiveSelectedMonitorID, monitors: sortedMonitors, labels: labels
                    )
                    ForEach(neighbors, id: \.direction) { entry in
                        LabeledContent(entry.direction) {
                            Text(entry.name).foregroundStyle(.secondary)
                        }
                    }
                }

                Button("Reset Custom Arrangement to macOS Layout") { seedFromMacOS() }
                    .id("Reset Custom Arrangement to macOS Layout")

                SettingsCaption(
                    "Displays in the same row or column can exchange focus, windows, and the pointer."
                )
            } else {
                SettingsCaption(
                    "Routing currently follows the macOS display arrangement."
                )
            }
        }
        .id("Pomni Routing Arrangement")

        MonitorRolesSection(
            settings: settings.monitors,
            connectedMonitors: connectedMonitors,
            displayLabels: labels,
            onRankingChanged: controller.updateWorkspaceConfig
        )
        .id("Display Roles")
    }

    @ViewBuilder
    private var behaviorSections: some View {
        Section("Cross-Display Behavior") {
            Toggle("Focus Across Displays at Edge", isOn: Bindable(settings.focus).crossesMonitorAtEdge)
                .id("Focus Across Displays at Edge")
            Toggle("Move Window Across Displays at Edge", isOn: Bindable(settings.focus).moveCrossesMonitorAtEdge)
                .id("Move Window Across Displays at Edge")
            Toggle("Follow Window to Display", isOn: Bindable(settings.focus).followsWindowToMonitor)
                .id("Follow Window to Display")
            Toggle(isOn: Bindable(settings.pointer).enabled) {
                HStack(spacing: 8) {
                    Text("Mouse Warp")
                    MonitorBadge(text: "Recommended")
                }
            }
            Toggle("Constrain Cursor to Arrangement", isOn: Bindable(settings.pointer).constrainToArrangement)
                .id("Constrain Cursor to Arrangement")
                .disabled(!settings.pointer.enabled || settings.monitors.routingMode != .custom)
            Picker("Line Up Displays", selection: Bindable(settings.pointer).crossingAlignment) {
                ForEach(MouseWarpAlignment.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .id("Line Up Displays")
            .disabled(!settings.pointer.enabled)

            LabeledContent("Mouse Warp Margin") {
                Stepper(value: Bindable(settings.pointer).margin, in: 1 ... 10) {
                    Text("\(settings.pointer.margin) px")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .disabled(!settings.pointer.enabled)

            SettingsCaption(
                "Mouse Warp moves the pointer across matching display edges using the Pomni routing arrangement."
            )
        }
        .id("Cross-Display Behavior")

        Section("Display Orientation") {
            if let monitor = selectedConnectedMonitor,
               let displayLabel = displayLabels[monitor.id]
            {
                SelectedMonitorDetails(
                    settings: settings,
                    controller: controller,
                    monitor: monitor,
                    displayLabel: displayLabel
                )
                .id(OutputId(from: monitor))
            } else {
                Text("No displays detected.")
                    .foregroundStyle(.secondary)
            }
        }
        .id("Display Orientation")
    }

    private func routingMoveButton(
        _ monitorID: Monitor.ID,
        _ direction: Direction,
        symbol: String,
        label: String
    ) -> some View {
        Button {
            selectedMonitor = monitorID
            moveRouting(monitorID, direction)
        } label: {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(label)
    }

    private func refreshConnectedMonitors() {
        let monitors = Monitor.current()
        selectedMonitor = MonitorSettingsTabModel.refreshedSelection(selectedConnectedMonitor, monitors: monitors)
        connectedMonitors = monitors
    }
}

extension MonitorSettingsTab {
    private func ensureRoutingSeeded() {
        guard settings.monitors.routingMode == .custom else { return }
        guard MonitorSettingsTabModel.shouldSeedRouting(
            arrangements: settings.monitors.arrangements,
            monitors: connectedMonitors
        ) else { return }
        seedFromMacOS()
    }

    private func seedFromMacOS() {
        settings.monitors.storeRoutingLayout(MonitorRouting.seedLayout(from: connectedMonitors), for: connectedMonitors)
    }

    private func moveRouting(_ monitorID: Monitor.ID, _ direction: Direction) {
        let monitors = sortedMonitors
        let layout = routingEditorLayout.settings
        guard let index = monitors.firstIndex(where: { $0.id == monitorID }),
              layout.indices.contains(index)
        else { return }

        var cells: [Monitor.ID: (column: Int, row: Int)] = [:]
        for (monitor, entry) in zip(monitors, layout) {
            cells[monitor.id] = (column: entry.gridColumn, row: entry.gridRow)
        }
        let source = cells[monitorID]!
        let destination: (column: Int, row: Int) = switch direction {
        case .left: (source.column - 1, source.row)
        case .right: (source.column + 1, source.row)
        case .up: (source.column, source.row - 1)
        case .down: (source.column, source.row + 1)
        }
        if let occupant = cells.first(where: { $0.key != monitorID && $0.value == destination })?.key {
            cells[occupant] = source
        }
        cells[monitorID] = destination

        let columns = Array(Set(cells.values.map(\.column))).sorted()
        let rows = Array(Set(cells.values.map(\.row))).sorted()
        let colMap = Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1, $0) })
        let rowMap = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1, $0) })
        cells = cells.mapValues { (colMap[$0.column] ?? 0, rowMap[$0.row] ?? 0) }

        settings.monitors.storeRoutingLayout(
            MonitorSettingsTabModel.routingSettingsAfterEdit(monitors: monitors, cells: cells),
            for: monitors
        )
    }
}

private struct MonitorBadgeRow: View {
    let displayLabel: MonitorDisplayLabel
    let isMain: Bool

    var body: some View {
        HStack(spacing: 6) {
            if let duplicateBadge = displayLabel.badgeText {
                MonitorBadge(text: duplicateBadge)
            }
            if isMain {
                MonitorBadge(text: "Main")
            }
        }
    }
}

private struct MonitorBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12), in: Capsule())
    }
}

private struct SelectedMonitorDetails: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    let monitor: Monitor
    let displayLabel: MonitorDisplayLabel

    private var gestureConflict: TrackpadGestureConflict? {
        GestureSettingsValidation.conflict(
            gestures: settings.gestures.export(),
            monitors: controller.workspaceManager.monitors
        )
    }

    var body: some View {
        LabeledContent("Display") {
            HStack(spacing: 8) {
                Text(displayLabel.name)
                    .fontWeight(.medium)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)

                MonitorBadgeRow(displayLabel: displayLabel, isMain: monitor.isMain)
            }
        }

        if let conflict = gestureConflict {
            Label(conflict.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }
}
