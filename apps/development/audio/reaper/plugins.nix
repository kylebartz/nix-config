{
  flake.modules.homeManager.development = {pkgs, ...}: {
    home.packages = with pkgs; [
      # Synths
      (pkgs.lib.hideDesktopEntries vital)

      # FX
    ];

    home.preserve.directories = [
      ".local/share/vital"
    ];
  };
}
