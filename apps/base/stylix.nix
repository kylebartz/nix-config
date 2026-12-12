{inputs, ...}: {
  flake.modules.nixos.base = {
    imports = [inputs.stylix.nixosModules.stylix];
    stylix = {
      homeManagerIntegration.autoImport = true;
    };
  };

  flake.modules.homeManager.base = {
    imports = [inputs.stylix.homeModules.stylix];

    stylix = {
      autoEnable = false;
      # Stylix master still declares release 26.11 while Home Manager master is 27.05, so every
      # build warns (and CI's abort-on-warn fails). See WORKAROUNDS.md.
      enableReleaseChecks = false;
    };
  };
}
