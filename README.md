<p align="center"><img src="assets/brand/pomni.png" alt="Pomni" width="160"></p>

# Pomni

Pomni is a lightweight Niri-scrolling tiling window manager for Apple Silicon Macs, forked from [OmniWM](https://github.com/OmniNull/OmniWM). Use Settings, edit [one YAML file](docs/configuration.md), or generate it with Nix.

[PomniShell](website/src/content/docs/features/pomnishell.md) builds your bar from native controls and widgets. No embedded scripting runtime or plugin manager is required. For automation, use [`pomnictl` and local IPC](website/src/content/docs/reference/cli/overview.md).

## Build and install

Pomni runs on Apple Silicon with macOS 26 or later. Hidden Bar concealment requires macOS 27 or later and Full Disk Access.

Building from source requires macOS 27, Xcode 27, [swiftly](https://www.swift.org/install/macos/) and a Nix installation with flakes enabled. To build from source, run

```sh
git clone https://github.com/dappermint/pomni.git
cd pomni
swiftly install
make setup
make build
```

To build, verify and install the release bundle into `/Applications/Pomni.app` (backing up any existing copy, quitting gracefully and relaunching):

```sh
make install
# or
nix run .#install
```

Both use `POMNI_SIGNING_IDENTITY` (defaulting to `Apollo Local Signing`, falling back to ad-hoc `-` signing in `dev` mode when absent from the keychain). Run `nix run .#package` to build the standalone `dist/Pomni Dev.app` bundle without installing it.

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

- Niri-style horizontal scrolling layout with tabbed containers and native macOS window-tab support
- Overview with live wallpapers, window thumbnails and active-workspace shape indicators
- Interactive workspace and app-icon bar with [two example PomniShell profiles](examples/pomnishell.yaml)
- Native macOS menu-bar status item (`NSMenu`)
- [Hidden Bar](website/src/content/docs/features/hidden-bar.md) for concealing menu-bar icons on macOS 27+ with Full Disk Access
- Keep Awake (similar to Caffeine)
- Local IPC and `pomnictl` automation

## Local verification

GitHub CI runs fast checks on `ubuntu-latest` (pinned downloads, generated IPC wire sources, native config checks and `make test-dev-tools`). Full Swift builds and tests require macOS 27 + Swift snapshot toolchains locally:

```sh
export PATH="$HOME/.swiftly/bin:$PATH"
make verify
swift test --arch arm64
POMNI_LIVE_CHECKS=1 swift build --build-tests --arch arm64
```

## Removed subsystems

To keep Pomni lightweight and focused, this fork removes Dwindle BSP layout, vertical/portrait Niri orientation, edge peeks, custom window borders, inactive-window dimming, Quake Terminal (`GhosttyKit`), the self-updater, focus-follows-mouse, launcher, clipboard history, window switcher, scratchpads, Command Palette, Menu Anywhere, the custom status-bar panel (replaced by a native `NSMenu` status item), `Welcome`/`MonitorSetup` wizards, `IPCJSONWriter`, `Diagnostics` traces and non-core `WorkspaceBar` chrome. See [footprint review](docs/footprint.md) for exact line counts and details.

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
