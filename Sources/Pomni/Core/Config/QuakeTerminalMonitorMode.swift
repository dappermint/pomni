// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

enum QuakeTerminalMonitorMode: String, CaseIterable, Codable {
    case mouseCursor
    case focusedWindow
    case mainMonitor

    var displayName: String {
        switch self {
        case .mouseCursor: "Mouse Cursor's Display"
        case .focusedWindow: "Focused Window's Display"
        case .mainMonitor: "Main Display"
        }
    }
}
