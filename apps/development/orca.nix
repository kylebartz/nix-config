{
  # Orca (https://orca.dev): desktop ADE running coding agents side by side in git worktrees.
  # Not in nixpkgs; packaged from the upstream AppImage in packages/orca-ide.
  flake.modules.homeManager.development = {
    lib,
    pkgs,
    ...
  }: {
    home.packages = [pkgs.local.orca-ide];

    # .config/orca: settings, profiles, terminal history; .orca: agent hooks
    home.preserve.directories = [".config/orca" ".orca"];
    home.preserve.ephemeral = [
      ".agents/skills/orca-cli/" # Orca installs its CLI skill for agents on every launch
      ".local/bin/orca" # CLI shims, rewritten on every start
      ".local/bin/orca-ide"
    ];

    # The one Orca runtime on this machine, so phone (and other) clients reach agents without
    # anyone logged in (the user manager starts at boot via linger, see apps/users). It runs
    # Electron (this profile has SSH targets, which the lighter orcad can't serve yet), which
    # needs an X display for browser panes; with Xvfb on PATH it starts its own when there is
    # no session. The desktop launcher doesn't start a second Orca: it asks this one for a
    # window, which only shows up while it runs on the session's display (see below).
    systemd.user.services.orca-serve = {
      Unit.Description = "Orca runtime server";
      Service = {
        ExecStart = "${lib.getExe' pkgs.local.orca-ide.cli "orca-cli"} serve --supervise";
        Environment = ["PATH=${pkgs.xvfb}/bin:/run/wrappers/bin:/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin"];
        # --supervise restarts the server itself and exits 0 when it gives up
        Restart = "on-failure";
      };
      Install.WantedBy = ["default.target"];
    };

    # Move orca-serve onto the desktop while a graphical session runs (uwsm has imported
    # WAYLAND_DISPLAY/DISPLAY into the user manager by graphical-session.target), and back to
    # headless when it ends: drop the dead session's display variables first, or the server
    # would keep reconnecting to a display that's gone. Agent terminals live in Orca's terminal
    # daemon and survive the restart.
    systemd.user.services.orca-serve-display = {
      Unit = {
        Description = "Run the Orca server on the graphical session's display";
        PartOf = ["graphical-session.target"];
        After = ["graphical-session.target"];
      };
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.systemd}/bin/systemctl --user restart orca-serve.service";
        ExecStop = [
          "${pkgs.systemd}/bin/systemctl --user unset-environment WAYLAND_DISPLAY DISPLAY"
          "${pkgs.systemd}/bin/systemctl --user restart orca-serve.service"
        ];
      };
      Install.WantedBy = ["graphical-session.target"];
    };
  };
}
