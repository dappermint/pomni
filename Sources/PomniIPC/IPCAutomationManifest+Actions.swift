// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniAutomation

extension IPCAutomationManifest {
    public static let workspaceActionDescriptors: [IPCWorkspaceActionDescriptor] = [
        .init(
            actionWords: ["focus-name"],
            name: .focusName,
            summary: "Focus a workspace by raw workspace ID or unambiguous configured display name.",
            arguments: ["name"]
        ),
        .init(
            actionWords: ["move-to-monitor"],
            name: .moveToMonitor,
            summary: "Move a workspace to an adjacent monitor; --force temporarily overrides its configured assignment.",
            arguments: ["workspace", "left|right|up|down"],
            optionalFlags: ["--force"]
        ),
        .init(
            actionWords: ["rename"],
            name: .rename,
            summary: "Set or clear a workspace display name; an empty name restores the raw workspace ID.",
            arguments: ["workspace", "display-name"]
        )
    ]

    public static let windowActionDescriptors = IPCWindowActionForm.all.map { form in
        IPCWindowActionDescriptor(
            path: (["window", form.name.rawValue] + form.arguments.map { "<\($0.usagePlaceholder)>" })
                .joined(separator: " "),
            name: form.name,
            summary: windowActionSummary(for: form.name),
            arguments: form.arguments.map(\.rawValue)
        )
    }

    private static func windowActionSummary(for name: IPCWindowActionName) -> String {
        switch name {
        case .focus:
            "Focus a managed window by session-scoped opaque id."
        case .navigate:
            "Navigate to a managed window by session-scoped opaque id."
        case .close:
            "Close a managed window by session-scoped opaque id through its close button."
        case .moveToWorkspace:
            "Move a managed window to a workspace by raw id or unambiguous display name without changing focus."
        case .moveColumnToFirst:
            "Move the column containing a managed window to the first position without changing focus (Niri only)."
        case .moveColumnToLast:
            "Move the column containing a managed window to the last position without changing focus (Niri only)."
        case .moveColumnToIndex:
            "Move the column containing a managed window to a one-based column index without changing focus (Niri only)."
        case .moveColumn:
            "Move the column containing a managed window one step in a direction without changing focus (Niri only)."
        case .toggleContainerFullPrimarySpan:
            "Toggle full primary span for the column containing a managed window without changing focus (Niri only)."
        case .setContainerPrimarySpan:
            "Set the primary span of the column containing a managed window without changing focus (Niri only)."
        case .setWindowPrimarySpan:
            "Set the primary span of a managed window without changing focus (Niri only)."
        case .cycleWindowPrimarySpan:
            "Cycle the primary span preset of a managed window without changing focus (Niri only)."
        case .setWindowSecondarySpan:
            "Set the secondary span of a managed window within its column without changing focus (Niri only)."
        case .resetWindowSecondarySpan:
            "Reset the secondary span of a managed window within its column without changing focus (Niri only)."
        case .cycleWindowSecondarySpan:
            "Cycle the secondary span preset of a managed window without changing focus (Niri only)."
        case .toggleColumnTabbed:
            "Toggle tabbed display for the column containing a managed window without changing focus (Niri only)."
        case .toggleFloating:
            "Toggle a managed window between tiled and floating without changing focus."
        }
    }

    public static func workspaceActionDescriptors(matching actionWords: [String]) -> [IPCWorkspaceActionDescriptor] {
        let catalog = workspaceActionDescriptors
        var matches: [IPCWorkspaceActionDescriptor] = []
        for index in catalog.indices
            where actionWords.count >= catalog[index].actionWords.count
            && actionWords.starts(with: catalog[index].actionWords)
        {
            matches.append(catalog[index])
        }
        matches.sort { $0.path < $1.path }
        return matches
    }
}

extension IPCWindowActionArgumentKind {
    var usagePlaceholder: String {
        switch self {
        case .direction: IPCDirection.allCases.map(\.rawValue).joined(separator: "|")
        case .cycleDirection: IPCCycleDirection.allCases.map(\.rawValue).joined(separator: "|")
        case .windowID,
             .workspace,
             .number,
             .sizeChange: rawValue
        }
    }
}
