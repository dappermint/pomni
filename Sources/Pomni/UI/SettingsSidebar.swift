// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct SettingsSidebar: View {
    @Bindable var navigation: SettingsNavigationModel

    var body: some View {
        List(selection: Binding(
            get: { navigation.section },
            set: { navigation.section = $0 }
        )) {
            ForEach(SettingsSectionGroup.allCases) { group in
                Section(group.displayName) {
                    ForEach(group.sections) { section in
                        Label(section.displayName, systemImage: section.icon)
                            .tag(section)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}
