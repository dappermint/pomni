---
title: Quake Terminal
description: Summon an embedded Ghostty terminal, Kitty's quick-access terminal or foot's Quake terminal with a single hotkey.
sidebar:
  order: 1
---

Pomni's Quake terminal can be summoned over any workspace. By default, it runs an embedded terminal built on Ghostty's [libghostty](https://ghostty.org), with multiple tabs and splits within tabs. You can also choose Kitty's quick-access terminal or foot's Quake terminal.

Toggle it with `` Option + ` `` (backtick) by default; the binding is configurable in Settings under Keyboard Shortcuts, alongside the rest of the [keyboard shortcuts](/guides/keyboard-shortcuts/).

In the embedded terminal, choose a hidden tab from the overflow menu to bring it into view. Press and release a visible close button to close a tab and its splits. If the terminal reports a running job that needs confirmation, Pomni asks before closing it. Choose **Cancel** to keep it running.

## Kitty provider

Install the Kitty app, then open **Settings → Quake Terminal** and choose **Kitty** in the **Terminal** picker. The same global shortcut toggles a dedicated Kitty quick-access terminal instance.

Kitty's `quick-access-terminal.conf` supplies its configuration, including fonts, tabs, splits and keybindings. In Pomni's Settings, you can override the panel's placement, auto-hide on focus loss and background opacity. Unset overrides follow Kitty's configuration when a new quick-access process starts. Turning an override off keeps its last applied value in the running process; start a new Kitty quick-access process to restore that setting from Kitty's file. Hiding and showing the panel reuses the current process. Placement changes apply the next time it is shown.

Opacity changes apply live. If the panel was created without transparency support, Settings explains that it needs to be closed and reopened; Pomni does not restart its shell sessions automatically. See the [Kitty settings reference](/config/settings-reference/#quaketerminalkitty) for the settings keys.

## foot provider

Install [foot for macOS](https://github.com/gobijan/foot-macos) 1.28.0-macos.8 or newer, then choose **foot** in **Settings → Quake Terminal → Terminal**. Pomni uses the `foot` and `footclient` inside the app, not copies on your `PATH`. The same global shortcut toggles foot's Quake terminal on a dedicated foot server that Pomni starts with its own private socket; your regular foot app and its default socket are left alone. The server and its shell keep running when you hide the panel, switch providers or quit Pomni, and Pomni reuses them next time.

`foot.ini` supplies fonts, colors and everything not overridden, as loaded when that server started; foot has no tabs or splits. In Pomni's Settings you can override the panel's placement, auto-hide on focus loss, background opacity and screen dimming, and the shared **Animation Duration** sets foot's slide-in speed. Pomni places the panel on the monitor under the pointer, below the top workspace bar. Dimming defaults to off, unlike foot's own `0.6`. Changes apply the next time foot is shown; turning an override off returns that setting to the server's `foot.ini`. See the [foot settings reference](/config/settings-reference/#quaketerminalfoot) for the settings keys.

While the regular foot app is running, its own `` Option + ` `` hotkey can clash with Pomni's shortcut. Change one of them, or set `macos-quake-hotkey=none` in `foot.ini` and restart foot. If foot is missing or too old, Settings and the shortcut say so; Pomni does not switch to another terminal.

The sections below describe the embedded Ghostty provider and its shortcuts.

## Position and size

Configure Ghostty's embedded terminal in **Settings → Quake Terminal**:

- **Position** — `Top`, `Bottom`, `Left`, `Right`, or `Center`. The default is `Center`, which fades the terminal in place; the four edge positions slide it in from that screen edge.
- **Show On** — which monitor the terminal appears on: `Mouse Cursor's Display`, `Focused Window's Display` (the default), or `Main Display`. `Main Display` follows the **Display Roles** ranking in **Settings → Displays** when one is set, so you can pin the terminal to a preferred display with a fallback when it is disconnected; without a ranking it is the display with the macOS menu bar. See [Multi-Monitor Setup](/guides/multi-monitor/#display-roles).
- **Width / Height** — each 10–100% of the monitor's available screen area in 5% steps; both default to 50%.

You can also adjust the terminal directly with the mouse: drag its edges to resize, hold `Command`+`Option` and drag to move it, and hold `Option` and drag to select a rectangular block of text. Inside apps that capture the mouse, such as tmux or vim, add `Shift` (`Shift`+`Option`-drag) so the selection reaches the terminal instead of the app. Pomni remembers one custom size and position. It reuses that frame when it fits the selected monitor; otherwise it uses the configured position and percentages. A **Reset to Default Position** button appears in Settings once a custom frame is in use.

## Appearance

Pomni starts the built-in Ghostty runtime when you first open the terminal or launch a command in it. It reads Ghostty’s own configuration, including the font and theme. Adjust opacity and background effects in **Settings → Quake Terminal**.

- **Background Effect** — choose `Standard Blur`, `Regular Glass`, or `Clear Glass`. `Standard Blur` comes with an adjustable blur radius; the native glass effects do not, but switching effects preserves the saved Standard Blur radius so it becomes active again when you return to it.
- **Quake Background Opacity** — 10–100%.

:::tip
Blur only shows through a translucent terminal — lower the opacity to see it.
:::

## Behavior

When macOS can locate an installed Ghostty app with a `ghostty` executable, Quake sets `GHOSTTY_BIN_DIR` to that executable's directory after loading your Ghostty configuration. This lets Ghostty's shell integration run `ghostty +ssh` when you enable `ssh-terminfo` or `ssh-env`. The setting applies to new Quake sessions and takes precedence over an `env` entry for that variable in the Ghostty configuration. If Ghostty isn't installed, Quake leaves the variable alone.

Command-click an OSC 8 web or email hyperlink printed by a terminal application to open it in the default browser or mail app. Supported schemes are `http`, `https`, and `mailto`; file links and custom application schemes remain blocked. Plain URL detection continues to follow Ghostty's `link-url` setting.

- **Animation Duration** — 0 to 1 second, default 0.2s, also used for foot. Ignored while global animations are disabled.
- **Auto-hide on Focus Loss** — optionally hide the terminal whenever it loses focus.

## Inside-terminal shortcuts

Customize tab and pane shortcuts with Ghostty `keybind` entries in `~/.config/ghostty/config.ghostty` (or your existing Ghostty config). User bindings override the defaults below; `unbind` removes a binding. Reload inside Quake with `Cmd + Shift + ,`, or relaunch Pomni. The global toggle stays in **Settings → Keyboard Shortcuts** and Pomni's `settings.yaml`.

```ini
keybind = cmd+t=unbind
keybind = ctrl+shift+t=new_tab
keybind = cmd+enter=new_split:right
keybind = cmd+shift+enter=close_surface
```

See [Ghostty's keybinding syntax](https://ghostty.org/docs/config/keybind). Quake supports `new_tab`, `close_tab`, `goto_tab`, `next_tab`, `previous_tab`, `last_tab`, `new_split`, `goto_split`, `close_surface`, and `equalize_splits`, alongside Ghostty's terminal actions such as copy, paste, and font sizing.

| Action | Default Shortcut |
|--------|----------|
| New Tab | `Cmd + T` |
| Close Tab | `Cmd + W` |
| Next Tab | `Cmd + Shift + ]` |
| Previous Tab | `Cmd + Shift + [` |
| Next Tab (Alt) | `Ctrl + Tab` |
| Previous Tab (Alt) | `Ctrl + Shift + Tab` |
| Select Tab 1-9 | `Cmd + 1-9` |
| Split Pane (Horizontal) | `Cmd + D` |
| Split Pane (Vertical) | `Cmd + Shift + D` |
| Close Pane | `Cmd + Shift + W` |
| Equalize Splits | `Cmd + Shift + =` |
| Navigate Pane | `Cmd + Option + Arrow Keys` |
