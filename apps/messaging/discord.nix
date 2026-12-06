{
  flake.modules.homeManager.messaging = {pkgs, ...}: {
    programs.discord = {
      enable = true;
      # Pinned to 1.0.168: the 1.0.171 host bootstrap dropped the legacy module loader,
      # so nothing adds the Nix-staged modules dir to require paths and startup dies with
      # "Cannot find module 'discord_desktop_core'". Drop once nixpkgs ships a fix.
      package = pkgs.discord.override {
        source = pkgs.lib.importJSON ./discord-source-1.0.168.json;
      };
      # nixpkgs' launcher rewrites settings.json if this is missing, replacing HM's symlink
      # with a plain file that then blocks the next activation ("would be clobbered").
      settings.SKIP_MODULE_UPDATE = true;
    };

    # Startup logic and window rules for hyprland compositor
    wayland.windowManager.hyprland.settings = {
      on = [
        (pkgs.lib.hypr.execOnce "sleep 1 && app2unit -- discord")
      ];

      window_rule = [
        {
          match.class = "discord";
          float = true;
          size = "2000 1200";
        }
      ];
    };

    home.preserve.directories = [".config/discord"];
  };
}
