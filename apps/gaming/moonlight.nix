{
  flake.modules.homeManager.gaming = {
    pkgs,
    lib,
    ...
  }: let
    # Moonlight.conf also holds the pairing certificate and host list, which Moonlight writes
    # itself, so it can't be a generated file. The wrapper merges these keys in on every start;
    # changing them in Moonlight's UI won't stick.
    moonlight = pkgs.lib.wrapWithIniSettings {
      package = pkgs.moonlight-qt;
      configFile = "Moonlight Game Streaming Project/Moonlight.conf";

      settings.General = {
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
        # Closing Moonlight ends the session on the host instead of leaving it running until
        # it's stopped from Vibepollo's UI. Costs resume: reconnecting starts a fresh session.
        quitAppAfter = true;
      };

      # Discord only recognizes audio from PulseAudio sources, not native PipeWire ones, even
      # when running on PipeWire.
      env.SDL_AUDIODRIVER = "pulse";
    };

    # Discord gets the shared screen through the portal, so it can't tell which app owns it and
    # feeds every app's audio (notifications included) into its share. Drop any link into its
    # capture node that doesn't come from Moonlight, so the share only carries the stream. Only
    # while Moonlight is in the share: sharing anything else keeps Discord's normal audio.
    discord-share-moonlight-only = pkgs.writeShellApplication {
      name = "discord-share-moonlight-only";
      runtimeInputs = [pkgs.pipewire pkgs.gawk];
      text = ''
        prune() {
          pw-link -l -I | awk '
            /^ *[0-9]+ [^ ]/ { inp = ($2 ~ /^discord_capture:input_/); next }
            inp && $2 == "|<-" && $4 ~ /^Moonlight:/ { moonlight = 1 }
            inp && $2 == "|<-" && $4 !~ /^Moonlight:/ { other[$1] = 1 }
            END { if (moonlight) for (link in other) print link }
          ' | while read -r link; do pw-link -d "$link" || true; done
        }

        prune
        pw-link -m -l | while read -r line; do
          if [[ $line == *discord_capture:input_* ]]; then prune; fi
        done
      '';
    };
  in {
    home.packages = [moonlight];

    xdg.desktopEntries = {
      # Everyday launcher: native Wayland has the lowest latency (no XWayland copy) and is the
      # only path that can do HDR. Owns the real app ID so the running window matches it.
      "com.moonlight_stream.Moonlight" = {
        name = "Moonlight";
        comment = "Stream games and other applications from another PC running Sunshine or GeForce Experience";
        exec = lib.getExe moonlight;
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
        exec = "env QT_QPA_PLATFORM=xcb ${lib.getExe moonlight}";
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

    systemd.user.services.discord-share-moonlight-only = {
      Unit = {
        Description = "Keep Discord screen-share audio to Moonlight only";
        After = ["pipewire.service"];
        PartOf = ["graphical-session.target"];
      };
      Service = {
        ExecStart = lib.getExe discord-share-moonlight-only;
        # pw-link's monitor exits when PipeWire restarts
        Restart = "always";
        RestartSec = 2;
      };
      Install.WantedBy = ["graphical-session.target"];
    };

    home.preserve.files = [".config/Moonlight Game Streaming Project/Moonlight.conf"];
  };
}
