{
  flake.modules.homeManager.base = {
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
      };
    };

    home.preserve.directories = [".local/share/direnv"];
  };
}
