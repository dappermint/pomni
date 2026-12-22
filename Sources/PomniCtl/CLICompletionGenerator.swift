// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import PomniIPC

enum CLICompletionGenerator {
    static func script(for shell: CLIShell) -> String {
        switch shell {
        case .fish:
            fishScript
        }
    }

    private static let fishScript: String = {
        let queries = IPCAutomationManifest.queryDescriptors.map(\.name.rawValue).joined(separator: " ")
        let workspaceActions = IPCAutomationManifest.workspaceActionDescriptors
            .map { $0.actionWords.joined(separator: " ") }
            .joined(separator: " ")
        let windowActions = IPCAutomationManifest.windowActionDescriptors.map(\.name.rawValue).joined(separator: " ")
        let commandWords = Set(IPCAutomationManifest.commandDescriptors.compactMap(\.commandWords.first))
            .sorted()
            .joined(separator: " ")

        return """
        complete -c pomnictl -f
        complete -c pomnictl -l json -d 'output json'
        complete -c pomnictl -l format -xa 'json text' -d 'output format'
        complete -c pomnictl -n __fish_use_subcommand -a 'ping version help completion query command workspace window'
        complete -c pomnictl -n '__fish_seen_subcommand_from completion' -a 'fish'
        complete -c pomnictl -n '__fish_seen_subcommand_from query' -a '\(queries)'
        complete -c pomnictl -n '__fish_seen_subcommand_from command' -a '\(commandWords)'
        complete -c pomnictl -n '__fish_seen_subcommand_from workspace' -a '\(workspaceActions)'
        complete -c pomnictl -n '__fish_seen_subcommand_from window' -a '\(windowActions)'
        """
    }()
}
