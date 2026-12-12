{
  flake.modules.homeManager.base = {
    programs.gh = {
      enable = true;
      settings = {
        git_protocol = "ssh";
      };
    };

    # Preserve the directory, not hosts.yml itself: gh saves logins by renaming a temp file
    # over hosts.yml, which fails (EBUSY) when hosts.yml is a single-file bind mount.
    # config.yml stays a Home Manager symlink inside the preserved directory.
    home.preserve.directories = [".config/gh"];
    home.preserve.ephemeral = [".local/state/gh/"]; # update-check lock
  };
}
