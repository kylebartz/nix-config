{
  pkgs,
  lib,
  config,
  ...
}: let
  cfg = config.programs.reaper;
  reaperDir = "${config.xdg.configHome}/REAPER";

  toINI = lib.generators.toINI {};

  # reaper.ini = settings
  # reaper-kb.ini = keyboard shortcuts
  # reaper-mouse.ini = mouse shortcuts
  # reaper-themeconfig.ini = theme configurations
  reaperIni = lib.types.attrsOf (pkgs.formats.json {}).type;

  reaper-settings-ini = pkgs.writeText "reaper-settings-ini" (toINI cfg.settings);
in {
  options.programs.reaper = {
    enable = lib.mkEnableOption "Reaper";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.reaper;
    };

    extensions = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [];
    };

    settings = lib.mkOption {
      type = reaperIni;
      default = {};
      description = "Settings to add to reaper.ini";
    };
  };

  imports = [
    ./theme.nix
    ./plugins.nix
    ./version.nix
  ];

  config = lib.mkIf cfg.enable {
    home.packages = [cfg.package];

    # Install extensions
    xdg.configFile."REAPER" = {
      source = pkgs.symlinkJoin {
        name = "reaper-extensions";
        paths = cfg.extensions;
      };
      recursive = true;
      force = true;
    };

    # Generate the configuration files
    home.activation.reaperFileGeneration = lib.hm.dag.entryAfter ["linkGeneration"] ''
      cp --remove-destination --no-preserve=mode ${reaper-settings-ini} ${reaperDir}/reaper.ini
    '';
  };
}
