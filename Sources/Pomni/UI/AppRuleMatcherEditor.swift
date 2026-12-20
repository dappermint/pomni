// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct AdvancedMatchersEditor: View {
    @Binding var draft: AppRuleDraft
    var row: String?
    let regexError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCaption("Narrow a rule to specific windows within an app.")

            Picker("Title Match", selection: $draft.titleMatcherMode) {
                ForEach(TitleMatcherMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            switch draft.titleMatcherMode {
            case .none:
                EmptyView()
            case .substring:
                TextField("Title contains", text: $draft.titleSubstring)
                    .textFieldStyle(.roundedBorder)
            case .regex:
                TextField("Title regex", text: $draft.titleRegex)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                if let regexError {
                    Text("Title regex is invalid: \(regexError)")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Toggle("AX Role", isOn: $draft.axRoleEnabled)
            if draft.axRoleEnabled {
                TextField("e.g. AXWindow", text: $draft.axRole)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }

            Toggle("AX Subrole", isOn: $draft.axSubroleEnabled)
            if draft.axSubroleEnabled {
                TextField("e.g. AXStandardWindow", text: $draft.axSubrole)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }
        }
        .padding(.vertical, 4)
    }
}
