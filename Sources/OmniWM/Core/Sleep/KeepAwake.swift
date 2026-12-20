// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum KeepAwakeCommand: Equatable, Sendable {
    static let maximumMinutes = 1440.0

    case on
    case off
    case timed(minutes: Double)

    init?(words: [String]) {
        switch words {
        case ["awake", "on"]: self = .on
        case ["awake", "off"]: self = .off
        case let words where words.count == 2 && words[0] == "awake":
            guard let minutes = Double(words[1]), minutes.isFinite,
                  minutes > 0, minutes <= Self.maximumMinutes
            else { return nil }
            self = .timed(minutes: minutes)
        default: return nil
        }
    }
}

struct KeepAwake: Equatable, Sendable {
    let on: Bool
    let until: Double?

    var indefinite: Bool {
        on && until == nil
    }
}
