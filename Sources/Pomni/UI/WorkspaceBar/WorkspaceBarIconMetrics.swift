// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct WorkspaceBarIconMetrics {
    let window: CGFloat
    let windowTarget: CGFloat
    let menu: CGFloat
    let symbol: CGFloat

    init(itemHeight: CGFloat) {
        // A focused window grows by 10%. Leave room for it inside the workspace pill.
        window = min(22, max(12, itemHeight - 6))
        windowTarget = max(20, itemHeight - 2)
        menu = min(24, max(14, (itemHeight * 0.72).rounded()))
        symbol = min(20, max(12, (itemHeight * 0.55).rounded()))
    }
}
