// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import PomniIPC

enum CLIOutputFormat: String, CaseIterable, Equatable {
    case json
    case text

    var prefersJSON: Bool {
        self == .json
    }

    static func defaultFormat(for command: String?) -> CLIOutputFormat {
        command == "query" ? .json : .text
    }
}

enum CLILocalAction: Equatable {
    case help
    case completion(CLIShell)
}

enum CLIInvocation: Equatable {
    case remote(IPCRequest)
    case local(CLILocalAction)
}

enum CLIShell: String, CaseIterable, Equatable {
    case fish
}
