---
title: Configuration
description: Edit YAML or generate the settings file with Nix, then apply changes live.
sidebar:
  order: 1
---

## Edit settings.yaml

Pomni reads `~/.config/pomni/settings.yaml`. If you set an absolute `XDG_CONFIG_HOME`, the file is `$XDG_CONFIG_HOME/pomni/settings.yaml`. The Dev app uses `pomni-dev` in place of `pomni`.

Start with the settings you want to change. Missing keys keep their defaults. Use one mapping at the top level. Put each section in the file once and combine its settings underneath it.

```yaml
general:
  animationsEnabled: true
gaps:
  size: 8
niri:
  firstPairRatio: 0.666666667
workspaceBar:
  enabled: true
  layout:
    leading: [apple-menu, app-menu, workspaces]
    center: []
    trailing: [stats, launcher]
```

Quote strings that might otherwise be numbers or booleans, such as a workspace named `"1"`. Indent nested settings with spaces. Lists replace the default list, so check the [hotkeys reference](/config/settings-reference/#hotkeys) before supplying your own bindings.

Check a file with `Pomni --check-config /path/to/settings.yaml`. It validates the file with any defaults in the same directory and exits without starting the window manager.

## Generate settings with Nix

Import the fork's Home Manager module to keep your Settings edits across rebuilds. This example assumes your flake input is called `pomni` and you pass `inputs` to Home Manager.

```nix
{ inputs, ... }:
{
  imports = [ inputs.pomni.homeManagerModules.default ];
  programs.pomni = {
    enable = true;
    dev = true;
    editable = true;
    settings.gaps.size = 8;
  };
}
```

Open **Settings → Advanced → Configuration Files → Setting Sources** to see which keys come from each file. Remove a key from `settings.yaml` to inherit its default again. If a file fails validation, the list reflects the last accepted configuration. See **Troubleshooting** for the error.

Set `dev = false` for the normal app. In editable mode, Home Manager generates `defaults.yaml` and the app keeps local changes in `settings.yaml`. Local values win. Mappings merge by key and lists replace earlier lists. Remove a local key to inherit its Nix value again. A local `null` restores the built-in default.

Set `editable = false` to have Home Manager own `settings.yaml` directly. You can also generate this read-only file without importing the module. JSON is valid YAML, so this example needs no extra packages.

```nix
{
  xdg.configFile."pomni/settings.yaml".text = builtins.toJSON {
    general.animationsEnabled = true;
    gaps.size = 8;
    niri.firstPairRatio = 0.666666667;
    workspaceBar = {
      enabled = true;
      layout = {
        leading = [ "apple-menu" "app-menu" "workspaces" ];
        center = [ ];
        trailing = [ "stats" "launcher" ];
      };
    };
  };
}
```

If you already have a settings file, back it up before letting Home Manager create the link. Make persistent changes in your Nix configuration when the link points into the read-only Nix store.

## Settings window

For a writable file, the Settings window updates the changed fields and saves the document atomically. The writer serialises the document, so comments, formatting and key order may change. Use a managed file if you prefer to keep the original source under version control.

## Live reload and recovery

Saving either file with valid settings updates the running app. An unknown field, an invalid value or a gesture conflict can reject the change. Check the diagnostic, correct the file and save again. The last valid configuration remains active after a failed reload.

## Runtime state lives elsewhere

Volatile runtime state is kept out of the config file so `settings.yaml` stays clean for dotfile management. Clipboard history, update-check timestamps, the persisted window restore catalog (including Niri column and Dwindle tree placements), the Quake terminal's custom frame, and the last palette mode live in `${XDG_STATE_HOME:-$HOME/.local/state}/pomni`. `XDG_STATE_HOME` is honored only when it is an absolute path beginning with `/`; otherwise Pomni uses `~/.local/state/pomni`.

The separate **Pomni Dev** app uses `pomni-dev` instead of `pomni` for both its config and state directories. See [Building from Source](/developers/building/) for the development build workflow.

## What's in the file

The full schema is documented key by key in the [Settings Reference](/config/settings-reference/). At the top level:

| Table / array | Covers |
| --- | --- |
| [`general`](/config/settings-reference/#general) | Hotkeys master switch, Hyper key, default layout, updates, IPC, animations |
| [`focus`](/config/settings-reference/#focus) | Focus-follows-mouse and monitor-edge focus behavior |
| [`mouseWarp`](/config/settings-reference/#mousewarp) | Cursor warping between monitors |
| [`routing`](/config/settings-reference/#routing) | macOS vs. custom routing and saved arrangements per connected display set |
| [`monitors`](/config/settings-reference/#monitors) | Optional ranking that decides which connected display is Main, Secondary, and so on |
| [`gaps`](/config/settings-reference/#gaps) | Inner and outer gaps |
| [`niri`](/config/settings-reference/#niri) | Scrolling (Niri) layout options |
| [`dwindle`](/config/settings-reference/#dwindle) | Dwindle (BSP) layout options |
| [`borders`](/config/settings-reference/#borders) | Focused-window border |
| [`overview`](/config/settings-reference/#overview) | Overview visibility, zoom, input and colors |
| [`windowSwitcher`](/config/settings-reference/#windowswitcher) | Command-Tab / Option-Tab window switcher |
| [`keyboardModes`](/config/settings-reference/#keyboardmodes) | Shortcut pause timeout |
| [`pomniShell`](/features/pomnishell/) | Named profiles, shared palettes, native widgets, drawers and an optional island |
| [`workspaceBar`](/config/settings-reference/#workspacebar) | Workspace bar appearance and behavior |
| [`gestures`](/config/settings-reference/#gestures) | Mouse and trackpad gestures |
| [`statusBar`](/config/settings-reference/#statusbar) | Menu bar icon extras |
| [`statusMenu`](/config/settings-reference/#statusmenu) | Status menu panel contents |
| [`hiddenBar`](/config/settings-reference/#hiddenbar) | Menu bar icon concealment |
| [`clipboard`](/config/settings-reference/#clipboard) | Clipboard history limits |
| [`launcher`](/config/settings-reference/#launcher) | Saved applications, commands, scripts and CLI launches; execution defaults and discovery folders |
| [`commandPalette`](/config/settings-reference/#commandpalette) | Unified search and the palette modes it covers |
| [`quakeTerminal`](/config/settings-reference/#quaketerminal) | Drop-down terminal |
| [`scratchpads`](/config/settings-reference/#scratchpads) | Scratchpad slot labels |
| [`appearance`](/config/settings-reference/#appearance) | Light/dark appearance of Pomni's own UI |
| [`hotkeys`](/config/settings-reference/#hotkeys) | One entry per assignable action |
| [`workspaces`](/config/settings-reference/#workspaces) | Workspace definitions |
| [`appRules`](/config/settings-reference/#apprules) | Per-app window rules |
| [`monitor*Overrides`](/config/settings-reference/#per-monitor-overrides) | Per-monitor bar, orientation, Niri, Dwindle, and gap overrides |

## Upgrading an existing profile

Pomni no longer writes themes to other applications. You can remove the old `appTheming` section. Pomni ignores it and preserves it when saving other settings. Existing theme files and backups stay where they are. Check for references in the other application's settings before deleting any generated files.

The `sponsors` entry in `statusMenu.hiddenMenuItems` is also safe to remove. Upstream credits live on the website.
