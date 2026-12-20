// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct AppRulesSidebarRows {
    let rules: [AppRule]

    init(rules: [AppRule], search: String) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rules = query.isEmpty ? rules : rules.filter { Self.matches($0, query) }
    }

    private static func matches(_ rule: AppRule, _ query: String) -> Bool {
        if rule.displayLabel.localizedCaseInsensitiveContains(query) { return true }
        return [
            rule.appNameSubstring,
            rule.titleSubstring,
            rule.titleRegex,
            rule.axRole,
            rule.axSubrole,
            rule.assignToWorkspace,
            rule.layout?.rawValue
        ]
        .contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }
}
