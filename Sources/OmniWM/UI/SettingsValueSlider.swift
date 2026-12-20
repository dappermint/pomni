// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

struct SettingsValueSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueText: String
    let width: CGFloat
    var formatDraft: ((Double) -> String)?

    var body: some View {
        Slider(value: $value, in: range, step: step) { Text(label) }
            .labelsHidden()
            .accessibilityLabel(label)
            .accessibilityValue(valueText)

        SettingsValueText(text: valueText, width: width)
    }
}
