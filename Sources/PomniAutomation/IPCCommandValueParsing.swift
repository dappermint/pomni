// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension IPCSizeChange {
    public init?(token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isProportion = trimmed.hasSuffix("%")
        let numericText = isProportion ? String(trimmed.dropLast()) : trimmed
        guard let value = Double(numericText), value.isFinite else { return nil }
        if trimmed.hasPrefix("+") || trimmed.hasPrefix("-") {
            self = isProportion ? .adjustProportion(value) : .adjustFixed(value)
        } else {
            self = isProportion ? .setProportion(value) : .setFixed(value)
        }
    }
}

extension IPCCommandArgumentValue {
    public init?(token: String, kind: IPCCommandArgumentKind) {
        switch kind {
        case .direction:
            guard let direction = IPCDirection(rawValue: token) else { return nil }
            self = .direction(direction)
        case .workspaceNumber,
             .columnIndex,
             .windowIndex:
            guard let value = Int(token), value > 0 else { return nil }
            self = .integer(value)
        case .visibleContainerCount:
            guard let value = Int(token), IPCVisibleContainerCounts.range.contains(value) else { return nil }
            self = .integer(value)
        case .layout:
            guard let layout = IPCWorkspaceLayout(rawValue: token) else { return nil }
            self = .layout(layout)
        case .resizeAxis:
            guard let axis = IPCResizeAxis(rawValue: token) else { return nil }
            self = .resizeAxis(axis)
        case .resizeOperation:
            guard let operation = IPCResizeOperation(rawValue: token) else { return nil }
            self = .resizeOperation(operation)
        case .sizeChange:
            guard let change = IPCSizeChange(token: token) else { return nil }
            self = .sizeChange(change)
        }
    }
}
