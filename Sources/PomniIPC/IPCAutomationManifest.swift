// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniAutomation

public enum IPCQuerySelectorName: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case window
    case workspace
    case display
    case focused
    case visible
    case floating
    case app
    case bundleId = "bundle-id"
    case current
    case main

    public var flag: String {
        "--\(rawValue)"
    }

    public var expectsValue: Bool {
        switch self {
        case .window,
             .workspace,
             .display,
             .app,
             .bundleId:
            true
        case .focused,
             .visible,
             .floating,
             .current,
             .main:
            false
        }
    }
}

extension IPCCommandArgumentKind {
    public var usagePlaceholder: String {
        switch self {
        case .direction:
            "<left|right|up|down>"
        case .workspaceNumber,
             .columnIndex,
             .windowIndex,
             .visibleContainerCount:
            "<number>"
        case .layout:
            "<default|niri>"
        case .resizeAxis:
            "<horizontal|vertical>"
        case .resizeOperation:
            "<grow|shrink>"
        case .sizeChange:
            "<size-change>"
        }
    }
}

public struct IPCQuerySelectorDescriptor: Codable, Equatable, Sendable {
    public let name: IPCQuerySelectorName
    public let summary: String

    public init(name: IPCQuerySelectorName, summary: String) {
        self.name = name
        self.summary = summary
    }
}

public struct IPCQueryDescriptor: Codable, Equatable, Sendable {
    public let name: IPCQueryName
    public let summary: String
    public let selectors: [IPCQuerySelectorDescriptor]
    public let fields: [String]

    public init(
        name: IPCQueryName,
        summary: String,
        selectors: [IPCQuerySelectorDescriptor] = [],
        fields: [String] = []
    ) {
        self.name = name
        self.summary = summary
        self.selectors = selectors
        self.fields = fields
    }
}

public struct IPCCommandArgumentDescriptor: Codable, Equatable, Sendable {
    public let kind: IPCCommandArgumentKind
    public let summary: String

    static let direction = Self(
        kind: .direction,
        summary: "Direction argument."
    )
    static let workspaceNumber = Self(
        kind: .workspaceNumber,
        summary: "Positive numeric workspace ID."
    )
    static let slotNumber = Self(
        kind: .workspaceNumber,
        summary: "One-based position in the interaction monitor's ordered workspace list."
    )
    static let columnIndex = Self(
        kind: .columnIndex,
        summary: "One-based column index."
    )
    static let windowIndex = Self(
        kind: .windowIndex,
        summary: "One-based window index within the focused column."
    )
    static let visibleContainerCount = Self(
        kind: .visibleContainerCount,
        summary: "Number of columns that fit on screen, from 1 to 5, or 0 for Off."
    )
    static let layout = Self(
        kind: .layout,
        summary: "Workspace layout selection."
    )
    static let resizeAxis = Self(
        kind: .resizeAxis,
        summary: "Resize axis."
    )
    static let resizeOperation = Self(
        kind: .resizeOperation,
        summary: "Whether to grow or shrink."
    )
    static let sizeChange = Self(
        kind: .sizeChange,
        summary: "Size change such as 100, 50%, +10, or -10%."
    )
    public init(kind: IPCCommandArgumentKind, summary: String) {
        self.kind = kind
        self.summary = summary
    }
}

public struct IPCCommandDescriptor: Codable, Equatable, Sendable {
    public let commandWords: [String]
    public let path: String
    public let name: IPCCommandName
    public let summary: String
    public let arguments: [IPCCommandArgumentDescriptor]
    public let layoutCompatibility: IPCAutomationLayoutCompatibility

    public init(
        commandWords: [String],
        name: IPCCommandName,
        summary: String,
        arguments: [IPCCommandArgumentDescriptor] = [],
        layoutCompatibility: IPCAutomationLayoutCompatibility = .shared
    ) {
        self.commandWords = commandWords
        self.path = IPCCommandDescriptor.makePath(commandWords: commandWords, arguments: arguments)
        self.name = name
        self.summary = summary
        self.arguments = arguments
        self.layoutCompatibility = layoutCompatibility
    }

    init(
        name: IPCCommandName,
        summary: String,
        arguments: [IPCCommandArgumentDescriptor] = [],
        layoutCompatibility: IPCAutomationLayoutCompatibility = .shared
    ) {
        self.init(
            commandWords: [name.rawValue],
            name: name,
            summary: summary,
            arguments: arguments,
            layoutCompatibility: layoutCompatibility
        )
    }

    private static func makePath(
        commandWords: [String],
        arguments: [IPCCommandArgumentDescriptor]
    ) -> String {
        let parts = ["command"] + commandWords + arguments.map(\.kind.usagePlaceholder)
        return parts.joined(separator: " ")
    }
}

public struct IPCWorkspaceActionDescriptor: Codable, Equatable, Sendable {
    public let actionWords: [String]
    public let path: String
    public let name: IPCWorkspaceActionName
    public let summary: String
    public let arguments: [String]
    public let optionalFlags: [String]

    public init(
        actionWords: [String],
        name: IPCWorkspaceActionName,
        summary: String,
        arguments: [String] = [],
        optionalFlags: [String] = []
    ) {
        self.actionWords = actionWords
        path = Self.makePath(actionWords: actionWords, arguments: arguments, optionalFlags: optionalFlags)
        self.name = name
        self.summary = summary
        self.arguments = arguments
        self.optionalFlags = optionalFlags
    }

    private static func makePath(
        actionWords: [String],
        arguments: [String],
        optionalFlags: [String]
    ) -> String {
        let parts = ["workspace"] + actionWords + arguments.map { "<\($0)>" } + optionalFlags.map { "[\($0)]" }
        return parts.joined(separator: " ")
    }
}

public struct IPCWindowActionDescriptor: Codable, Equatable, Sendable {
    public let path: String
    public let name: IPCWindowActionName
    public let summary: String
    public let arguments: [String]

    public init(
        path: String,
        name: IPCWindowActionName,
        summary: String,
        arguments: [String] = []
    ) {
        self.path = path
        self.name = name
        self.summary = summary
        self.arguments = arguments
    }
}

public enum IPCAutomationManifest {
    public static func commandDescriptor(for name: IPCCommandName) -> IPCCommandDescriptor? {
        commandDescriptors.first { $0.name == name }
    }

    public static func commandDescriptors(matching commandWords: [String]) -> [IPCCommandDescriptor] {
        let catalog = commandDescriptors
        var matches: [IPCCommandDescriptor] = []
        for index in catalog.indices
            where commandWords.count >= catalog[index].commandWords.count
            && commandWords.starts(with: catalog[index].commandWords)
        {
            matches.append(catalog[index])
        }
        matches.sort {
            if $0.commandWords.count != $1.commandWords.count {
                return $0.commandWords.count > $1.commandWords.count
            }
            return $0.path < $1.path
        }
        return matches
    }
}
