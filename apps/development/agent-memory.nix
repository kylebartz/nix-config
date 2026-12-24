# Persistent memory shared by every AI coding agent: one folder of Markdown files per repository
# under ~/.local/share/agent-memory (_agent-memory/agent-memory.sh). Claude Code keeps its native
# auto memory, which loads MEMORY.md by itself; its per-project memory folder becomes a link into
# the shared root. Codex has no such memory, so a session-start hook hands it the index and the
# instructions for writing to it.
#
# The hooks are agent policy (agent-policy.nix). They run the user's own `agent-memory`, and do
# nothing for a user without it.
{
  flake.modules.nixos.development = {pkgs, ...}: let
    hook = harness:
      pkgs.writeShellScript "agent-memory-hook-${harness}" ''
        bin="/etc/profiles/per-user/$USER/bin/agent-memory"
        [ -x "$bin" ] || exit 0
        exec "$bin" hook ${harness}
      '';
  in {
    agents.policy.claude.hooks.SessionStart = [
      {
        hooks = [
          {
            type = "command";
            command = "${hook "claude"}";
          }
        ];
      }
    ];

    environment.etc."codex/hooks/agent-memory".source = hook "codex";
    # not on resume: the context is already in the resumed conversation
    agents.policy.codex.hooks.SessionStart = [
      {
        matcher = "^(startup|clear|compact)$";
        hooks = [
          {
            type = "command";
            command = "/etc/codex/hooks/agent-memory";
            # the hook caps MEMORY.md itself, as Claude Code does (200 lines, 25 KB)
            additionalContextLimit = 0;
          }
        ];
      }
    ];
  };

  flake.modules.homeManager.development = {
    config,
    lib,
    pkgs,
    ...
  }: {
    home.packages = [
      (pkgs.writeShellApplication {
        name = "agent-memory";
        runtimeInputs = with pkgs; [coreutils gnused git jq];
        text =
          ''
            claude_config_dir=${lib.escapeShellArg config.programs.claude-code.configDir}
          ''
          + builtins.readFile ./_agent-memory/agent-memory.sh;
      })
    ];

    home.preserve.directories = [".local/share/agent-memory"];

    # the link out of Claude's config dir: writes through it need no prompt in any mode
    programs.claude-code.settings.permissions.allow = ["Edit(~/.local/share/agent-memory/**)"];
    # Codex's workspace-write sandbox only lets it write the workspace
    programs.codex.settings.sandbox_workspace_write.writable_roots = [
      "${config.home.homeDirectory}/.local/share/agent-memory"
    ];
  };
}
