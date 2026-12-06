{
  flake.modules.homeManager.programs = {pkgs, ...}: {
    home.packages = with pkgs; [
      pear-desktop
    ];

    wayland.windowManager.hyprland.settings = {
      window_rule = [
        {
          match.class = "com.github.th_ch.youtube_music";
          float = true;
          animation = "popout";
        }
      ];
    };

    home.preserve.directories = [".config/YouTube Music"];
  };
}
