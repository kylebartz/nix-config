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
    }: let
      # Is the machine still reachable and usable? Shared by switch, verify and the boot gate.
      health = pkgs.writeShellApplication {
        name = "dradis-health";
        runtimeInputs = with pkgs; [coreutils gnugrep gnused iproute2 iputils jq config.systemd.package];
        text = builtins.readFile ./_dradis/health.sh;
      };
      # Root side of `dradis switch`; runs in a transient unit so it outlives the caller.
      activate = pkgs.writeShellApplication {
        name = "dradis-activate";
        runtimeInputs = [pkgs.coreutils config.nix.package health];
        text = builtins.readFile ./_dradis/activate.sh;
      };
    in {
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
        health = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = health;
          description = "`dradis-health`: snapshot / check <snapshot> / now.";
        };
      };

      config = {
        dradis.commands =
          repoCommands pkgs
          // {
            switch = {
              description = "Build, activate with automatic rollback if the machine becomes unreachable, then verify";
              usage = "[--boot|--test] [nh build args]";
              runtimeInputs = [config.programs.nh.package pkgs.coreutils config.systemd.package];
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
                tmp=$(mktemp -d)
                trap 'rm -rf "$tmp"' EXIT

                echo "dradis: building $flake"
                nh os build --out-link "$tmp/result" "$flake" "''${args[@]}"
                new=$(readlink -f "$tmp/result")
                # keep the build alive until it is the system profile
                nix-store --add-root "$tmp/gcroot" --realise "$new" >/dev/null

                # Activation runs as a transient root unit (polkit lets wheel start it without a
                # password, even under no_new_privs), so it completes or rolls back even if this
                # shell, its terminal or the network goes away. Its output goes to the journal;
                # follow it here.
                unit=dradis-switch
                journalctl --follow --lines=0 --output=cat --unit="$unit" &
                follower=$!
                status=0
                systemd-run --unit="$unit" --wait --collect --quiet --service-type=exec \
                  --property=StandardOutput=journal --property=StandardError=journal \
                  ${lib.getExe activate} "$mode" "$new" || status=$?
                sleep 1
                kill "$follower" 2>/dev/null || true

                if [ "$status" -ne 0 ]; then
                  echo "dradis: activation unit failed (exit $status); see journalctl -u $unit" >&2
                  exit "$status"
                fi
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
