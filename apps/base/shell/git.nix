{
  flake.modules.homeManager.base = {
    programs.git = {
      enable = true;
      lfs.enable = true;
      settings = {
        alias = {
          last = "log -1 HEAD --stat";
        };
        init.defaultBranch = "main";
        merge.conflictStyle = "zdiff3";
        # pushing a new branch sets its upstream instead of failing
        push.autoSetupRemote = true;
        user = {
          name = "Kyle Bartz";
          email = "mail@kyle.fail";
        };
      };
      ignores = [
        ".direnv"
      ];
    };
  };
}
