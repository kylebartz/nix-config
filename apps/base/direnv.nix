{
  flake.modules.homeManager.base = {config, ...}: {
    programs.direnv = {
      enable = true;
      nix-direnv.enable = true;
      config = {
        global = {
          hide_env_diff = true;
          warn_timeout = "100s";
          # drop direnv's own loading/export lines; errors (blocked .envrc, eval failures) still print
          log_filter = "^$";
        };
        # Auto-trust our own checkouts, including Orca worktrees (~/Code/.worktrees): `direnv allow`
        # is recorded per path, so every new worktree would otherwise start blocked. ~/Code is for
        # trusted repos only; clone anything you're just inspecting elsewhere, where it stays
        # blocked. Prefixes are plain string matches, so each must end in "/".
        whitelist.prefix = [
          "${config.home.homeDirectory}/Code/"
          "${config.home.homeDirectory}/.nix-config/"
        ];
      };
    };

    home.preserve.directories = [".local/share/direnv"];
  };
}
