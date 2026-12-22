---
title: Installation
description: Build the fork from source and set up macOS permissions.
sidebar:
  order: 2
---

## Requirements

- macOS 26+ (Tahoe) on Apple Silicon
- Accessibility and Input Monitoring permissions (required at launch)
- Screen Recording for Overview thumbnails, drag previews and captured Hidden Bar icons (optional)
- macOS 27+ and Full Disk Access for Hidden Bar concealment (optional)
- `Displays have separate Spaces` **ON** (the macOS default; Pomni pauses window management until it is enabled)

## Build from source

The build needs macOS 27 on Apple Silicon, Xcode 27, [swiftly](https://www.swift.org/install/macos/) and Nix with flakes enabled. Complete Xcode’s first launch, then run these commands in a checkout of this fork.

```sh
swiftly install
make setup
make build
```

Setup fetches the pinned development tools. The build produces `.build/debug/Pomni` and `.build/debug/pomnictl`.

To build, verify and install the release bundle into `/Applications/Pomni.app` (backing up any existing copy, quitting gracefully and relaunching):

```sh
make install
# or
nix run .#install
```

## First launch

Quit any other window manager. Launch `/Applications/Pomni.app` or `.build/debug/Pomni` for the normal settings directory, or follow the [Pomni Dev instructions](/developers/contributing/#quick-start) to build a separate application with its own settings.

Grant Accessibility and Input Monitoring in **System Settings → Privacy & Security**. If you had to enable **Displays have separate Spaces**, log out and back in. Continue to [Quick Start](/guides/quick-start/).

## Nix

Use the [configuration guide](/config/configuration/#generate-settings-with-nix) to generate the settings file. You can also edit YAML directly.

## Upgrading

Quit the app, update the checkout, then run `make setup` and `make install` (or `nix run .#install`) again. Keep your settings in `settings.yaml`. If moving from another build, start with a small file and add your preferences from the [settings reference](/config/settings-reference/).
