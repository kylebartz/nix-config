{
  flake.modules.homeManager.gaming = {
    pkgs,
    lib,
    ...
  }: let
    # Stream settings owned by Nix. Moonlight.conf also holds the pairing certificate and host
    # list, which Moonlight writes itself, so it can't be a generated file. Instead the launchers
    # set these [General] keys on every start; changing them in Moonlight's UI won't stick.
    settings = {
      width = 3840;
      height = 2160;
      fps = 120;
      # caprica sits on a 2.5GbE port behind babylon's 10GbE: larger streams overrun the
      # switch's buffers and drop frames. Raise once both ends are on 10GbE.
      bitrate = 150000;
      unlockbitrate = true;
      # Smoothing that buffers frames; with a 240Hz VRR panel it only adds latency.
      framepacing = false;
      vsync = true;
      # HDR makes Moonlight request 10-bit streams even for SDR content, which is slower to
      # render, and HDR streams currently crash on Hyprland.
      hdr = false;
    };

    settingsIni = (pkgs.formats.ini {}).generate "moonlight-settings.ini" {General = settings;};

    # Merge only the managed keys; --inplace because the file is a bind mount from the
    # preservation store and can't be replaced by a rename.
    applySettings = pkgs.writeShellScript "moonlight-apply-settings" ''
      dir="$HOME/.config/Moonlight Game Streaming Project"
      mkdir -p "$dir"
      [ -e "$dir/Moonlight.conf" ] || printf '[General]\n' > "$dir/Moonlight.conf"
      ${lib.getExe pkgs.crudini} --merge --inplace "$dir/Moonlight.conf" < ${settingsIni}
    '';

    launch = extraEnv:
      pkgs.writeShellScript "moonlight-launch" ''
        ${applySettings}
        exec env SDL_AUDIODRIVER=pulse ${extraEnv} ${pkgs.moonlight-qt}/bin/moonlight "$@"
      '';
  in {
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
        exec = "${launch ""}";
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
        exec = "${launch "QT_QPA_PLATFORM=xcb"}";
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
