{
  flake.modules.homeManager.development = {
    config,
    lib,
    pkgs,
    ...
  }: {
    programs.claude-code = {
      enable = true;

      # Sets CLAUDE_CONFIG_DIR, which also moves ~/.claude.json inside this directory,
      # so a single preserved directory holds all claude state on the impermanent root
      configDir = "${config.xdg.configHome}/claude";

      # Orca writes its hooks and statusLine into settings.json, so merge ours into the file on
      # activation instead of owning it as a read-only symlink
      mutableSettings = true;
      settings = {
        # no Co-Authored-By trailer or "Generated with" line
        attribution = {
          commit = "";
          pr = "";
        };
        env = {
          ENABLE_LSP_TOOL = "1";
          # Claude's Bash tool runs non-interactive bash, which never reaches the interactive
          # direnv hook. Claude runs this file ahead of every Bash command, so each one loads
          # the nearest allowed .envrc. (Not BASH_ENV: every command first sources the shell
          # snapshot taken at session start, whose PATH replaced the devshell's.)
          CLAUDE_ENV_FILE = "${pkgs.writeText "claude-direnv-env.sh" ''
            if command -v direnv >/dev/null 2>&1; then
              eval "$(direnv export bash)"
            fi
          ''}";
        };
        # A nudge, not a boundary: patterns don't catch every way to spell a command.
        # The shared agent instructions (agents.nix) carry the actual rules.
        permissions.deny = [
          # skipping hooks (-n is --no-verify for commit) bypasses the treefmt pre-commit hook
          "Bash(*--no-verify*)"
          "Bash(git commit -n*)"
          "Bash(*core.hooksPath*)"
          # identity is declared in Home Manager
          "Bash(*user.name=*)"
          "Bash(*user.email=*)"
          "Bash(git config --global *)"
          # CLAUDE_ENV_FILE runs whatever .envrc is allowed; trusting one stays a human decision
          "Bash(*direnv allow*)"
        ];
        # Kyle approves these in the permission prompt, whatever the session's permission mode
        permissions.ask = [
          # deletes leftovers in /persist and /nobackup (snapshotted first, undoable for 30 days)
          "Bash(*dradis prune*--yes*)"
        ];
      };

      lspServers = {
        nix = {
          command = lib.getExe pkgs.nixd;
          extensionToLanguage.".nix" = "nix";
        };
        bash = {
          command = lib.getExe pkgs.bash-language-server;
          args = ["start"];
          extensionToLanguage = {
            ".sh" = "shellscript";
            ".bash" = "shellscript";
          };
        };
        yaml = {
          command = lib.getExe pkgs.yaml-language-server;
          args = ["--stdio"];
          extensionToLanguage = {
            ".yaml" = "yaml";
            ".yml" = "yaml";
          };
        };
      };
    };

    home.preserve.directories = [".config/claude"];
    # rewritten on every launch
    home.preserve.ephemeral = [".local/share/applications/claude-code-url-handler.desktop"];
  };
}
