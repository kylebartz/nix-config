{pkgs, ...}: let
  p = x: pkgs.callPackage x {};
in {
  placeholder = p ./placeholder;
}
