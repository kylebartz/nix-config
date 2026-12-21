# MCP servers are declared once, in Home Manager's tool-neutral `programs.mcp.servers`, by
# whichever aspect owns them (e.g. apps/gamedev/mcp.nix). Every AI harness here reads that list,
# so adding a harness means one `enableMcpIntegration` (or a small adapter), not a second list.
{
  flake.modules.homeManager.development = {
    programs.mcp.enable = true;
    programs.claude-code.enableMcpIntegration = true;
    programs.codex.enableMcpIntegration = true;
  };
}
