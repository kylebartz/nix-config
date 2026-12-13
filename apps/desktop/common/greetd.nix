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

    # Autologin once per boot, but only when something vouched for it by creating
    # /run/autologin-allowed before greetd started (the yubikey aspect does, when an allowed key
    # is plugged in). Otherwise this exits at once and greetd shows the normal greeter.
    users = lib.attrNames host.users;
    autologin = lib.optionalAttrs (defaultCmd ? ${host.compositor} && lib.length users == 1) {
      user = lib.head users;
      command = toString (pkgs.writeShellScript "autologin-if-allowed" ''
        [ -e /run/autologin-allowed ] || exit 0
        exec ${defaultCmd.${host.compositor}}
      '');
    };
  in {
    services.greetd = {
      enable = true;
      useTextGreeter = true;
      settings = {
        initial_session = lib.mkIf (autologin != {}) autologin;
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
