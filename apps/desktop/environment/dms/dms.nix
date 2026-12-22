{inputs, ...}: {
  flake.modules.nixos.desktop-dms = {};

  flake.modules.homeManager.desktop-dms = {
    imports = [inputs.dankMaterialShell.homeModules.dank-material-shell];

    home.sessionVariables = {
      DMS_HIDE_TRAYIDS = "copyq";
    };

    programs.dank-material-shell = {
      enable = true;

      systemd = {
        enable = true;
        restartIfChanged = true;
      };

      enableSystemMonitoring = true;
      # enableClipboard = true;
      enableVPN = false;
      # enableBrightnessControl = false;
      # enableColorPicker = false;
      enableDynamicTheming = false;
      enableAudioWavelength = true;
      enableCalendarEvents = false;
      # enableSystemSound = true;
    };

    home.preserve.directories = [
      # first-launch and per-version changelog markers (without them the changelog opens on
      # every boot), downloaded themes; settings.json is a Home Manager link. DMS 2.x renamed
      # this from .config/DankMaterialShell, and its migration can't move a preserve mount.
      ".config/dms"
      # launcher ranking and query history, wellbeing (screen time) database, notepad
      ".local/state/dms"
    ];
    home.preserve.ephemeral = [
      # cava (enableAudioWavelength) writes its default shaders and themes on start
      ".config/cava/"
      # DMS regenerates these Hyprland snippets from its settings on start
      ".config/hypr/dms/"
    ];
  };
}
