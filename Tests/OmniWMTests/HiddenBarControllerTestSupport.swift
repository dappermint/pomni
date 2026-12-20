// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM

extension HiddenBarController {
    var isItemServiceRunningForTests: Bool {
        itemService.isRunning
    }

    func startReconcealForTests(revealedBundleIDs: Set<String>) {
        guard !temporarilyRevealed.isEmpty || revealedBundleIDs.isEmpty || takeMenuAccessForReveal() else { return }
        temporarilyRevealed = revealedBundleIDs
        reconcealment.schedule(intervalSeconds: settings.hiddenBar.rehideIntervalSeconds)
    }

    var temporarilyRevealedBundleIDsForTests: Set<String> {
        temporarilyRevealed
    }
}
