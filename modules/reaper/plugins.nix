{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.programs.reaper;

  homePathPrefix = "${config.home.homeDirectory}${lib.optionalString (cfg.plugins.homePrefix != null) "/${cfg.plugins.homePrefix}"}";
  mkPluginsPath = format:
    (pkgs.lib.concatStringsSep ";" [
      "${homePathPrefix}/.${format}"
      "/etc/profiles/per-user/${config.home.username}/lib/${format}"
      "${config.home.homeDirectory}/.nix-profile/lib/${format}"
      "/run/current-system/sw/lib/${format}"
    ])
    + ";";

  vstPath =
    (lib.optionalString (cfg.plugins.vst3Path != null) cfg.plugins.vst3Path)
    + (lib.optionalString (cfg.plugins.vst2Path != null) cfg.plugins.vst2Path);
in {
  options.programs.reaper.plugins = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable Reaper Plugins default configuration (vst, clap, lv2 paths)";
    };

    homePrefix = lib.mkOption {
      type = with lib.types; nullOr singleLineStr;
      default = null;
      description = "Sets a prefix for local plugins path. Default expects the folders in home root";
    };

    vst3Path = lib.mkOption {
      type = with lib.types; nullOr singleLineStr;
      default = mkPluginsPath "vst3";
    };

    vst2Path = lib.mkOption {
      type = with lib.types; nullOr singleLineStr;
      default = mkPluginsPath "vst2";
    };

    clapPath = lib.mkOption {
      type = with lib.types; nullOr singleLineStr;
      default = mkPluginsPath "clap";
    };

    lv2Path = lib.mkOption {
      type = with lib.types; nullOr singleLineStr;
      default = mkPluginsPath "lv2";
    };
  };

  config = lib.mkIf cfg.enable {
    programs.reaper.settings = {
      reaper = {
        vstpath = lib.mkIf (vstPath != "") vstPath;
        clap_path_linux-x86_64 = lib.mkIf (cfg.plugins.clapPath != null) cfg.plugins.clapPath;
        lv2path_linux = lib.mkIf (cfg.plugins.lv2Path != null) cfg.plugins.lv2Path;
      };
    };
  };
}
