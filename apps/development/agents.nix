# Global instructions for every AI coding agent, from one file: each harness reads its own
# user-level file (Claude Code CLAUDE.md, Codex AGENTS.md), so the text must not assume which
# one reads it. Rules a harness can enforce go in its settings too (claude-code.nix's deny list).
{
  flake.modules.homeManager.development = {
    programs.claude-code.context = ./agent-instructions.md;
    programs.codex.context = ./agent-instructions.md;
  };
}
