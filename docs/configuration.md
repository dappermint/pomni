# Configure Pomni

The app reads YAML. You can write it by hand, generate it from Nix or keep Nix defaults and make local changes in Settings. All three routes use the same [settings reference](../website/src/content/docs/config/settings-reference.md).

## Build and check a configuration

On Apple Silicon with Xcode, Nix flakes and [Swiftly](https://www.swift.org/install/macos/) installed, run these commands in the checkout.

```sh
swiftly install
nix run .#package
example=$(nix build .#example-settings --no-link --print-out-paths)
"dist/Pomni Dev.app/Contents/MacOS/Pomni" --check-config "$example"
```

The package command uses the host Xcode toolchain and leaves a signed development bundle in `dist`. It does not install or open the app. Without a local **Pomni Dev** certificate, the bundle is signed ad hoc. See the [contributor guide](../CONTRIBUTING.md#optional-signing-certificate) for a persistent identity.

Pass a file to `--check-config` to validate it without starting the window manager. The command also reads a sibling `defaults.yaml` if present. To check the app's usual settings file, omit the path. An invalid configuration produces a diagnostic and a non-zero exit status.

## Choose where settings live

| Build | Configuration directory |
| --- | --- |
| Pomni | `~/.config/pomni` |
| Pomni Dev | `~/.config/pomni-dev` |

An absolute `XDG_CONFIG_HOME` replaces `~/.config`. Quit the other window manager before launching either build.

Start with a `settings.yaml` in the appropriate directory. For example, this gives the first window two thirds of the space when a second column opens and puts the system stats button on the right.

```yaml
niri:
  firstPairRatio: 0.6666666666666666
workspaceBar:
  enabled: true
  layout:
    leading: [apple-menu, app-menu, workspaces]
    center: []
    trailing: [stats, launcher]
    palette:
      background: "#17191B"
      foreground: "#D2D0CB"
      accent: "#B3A6BC"
```

The native bar accepts `pomni`, `apple-menu`, `app-menu`, `workspaces`, `scratchpads`, `stats` and `launcher`. Include at least one item and use each at most once. Omit `layout` for the built-in arrangement. The stats button opens a popup. The launcher opens the Applications palette, or tries to open the app named by `layout.launcherBundleID` first. Quote hex colours so YAML treats them as strings. See [Workspace Bar](../website/src/content/docs/features/workspace-bar.md) for display and appearance options.

## PomniShell

Use [PomniShell](../website/src/content/docs/features/pomnishell.md) to switch between bar layouts, share palettes and add native widgets, drawers or a floating island. See the [complete YAML example](../examples/pomnishell.yaml) and [Nix example](../nix/example.nix). Keep display settings in `workspaceBar`. When present, the active profile takes precedence over `workspaceBar.layout`.

For example, add this to your Home Manager module and switch profiles in **Settings > Workspace Bar**.

```nix
programs.pomni.settings.pomniShell = {
  profile = "default";
  profiles.default.leading = [ "apple-menu" "workspaces" "monitor" ];
  profiles.quiet.leading = [ "workspaces" "clock" ];
};
```

## Use Home Manager

Set `inputs.pomni.url = "github:dappermint/pomni/pomni";` in your flake and pass `inputs` to your Home Manager modules. The module configures the app separately from installation.

```nix
{ inputs, ... }:
{
  imports = [ inputs.pomni.homeManagerModules.default ];

  programs.pomni = {
    enable = true;
    dev = true;
    editable = true;
    settings = {
      niri.firstPairRatio = 2.0 / 3.0;
      workspaceBar = {
        enabled = true;
        layout = {
          leading = [ "apple-menu" "app-menu" "workspaces" ];
          trailing = [ "stats" "launcher" ];
        };
      };
    };
  };
}
```

Use `dev = false` (the default) for the normal build. You can also put the settings attribute set in a separate file, as in [nix/example.nix](../nix/example.nix), and use `settings = import ./settings.nix;`. Home Manager writes the JSON subset of YAML.

- **Editable** is the default. Home Manager owns `defaults.yaml`. The app stores local overrides in `settings.yaml`. An existing local setting takes precedence, including after a Home Manager switch.
- **Nix only** uses `editable = false`. Home Manager owns `settings.yaml` directly. Back up any existing local file before switching to this mode. Make persistent edits in Nix.

## How overrides work

The app reads built-in settings, then `defaults.yaml`, then `settings.yaml`. Mappings merge by key. A list replaces the whole earlier list. Remove a local key to follow the Nix value again. Set a field to `null` to use its built-in default even when Nix supplies a value.

Open **Settings → Advanced → Configuration Files → Setting Sources** to compare the keys in the last accepted files. If a change fails, open **Troubleshooting** for the file and the next step.

Settings edits rewrite the local document atomically and may change comments, formatting and key order. The app watches both files. If a change fails validation, the last valid settings stay active until you fix the problem and save again. Automatic checks for Pomni releases are off by default.

## Upgrading an existing profile

Pomni no longer writes themes to other applications. You can remove the old `appTheming` section. Pomni ignores it and preserves it when saving other settings. Existing theme files and backups stay where they are. Check for references in the other application's settings before deleting any generated files.

The `sponsors` entry in `statusMenu.hiddenMenuItems` is also safe to remove. Upstream credits live on the website.
