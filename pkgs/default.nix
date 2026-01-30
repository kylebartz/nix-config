{pkgs, ...}: let
  p = x: pkgs.callPackage x {};
in {
  placeholder = p ./placeholder;

  openutau-resamplers = pkgs.lib.recurseIntoAttrs (import ./openutau-resamplers {inherit pkgs;});
}
