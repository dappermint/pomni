---
title: Workspace Bar
description: A per-display bar that shows your workspaces and their windows at a glance.
sidebar:
  order: 4
---

The workspace bar runs along the selected edge of each display, as a floating island or, with **Full Width**, across the whole edge. It shows a chip per workspace — with the workspace's name, emoji-friendly — and the icons of the apps open there.

SwiftUI draws the bar using your [YAML settings](/config/configuration/). For named profiles, live widgets, drawers and a floating island, see [PomniShell](/features/pomnishell/). Its selected profile takes precedence over `workspaceBar.layout`.

Window hover previews can be turned off separately. Turning off the global Workspace Bar hides it on every monitor, while saved monitor overrides take effect again when it is re-enabled.

## Use the keyboard

Choose **Focus Workspace Bar** in Pomni’s Window menu or status menu. Move between controls with the arrow keys and press Space to activate one. Tab and Shift-Tab move between visible bar sections and the island. Escape leaves the bar. Clicking the bar still works without first giving it keyboard focus.

## Settings

Open **Settings > Workspace Bar** to change position, appearance and behaviour. Choose a display to override the global settings for that display.

## Arrange the controls

Set `workspaceBar.layout` to choose the order of the native controls. Choose at least one item. Each item can appear once across the three groups. For example, keep the menus on the left and the launcher on the right.

```yaml
workspaceBar:
  enabled: true
  layout:
    leading: [apple-menu, app-menu, workspaces, scratchpads]
    center: []
    trailing: [stats, launcher]
    palette:
      background: "#17191B"
      foreground: "#D2D0CB"
      accent: "#B3A6BC"
```

The available items are `pomni`, `apple-menu`, `app-menu`, `workspaces`, `scratchpads`, `stats` and `launcher`. The launcher opens the Applications mode of the command palette. To open a specific app first, set `launcherBundleID` alongside `leading`, `center` and `trailing`. If macOS cannot open the app, Pomni falls back to the palette.

Quote the colours in `layout.palette`. The bar uses `background`, `foreground` and `accent`. Explicit text and accent colours take precedence over the palette.

Omit `layout` to restore the default bar with its Pomni menu, workspaces and scratchpads. In this layout you can toggle **System Stats Button** in Settings.

## Clicking the bar

- Click a workspace chip to switch to that workspace.
- Click an app icon to focus that window directly.
- When the bar covers the macOS menus, use the **App Menu** button to open the focused app’s menu. In JetBrains IDEs such as PhpStorm, selecting a heading such as **File** opens the IDE’s native menu.
- When **Deduplicate App Icons** is enabled, multiple windows from one app share a single grouped icon with a count badge; click a grouped icon to open their window list, while a single-window icon focuses that window directly.
- macOS-hidden windows are marked with an eye-slash badge; selecting a hidden window unhides its app and focuses that exact window.
- Non-empty [scratchpad](/features/scratchpads/) slots appear as pills; clicking a pill toggles that scratchpad.

## System Stats

Place `stats` in the bar layout to open a popup with CPU, memory, GPU, disk and uptime readings. The `Toggle System Stats` shortcut and `pomnictl command toggle-system-stats` use the same popup.

## Notification badges

With **All Displays** selected, set **Notification Badges** under **Workspace Bar Behavior** to **Dot** or **Text** to show each app's Dock badge at the upper-left of its existing icons. **Text** shows the Dock's count or symbol, using a dot when the full text cannot fit at a readable size. Hover over the icon or use VoiceOver to read the full badge. Badges are off by default.

The same app-wide badge appears on every matching icon, including expanded scratchpads. Focusing a window does not clear it. Apps without a Dock badge do not show one, and badges do not add otherwise absent app icons.

**Refresh Interval** controls how often badges update, from 1 to 60 seconds (default 5). Turning off badges or the Workspace Bar stops badge checks.

```yaml
workspaceBar:
  notificationBadges: text
  notificationBadgeRefreshIntervalSeconds: 5
```

## Layout and appearance options

Configure position, height, and appearance in Settings:

- **Position** — overlap the menu bar, sit below it, or dock at **Bottom**, **Left**, or **Right**. Available globally and per display.
- **Full Width** — span the whole edge of the display.
- **Ignore Side Dock** — A full-width bar below the menu bar (including one a notch setting moves there) or at the bottom spans the whole display width instead of stopping at a visible side Dock. It keeps its height and window level, so an auto-hidden macOS menu bar still slides over a bar below it.
- **Notch handling** — `Off`, `Move Below Menu Bar`, `Right of Notch`, or a split layout (`Split — Active Left` / `Split — Active Right`) that flows the bar around the notch with your chosen side for the active workspace. `Right of Notch` centers the bar without a notch, or places it 8 points to the right of the notch; offsets still apply.
- **Automatically hide and show** — reveal at the bar's edge and hide when the pointer moves inward past the bar and interactions end. See [Automatic hiding](#automatic-hiding).
- **Reveal on modifier hold** — reveal automatically hidden bars while holding a chosen modifier. Displays with automatic hiding off keep their bars visible.
- **Hide empty workspaces** — omit chips for workspaces with no windows.
- **Reserve layout space** — reserve space at the bar's selected edge for tiled and layout-fullscreen windows.
- **Hide in Native Fullscreen** — hide the bar on a monitor while that monitor shows a macOS native fullscreen window, and bring it back on exit; reserved tiled layout space is left untouched so windows do not shuffle around the fullscreen session.
- **Custom accent and text colors**.
- **Per-monitor overrides** — change an individual display's bar independently.

Overlapping placement reserves only the space below the menu bar reached by the bar's actual bottom edge, after applying Y offset and constraining it to the display. A bar that fits entirely within the menu-bar area adds no reservation. Below-menu-bar, bottom, left, and right placement continue reserving the configured bar thickness regardless of offsets.

### Bottom and side placement

```yaml
workspaceBar:
  position: bottom
```

Placement follows the usable display edge, avoiding a visible Dock. X/Y offsets still apply (positive X moves right; positive Y moves upward). **Reserve layout space** reserves the configured bar thickness at the selected edge, including layout-fullscreen windows; offsets do not change that reservation.

Side bars stack upright labels and icons and scroll vertically when needed. **Bar Thickness** (`height` in `settings.yaml`) controls their width. Drag-and-drop follows the bar's horizontal or vertical order. Stats, hover previews, workspace rename panels, hidden-icon panels, and the fallback Pomni menu open inward from the displayed bar or icon.

Notch modes, including **Fill Left of Notch**, are ignored at bottom/left/right without changing your saved preference. Existing visibility settings still apply; automatically hidden bars remain overlay-only.

### Automatic hiding

Enable **Automatically hide and show the workspace bar** globally or per display:

```yaml
workspaceBar:
  autoHide: true
  autoHideRevealDelayMilliseconds: 0
  autoHideHideDelayMilliseconds: 0
```

The bar appears when the pointer touches the edge along its span, not anywhere along the display edge. Once visible, it stays up while the pointer moves along that edge on the same display. It hides when the pointer moves inward beyond the bar's thickness (height for horizontal bars, width for side bars) and interactions end. Menus, popups, previews, renaming, and sheets retain their display's bar; dragging can retain visible bars across displays.

When **Mouse Warp** routes the same edge to another display, pause over the bar to reveal it. Keep pushing toward the other display to cross. You can also cross through the gap between split panels.

The reveal edge follows the bar's placement and offsets. With no vertical offset, top bars reveal at the screen edge; below-menu-bar placement retains the path across the menu bar to the bar itself. There is no extra activation or retention padding and no animation.

**Auto-Hide Reveal Delay** is how long the pointer must stay at the edge before the bar appears; leaving the edge sooner cancels the reveal. **Auto-Hide Hide Delay** is how long the bar stays after the pointer moves inward past it and interactions end; returning to the bar sooner cancels the hide. Both default to 0 ms, apply to every display that auto-hides, and accept up to 1000 ms.

Auto-hidden bars never reserve layout space, even while visible. Manual hiding, disabling, and native-fullscreen suppression take precedence. Touching the edge or holding the reveal modifier can reveal an auto-hidden bar. The modifier hold delay applies only to the modifier trigger, and the auto-hide delays only to the pointer.

`autoHide = false` keeps a display's bar visible even when a reveal modifier is configured, and **Reserve layout space** still applies. For modifier-only reveal, enable `autoHide`, choose a `revealModifier`, and turn off **Reveal at Screen Edge** (`edgeReveal = false`). Releasing the modifier hides the bar even when the pointer rests at the edge. For example, keep external bars visible while revealing the built-in display's bar on hover or Control+Shift. Replace the example name and ID with the ones saved by the per-display settings editor.

```yaml
workspaceBar:
  autoHide: false
  revealModifier: controlShift
monitorBarOverrides:
  - id: "76533B3E-3719-421D-AB11-1F93EE2434A0"
    monitorName: Built-in Retina Display
    autoHide: true
```

### Additional appearance controls

- **Fill Left of Notch** — cover the menu-bar area to the left of the notch, or the left half of the menu bar on a display without a notch. The bar hides while macOS expands its menu overflow.
- **Menu bar appearance** — a bar placed over the menu bar (**Overlapping Menu Bar** without **Full Width**, including **Fill Left of Notch**) draws dark while the menu bar is dark, even when Pomni is light. What counts is where the bar ends up: on a notched display, **Move Below Menu Bar** places it below the menu bar, so it follows the Pomni appearance there while the same settings draw dark on a display without a notch. Bars in other positions, and full-width bars that hide the menu bar, follow the Pomni appearance.
- **Inactive Icon Opacity** — adjust unfocused app icons from 0–100%.
- **Transparent Background** — hide the bar material, tint, and border while keeping its contents interactive.
- **Solid Black Background** — use an opaque black bar; it takes precedence over **Transparent Background** when both are enabled.
- **Show Item Backgrounds** — show or hide backgrounds behind workspace groups, floating windows, scratchpads, and stats.
- **Show Accent Highlights** — show or hide the focused-workspace outline and focused-icon glow.

These options also support per-monitor overrides. See the [Settings Reference](/config/settings-reference/#workspacebar) for keys and defaults.

## Keep your macOS menu bar icons

To keep the real macOS menu bar icons, such as Wi-Fi, the clock or an app like Stats, live and clickable next to the workspace bar:

1. Set **Position** to **Overlapping Menu Bar**.
2. Turn off **Full Width**.
3. Set **Notch handling** to **Fill Left of Notch**.

The bar covers the app menus on the left, and the macOS icons stay on the right. On a display without a notch, it covers the left half of the menu bar. For one even strip, turn on **Solid Black Background**, and turn off the menu bar background in macOS's Menu Bar settings.

Use **Fill Width > Custom** to choose a narrower width in points for that display. App menus wider than the bar remain visible to its right. See [`fillLeftOfNotchWidth`](/config/settings-reference/#workspacebar).

## Excluding apps and overriding icons

Exclude individual apps or choose alternate app icons across all monitors in Settings. Icon overrides can also be configured in `settings.yaml` (see [Configuration](/config/configuration/)). Use a bracketed string key for each bundle ID so the periods stay part of its name.

```yaml
workspaceBar:
  iconOverrides:
    com.example.App: icons/custom.icns
    com.cmuxterm.app: bundle-resource:AppIconDark
```

`bundle-resource:` loads a named image packaged inside the selected app. The Settings picker discovers likely app-icon resources on demand; runtime-generated or downloaded Dock icons may not be available. Absolute paths are used as written, `~` expands to your home directory, and relative paths are resolved from the directory containing `settings.yaml`.

:::note
Overrides affect only the workspace bar. A valid override takes precedence over the app's standard icon; an unavailable or invalid image falls back to the standard icon, then the dashed placeholder when no app icon is available. Pomni does not watch image files; use Replace to reload a file changed in place.
:::
