{
  flake.modules.homeManager.desktop-hyprland = {
    # Goal is to keep startup commands out of Hyprland. Anything that we want to run on startup
    # should instead setup and use systemd which will also have the advantage of improved startup
    # order. When an exec-once entry is unavoidable, add it to `settings.on` using
    # `pkgs.lib.hypr.execOnce` (see apps/programs/1pass.nix).
  };
}
