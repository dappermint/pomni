{
  general.updateChecksEnabled = false;
  niri.firstPairRatio = 2.0 / 3.0;
  workspaceBar = {
    enabled = true;
    position = "overlappingMenuBar";
    notchMode = "fillLeftOfNotch";
  };
  pomniShell = {
    profile = "default";
    palettes.dusk = {
      background = "#17191B";
      foreground = "#D2D0CB";
      accent = "#B3A6BC";
    };
    profiles.default = {
      theme = "dusk";
      leading = [ "apple-menu" "app-menu" "workspaces" "monitor" ];
      trailing = [ "launcher" ];
      widgets.monitor = {
        type = "monitor";
        look = "trace";
        metrics = [ "cpu" "memory" "network" ];
      };
    };
    profiles.quiet = {
      theme = "dusk";
      leading = [ "pomni" "workspaces" ];
      trailing = [ "clock" ];
    };
  };
}
