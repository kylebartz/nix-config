{
  flake.modules.homeManager.desktop-hyprland = {
    lib,
    pkgs,
    ...
  }: let
    # Hyprland only reads permission rules at startup, so exact store paths go stale whenever a
    # rebuild changes a package's hash and every capture prompts until the next login. Match any
    # store path of the package instead, so rules keep working across updates.
    allowScreencopy = pkg: relPath: {
      binary = "^/nix/store/[a-z0-9]{32}-${lib.escapeRegex pkg.pname}-[^/]+/${lib.escapeRegex relPath}$";
      type = "screencopy";
      mode = "allow";
    };
  in {
    wayland.windowManager.hyprland.settings = {
      # screencopy asks for permission to capture the screen by default, allow expected programs
      permission = [
        (allowScreencopy pkgs.grim "bin/grim")
        (allowScreencopy pkgs.hyprlock "bin/hyprlock")
        (allowScreencopy pkgs.hyprpicker "bin/hyprpicker")
        (allowScreencopy pkgs.xdg-desktop-portal-hyprland "libexec/.xdg-desktop-portal-hyprland-wrapped")
      ];
    };
  };
}
