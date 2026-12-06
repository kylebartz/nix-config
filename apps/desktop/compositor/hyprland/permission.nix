{
  flake.modules.homeManager.desktop-hyprland = {
    lib,
    pkgs,
    ...
  }: let
    allowScreencopy = binary: {
      inherit binary;
      type = "screencopy";
      mode = "allow";
    };
  in {
    wayland.windowManager.hyprland.settings = {
      # screencopy asks for permission to capture the screen by default, allow expected programs
      permission = map allowScreencopy [
        (lib.getExe pkgs.grim)
        (lib.getExe pkgs.hyprlock)
        (lib.getExe pkgs.hyprpicker)
        "${pkgs.xdg-desktop-portal-hyprland}/libexec/.xdg-desktop-portal-hyprland-wrapped"
      ];
    };
  };
}
