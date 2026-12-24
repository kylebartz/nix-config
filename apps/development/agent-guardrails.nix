# Command guardrails for every AI coding agent, from one list: a PreToolUse hook (agent policy,
# agent-policy.nix) checks each shell command an agent runs against these regexes, whatever the
# session's permission mode. A nudge, not a boundary: a pattern doesn't catch every way to spell a
# command. The shared agent instructions (agents.nix) carry the actual rules.
#
#   deny  the command is refused, with the reason shown to the agent
#   ask   Kyle approves it in Claude's permission prompt. Codex hooks can't ask yet, so Codex
#         refuses it and is told to hand the command to Kyle.
{
  flake.modules.nixos.development = {
    lib,
    pkgs,
    ...
  }: let
    rules = [
      {
        # -n is --no-verify for commit
        regex = ''--no-verify|\bgit\s+commit\b.*\s-[A-Za-z]*n[A-Za-z]*(\s|$)'';
        decision = "deny";
        reason = "Skipping hooks bypasses the treefmt pre-commit hook. If it rewrote files, re-stage and commit again; if it fails, fix the cause.";
      }
      {
        regex = ''core\.hooksPath'';
        decision = "deny";
        reason = "Git hooks are configured declaratively; don't change core.hooksPath.";
      }
      {
        regex = ''user\.(name|email|signingkey)\s*=|\bgit\s+config\s+--global\b|\bgit\s+config\b(?!.*\s--(get|get-all|get-regexp|list)\b)(?!\s+(get|list)\b).*\buser\.(name|email|signingkey)\b'';
        decision = "deny";
        reason = "Git identity and global config are declared in Home Manager; don't change them.";
      }
      {
        regex = ''\bdirenv\s+allow\b'';
        decision = "deny";
        reason = "Trusting an .envrc is Kyle's decision. Say it is blocked and carry on without it, or ask Kyle.";
      }
      {
        # deletes leftovers in /persist and /nobackup (snapshotted first, undoable for 30 days)
        regex = ''\bdradis\s+prune\b.*\s--yes\b'';
        decision = "ask";
        reason = "dradis prune --yes deletes data in the preserve roots: Kyle approves each run.";
      }
    ];

    guard = harness:
      pkgs.writeShellApplication {
        name = "agent-guard-${harness}";
        runtimeInputs = [pkgs.jq];
        text = ''
          # never fail the tool call on bad input: an unreadable payload just isn't a command
          jq -c --arg harness ${harness} --slurpfile rules ${pkgs.writers.writeJSON "agent-guard-rules.json" rules} '
            (.tool_input.command? // empty | if type == "array" then join(" ") else tostring end) as $cmd
            | first($rules[0][] | select(.regex as $re | $cmd | test($re))) // empty
            | if .decision == "ask" and $harness != "claude" then
                .decision = "deny"
                | .reason += " Codex cannot ask for approval: give Kyle the command to run himself."
              end
            | {hookSpecificOutput: {
                hookEventName: "PreToolUse",
                permissionDecision: .decision,
                permissionDecisionReason: .reason
              }}
          ' 2>/dev/null || true
        '';
      };
  in {
    agents.policy.claude.hooks.PreToolUse = [
      {
        matcher = "Bash";
        hooks = [
          {
            type = "command";
            command = lib.getExe (guard "claude");
          }
        ];
      }
    ];

    environment.etc."codex/hooks/agent-guard".source = lib.getExe (guard "codex");
    agents.policy.codex.hooks.PreToolUse = [
      {
        matcher = "^Bash$";
        hooks = [
          {
            type = "command";
            command = "/etc/codex/hooks/agent-guard";
          }
        ];
      }
    ];
  };
}
