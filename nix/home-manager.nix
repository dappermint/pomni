{ config, lib, pkgs, ... }:
let
  cfg = config.programs.omniwmFork;
  directory = if cfg.dev then "omniwm-dev" else "omniwm";
  file = if cfg.editable then "defaults.yaml" else "settings.yaml";
  json = pkgs.formats.json { };
in
{
  options.programs.omniwmFork = {
    enable = lib.mkEnableOption "declarative OmniWM settings";

    settings = lib.mkOption {
      type = lib.types.attrsOf json.type;
      default = { };
      example = {
        general.ipcEnabled = true;
        workspaceBar.layout.leading = [ "workspaces" "stats" ];
      };
      description = "OmniWM settings. Attribute names match the keys in the YAML document.";
    };

    editable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Generate defaults.yaml and keep edits from the Settings window in settings.yaml.
        Set to false to manage settings.yaml directly and keep it read-only.
      '';
    };

    dev = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Write configuration for the OmniWM Dev bundle.";
    };
  };

  config = lib.mkIf cfg.enable {
    xdg.configFile."${directory}/${file}".text = builtins.toJSON cfg.settings + "\n";
  };
}
