// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct WorkspaceBarLayout: Codable, Equatable {
    enum Item: String, Codable {
        case omniwm
        case appleMenu = "apple-menu"
        case appMenu = "app-menu"
        case workspaces
        case scratchpads
        case stats
        case launcher
    }

    let leading: [Item]
    let center: [Item]
    let trailing: [Item]
    let launcherBundleID: String?
    let palette: [String: String]?

    var items: [Item] {
        leading + center + trailing
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        leading = try container.decodeIfPresent([Item].self, forKey: .leading) ?? []
        center = try container.decodeIfPresent([Item].self, forKey: .center) ?? []
        trailing = try container.decodeIfPresent([Item].self, forKey: .trailing) ?? []
        launcherBundleID = try container.decodeIfPresent(String.self, forKey: .launcherBundleID)
        palette = try container.decodeIfPresent([String: String].self, forKey: .palette)
        for (key, value) in palette ?? [:] {
            guard ThemeRole(name: key) != nil, NSColor(hex: value) != nil else {
                throw DecodingError.dataCorruptedError(
                    forKey: .palette, in: container,
                    debugDescription: "Expected a colour role and quoted #RRGGBB or #RRGGBBAA value for \(key)."
                )
            }
        }
        guard !items.isEmpty, Set(items).count == items.count else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Choose at least one bar item and list each item only once."
            ))
        }
    }
}
