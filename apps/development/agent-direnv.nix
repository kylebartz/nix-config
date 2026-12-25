# direnv for every AI coding agent. Their shell tools run non-interactive bash, which never
# reaches direnv's interactive hook, so each harness runs one script ahead of every command: it
# loads the nearest allowed .envrc (`direnv allow` stays Kyle's decision, agent-guardrails.nix).
#
#   Claude Code  CLAUDE_ENV_FILE. Not BASH_ENV: every command first sources the shell snapshot
#                taken at session start, whose PATH would replace the devshell's.
#   Codex        BASH_ENV, which `bash -c` runs before the command. Unset there, so scripts the
#                command starts don't load the .envrc of whatever directory they cd into.
{
  flake.modules.homeManager.development = {pkgs, ...}: let
    load = pkgs.writeText "agent-direnv.sh" ''
      unset BASH_ENV
      if command -v direnv >/dev/null 2>&1; then
        eval "$(DIRENV_LOG_FORMAT= direnv export bash)"
      fi
    '';
  in {
    programs.claude-code.settings.env.CLAUDE_ENV_FILE = "${load}";
    programs.codex.settings.shell_environment_policy.set.BASH_ENV = "${load}";
  };
}
