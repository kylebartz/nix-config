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

    home.preserve.directories = [".config/DankMaterialShell"];
    # cava (enableAudioWavelength) writes its default shaders and themes on start
    home.preserve.ephemeral = [".config/cava/"];
  };
}
