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
      # Orca installs its agent hooks into ~/.claude as well as CLAUDE_CONFIG_DIR on every start;
      # Claude Code reads only the latter (.config/claude, preserved in claude-code.nix)
      ".claude/settings.json"
    ];

    # One Orca runtime serves this profile at a time, either of two:
    #   orca-serve    headless (`orca serve`, never opens a window). Starts at boot without
    #                 a login (linger, see apps/users) so the phone reaches agents.
    #   orca-desktop  the desktop app, started from the launcher. It serves the phone too.
    # Opening the app stops the server, and the server comes back when the app exits or the
    # session ends. Agent terminals live in Orca's terminal daemon and survive the handover.
    # Launching the app while the server holds the profile would only hand the request to the
    # server, which has no window to show.
    # No Conflicts= between them: a switch re-starts default.target's wants, and a conflict
    # would let that start of orca-serve stop the open app. The app stops the server itself
    # (ExecStartPre), and the server declines to start while the app runs (ExecCondition).
    systemd.user.services.orca-serve = {
      Unit = {
        Description = "Orca runtime server (headless)";
      };
      Service = {
        # exit 1 skips the start without failing the unit
        ExecCondition = "${pkgs.runtimeShell} -c '! ${pkgs.systemd}/bin/systemctl --user is-active --quiet orca-desktop.service'";
        ExecStart = "${lib.getExe' pkgs.local.orca-ide.cli "orca-cli"} serve --supervise";
        # Electron (this profile has SSH targets, which the lighter orcad can't serve yet);
        # browser panes need an X display, so it starts Xvfb when there is no session
        Environment = ["PATH=${pkgs.xvfb}/bin:/run/wrappers/bin:/etc/profiles/per-user/%u/bin:/run/current-system/sw/bin"];
        # --supervise restarts the server itself and exits 0 when it gives up
        Restart = "on-failure";
      };
      Install.WantedBy = ["default.target"];
    };

    systemd.user.services.orca-desktop = {
      Unit = {
        Description = "Orca desktop app";
        PartOf = ["graphical-session.target"];
        After = ["graphical-session.target"];
        # a switch must not close the open app
        X-SwitchMethod = "keep-old";
      };
      Service = {
        # waits until the server has released the profile
        ExecStartPre = "${pkgs.systemd}/bin/systemctl --user stop orca-serve.service";
        ExecStart = lib.getExe pkgs.local.orca-ide;
        ExecStopPost = "${pkgs.systemd}/bin/systemctl --user --no-block start orca-serve.service";
        Slice = "app-graphical.slice";
      };
    };

    # Replaces the package's entry (same id): start the app unit, or hand links and focus
    # requests to the running app. (A link that cold-starts the app only opens it.)
    xdg.desktopEntries.orca-ide = {
      name = "Orca";
      genericName = "IDE";
      comment = "Next-gen IDE for parallel agentic development";
      icon = "orca-ide";
      exec = "${pkgs.writeShellScript "orca-desktop-open" ''
        if ${pkgs.systemd}/bin/systemctl --user is-active --quiet orca-desktop.service; then
          exec ${lib.getExe pkgs.local.orca-ide} "$@"
        fi
        exec ${pkgs.systemd}/bin/systemctl --user start orca-desktop.service
      ''} %U";
      categories = ["Development" "IDE"];
      mimeType = ["text/markdown" "text/csv" "text/tab-separated-values" "x-scheme-handler/orca"];
      settings = {
        StartupWMClass = "orca";
        Keywords = "IDE;agent;agents;AI;coding;terminal;git;worktree;";
      };
    };
  };
}
