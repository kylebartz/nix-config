{pkgs, ...}: let
  p = x: pkgs.callPackage x {};
in {
  orca-ide = p ./orca-ide;
  placeholder = p ./placeholder;
}
