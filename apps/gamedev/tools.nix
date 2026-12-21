# Game modding and reverse engineering on caprica. Projects build in their own devshells; this
# aspect holds the GUI tools and anything shared across projects. Running the games, debuggers
# and Frida happens on Babylon (see bt.nix).
{
  flake.modules.homeManager.gamedev = {pkgs, ...}: {
    home.packages = with pkgs; [
      ghidra
      imhex
    ];
  };
}
