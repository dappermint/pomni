# What belongs in Pomni?

Pomni manages windows, workspaces and displays using the Niri scrolling layout. PomniShell shows and controls that state. Settings, YAML and Nix configure both.

## What changed

| Area | Decision | Effect |
| --- | --- | --- |
| Layout engines | Niri-only. Removed Dwindle BSP layout, tile groups and per-display Dwindle overrides. | Single scrolling layout model across code, settings and tests. |
| Window chrome | Removed custom window borders (`borders`, `monitorBorderOverrides`) and inactive-window dimming (`inactiveWindowDimming`). | Relies on native macOS focus cues and Overview active-workspace shape indicators (border + accent pill). |
| Drop-down terminal | Removed Quake Terminal and `GhosttyKit.xcframework` completely. | No embedded terminal runtime, binary xcframework, or `libz`/`libc++` link dependency. |
| Extra utilities | Removed app self-updater, focus-follows-mouse, launcher, clipboard history, window switcher and scratchpads. | Keeps Pomni focused on tiling, workspaces, Overview, PomniShell and local IPC. |
| Themes | Keep Pomni's own palettes. Remove the template engine, file writers and reload commands for Ghostty, kitty and Neovim. | Pomni leaves existing files alone. Old `appTheming` values survive unrelated settings edits as retired keys. See [configuration](configuration.md). |
| Credits | Keep [upstream credits](upstream-credits.md) in the repository and on the website. | Drops the scrolling gallery, 37 images and launch overlay artwork. |
| Release packaging | Strip local symbols and debugging information from the app and CLI copies before signing. | Developers keep original build products and debug symbols. |
| CI and tooling | Replaced upstream Blacksmith/release/canary/draft-pr/greetings workflows with standard `ubuntu-latest` CI for tooling, pins, IPC wire and native config checks. | Local Apple Silicon verification handles Swift builds, tests and live checks. |
| Install flow | Added `nix run .#install` and `make install` via `Scripts/install-app.sh`. | Builds `release dev`, checks config and codesign, backs up `/Applications/Pomni.app`, replaces and relaunches it. |
| PomniShell | Combine the readings requested by bar layouts and open popovers across displays. Tick clocks by the minute unless their format needs seconds. | Closing a drawer stops sampling metrics only it requested. |
| Menu and workspace bars | Skip notification target collection when badges are off. Stop Hidden Bar observers with an empty selection. | Enabling badges or choosing an item starts the relevant work again. |
| Overview and workspace swipes | Capture live wallpaper on a separate queue and connection. Combine pending size requests per display within each cache. | Window input and metadata queries stay responsive during slow captures. |
| Command palette & Menu Anywhere | Removed `CommandPalette` and `MenuAnywhere` completely. | Drops palette UI, menu scanning and global menu popup runtime. |
| Status bar & WorkspaceBar chrome | Replaced custom `StatusBar` panel and badges with a native `NSMenu` status item (`313` lines). Trimmed non-core `WorkspaceBar` chrome. | Lighter menu-bar footprint using native AppKit menu behavior. |
| Onboarding & diagnostics | Removed `Welcome`/`MonitorSetup` wizards, `IPCJSONWriter`, and on-demand `Diagnostics` traces (`9,732` → `513` lines). | Smaller settings and runtime surface without trace recorders. |
| Vertical Niri & edge peeks | Removed portrait/vertical Niri orientation (`monitorOrientationOverrides`) and `edgePeekPercent` (`SettingsDocument` keeps both as retired keys). | Single horizontal scrolling layout axis across code, config and tests. |

## Current footprint

A large directory identifies a maintenance cost. Line counts include comments and blank lines.

| Area | Swift lines in selected directories | Decision |
| --- | ---: | --- |
| Controller, Niri layout and Accessibility (`Controller`, `Layout`, `Ax`) | 77,601 | Keep horizontal Niri scrolling layout, window tracking and app compatibility handling. |
| Overview (`Core/Overview`) | 10,152 | Keep previews, live backgrounds and active-workspace border/pill shape cue. |
| Configuration (`Core/Config`) | 7,046 | Keep one settings model for UI, YAML and Nix-generated defaults. |
| CLI, IPC and automation (`IPC`, `PomniIPC`, `PomniCtl`, `PomniAutomation`) | 6,908 | Keep the local automation interface. IPC is opt-in. |
| Workspace bar, PomniShell and System Stats (`UI/WorkspaceBar`, `UI/PomniShell`, `UI/SystemStats`) | 5,843 | Keep core native widgets and on-demand stats sampling. |
| Hidden Bar (`UI/HiddenBar`) | 4,997 | Keep optional menu-bar item concealment. |
| Diagnostics (`Core/Diagnostics`) | 513 | Minimal diagnostics surface only (tracing recorders removed). |
| Status bar (`UI/StatusBar`) | 313 | Native `NSMenu` status item replacing the custom panel. |

## Measurements

| Tree | Total files | Total bytes | Swift files | Swift bytes | Swift lines |
| --- | ---: | ---: | ---: | ---: | ---: |
| OmniWM base `bd1c0fa01` (`Sources`) | 2,503 | 20,360,641 | 2,151 | 14,209,957 | — |
| Pomni before first pass `018b40e4a` (`Sources`) | 1,618 | 13,091,583 | 1,574 | 9,991,738 | — |
| Pomni after first pass `d8ae6557d` (`Sources`) | 1,549 | 10,489,720 | 1,542 | 9,816,197 | 257,210 |
| Pomni before diet waves (`Sources`) | 1,311 | 8,167,850 | 1,308 | 8,157,303 | 214,288 |
| Pomni current working tree (`Sources`) | 510 | 6,178,998 | 507 | 6,168,451 | 161,897 |
| Pomni before diet waves (`Tests`) | 838 | 11,558,600 | 631 | 9,591,128 | 214,760 |
| Pomni current working tree (`Tests`) | 679 | 8,866,280 | 477 | 7,267,622 | 163,053 |

Compared to the first pass (`d8ae6557d`), `Sources` dropped by 95,313 Swift lines and 1,035 Swift files (about 3.65 MB of Swift source). Compared to the base OmniWM tree (`bd1c0fa01`), `Sources` dropped by 1,644 Swift files and 8.04 MB of Swift source. `Tests` holds 163,053 Swift lines across 477 Swift files.

For release size, sum regular file lengths in each signed `.app` built with the same toolchain and architecture. Neither source size nor bundle size predicts resident memory or CPU use.
