// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum WindowRuleLayoutAction: String, Codable, CaseIterable, Identifiable {
    case auto
    case tile
    case float

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .auto: "Automatic"
        case .tile: "Tile"
        case .float: "Float"
        }
    }
}

struct AppRule: Codable, Identifiable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case id
        case bundleId
        case appNameSubstring
        case titleSubstring
        case titleRegex
        case axRole
        case axSubrole
        case layout
        case assignToWorkspace
        case assignToWorkspaceForAllWindows
        case initialContainerPrimarySpan
        case minWidth
        case minHeight
        case passThrough
    }

    let id: UUID
    var bundleId: String
    var appNameSubstring: String?
    var titleSubstring: String?
    var titleRegex: String?
    var axRole: String?
    var axSubrole: String?
    var layout: WindowRuleLayoutAction?
    var assignToWorkspace: String?
    var assignToWorkspaceForAllWindows: Bool?
    var initialContainerPrimarySpan: Double?
    var minWidth: Double?
    var minHeight: Double?
    var passThrough: AppRuleShortcutPassThrough

    init(
        id: UUID = UUID(),
        bundleId: String,
        appNameSubstring: String? = nil,
        titleSubstring: String? = nil,
        titleRegex: String? = nil,
        axRole: String? = nil,
        axSubrole: String? = nil,
        layout: WindowRuleLayoutAction? = nil,
        assignToWorkspace: String? = nil,
        assignToWorkspaceForAllWindows: Bool? = nil,
        initialContainerPrimarySpan: Double? = nil,
        minWidth: Double? = nil,
        minHeight: Double? = nil,
        passThrough: AppRuleShortcutPassThrough = .unspecified
    ) {
        self.id = id
        self.bundleId = bundleId
        self.appNameSubstring = appNameSubstring
        self.titleSubstring = titleSubstring
        self.titleRegex = titleRegex
        self.axRole = axRole
        self.axSubrole = axSubrole
        self.layout = layout
        self.assignToWorkspace = assignToWorkspace
        self.assignToWorkspaceForAllWindows = assignToWorkspaceForAllWindows
        self.initialContainerPrimarySpan = initialContainerPrimarySpan
        self.minWidth = minWidth
        self.minHeight = minHeight
        self.passThrough = passThrough
        normalizeSingleTitle()
    }

    var effectiveLayoutAction: WindowRuleLayoutAction {
        layout ?? .auto
    }

    var validInitialContainerPrimarySpan: Double? {
        guard let initialContainerPrimarySpan,
              initialContainerPrimarySpan.isFinite,
              (0.05 ... 1.0).contains(initialContainerPrimarySpan)
        else {
            return nil
        }
        return initialContainerPrimarySpan
    }

    var assignedWorkspaceName: String? {
        guard let trimmed = assignToWorkspace?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }

    var hasEffect: Bool {
        hasWindowManagementEffect || !passThrough.isEmpty
    }

    var hasWindowManagementEffect: Bool {
        effectiveLayoutAction != .auto ||
            assignedWorkspaceName != nil ||
            validInitialContainerPrimarySpan != nil ||
            minWidth != nil || minHeight != nil
    }

    var hasAdvancedMatchers: Bool {
        appNameSubstring?.isEmpty == false ||
            titleSubstring?.isEmpty == false ||
            titleRegex?.isEmpty == false ||
            axRole?.isEmpty == false ||
            axSubrole?.isEmpty == false
    }

    var hasBundleId: Bool {
        !bundleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasIdentifyingMatcher: Bool {
        hasBundleId ||
            appNameSubstring?.isEmpty == false ||
            titleSubstring?.isEmpty == false ||
            titleRegex?.isEmpty == false
    }

    var displayLabel: String {
        if hasBundleId { return bundleId }
        for candidate in [appNameSubstring, titleSubstring, titleRegex, axRole, axSubrole] {
            if let candidate, !candidate.isEmpty { return candidate }
        }
        return "Any window"
    }

    var specificity: Int {
        var score = 0
        if hasBundleId { score += 2 }
        if appNameSubstring?.isEmpty == false { score += 1 }
        if titleSubstring?.isEmpty == false { score += 1 }
        if titleRegex?.isEmpty == false { score += 1 }
        if axRole?.isEmpty == false { score += 1 }
        if axSubrole?.isEmpty == false { score += 1 }
        return score
    }

    var hasAnyRule: Bool {
        effectiveLayoutAction != .auto ||
            assignToWorkspace != nil ||
            initialContainerPrimarySpan != nil ||
            minWidth != nil || minHeight != nil ||
            !passThrough.isEmpty ||
            hasAdvancedMatchers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bundleId = try container.decode(String.self, forKey: .bundleId)
        appNameSubstring = try container.decodeIfPresent(String.self, forKey: .appNameSubstring)
        titleSubstring = try container.decodeIfPresent(String.self, forKey: .titleSubstring)
        titleRegex = try container.decodeIfPresent(String.self, forKey: .titleRegex)
        axRole = try container.decodeIfPresent(String.self, forKey: .axRole)
        axSubrole = try container.decodeIfPresent(String.self, forKey: .axSubrole)
        layout = try container.decodeIfPresent(WindowRuleLayoutAction.self, forKey: .layout)
        assignToWorkspace = try container.decodeIfPresent(String.self, forKey: .assignToWorkspace)
        assignToWorkspaceForAllWindows = try container.decodeIfPresent(
            Bool.self,
            forKey: .assignToWorkspaceForAllWindows
        )
        initialContainerPrimarySpan = try container.decodeIfPresent(Double.self, forKey: .initialContainerPrimarySpan)
        minWidth = try container.decodeIfPresent(Double.self, forKey: .minWidth)
        minHeight = try container.decodeIfPresent(Double.self, forKey: .minHeight)
        passThrough = try container
            .decodeIfPresent(AppRuleShortcutPassThrough.self, forKey: .passThrough) ?? .unspecified
        normalizeSingleTitle()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(bundleId, forKey: .bundleId)
        try container.encodeIfPresent(appNameSubstring, forKey: .appNameSubstring)
        try container.encodeIfPresent(titleSubstring, forKey: .titleSubstring)
        try container.encodeIfPresent(titleRegex, forKey: .titleRegex)
        try container.encodeIfPresent(axRole, forKey: .axRole)
        try container.encodeIfPresent(axSubrole, forKey: .axSubrole)
        try container.encodeIfPresent(layout, forKey: .layout)
        try container.encodeIfPresent(assignToWorkspace, forKey: .assignToWorkspace)
        try container.encodeIfPresent(assignToWorkspaceForAllWindows, forKey: .assignToWorkspaceForAllWindows)
        try container.encodeIfPresent(initialContainerPrimarySpan, forKey: .initialContainerPrimarySpan)
        try container.encodeIfPresent(minWidth, forKey: .minWidth)
        try container.encodeIfPresent(minHeight, forKey: .minHeight)
        if passThrough.isSpecified { try container.encode(passThrough, forKey: .passThrough) }
    }

    private mutating func normalizeSingleTitle() {
        if titleRegex?.isEmpty == false, titleSubstring?.isEmpty == false {
            titleSubstring = nil
        }
    }
}

enum AppRuleValidation {
    static func bundleIdError(for bundleId: String) -> String? {
        let trimmed = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.wholeMatch(of: /[a-zA-Z0-9]+(?:[.-][a-zA-Z0-9]+)*/) != nil else {
            return "Invalid bundle ID format"
        }
        return nil
    }

    static func initialContainerPrimarySpanError(for value: Double?) -> String? {
        guard let value else { return nil }
        guard value.isFinite, (0.05 ... 1.0).contains(value) else {
            return "Initial container primary span must be a finite proportion from 0.05 through 1.0 (5% through 100%)"
        }
        return nil
    }

    static func invalidRegexMessage(for pattern: String?) -> String? {
        guard let pattern = pattern?.trimmingCharacters(in: .whitespacesAndNewlines), !pattern.isEmpty else {
            return nil
        }
        do {
            _ = try NSRegularExpression(pattern: pattern)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

struct EffectiveAppRules {
    private(set) var effective: [AppRule]
    private(set) var revision: UInt64 = 0

    init(configured: [AppRule]) {
        effective = configured
    }

    mutating func setConfiguredRules(_ configured: [AppRule]) {
        guard configured != effective else { return }
        effective = configured
        revision &+= 1
    }
}

struct AppRuleShortcutPassThrough: Codable, Equatable, Sendable {
    static let maximumCount = 64
    static let maximumChordBytes = 256

    enum ValidationError: Error, CustomStringConvertible {
        case tooMany
        case tooLong
        case invalidChord(String)

        var description: String {
            switch self {
            case .tooMany: "Too many keyboard chords in rule passThrough."
            case .tooLong: "A keyboard chord in rule passThrough is too long."
            case let .invalidChord(chord): "Invalid keyboard chord '\(chord)' in rule passThrough."
            }
        }
    }

    private enum Storage: Equatable, Sendable {
        case empty(explicitlySet: Bool)
        case chords([String])
    }

    private let storage: Storage
    static let unspecified = AppRuleShortcutPassThrough(storage: .empty(explicitlySet: false))

    var chords: [String] {
        guard case let .chords(chords) = storage else { return [] }
        return chords
    }

    var isEmpty: Bool {
        if case .empty = storage { return true }
        return false
    }

    var isSpecified: Bool {
        if case let .empty(explicitlySet) = storage { return explicitlySet }
        return true
    }

    private init(storage: Storage) {
        self.storage = storage
    }

    init(_ chords: [String]) throws(ValidationError) {
        guard chords.count <= Self.maximumCount else { throw .tooMany }
        for chord in chords {
            guard chord.utf8.count <= Self.maximumChordBytes else { throw .tooLong }
            guard let binding = KeySymbolMapper.fromHumanReadable(
                      chord,
                      hyperMask: HyperKeyModifiers.default.carbonMask
                  ),
                  !binding.isUnassigned
            else { throw .invalidChord(chord) }
        }
        storage = chords.isEmpty ? .empty(explicitlySet: true) : .chords(chords)
    }

    func removingChord(at index: Int) -> Self {
        var remaining = chords
        guard remaining.indices.contains(index) else { return self }
        remaining.remove(at: index)
        return remaining.isEmpty ? .unspecified : Self(storage: .chords(remaining))
    }

    func resolve(hyperMask: UInt32) -> [KeyBinding] {
        chords.compactMap { KeySymbolMapper.fromHumanReadable($0, hyperMask: hyperMask) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let chords = try container.decode([String].self)
        do throws(ValidationError) {
            try self.init(chords)
        } catch {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: error.description)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(chords)
    }
}
