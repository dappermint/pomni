---
title: Quick Start
description: Get Pomni tiling your windows in five minutes.
sidebar:
  order: 1
---

## Install

[Build this fork](/guides/install/) with the pinned Swift toolchain and Nix. Quit your current window manager before trying the new build.

## First launch

1. Launch the built executable or open Pomni Dev in your Applications folder.
2. In **System Settings > Desktop & Dock > Mission Control**, turn **ON** `Displays have separate Spaces`, then log out of macOS and back in for the change to take effect (skip the logout if it was already on). Pomni pauses window management until this setting is enabled.
3. Grant **Accessibility** and **Input Monitoring** in the launch permissions window.
4. Optionally grant **Screen Recording** for previews such as Overview thumbnails. Pomni remembers if you continue without it. You can enable previews later from **Settings → Overview** or **Settings → Window Switcher**.
5. Return to Pomni’s permissions window and click **Start Pomni** or **Continue Without Screen Recording**. If a required permission still appears missing, click **Check Again**.

On first launch, Welcome checks your Mac and offers mouse-first tiling, keyboard-first tiling or scrolling. Choose **Apply Setup** to try the preset live. **Undo Setup** restores your previous choices for the settings Welcome changed. **Skip Setup** keeps your current settings. On a fresh install, that means Niri and the standard keyboard shortcuts.

If you are coming from Rectangle or Magnet, start with mouse-first tiling. Dwindle tiles windows automatically and uses click-to-focus and the macOS menu bar.

The tour shows your shortcuts and links to feature guides. With multiple displays, choose **Set Up Multiple Displays…** to open Display Setup. Reopen Welcome from **Help & Links > Welcome to Pomni** in the Pomni menu, or search for **Welcome** in the Command Palette.

:::note[One Space per display]
Keep one macOS Space per display and navigate with Pomni workspaces instead. Extra native Spaces are tolerated — their windows are left to macOS, not tiled.
:::

## First hotkeys to try

| Shortcut | What it does |
|----------|--------------|
| `Option + 1-9` | Switch to workspace 1-9 |
| `Option + Arrow Keys` | Focus the window to the left / right / up / down |
| `Option + Shift + Arrow Keys` | Move the focused window |
| `` Option + ` `` | Toggle the [Quake Terminal](/features/quake-terminal/) |
| `Control + Option + Space` | Toggle the [Command Palette](/features/command-palette/) |
| `Option + Shift + O` | Toggle [Overview](/features/overview/) |

Every shortcut is customizable in **Settings > Keyboard Shortcuts**; the complete list lives in [Keyboard Shortcuts](/guides/keyboard-shortcuts/).

## Where Settings lives

Pomni is a menu-bar-only app: click its menu bar icon to open **Settings** or **App Rules**.

- Enable `Start at Login` under **Settings > General > Startup** to launch Pomni automatically when you log in.
- Update behavior lives under **Settings > General > Updates**; run a manual check any time with `Check for Updates...` in the status bar menu.

## The config file

Pomni configuration is stored at `${XDG_CONFIG_HOME:-$HOME/.config}/pomni/settings.yaml` (`~/.config/pomni/settings.yaml` by default). `XDG_CONFIG_HOME` is honored only when it is an absolute path beginning with `/`; otherwise the default applies. The file is live-reloaded when saved from an editor, so you can manage Pomni from your dotfiles too. Start at Login and System-wide Window Corners are managed separately by macOS. See [Configuration](/config/configuration/).

## Next steps

- Pick a layout engine per workspace: [Layout Modes](/guides/layouts/)
- Using more than one display? [Multi-Monitor Setup](/guides/multi-monitor/)
- Mouse, trackpad, and workspace tricks: [Tips](/guides/tips/)
