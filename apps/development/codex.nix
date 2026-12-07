{
  flake.modules.homeManager.development = {
    programs.codex.enable = true;

    # Login (auth.json), history and sessions live in CODEX_HOME (~/.codex)
    home.preserve.directories = [".codex"];
  };
}
