// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct PomniShell: Codable, Equatable {
    private(set) var profile: String
    let profiles: [String: WorkspaceBarLayout]
    let palettes: [String: [String: String]]?

    var activeLayout: WorkspaceBarLayout? {
        guard var layout = profiles[profile] else { return nil }
        if let theme = layout.theme, let colors = palettes?[theme] {
            layout.palette = colors.merging(layout.palette ?? [:]) { _, local in local }
        }
        return layout
    }

    mutating func select(_ name: String) {
        if profiles[name] != nil { profile = name }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        profile = try values.decodeIfPresent(String.self, forKey: .profile) ?? "default"
        profiles = try values.decode([String: WorkspaceBarLayout].self, forKey: .profiles)
        palettes = try values.decodeIfPresent([String: [String: String]].self, forKey: .palettes)
        guard profiles[profile] != nil else {
            throw DecodingError.dataCorruptedError(
                forKey: .profile, in: values, debugDescription: "No profile named '\(profile)' in pomniShell.profiles."
            )
        }
        for (name, colors) in palettes ?? [:] {
            try Self.validate(colors, path: values.codingPath + [CodingKeys.palettes, DynamicCodingKey(name)])
        }
        for (name, layout) in profiles {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .profiles, in: values, debugDescription: "Profile names cannot be empty."
                )
            }
            if let theme = layout.theme, palettes?[theme] == nil {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: values.codingPath + [
                        CodingKeys.profiles,
                        DynamicCodingKey(name),
                        DynamicCodingKey("theme")
                    ],
                    debugDescription: "No palette named '\(theme)' in pomniShell.palettes."
                ))
            }
        }
    }

    static func validate(_ colors: [String: String], path: [any CodingKey]) throws {
        for (role, hex) in colors {
            guard ThemeRole(rawValue: role) != nil, NSColor(hex: hex) != nil else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: path + [DynamicCodingKey(role)],
                    debugDescription: "Expected a colour role and a quoted #RRGGBB or #RRGGBBAA value."
                ))
            }
        }
    }
}

struct PomniWidget: Codable, Equatable {
    enum Kind: String, Codable {
        case monitor, clock, battery, focus, label, button, drawer, separator
    }

    enum Metric: String, Codable, CaseIterable {
        case cpu, memory, network
    }

    enum Look: String, Codable {
        case trace, text
    }

    enum Action: String, Codable {
        case launcher, settings, overview, palette
    }

    let type: Kind
    var text: String?
    var symbol: String?
    var color: String?
    var width: Int?
    var format: String?
    var timeZone: String?
    var metrics: [Metric]?
    var look: Look?
    var action: Action?
    var app: String?
    var items: [String]?

    static let builtins: [String: Self] = [
        "monitor": Self(type: .monitor), "clock": Self(type: .clock), "battery": Self(type: .battery),
        "focus": Self(type: .focus), "separator": Self(type: .separator)
    ]

    private enum CodingKeys: String, CodingKey {
        case type, text, symbol, color, width, format, timeZone, metrics, look, action, app, items
    }

    private var allowedKeys: Set<CodingKeys> {
        var result: Set<CodingKeys> = [.type, .color]
        switch type {
        case .monitor: result.formUnion([.metrics, .look])
        case .clock: result.formUnion([.format, .timeZone, .width])
        case .focus,
             .label: result.formUnion([.text, .width, .symbol])
        case .button: result.formUnion([.text, .symbol, .action, .app])
        case .drawer: result.formUnion([.text, .symbol, .items])
        case .battery,
             .separator: break
        }
        return result
    }

    func validate(path: [any CodingKey]) throws {
        func reject(_ message: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: path, debugDescription: message))
        }
        if let width, !(24 ... 600).contains(width) { throw reject("Width must be between 24 and 600 points.") }
        if let timeZone, TimeZone(identifier: timeZone) == nil { throw reject("Unknown time zone '\(timeZone)'.") }
        if let metrics, metrics.isEmpty || Set(metrics).count != metrics.count {
            throw reject("Choose each monitor metric at most once and include at least one.")
        }
        if let color, ThemeRole(rawValue: color) == nil, NSColor(hex: color) == nil {
            throw reject("Expected a palette role or a quoted hex colour.")
        }
        if type == .label, text == nil { throw reject("A label needs text.") }
        if type == .button {
            guard (app != nil) != (action != nil) else { throw reject("Choose either an action or an app bundle ID.") }
            if let app, app.contains("/") || !app.contains(".") || app.contains(where: \.isWhitespace) {
                throw reject("Expected an application bundle ID.")
            }
        }
        if type == .button || type == .drawer, symbol == nil && text == nil {
            throw reject("Supply a symbol or text.")
        }
        for value in [text, symbol, format].compactMap({ $0 }) where value.isEmpty || value.count > 256 {
            throw reject("Widget strings must contain 1 to 256 characters.")
        }
    }

    init(type: Kind) {
        self.type = type
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(type: try values.decode(Kind.self, forKey: .type))
        for key in values.allKeys where !allowedKeys.contains(key) {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: values, debugDescription: "'\(key.stringValue)' is not a \(type.rawValue) option."
            )
        }
        text = try values.decodeIfPresent(String.self, forKey: .text)
        symbol = try values.decodeIfPresent(String.self, forKey: .symbol)
        color = try values.decodeIfPresent(String.self, forKey: .color)
        width = try values.decodeIfPresent(Int.self, forKey: .width)
        format = try values.decodeIfPresent(String.self, forKey: .format)
        timeZone = try values.decodeIfPresent(String.self, forKey: .timeZone)
        metrics = try values.decodeIfPresent([Metric].self, forKey: .metrics)
        look = try values.decodeIfPresent(Look.self, forKey: .look)
        action = try values.decodeIfPresent(Action.self, forKey: .action)
        app = try values.decodeIfPresent(String.self, forKey: .app)
        items = try values.decodeIfPresent([String].self, forKey: .items)
        try validate(path: decoder.codingPath)
    }
}

struct PomniIsland: Codable, Equatable {
    let items: [String]
    var expanded: [String]?
}
