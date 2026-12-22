// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension AppDelegate {
    func prepareForQuit(
        controller: WMController,
        confirmDiscard: (Error) -> Bool
    ) -> Bool {
        guard controller.hostedWindowManager.shutdown() else {
            return false
        }
        return true
    }
}
