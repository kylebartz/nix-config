{
  flake.modules.homeManager.messaging = {pkgs, ...}: {
    programs.discord.enable = true;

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
