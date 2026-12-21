{
  flake.modules.homeManager.development = {
    programs.codex = {
      enable = true;
      # Codex records hook and project trust in config.toml itself, so merge declared settings
      # (MCP servers, see mcp.nix) into the file on activation instead of owning it read-only
      mutableSettings = true;
    };

    # Login (auth.json), history and sessions live in CODEX_HOME (~/.codex)
    home.preserve.directories = [".codex"];
  };
}
