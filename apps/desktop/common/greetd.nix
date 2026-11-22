{
  flake.modules.nixos.desktop = {
    lib,
    pkgs,
    config,
    host,
    ...
  }: let
    # Default to the uwsm-managed session. The plain "Hyprland" session never starts
    # graphical-session.target, so systemd user services (dms, hypridle, wallpaper) don't start.
    defaultCmd = {
      hyprland = "${lib.getExe config.programs.uwsm.package} start -e -D Hyprland hyprland.desktop";
    };
  in {
    services.greetd = {
      enable = true;
      useTextGreeter = true;
      settings = {
        default_session = {
          command = lib.concatStringsSep " " (
            [
              (lib.getExe pkgs.tuigreet)
              "--time"
              "--sessions ${config.services.displayManager.sessionData.desktops}/share/wayland-sessions"
              "--remember"
              "--remember-user-session"
            ]
            ++ lib.optional (defaultCmd ? ${host.compositor}) "--cmd '${defaultCmd.${host.compositor}}'"
          );
          user = "greeter";
        };
      };
    };

    # remembered user/session, otherwise lost on every rollback and tuigreet falls back
    # to the first session in the list
    preserve.system.directories = [
      {
        directory = "/var/cache/tuigreet";
        user = "greeter";
        group = "greeter";
        mode = "0755";
      }
    ];
  };
}
