{
  flake.modules.homeManager.desktop-dms = {pkgs, ...}: let
    inherit (pkgs.lib.hypr) bind exec;

    bezier = name: x0: y0: x1: y1: {
      _args = [
        name
        {
          type = "bezier";
          points = [[x0 y0] [x1 y1]];
        }
      ];
    };

    animation = leaf: speed: curve: style:
      {
        inherit leaf speed;
        enabled = true;
        bezier = curve;
      }
      // (
        if style == null
        then {}
        else {inherit style;}
      );

    dmsMenus = "^dms:(color-picker|clipboard|spotlight|settings)$";
  in {
    wayland.windowManager.hyprland.settings = {
      config = {
        general = {
          gaps_in = 4;
          gaps_out = 4;
          border_size = 0;
        };

        decoration = {
          rounding = 10;
          dim_special = 0.3;

          # Default opacity settings for this DE
          # Setting to 1.0 to instead use window rules to configure opacity
          active_opacity = 1.0;
          inactive_opacity = 1.0;
          fullscreen_opacity = 1.0;

          # Blur behind transparency
          blur = {
            enabled = true;
            new_optimizations = true;
            ignore_opacity = true;
            special = true;
            xray = false;
            size = 6;
            passes = 2;
            # noise = 0.02;
            contrast = 1.1;
            vibrancy = 0.2;
            vibrancy_darkness = 0.3;
          };

          # Shadow
          shadow = {
            enabled = true;
            range = 40;
            render_power = 4; # max is 4
            offset = [0 5];
          };
        };

        animations.enabled = true;
      };

      curve = [
        (bezier "customBezier" 0.05 0.9 0.1 1.05)
        (bezier "easeoutquad" 0.25 0.46 0.45 0.94)
        (bezier "easeinoutcirc" 0.785 0.135 0.15 0.86)
      ];

      animation = [
        (animation "border" 5 "easeoutquad" null)

        (animation "fadeIn" 3 "easeoutquad" null)
        (animation "fadeOut" 3 "easeoutquad" null)
        (animation "fadeLayers" 3 "easeoutquad" null)
        (animation "fadeSwitch" 5 "easeoutquad" null)

        (animation "layers" 3 "easeinoutcirc" "slide")

        (animation "windowsIn" 5 "easeoutquad" "slide")
        (animation "windowsOut" 5 "easeoutquad" "slide")
        (animation "windowsMove" 5 "easeinoutcirc" "slide")

        (animation "workspaces" 3 "easeinoutcirc" "slidefade")
        (animation "specialWorkspace" 3 "easeinoutcirc" "slidefade")
      ];

      bind = [
        (bind "SUPER + R" (exec "dms ipc call spotlight toggle"))
      ];

      layer_rule = [
        {
          match.namespace = "^dms:osd$";
          animation = "popin";
          above_lock = 1;
        }
        {
          match.namespace = dmsMenus;
          dim_around = true;
          animation = "popin";
        }
      ];

      window_rule = [
        # Opacity Rules
        {
          # reduce opacity of inactive non-floating windows
          match.float = false;
          opacity = "1.00 0.8";
        }
        {
          # floating windows have less opacity when active
          match.float = true;
          opacity = "0.95 0.8";
        }

        # Application rules
        {
          match.class = "^(firefox)$";
          idle_inhibit = "fullscreen";
        }
        {
          match.class = "^(org.quickshell)$";
          float = true;
        }

        # Float, Pin, and remove opacity for Picture-in-Picture from browsers
        {
          match = {
            title = "^(Picture-in-Picture)$";
            class = "^(zen|zen-beta|floorp|firefox)$";
          };
          float = true;
          pin = true;
          opacity = "1.0";
        }
      ];
    };
  };
}
