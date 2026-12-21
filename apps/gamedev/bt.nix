# bt: drive Babylon (the Windows game PC) from caprica: wake it, run PowerShell on it, copy files,
# and apply its declarative base setup (babylon/configuration.winget). See _bt/bt.py.
{
  perSystem = {pkgs, ...}: {
    packages.bt = pkgs.callPackage ./_bt/package.nix {};
  };

  flake.modules.homeManager.gamedev = {
    outputs,
    pkgs,
    ...
  }: {
    home.packages = [outputs.packages.${pkgs.stdenv.hostPlatform.system}.bt];
  };
}
