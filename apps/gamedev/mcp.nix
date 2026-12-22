# MCP servers and agent know-how for game modding, shared by every harness (see
# apps/development/mcp.nix). Servers are plain commands or local URLs: `bt mcp` hides the SSH
# tunnel to Babylon, so no harness needs to know about it.
{
  flake.modules.homeManager.gamedev = {
    lib,
    outputs,
    pkgs,
    ...
  }: let
    bt = lib.getExe outputs.packages.${pkgs.stdenv.hostPlatform.system}.bt;
  in {
    programs.mcp.servers = {
      # Babylon's desktop through Windows-MCP: screenshots, UI tree, input, apps, PowerShell in
      # the logged-in session. Unavailable (fails fast) while Babylon sleeps.
      babylon.command = bt;
      babylon.args = ["mcp" "windows"];
      # No entry for ReVa (Ghidra): harnesses connect to MCP servers only when a session starts,
      # and Ghidra runs on demand, so agents reach it with `bt ghidra call` instead (skill:
      # skills/babylon/ghidra.md).
    };

    programs.claude-code.skills.babylon = ./skills/babylon;
    programs.codex.skills.babylon = ./skills/babylon;
  };
}
