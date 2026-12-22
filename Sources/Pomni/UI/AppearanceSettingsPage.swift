// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct AppearanceSettingsPage: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @Environment(SettingsNavigationModel.self) private var navigation

    var body: some View {
        appAppearance
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
    }

    private var appAppearance: some View {
        let animationsEnabled = Binding(
            get: { controller.motionPolicy.userAnimationsEnabled },
            set: { controller.setAnimationsEnabled($0) }
        )
        return Form {
            Section("Appearance") {
                Picker("Tab Rails", selection: Binding(
                    get: { settings.tabRailMode },
                    set: { controller.setTabRailMode($0) }
                )) {
                    Text("Beside Windows").tag(TabRailMode.reserved)
                    Text("Over Windows").tag(TabRailMode.overlay)
                    Text("Hidden").tag(TabRailMode.hidden)
                }
                .id("Tab Rails")
                SettingsCaption(
                    "Over Windows and Hidden give grouped windows the rail’s width."
                )

                Toggle("Show app icons in tab rails", isOn: Binding(
                    get: { settings.tabRailAppIcons },
                    set: { controller.setTabRailAppIcons($0) }
                ))
                .id("Show app icons in tab rails")
                .disabled(settings.tabRailMode == .hidden)
                SettingsCaption("Replaces compact markers with app icons.")

                Toggle("Enable Animations", isOn: animationsEnabled)
                    .id("Enable Animations")
                    .disabled(controller.motionPolicy.systemReducesMotion)
                SettingsCaption(
                    controller.motionPolicy.systemReducesMotion
                        ? "Off while macOS Reduce Motion is on."
                        : "Turns Pomni-authored animations on or off live without relaunching."
                )

                Toggle("Slide Workspace Switches", isOn: $settings.slideWorkspaceSwitches)
                    .id("Slide Workspace Switches")
                    .disabled(!controller.motionPolicy.animationsEnabled)
                SettingsCaption(
                    "Workspace switches from shortcuts, the command palette and pomnictl slide like a trackpad swipe. Needs Screen Recording."
                )

                Picker("Slide Direction", selection: $settings.workspaceSlideDirection) {
                    ForEach(WorkspaceSlideDirection.allCases) { direction in
                        Text(direction.displayName).tag(direction)
                    }
                }
                .id("Slide Direction")
                .disabled(!controller.motionPolicy.animationsEnabled || !settings.slideWorkspaceSwitches)
                SettingsCaption("Applies to the switches above. Trackpad swipes follow your fingers.")

                SettingsSliderRow(
                    label: "Tiling Animation Speed",
                    value: Binding(
                        get: { controller.motionPolicy.animationSpeed },
                        set: { controller.setAnimationSpeed($0) }
                    ),
                    range: AnimationSpeed.range,
                    step: 0.25,
                    valueText: "\(controller.motionPolicy.animationSpeed.formatted(.number.precision(.fractionLength(0 ... 2))))×",
                    resetAction: { controller.setAnimationSpeed(SettingsExport.defaults().animationSpeed) }
                )
                .id("Tiling Animation Speed")
                .disabled(!controller.motionPolicy.animationsEnabled)
                SettingsCaption(
                    "1× is the default. Higher values make window and workspace transitions faster."
                )
            }
            .id("Appearance")
        }
        .formStyle(.grouped)
    }
}
