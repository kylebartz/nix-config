{
  flake.modules.homeManager.programs = {pkgs, ...}: {
    home.packages = with pkgs; [
      grim
      grimblast
      slurp
      hyprpicker
      stable.wl-screenrec
    ];

    # Hyprland configuration options + bindings
    wayland.windowManager.hyprland.settings = {
      bind = with pkgs.lib.hypr; [
        (bind "Print" (exec "grimblast --notify copysave screen"))
        (bind "ALT + Print" (exec "grimblast --notify copysave output"))
        (bind "SUPER + S" (exec "grimblast copy area"))
        (bind "SUPER + SHIFT + S" (exec "grimblast --notify copysave area"))
      ];
    };
  };
}
