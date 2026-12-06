{
  flake.modules.homeManager.desktop-hyprland = {pkgs, ...}: let
    inherit (pkgs.lib.hypr) bind bindOpts dsp exec;

    brightnessctl = "${pkgs.brightnessctl}/bin/brightnessctl";
    playerctl = "${pkgs.playerctl}/bin/playerctl";
    wpctl = "${pkgs.wireplumber}/bin/wpctl";

    # Same binding for both arrow keys and hjkl
    directions = {
      left = ["LEFT" "H"];
      right = ["RIGHT" "L"];
      up = ["UP" "K"];
      down = ["DOWN" "J"];
    };
    forDirections = f:
      builtins.concatLists (pkgs.lib.mapAttrsToList (dir: keys: map (key: f dir key) keys) directions);

    resizeDelta = {
      left = "x = -20, y = 0";
      right = "x = 20, y = 0";
      up = "x = 0, y = -20";
      down = "x = 0, y = 20";
    };

    locked = {locked = true;};
    lockedRepeat = {
      locked = true;
      repeating = true;
    };
  in {
    wayland.windowManager.hyprland.settings = {
      config.input = {
        numlock_by_default = true;

        # Must click a window to change focus, including floating windows
        follow_mouse = 2;
        float_switch_override_focus = 0;

        # Mouse & Trackpad Sensitivity
        accel_profile = "flat";
        sensitivity = 0.0;
        touchpad = {
          natural_scroll = true;
          clickfinger_behavior = true;
          disable_while_typing = true;
          tap_to_click = false;
          tap_and_drag = false;
        };
      };

      bind =
        [
          # Mouse bindings to drag windows
          (bindOpts "SUPER + mouse:272" (dsp "window.drag()") {mouse = true;})
          (bindOpts "SUPER + mouse:273" (dsp "window.resize()") {mouse = true;})

          # Core Bindings
          (bind "SUPER + Q" (dsp "window.close()"))
          (bind "SUPER + F" (dsp "window.fullscreen()"))
          (bind "SUPER + Space" (dsp "window.float()"))
          (bind "SUPER + X" (dsp ''layout("togglesplit")''))
          (bind "SUPER + P" (dsp "window.pseudo()"))
          (bind "SUPER + G" (dsp "group.toggle()"))

          # Terminal launch actions (uses xdg-terminal-exec spec)
          (bind "SUPER + T" (exec "xdg-terminal-exec"))
          (bind "SUPER + ALT + T" (exec "xdg-terminal-exec --app-id=floating.terminal"))
          (bind "SUPER + Return" (exec "xdg-terminal-exec"))
          (bind "SUPER + ALT + Return" (exec "xdg-terminal-exec --app-id=floating.terminal"))

          # Scroll switch between workspaces on a monitor
          (bind "SUPER + mouse_down" (dsp ''focus({ workspace = "e+1" })''))
          (bind "SUPER + mouse_up" (dsp ''focus({ workspace = "e-1" })''))

          # Swap to next/prev position
          (bind "SUPER + TAB" (dsp "window.cycle_next()"))
          (bind "SUPER + TAB" (dsp "window.bring_to_top()"))
          (bind "SUPER + TAB" (dsp "group.next()"))
        ]
        # Move Window or Group (arrow keys & hjkl)
        ++ forDirections (dir: key: bind "SUPER + SHIFT + ${key}" (dsp ''window.move({ direction = "${dir}", group_aware = true })''))
        # Focus Window (arrow keys & hjkl)
        ++ forDirections (dir: key: bind "SUPER + ${key}" (dsp ''focus({ direction = "${dir}" })''))
        # Resize Window (arrow keys & hjkl)
        ++ forDirections (dir: key:
          bindOpts "SUPER + CTRL + ${key}" (dsp "window.resize({ ${resizeDelta.${dir}}, relative = true })") {repeating = true;})
        ++ [
          # Hardware controls
          (bindOpts "XF86AudioMute" (exec "${wpctl} set-mute @DEFAULT_SINK@ toggle") locked)
          (bindOpts "XF86AudioMicMute" (exec "${wpctl} set-mute @DEFAULT_SOURCE@ toggle") locked)
          (bindOpts "XF86AudioNext" (exec "${playerctl} next") locked)
          (bindOpts "XF86AudioPlay" (exec "${playerctl} play-pause") locked)
          (bindOpts "XF86AudioPrev" (exec "${playerctl} previous") locked)

          # Hardware controls (repeatable)
          (bindOpts "XF86MonBrightnessUp" (exec "${brightnessctl} set 5%+") lockedRepeat)
          (bindOpts "XF86MonBrightnessDown" (exec "${brightnessctl} set 5%-") lockedRepeat)
          (bindOpts "XF86AudioRaiseVolume" (exec "${wpctl} set-volume @DEFAULT_SINK@ 5%+") lockedRepeat)
          (bindOpts "XF86AudioLowerVolume" (exec "${wpctl} set-volume @DEFAULT_SINK@ 5%-") lockedRepeat)
        ];
    };
  };
}
