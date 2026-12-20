# What belongs in Pomni?

Pomni manages windows, workspaces and displays. PomniShell shows and controls that state. Settings, YAML and Nix configure both. The first pass removed features that made Pomni responsible for other apps and cut work that ran even when nobody could see the result.

## What changed

| Area | Decision | Effect |
| --- | --- | --- |
| Themes | Keep Pomni's own palettes. Remove the template engine, file writers and reload commands for Ghostty, kitty and Neovim. | Pomni leaves existing files alone. Old `appTheming` values survive unrelated settings edits. See [configuration](configuration.md). |
| Credits | Keep [upstream credits](upstream-credits.md) in the repository and on the website. | The app drops the scrolling gallery and 37 images. The launch overlay and its artwork are gone. SwiftPM bundles the status item PDF and kitty helper. |
| Release packaging | Strip local symbols and debugging information from the app and CLI copies before signing. | Developers keep the original build products and debug symbols. Keep matching symbols when distributing a build for crash reports. |
| Startup | Create the drop-down terminal on first use. Compute the executable hash when a client requests the version. | First use pays the initialisation cost. The default build still links GhosttyKit. |
| PomniShell | Combine the readings requested by bar layouts and open popovers across displays. Tick clocks by the minute unless their format needs seconds. | Closing a drawer stops sampling metrics only it requested. A visible graph keeps its history when other readings change. |
| Menu and workspace bars | Skip notification target collection when badges are off. Stop Hidden Bar observers with an empty selection. | Enabling badges or choosing an item starts the relevant work again. |
| Overview and workspace swipes | Capture live wallpaper on a separate queue and connection. Combine pending size requests per display within each cache. | Window input and metadata queries can continue during slow captures. Overview can briefly show a plain background. A swipe preview can wait for its backdrop. |

## What remains

A large directory identifies a maintenance cost. To decide whether a feature costs time at idle, check when its timers, observers and services start and stop.

| Area | Swift lines in selected directories | Decision |
| --- | ---: | --- |
| Controller, layouts and Accessibility | 104,375 | Keep both Niri and Dwindle, window tracking and app compatibility handling. Profile event processing before removing workarounds. |
| CLI, IPC and automation | 16,398 | Keep the local automation interface. IPC is opt-in. Removing a command also affects clients. |
| Overview | 10,774 | Keep previews and live backgrounds. Investigate thumbnail memory on multiple high-resolution displays next. |
| Command palette and launcher | 10,446 | Keep one entry point for actions, applications and windows. Measure file indexing independently of palette display. |
| Configuration | 9,849 | Keep one settings model for the UI and YAML, including Nix-generated defaults. |
| Diagnostics | 9,769 | Keep on-demand tracing for layout and focus bugs. Check overhead with tracing off before pruning it. |
| Workspace bar and PomniShell | 9,005 | Keep native widgets. Test idle cost with no metrics, an open drawer and a visible monitor separately. |
| Drop-down terminal | 6,055 | First candidate for a smaller build variant. Compare signed builds with and without GhosttyKit before committing to a second build and test matrix. |
| Hidden Bar | 4,929 | Keep optional. Its item discovery and permissions are specific to hiding menu extras. |
| Clipboard history, window switcher and system stats | 3,208 | Keep history opt-in, switcher previews on demand and the system stats popup sampler tied to presentation. |

## Measurements

| Revision | Files under `Sources` | Bytes under `Sources` | Swift files | Swift bytes |
| --- | ---: | ---: | ---: | ---: |
| OmniWM base `bd1c0fa01` | 2,503 | 20,360,641 | 2,151 | 14,209,957 |
| Pomni before this pass `018b40e4a` | 1,618 | 13,091,583 | 1,574 | 9,991,738 |
| Pomni after the first pass `d8ae6557d` | 1,549 | 10,489,720 | 1,542 | 9,816,197 |

This pass removed a net 4,732 Swift lines from `Sources`, leaving 257,210. Most of the reduction in source-tree bytes came from images. The earlier fork accounts for the rest of the difference from OmniWM.

To reproduce the counts, use `git ls-tree -rl REV -- Sources` and sum the fourth column for all files and again for paths ending in `.swift`. Line counts include comments and blank lines. The directory totals above cover selected implementations and exclude related code elsewhere. Tests, the website, external dependencies and build products are outside `Sources`.

For release size, sum regular file lengths in each signed `.app` built with the same toolchain and architecture. Compare the main executable, CLI and resources separately. For runtime measurements, hold the displays, open windows and profile constant. Measure idle and first use separately. Neither source size nor bundle size predicts resident memory or CPU use.
