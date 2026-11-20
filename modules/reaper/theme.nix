{
  pkgs,
  lib,
  config,
  ...
}: let
  cfg = config.programs.reaper;
in {
  config = lib.mkIf cfg.enable {
    programs.reaper.settings = {
      reaper = {
        lastthemefn5 = "${config.xdg.configHome}/REAPER/ColorThemes/Reapertips.ReaperTheme";
      };
    };

    xdg.configFile = {
      "REAPER/ColorThemes/Reapertips.ReaperThemeZip".source = pkgs.nur.repos.mrtnvgr.reapertips-dark.override {
        undimmed = true;
        colored_track_names = true;
      };

      "REAPER/libSwell-user.colortheme".source = ./libSwell-user.colortheme;

      "REAPER/Data/color_maps/default.png".source = pkgs.fetchurl {
        url = "https://i.imgur.com/Ca0JhRF.png";
        hash = "sha256-FSANQn2V4TjYUvNr4UV1qUhOSeUkT+gsd1pPj4214GY=";
      };
    };

    # required fonts for reapertips theme
    home.packages = with pkgs; [
      fira-sans
      roboto
    ];
  };
}
