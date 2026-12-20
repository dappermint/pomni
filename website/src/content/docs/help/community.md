---
title: Community & Support
description: Community integrations, related forks, support links, and how to report bugs or contribute.
sidebar:
  order: 2
---

Pomni is a fork of [OmniWM](https://github.com/OmniNull/OmniWM). The community links below belong to the upstream project. Its integrations may expect `omniwmctl` and the original IPC socket. Pomni has a separate socket and ships `pomnictl`.

## Community chat

Join the [OmniWM Fluxer](https://fluxer.gg/EzdHp3aE) or [OmniWM Discord](https://discord.gg/NFrJKNmmrT) for setup help, configuration questions, and sharing your setup. Confirmed bugs still belong on GitHub — see [Reporting bugs](#reporting-bugs).

## Community integrations

- **[omacosy](https://github.com/paulsp94/omacosy)** is an Omarchy-inspired macOS desktop setup that supports OmniWM as a tiling window manager, with a custom status bar and coordinated desktop themes.
- **[OmniWM Computer Use](https://github.com/nick-s5/omniwm-computer-use)** is a community-maintained Codex skill for focus-safe Computer Use, browser automation, and app testing through `omniwmctl` across OmniWM workspaces and displays.
- **[OmniCast](https://github.com/imprisonedmind/omni-cast)** is a community-maintained Raycast extension for controlling OmniWM with plain-English search and commands through `omniwmctl`.

For OmniWM's automation interfaces, see the [CLI & IPC overview](/reference/cli/overview/).

## Related forks

- **[Nehir](https://github.com/apphane-dev/nehir)** is an endorsed OmniWM fork focused on a narrower, more opinionated Niri-style scrolling-column workflow. It may be friendlier for beginners who want guided defaults and a smaller feature surface, while OmniWM remains the broader upstream project with multiple layout modes and the full feature set.
- **[choru-k/OmniWM](https://github.com/choru-k/OmniWM)** is an interesting personal OmniWM fork experimenting with opt-in workflow layers on top of upstream OmniWM, including zone anchors for the Niri strip, a configurable F13-F20 leader-key chord menu, tabbed-column keyboard cycling, and trackpad-friendly modifier resizing. It is best read as a power-user workflow branch rather than a replacement for the main OmniWM release.

## Support development

If you find OmniWM useful, consider supporting development through [GitHub Sponsors](https://github.com/sponsors/BarutSRB).

## Reporting bugs

Report bugs with the [GitHub issue form](https://github.com/dappermint/pomni/issues/new/choose) and include your Pomni and macOS versions. To include a summary, open **Settings → Troubleshooting**, click **Start Recording**, reproduce the bug, then click **Stop & Save Recording**. In **Saved Diagnostics**, choose **Review Summary…**, check the text and use **Copy Summary** to paste it into the issue.

:::caution[Keep the original log private]
The original `.log` can include settings, app names, window titles, paths, launcher commands and arguments.
:::

## Contributing

Issues and pull requests are welcome on [GitHub](https://github.com/dappermint/pomni). Start with [the contributor guide](/developers/contributing/) for the project guidelines, expectations, and preferred direction.
