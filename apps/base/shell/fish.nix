{
  flake.modules.nixos.base = {
    programs.fish = {
      enable = true;
      vendor = {
        completions.enable = true;
        config.enable = true;
        functions.enable = true;
      };
    };

    preserve.users.directories = [".local/share/fish"];
  };

  flake.modules.homeManager.base = {
    programs.fish = {
      enable = true;
      functions = {
        fish_greeting = "";
      };
      # Tab accepts the autosuggestion when one is showing, otherwise completes as usual
      interactiveShellInit = ''
        bind tab 'if commandline --showing-suggestion; commandline -f accept-autosuggestion; else; commandline -f complete; end'
      '';
      shellAliases = {
        ".." = "cd ..";
        "..." = "cd ../..";
        cat = "bat";
        ls = "eza";
        ll = "eza -la";
        grep = "rg";

        us = "systemctl --user";
        rs = "sudo systemctl";

        # babylon has two NICs; send to both since only one may be wake-capable
        babylon-wake = "wakeonlan -i 255.255.255.255 34:5a:60:61:8e:ea 80:61:5f:10:e6:ad";
      };
      shellAbbrs = {
        find-root = "fd --one-file-system --base-directory / --type f --hidden --exclude \"{tmp}\"";
      };
    };

    stylix.targets.fish.enable = true;
  };
}
