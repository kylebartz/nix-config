{
  flake.modules.homeManager.development = {config, ...}: {
    programs.claude-code = {
      enable = true;

      # Sets CLAUDE_CONFIG_DIR, which also moves ~/.claude.json inside this directory,
      # so a single preserved directory holds all claude state on the impermanent root
      configDir = "${config.xdg.configHome}/claude";
    };

    home.preserve.directories = [".config/claude"];
  };
}
