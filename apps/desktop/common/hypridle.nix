{
  flake.modules.homeManager.desktop = {
    lib,
    config,
    ...
  }: let
    hyprctl = lib.getExe' config.wayland.windowManager.hyprland.package "hyprctl";
  in {
    # Idle only blanks the screen; nothing locks on idle or sleep. Locking is driven by YubiKey
    # presence instead (see apps/yubikey/presence-lock.nix), and the locker is DMS.
    services.hypridle = {
      enable = true;
      settings = {
        general.after_sleep_cmd = "${hyprctl} dispatch dpms on";

        listener = [
          {
            timeout = 300;
            on-timeout = "${hyprctl} dispatch dpms off";
            on-resume = "${hyprctl} dispatch dpms on";
          }
        ];
      };
    };
  };
}
