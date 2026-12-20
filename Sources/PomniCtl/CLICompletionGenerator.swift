// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

enum CLICompletionGenerator {
    static func script(for shell: CLIShell) -> String {
        switch shell {
        case .bash:
            #"complete -C 'pomnictl __complete bash' pomnictl"#
        case .zsh:
            #"""
            #compdef pomnictl
            _pomnictl() { local -a matches; matches=(${(f)"$(pomnictl __complete zsh "$CURRENT" "${words[@]}")"}); (( $#matches )) && compadd -- $matches }
            if [[ $funcstack[1] == _pomnictl ]]; then _pomnictl "$@"; else compdef _pomnictl pomnictl; fi
            """#
        case .fish:
            #"complete -c pomnictl -f -a '(pomnictl __complete fish -- (commandline -xpc) "$(commandline -ct)")'"#
        case .nu:
            """
            def "nu-complete pomnictl" [place: record] { ^pomnictl __complete nu ...$place.command | lines }
            @complete "nu-complete pomnictl"
            export extern pomnictl [...args: string]
            """
        }
    }
}
