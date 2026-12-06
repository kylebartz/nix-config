{
  flake.modules.homeManager.desktop = {
    lib,
    config,
    ...
  }: let
    hyprctl = lib.getExe' config.wayland.windowManager.hyprland.package "hyprctl";
    # hyprctl dispatch takes a Lua dispatcher expression since Hyprland switched to Lua config
    dpms = action: "${hyprctl} dispatch 'hl.dsp.dpms({ action = \"${action}\" })'";
  in {
    # Idle only blanks the screen; nothing locks on idle or sleep. Locking is driven by YubiKey
    # presence instead (see apps/yubikey/presence-lock.nix), and the locker is DMS.
    services.hypridle = {
      enable = true;
      settings = {
        general.after_sleep_cmd = dpms "on";

        listener = [
          {
            timeout = 300;
            on-timeout = dpms "off";
            on-resume = dpms "on";
          }
        ];
      };
    };
  };
}
