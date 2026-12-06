{
  flake.modules.homeManager.desktop-dms = {
    pkgs,
    host,
    ...
  }: let
    awww-random-wallpaper = pkgs.writeShellScript "awww-random-wallpaper" ''
      #!/usr/bin/env bash

      INTERVAL=300

      # awww-daemon may not have created its socket yet when this starts alongside it
      until awww query >/dev/null 2>&1; do
        sleep 0.5
      done

      while true; do
        find "$1" -type f \
          | while read -r img; do
            echo "$((RANDOM % 1000)):$img"
          done \
          | sort -n | cut -d':' -f2- \
          | while read -r img; do
            awww img "$img" --transition-fps 60 --transition-type any
            sleep $INTERVAL
          done
      done
    '';
  in {
    services.awww = {
      enable = true;
    };

    systemd.user.services.awww-random-wallpaper = {
      Unit = {
        Description = "awww daemon to select a random wallpaper";
        PartOf = ["awww.service"];
        After = ["awww.service"];
      };

      Service = {
        ExecStart = "${awww-random-wallpaper} ${host.wallpaper-directory}";
        Restart = "on-failure";
      };

      Install.WantedBy = ["awww.service"];
    };
  };
}
