// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @Bindable var windowCornerPreferences: GlobalWindowCornerPreferences
    let updateCoordinator: (any AppUpdateCoordinating)?
    @Bindable var navigation: SettingsNavigationModel

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(navigation: navigation, diagnosticsIssueCount: controller.diagnosticsIssues.count)
                .navigationSplitViewColumnWidth(220)
        } detail: {
            SettingsDetailView(
                settings: settings, controller: controller,
                windowCornerPreferences: windowCornerPreferences,
                updateCoordinator: updateCoordinator, navigation: navigation
            )
        }
        .safeAreaInset(edge: .top) {
            if settings.settingsFileIsManaged {
                Label("settings.yaml is read-only. Changes here last only for this session.", systemImage: "lock")
                    .font(.callout)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
        .environment(navigation)
        .environment(settings)
        .frame(minWidth: 760, minHeight: 560)
        .confirmationDialog("Discard unsaved changes?", isPresented: Binding(
            get: { navigation.pendingRoute != nil },
            set: { if !$0 { navigation.cancelNavigation() } }
        )) {
            Button("Discard Changes", role: .destructive) { navigation.discardAndNavigate() }
            Button("Cancel", role: .cancel) { navigation.cancelNavigation() }
        } message: {
            Text("You have unsaved changes to this app rule.")
        }
        .task { controller.refreshDiagnosticsIssues() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshDiagnosticsIssues()
        }
    }
}
