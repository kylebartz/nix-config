# Game modding and reverse engineering on caprica. Projects build in their own devshells; this
# aspect holds the GUI tools and anything shared across projects. Running the games, debuggers
# and Frida happens on Babylon (see bt.nix).
{
  flake.modules.homeManager.gamedev = {
    lib,
    outputs,
    pkgs,
    ...
  }: let
    # with ReVa; the same Ghidra `bt ghidra` runs headless
    inherit (outputs.packages.${pkgs.stdenv.hostPlatform.system}.bt) ghidra;
    # Ghidra's settings stay its own (it rewrites these files); activation only pins the few
    # keys below into them: the user agreement is accepted, and ReVa's MCP server runs in the
    # project window. ReVa has no plugin package Ghidra knows, so it is saved under
    # "Miscellaneous". Takes effect at Ghidra's next start.
    pinGhidraSettings = pkgs.writeShellScript "pin-ghidra-settings" ''
      set -eu
      dir="$HOME/.config/ghidra/ghidra_${pkgs.ghidra.version}_NIX"
      mkdir -p "$dir"
      chmod 710 "$dir"

      prefs="$dir/preferences"
      if ! grep -qx 'USER_AGREEMENT=ACCEPT' "$prefs" 2>/dev/null; then
        touch "$prefs"
        sed -i '/^USER_AGREEMENT=/d' "$prefs"
        echo 'USER_AGREEMENT=ACCEPT' >> "$prefs"
      fi

      tool="$dir/FrontEndTool.xml"
      include='<INCLUDE CLASS="reva.plugin.RevaApplicationPlugin" />'
      if [ ! -e "$tool" ]; then
        # what Ghidra writes on first exit, minus window layout; listing its default packages
        # keeps their plugins in the tool
        cat > "$tool" <<'EOF'
      <?xml version="1.0" encoding="UTF-8"?>
      <FRONTEND VERSION="${pkgs.ghidra.version}">
          <TOOL_CONFIG CONFIG_NAME="NO_LONGER_USED">
              <ICON LOCATION="view_detailed.png" />
              <TOOL TOOL_NAME="Ghidra" INSTANCE_NAME="">
                  <OPTIONS />
                  <PACKAGE NAME="Utility" />
                  <PACKAGE NAME="Miscellaneous">
                      <INCLUDE CLASS="reva.plugin.RevaApplicationPlugin" />
                  </PACKAGE>
                  <PACKAGE NAME="Ghidra Core" />
              </TOOL>
          </TOOL_CONFIG>
      </FRONTEND>
      EOF
        chmod 640 "$tool"
      elif ! grep -qF "$include" "$tool"; then
        if grep -q '<PACKAGE NAME="Miscellaneous" />' "$tool"; then
          sed -i "s|<PACKAGE NAME=\"Miscellaneous\" />|<PACKAGE NAME=\"Miscellaneous\">$include</PACKAGE>|" "$tool"
        elif grep -q '<PACKAGE NAME="Miscellaneous">' "$tool"; then
          sed -i "0,/<PACKAGE NAME=\"Miscellaneous\">/s||&$include|" "$tool"
        else
          sed -i "0,/<PACKAGE NAME=/s|<PACKAGE NAME=|<PACKAGE NAME=\"Miscellaneous\">$include</PACKAGE>\n&|" "$tool"
        fi
      fi
    '';
  in {
    home.packages = [
      # ReVa serves Ghidra to agents on localhost:8080 (`bt ghidra`, see _bt/bt.py)
      ghidra
      pkgs.imhex
    ];

    home.activation.pinGhidraSettings = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run ${pinGhidraSettings}
    '';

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
