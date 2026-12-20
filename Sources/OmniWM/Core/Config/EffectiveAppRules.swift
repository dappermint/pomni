// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct EffectiveAppRules {
    private(set) var effective: [AppRule]
    private(set) var snapshot: WindowClassificationRulesSnapshot

    init(configured: [AppRule]) {
        effective = configured
        snapshot = WindowClassificationRulesSnapshot(revision: 0, rules: configured)
    }

    mutating func setConfiguredRules(_ configured: [AppRule]) {
        guard configured != effective else { return }
        effective = configured
        snapshot = WindowClassificationRulesSnapshot(revision: snapshot.revision &+ 1, rules: configured)
    }
}
