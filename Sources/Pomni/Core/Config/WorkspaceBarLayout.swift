// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct WorkspaceBarLayout: Codable, Equatable {
    struct Item: RawRepresentable, Codable, Hashable {
        let rawValue: String

        static let pomni = Self(rawValue: "pomni")
        static let appleMenu = Self(rawValue: "apple-menu")
        static let appMenu = Self(rawValue: "app-menu")
        static let workspaces = Self(rawValue: "workspaces")
        static let scratchpads = Self(rawValue: "scratchpads")
        static let stats = Self(rawValue: "stats")
        static let launcher = Self(rawValue: "launcher")
        static let native: Set<Self> = [.pomni, .appleMenu, .appMenu, .workspaces, .scratchpads, .stats, .launcher]
    }

    let leading: [Item]
    let center: [Item]
    let trailing: [Item]
    let launcherBundleID: String?
    var palette: [String: String]?
    let theme: String?
    let widgets: [String: PomniWidget]?
    let island: PomniIsland?
    let spacing: Double?

    func widget(_ name: String) -> PomniWidget? {
        widgets?[name] ?? PomniWidget.builtins[name]
    }

    var visibleWidgets: [PomniWidget] {
        let names = items.map(\.rawValue) + (island?.items ?? []) + (island?.expanded ?? [])
        let roots = names.compactMap(widget)
        return roots + roots.flatMap { ($0.items ?? []).compactMap(widget) }
    }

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
        theme = try container.decodeIfPresent(String.self, forKey: .theme)
        widgets = try container.decodeIfPresent([String: PomniWidget].self, forKey: .widgets)
        island = try container.decodeIfPresent(PomniIsland.self, forKey: .island)
        spacing = try container.decodeIfPresent(Double.self, forKey: .spacing)
        try PomniShell.validate(palette ?? [:], path: decoder.codingPath + [CodingKeys.palette])
        try validate(path: decoder.codingPath)
    }

    private func validate(path: [any CodingKey]) throws {
        func reject(_ message: String, under key: String? = nil) -> DecodingError {
            .dataCorrupted(.init(
                codingPath: key.map { path + [DynamicCodingKey($0)] } ?? path,
                debugDescription: message
            ))
        }
        func validateGroup(_ names: [String], in parent: String) throws {
            guard !names.isEmpty, Set(names).count == names.count else {
                throw reject("Choose at least one widget and use each only once in \(parent).")
            }
            for name in names {
                guard let child = widget(name), child.type != .drawer else {
                    throw reject("Expected a non-drawer widget for '\(name)' in \(parent).")
                }
            }
        }
        if let spacing, !(0 ... 48).contains(spacing) { throw reject("Spacing must be 0 to 48.", under: "spacing") }
        guard !items.isEmpty, Set(items).count == items.count else {
            throw reject("Choose at least one bar item and list each item only once.")
        }
        for item in items where !Item.native.contains(item) && widget(item.rawValue) == nil {
            throw reject("Unknown widget '\(item.rawValue)'.")
        }
        for (name, widget) in widgets ?? [:] {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !Item.native.contains(Item(rawValue: name))
            else {
                throw reject("Invalid or reserved widget name '\(name)'.", under: "widgets")
            }
            if widget.type == .drawer { try validateGroup(widget.items ?? [], in: name) }
        }
        if let island {
            try validateGroup(island.items, in: "island.items")
            if let expanded = island.expanded { try validateGroup(expanded, in: "island.expanded") }
        }
    }
}
