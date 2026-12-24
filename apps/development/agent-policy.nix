# Machine-wide policy for the AI coding agents, which aspects add to: Claude Code's managed
# settings and Codex's requirements.toml. Policy rather than user settings because Orca rewrites
# both harnesses' user hook files, and Codex runs policy hooks without its per-hook trust prompt.
# Orca's sandbox only sees a new /etc entry after Orca restarts.
{
  flake.modules.nixos.development = {
    config,
    lib,
    pkgs,
    ...
  }: let
    json = pkgs.formats.json {};
    toml = pkgs.formats.toml {};
    cfg = config.agents.policy;
  in {
    options.agents.policy = {
      claude = lib.mkOption {
        inherit (json) type;
        default = {};
        description = "Claude Code managed settings (/etc/claude-code/managed-settings.d/nix.json).";
      };
      codex = lib.mkOption {
        inherit (toml) type;
        default = {};
        description = "Codex requirements (/etc/codex/requirements.toml).";
      };
    };

    # managed hook scripts go here, as environment.etc."codex/hooks/<name>"
    config.agents.policy.codex.hooks.managed_dir = "/etc/codex/hooks";

    config.environment.etc = {
      "claude-code/managed-settings.d/nix.json" = lib.mkIf (cfg.claude != {}) {
        source = json.generate "claude-managed-settings.json" cfg.claude;
      };
      "codex/requirements.toml" = lib.mkIf (cfg.codex != {}) {
        source = toml.generate "codex-requirements.toml" cfg.codex;
      };
    };
  };
}
