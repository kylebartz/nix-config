{
  flake.modules.homeManager.gaming = {pkgs, ...}: {
    home.packages = with pkgs; [
      moonlight-qt
    ];

    # Both entries use PulseAudio instead of the system default: Discord only recognizes audio
    # from PulseAudio sources, not native PipeWire ones, even when running on PipeWire.
    xdg.desktopEntries = {
      # Everyday launcher: native Wayland has the lowest latency (no XWayland copy) and is the
      # only path that can do HDR. Owns the real app ID so the running window matches it.
      "com.moonlight_stream.Moonlight" = {
        name = "Moonlight";
        comment = "Stream games and other applications from another PC running Sunshine or GeForce Experience";
        exec = "env SDL_AUDIODRIVER=pulse moonlight";
        icon = "moonlight";
        terminal = false;
        type = "Application";
        categories = ["Qt" "Game"];
      };

      # Discord can only capture the Moonlight window when it runs under XWayland, which costs
      # a few ms of latency and rules out HDR.
      "com.moonlight_stream.Moonlight.discord" = {
        name = "Moonlight (Discord)";
        comment = "Moonlight under XWayland so Discord can capture the window (no HDR, slightly higher latency)";
        exec = "env SDL_AUDIODRIVER=pulse QT_QPA_PLATFORM=xcb moonlight";
        icon = "moonlight";
        terminal = false;
        type = "Application";
        categories = ["Qt" "Game"];
      };
    };

    # Hyprland configuration options + bindings
    wayland.windowManager.hyprland.settings = {
      window_rule = [
        {
          match.class = "com.moonlight_stream.Moonlight";
          idle_inhibit = "fullscreen";
        }
      ];
    };

    home.preserve.files = [".config/Moonlight Game Streaming Project/Moonlight.conf"];
  };
}
