<p align="center"><img src="assets/brand/pomni.png" alt="Pomni" width="160"></p>

# Pomni

Pomni is a lightweight tiling window manager for Apple Silicon Macs, forked from [OmniWM](https://github.com/OmniNull/OmniWM). Scroll through columns with Niri or split the screen with Dwindle. Use Settings, edit [one YAML file](docs/configuration.md), or generate it with Nix.

[PomniShell](website/src/content/docs/features/pomnishell.md) builds your bar from native controls and widgets. No embedded scripting runtime or plugin manager is required. For automation, use [`pomnictl` and local IPC](website/src/content/docs/reference/cli/overview.md).

## Build Pomni

Pomni runs on Apple Silicon with macOS 26 or later. Hidden Bar concealment requires macOS 27 or later and Full Disk Access.

Building from source requires macOS 27, Xcode 27, [swiftly](https://www.swift.org/install/macos/) and a Nix installation with flakes enabled. To build from source, run

```sh
git clone https://github.com/dappermint/pomni.git
cd pomni
swiftly install
make setup
make build
```

Run `nix run .#package` to build the standalone `dist/Pomni Dev.app` bundle without installing it.

The build produces `.build/debug/Pomni` and `.build/debug/pomnictl`. Quit any other window manager before launching. For a separate **Pomni Dev** app and configuration directory, see the [contributor guide](CONTRIBUTING.md#quick-start).

The normal build reads `~/.config/pomni/settings.yaml`. A missing setting keeps its default. Try this minimal file, then save to apply it.

```yaml
general:
  animationsEnabled: true
workspaceBar:
  enabled: true
  layout:
    leading: [pomni, workspaces]
    trailing: [stats]
```

See [Quick Start](website/src/content/docs/guides/quick-start.md), [YAML and Nix](docs/configuration.md), [Settings Reference](website/src/content/docs/config/settings-reference.md) and [IPC & CLI](website/src/content/docs/reference/cli/overview.md).

## Highlights

- Optional [window switcher](website/src/content/docs/features/window-switcher.md) with previews and separate Command-Tab / Option-Tab workspace scopes
- Ghostty-powered drop-down terminal that starts on first use
- Native macOS window-tab support
- Local IPC and `pomnictl` automation
- Scratchpads and sticky windows for any app
- Overview
- Unified command palette for windows, app menus, clipboard history, Pomni commands, applications, and files
- Menu Anywhere
- Niri-style tabbed containers and Dwindle tile groups
- Niri-style scrolling and Hyprland-style Dwindle BSP layouts
- [Hidden Bar](website/src/content/docs/features/hidden-bar.md) for concealing menu-bar icons on macOS 27+ with Full Disk Access
- Keep Awake (similar to Caffeine)
- Interactive workspace and app-icon bar with [two example PomniShell profiles](examples/pomnishell.yaml)

## Requirements

- macOS 26+ (Tahoe) on Apple Silicon, SIP stays on
- Accessibility and Input Monitoring
- `Displays have separate Spaces` turned on in System Settings > Desktop & Dock > Mission Control
- Optional: Screen Recording (Overview thumbnails, drag previews) and Full Disk Access (Hidden Bar)

Details and known limitations: [Compatibility, Requirements & Limitations](website/src/content/docs/help/known-limitations.md).

## Documentation

- [Configuration](docs/configuration.md) · [Workspace Bar](website/src/content/docs/features/workspace-bar.md) · [App Rules](website/src/content/docs/features/app-rules.md)
- [Layout Modes](website/src/content/docs/guides/layouts.md) · [Keyboard Shortcuts](website/src/content/docs/guides/keyboard-shortcuts.md) · [Multi-Monitor](website/src/content/docs/guides/multi-monitor.md)
- [Contributing](CONTRIBUTING.md) · [Architecture](website/src/content/docs/developers/architecture.md) · [Footprint review](docs/footprint.md) · [Website development](website/README.md)

## Credits and licence

Pomni builds on [OmniWM](https://github.com/OmniNull/OmniWM), copyright (C) 2026 OmniNull and contributors. The code is licensed under the [GNU General Public License v2.0-only](LICENSE).

The [logo](assets/brand/README.md) uses a frame from [The Amazing Digital Circus pilot](https://www.youtube.com/watch?v=HwAPLk_sQ3w&t=128s) by Gooseworx and GLITCH Productions. The character and source artwork belong to their respective owners.

Thanks to the [OmniWM contributors and sponsors](docs/upstream-credits.md) who made this fork possible.
