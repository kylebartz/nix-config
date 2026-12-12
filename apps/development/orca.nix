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

    # Headless runtime, so phone (and other) clients reach agents without the desktop app open
    # or anyone logged in (the user manager starts at boot via linger, see apps/users). With the
    # desktop app running, --supervise waits for it to quit instead of fighting over the profile.
    # It runs Electron (this profile has SSH targets, which the lighter orcad can't serve yet),
    # which needs an X display for browser panes; with Xvfb on PATH it starts its own.
    systemd.user.services.orca-serve = {
      Unit.Description = "Orca runtime server (headless)";
      Service = {
        ExecStart = "${lib.getExe' pkgs.local.orca-ide.cli "orca-cli"} serve --supervise";
        Environment = ["PATH=${pkgs.xvfb}/bin:/run/wrappers/bin:/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin"];
        # --supervise restarts the server itself and exits 0 when it gives up
        Restart = "on-failure";
      };
      Install.WantedBy = ["default.target"];
    };
  };
}
