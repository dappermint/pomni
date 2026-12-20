---
title: PomniShell
description: Build a native workspace bar, drawers and an optional floating island in YAML.
sidebar:
  order: 4.5
---

PomniShell runs inside Pomni. Add `pomniShell` at the top level of `settings.yaml` or supply the same keys through [Home Manager](/config/configuration/#generate-settings-with-nix). The widgets use native macOS services. There is no separate process to start or plugin package to install.

Use [Focus Workspace Bar](/features/workspace-bar/#use-the-keyboard) to reach the widgets from the keyboard. Inside a drawer, open the monitor to see its history and use **Back** to return to the other widgets.

## Try two profiles

This example puts CPU and memory graphs beside the workspace chips and shows network speed in both directions. Click the sliders to open a drawer. The floating island shows the focused app and expands to show the window title, system monitor and Overview button. For a simpler bar, switch to `quiet` in **Settings > Workspace Bar > PomniShell profile**.

```yaml
workspaceBar:
  enabled: true
  position: overlappingMenuBar
  notchMode: fillLeftOfNotch
pomniShell:
  profile: everyday
  palettes:
    dusk:
      background: "#17191B"
      foreground: "#D2D0CB"
      accent: "#B3A6BC"
      cyan: "#8FA9B4"
  profiles:
    everyday:
      theme: dusk
      leading: [apple-menu, app-menu, workspaces, monitor]
      trailing: [tools, launcher]
      widgets:
        monitor:
          type: monitor
          metrics: [cpu, memory, network]
          look: trace
        tools:
          type: drawer
          symbol: slider.horizontal.3
          items: [clock, battery, overview, settings]
        overview: {type: button, text: Overview, symbol: rectangle.grid.2x2, action: overview}
        settings: {type: button, text: Settings, symbol: gearshape, action: settings}
        caption: {type: focus, text: "{workspace} · {app}", width: 160}
        window: {type: label, text: "{title}", width: 240}
      island:
        items: [caption]
        expanded: [window, monitor, overview]
    quiet:
      theme: dusk
      leading: [apple-menu, app-menu, pomni, workspaces]
      trailing: [clock]
      widgets:
        clock: {type: clock, format: "EEE HH:mm", width: 96}
```

## Choose a layout

- `profile` selects an entry in `profiles` and defaults to `default`. The selection applies to all enabled bars. With editable Home Manager defaults, choosing a profile in Settings writes just the selection as a local override.
- `workspaceBar` controls visibility, height, position and [display overrides](/features/workspace-bar/). The active profile takes precedence over `workspaceBar.layout`. Remove `pomniShell` to return to the previous layout.
- Each profile has up to three lists, `leading`, `center` and `trailing`. Include at least one item and use each name once across the lists. Set `spacing` from 0 to 48 points. The default is 8.
- Use [native controls](/features/workspace-bar/#arrange-the-controls) such as `workspaces` and `launcher` alongside widgets. Set `launcherBundleID` in the profile to try a specific app first. The `stats` control opens System Stats. The `monitor` widget displays live readings directly on the bar.
- Set `theme` to a name in `palettes`. Override individual roles in the profile's `palette`. Quote colours such as `"#17191B"` so YAML preserves them.

## Define widgets

Use `clock`, `focus`, `monitor`, `battery` or `separator` directly. To customise one, define it under the profile's `widgets` with a `type`. Give two clocks different names to use both on the same bar. Native control names are reserved.

| Type | Options |
| --- | --- |
| `monitor` | `metrics` lists any of `cpu`, `memory` and `network`, once each. All three are on by default. `look` is `trace` or `text`. Click for recent history. |
| `clock` | `format` uses a macOS date format such as `"HH:mm:ss"`. The default is `"HH:mm"` in the local time zone. Set `timeZone` to a name such as `Europe/London`. |
| `battery` | Shows the internal battery charge, or a dash if unavailable. |
| `focus` | Shows the focused app, falling back to the workspace name. Supply `text` to change the caption. |
| `label` | Requires `text`. For example, use `"{workspace} · {title}"`. |
| `button` | Supply `text` or `symbol` and one target. Use `action` with `overview`, `launcher`, `palette` or `settings`, or use `app` with an installed app's bundle ID, such as `com.apple.finder`. |
| `drawer` | Supply `text` or `symbol` and an `items` list. Click to open the list in a popover. |
| `separator` | Draws a divider. |

Widget `color` accepts a palette role or a quoted hex colour. Clocks, labels and focus widgets accept a `width` of 24 to 600 points. Captions and buttons can use an SF Symbol name in `symbol`. Text supports three substitutions, `{workspace}`, `{app}` and `{title}`. Window titles are displayed literally. PomniShell never executes commands from a widget.

## Add an island

Set `island.items` to display a capsule near the top of each display with a visible bar. Set `island.expanded` to add a disclosure button. Both lists and drawer contents accept non-drawer widgets. A widget can appear in several lists, once per list. Omit `island` to hide the capsule.

One sampler serves all displays. Only visible widgets request readings. A monitor inside a drawer or an island expansion starts sampling when you open it. Closing it stops any readings that no other widget needs. CPU, memory and network refresh each second. Traffic counts active `en*` interfaces to avoid double-counting VPNs and bridges. Battery charge refreshes every 30 seconds. CPU and network rates need two samples, so they may show a dash for the first second.

## Check your changes

Pomni validates all profiles, including inactive ones, before applying a reload. An invalid edit leaves the last good settings in use. To check a file before switching, run the app's executable with `--check-config`.

```sh
/Applications/Pomni.app/Contents/MacOS/Pomni --check-config ~/.config/pomni/settings.yaml
```
