# dradis: one CLI for running and maintaining these hosts (see _dradis/lib.nix).
#
# Commands are data, registered next to the feature they belong to:
# - host commands: `dradis.commands.<name>` in a NixOS module (e.g. verify/audit in verify.nix),
#   so a host only gets commands for the aspects it imports;
# - repo commands: `dradis.repoCommands` here at the flake level, since they work on the
#   checkout, not the host. They are in every host's dradis and in the dev shell.
{
  config,
  lib,
  ...
}: let
  dradisLib = import ./_dradis/lib.nix {inherit lib;};
  repoCommands = config.dradis.repoCommands;
in {
  options.dradis.repoCommands = lib.mkOption {
    type = lib.types.functionTo (lib.types.attrsOf dradisLib.commandType);
    default = _: {};
    description = "Repository commands, as a function of pkgs.";
  };

  config = {
    dradis.repoCommands = pkgs: {
      check = {
        group = "repo";
        description = "Build every host and run the lint and format checks; warnings are errors (same as CI)";
        usage = "[nix flake check args]";
        script = ''
          cd "$(dradis_flake)"
          dradis_github_token
          nix flake check --option abort-on-warn true "$@"
        '';
      };
      fmt = {
        group = "repo";
        description = "Format the repository (treefmt)";
        script = ''
          cd "$(dradis_flake)"
          nix fmt "$@"
        '';
      };
      update = {
        group = "repo";
        description = "Update flake inputs, then list the workarounds to re-check";
        usage = "[input...]";
        script = ''
          cd "$(dradis_flake)"
          dradis_github_token
          nix flake update "$@"
          echo
          echo "Re-check WORKAROUNDS.md and remove rows whose condition is met:"
          grep -E '^\| [^-W]' WORKAROUNDS.md | cut -d'|' -f2 | cut -c1-100 | sed 's/^ */  - /' || true
        '';
      };
      iso = {
        group = "repo";
        description = "Build the installer ISO into ./result";
        usage = "[--rebuild]";
        runtimeInputs = [pkgs.coreutils];
        script = ''
          cd "$(dradis_flake)"
          nix build .#nixosConfigurations.iso.config.system.build.isoImage "$@"
          ls -lh result/iso/
        '';
      };
    };

    perSystem = {pkgs, ...}: {
      make-shells.default.packages = [
        (dradisLib.mkPackage {
          inherit pkgs;
          commands = repoCommands pkgs;
          forward = true;
        })
      ];
    };

    flake.modules.nixos.base = {
      config,
      pkgs,
      ...
    }: {
      options.dradis = {
        commands = lib.mkOption {
          type = lib.types.attrsOf dradisLib.commandType;
          default = {};
        };
        package = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = dradisLib.mkPackage {
            inherit pkgs;
            inherit (config.dradis) commands;
          };
        };
      };

      config = {
        dradis.commands =
          repoCommands pkgs
          // {
            switch = {
              description = "Build and activate the config from the checkout, then run verify";
              usage = "[--boot|--test] [nh args]";
              runtimeInputs = [config.programs.nh.package pkgs.gnugrep];
              script = ''
                mode=switch
                args=()
                for arg in "$@"; do
                  case $arg in
                  --boot) mode="boot" ;;
                  --test) mode="test" ;;
                  *) args+=("$arg") ;;
                  esac
                done
                flake=$(dradis_flake)
                echo "dradis: nh os $mode $flake"
                # Sandboxed callers (bwrap, e.g. Orca) have no_new_privs, which blocks setuid sudo.
                # run0 asks PID 1 instead; polkit lets wheel use it without a password.
                elevation=()
                if grep -q '^NoNewPrivs:[[:space:]]*1' /proc/self/status; then
                  elevation=(--elevation-strategy run0)
                fi
                nh os "$mode" "''${elevation[@]}" "$flake" "''${args[@]}"
                if [ "$mode" != boot ]; then
                  exec /run/current-system/sw/bin/dradis verify
                fi
              '';
            };
          };

        environment.systemPackages = [config.dradis.package];
      };
    };

    flake.modules.homeManager.base = {
      # `d health` expands to `dradis health` as you type; scripts and agents use the full name
      programs.fish.shellAbbrs.d = "dradis";
    };
  };
}
