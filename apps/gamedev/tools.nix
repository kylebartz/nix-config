# Game modding and reverse engineering on caprica. Projects build in their own devshells; this
# aspect holds the GUI tools and anything shared across projects. Running the games, debuggers
# and Frida happens on Babylon (see bt.nix).
{
  flake.modules.homeManager.gamedev = {pkgs, ...}: {
    home.packages = with pkgs; [
      # ReVa serves Ghidra to agents over MCP (localhost:8080, see mcp.nix)
      (ghidra.withExtensions (e: [e.reva]))
      imhex
    ];

    # Ghidra projects live in each project's checkout (under ~/Code); these are app settings,
    # ImHex's recent files, and its installed patterns/workspaces.
    home.preserve.directories = [
      ".config/ghidra"
      ".config/imhex"
      ".local/share/imhex"
    ];
    # Ghidra's cache, and the JDK's font cache (regenerated at startup)
    home.preserve.ephemeral = [".cache/ghidra/" ".java/fonts/"];
  };
}
