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
          # direnv hook; BASH_ENV makes every such shell load the nearest allowed .envrc.
          BASH_ENV = "${pkgs.writeText "claude-direnv-bash-env.sh" ''
            # BASH_ENV is cleared for direnv itself: it evaluates .envrc in a child bash that
            # would otherwise source this file again and recurse until the process table is full.
            if command -v direnv >/dev/null 2>&1; then
              eval "$(BASH_ENV= direnv export bash)"
            fi
          ''}";
        };
        # A nudge, not a boundary: patterns don't catch every way to spell a command.
        # The CLAUDE.md note below carries the actual rule.
        permissions.deny = [
          # skipping hooks (-n is --no-verify for commit) bypasses the treefmt pre-commit hook
          "Bash(*--no-verify*)"
          "Bash(git commit -n*)"
          "Bash(*core.hooksPath*)"
          # identity is declared in Home Manager
          "Bash(*user.name=*)"
          "Bash(*user.email=*)"
          "Bash(git config --global *)"
          # BASH_ENV runs whatever .envrc is allowed; trusting one stays a human decision
          "Bash(*direnv allow*)"
        ];
      };

      context = ''
        # Git

        Git identity is configured declaratively (Home Manager); never run `git config --global`
        or change `user.*`, `core.hooksPath` or signing settings. Never skip hooks
        (`--no-verify`, `git commit -n`): if a pre-commit hook rewrites files, re-stage and commit
        again; if it fails, fix the cause.
      '';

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
