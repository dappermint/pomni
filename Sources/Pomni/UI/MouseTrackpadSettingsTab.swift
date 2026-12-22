// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct MouseTrackpadSettingsTab: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @State private var missionControlGestureProbe: MissionControlGestureProbe
    @State private var gestureEditor: GestureAssignmentEditor
    @Environment(SettingsNavigationModel.self) private var navigation
    @State private var connectedMonitors: [Monitor] = Monitor.current()

    init(
        settings: SettingsStore,
        controller: WMController,
        missionControlGestureProbe: MissionControlGestureProbe = MissionControlGestureProbe(),
        gestureEditor: GestureAssignmentEditor = GestureAssignmentEditor()
    ) {
        self.settings = settings
        self.controller = controller
        _missionControlGestureProbe = State(initialValue: missionControlGestureProbe)
        _gestureEditor = State(initialValue: gestureEditor)
    }

    var body: some View {
        SettingsTabs(
            selection: Binding(get: { navigation.route.tab ?? "trackpad" }, set: { navigation.selectTab($0) }),
            tabs: [("Trackpad", "trackpad"), ("Mouse & Focus", "mouse")]
        ) { tab in
            if tab == "mouse" {
                Form {
                    mouseMoveAndResizeSection
                }
                .formStyle(.grouped)
            } else {
                Form {
                    TrackpadGesturesSettingsPanel(
                        settings: settings,
                        monitors: connectedMonitors,
                        editor: gestureEditor
                    )
                    macOSGestureSection
                }
                .formStyle(.grouped)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .onAppear(perform: missionControlGestureProbe.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            missionControlGestureProbe.refresh()
        }
        .onReceive(
            NotificationCenter.default
                .publisher(for: NSApplication.didChangeScreenParametersNotification)
        ) { _ in
            connectedMonitors = Monitor.current()
        }
    }

    private var macOSGestureSection: some View {
        Section("macOS Gestures") {
            SettingsCaption(
                "macOS can also respond to the same fingers. Turn off matching gestures in System Settings → Trackpad → More Gestures if both actions fire."
            )
            if missionControlGestureProbe.status == .enabled {
                Label(
                    "Mission Control is enabled and may intercept matching upward swipes.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Button("Open Trackpad Settings", action: missionControlGestureProbe.openTrackpadSettings)
                .id("Open Trackpad Settings")
                .accessibilityHint("Opens macOS Trackpad settings. Select More Gestures to review system gestures.")
        }
        .id("macOS Gestures")
    }

    private var mouseMoveAndResizeSection: some View {
        Section("Mouse Move & Resize") {
            Picker("Left-Drag Move Modifier", selection: Bindable(settings.gestures).mouseMoveModifier) {
                ForEach(ModifierChord.allCases, id: \.self) { Text($0.localizedDisplayName).tag($0) }
            }
            .id("Left-Drag Move Modifier")

            SettingsCaption("Hold this modifier and left-drag inside a tiled window to move it.")

            Picker("Right-Drag Resize Modifier", selection: Bindable(settings.gestures).mouseResizeModifier) {
                ForEach(ModifierChord.allCases, id: \.self) { Text($0.localizedDisplayName).tag($0) }
            }
            .id("Right-Drag Resize Modifier")

            SettingsCaption("Hold this modifier and right-drag inside a tiled window to resize it.")
        }
        .id("Mouse Move & Resize")
    }
}
