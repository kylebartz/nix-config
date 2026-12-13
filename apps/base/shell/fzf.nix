{
  flake.modules.homeManager.base = {
    programs.fzf = {
      enable = true;
      # atuin owns Ctrl-R (shell history); fzf keeps Ctrl-T (files) and Alt-C (cd)
      historyWidget.command = "";
    };

    stylix.targets.fzf.enable = true;
  };
}
