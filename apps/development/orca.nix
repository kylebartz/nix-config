{
  # Orca (https://orca.dev): desktop ADE running coding agents side by side in git worktrees.
  # Not in nixpkgs; packaged from the upstream AppImage in packages/orca-ide.
  flake.modules.homeManager.development = {pkgs, ...}: {
    home.packages = [pkgs.local.orca-ide];

    # .config/orca: settings, profiles, terminal history; .orca: agent hooks
    home.preserve.directories = [".config/orca" ".orca"];
    # Orca installs its CLI skill for agents on every launch
    home.preserve.ephemeral = [".agents/skills/orca-cli/"];
  };
}
