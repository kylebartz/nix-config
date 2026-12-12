# dradis: one CLI for running and maintaining these hosts (see _dradis/lib.nix).
#
# Commands are data: any NixOS module can add `dradis.commands.<name>`, next to the feature it
# belongs to (e.g. verify/audit in verify.nix), so a host only gets commands for the aspects it
# imports. Repo commands live in _dradis/repo-commands.nix and act on the checkout you are in,
# else ~/.nix-config. Every host's dradis has them; anywhere else, `nix run .#dradis -- <cmd>`
# builds a dradis with only those.
{lib, ...}: let
  dradisLib = import ./_dradis/lib.nix {inherit lib;};
  repoCommands = import ./_dradis/repo-commands.nix;
in {
  perSystem = {pkgs, ...}: {
    packages.dradis = dradisLib.mkPackage pkgs (repoCommands pkgs);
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
        default = dradisLib.mkPackage pkgs config.dradis.commands;
      };
      health = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = health;
        description = "`dradis-health`: snapshot / check <snapshot> / now.";
      };
      rebootChecks = lib.mkOption {
        description = ''
          Must all pass before `dradis reboot` reboots: things that would leave the machine stuck
          at boot (e.g. the key that unlocks the disk is missing). Each runs as root.
        '';
        default = {};
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            description = lib.mkOption {type = lib.types.str;};
            check = lib.mkOption {
              type = lib.types.path;
              description = "Executable; exit 0 = ok.";
            };
          };
        });
      };
    };

    config = let
      reboot = {
        description = "Reboot into the boot default after safety checks (agents: only once Kyle has confirmed)";
        usage = "[--yes]";
        runtimeInputs = [pkgs.coreutils config.systemd.package];
        script = ''
          yes=false
          for arg in "$@"; do
            case $arg in
            --yes) yes=true ;;
            *) echo "unknown argument: $arg" >&2; exit 2 ;;
            esac
          done
          ok=true
          if systemctl -q is-active dradis-switch.service; then
            echo "✗ a dradis switch is still running"
            ok=false
          fi
          ${lib.concatStrings (lib.mapAttrsToList (_: c: ''
              # as root via polkit (works under no_new_privs)
              if systemd-run --wait --quiet --collect --pipe ${c.check} >/dev/null 2>&1; then
                echo ${lib.escapeShellArg "✓ ${c.description}"}
              else
                echo ${lib.escapeShellArg "✗ ${c.description}"}
                ok=false
              fi
            '')
            config.dradis.rebootChecks)}
          running=$(readlink -f /run/current-system)
          default=$(readlink -f /nix/var/nix/profiles/system)
          if [ "$running" = "$default" ]; then
            echo "  boots: the running generation ($default)"
          else
            echo "  boots: a NEW generation ($default); it gets 3 tries to come up healthy, else"
            echo "         the previous one boots (see apps/base/boot-assessment.nix)"
          fi
          echo "  afterwards: nothing from this boot keeps running; user services (e.g. the Orca"
          echo "  server) start again by themselves"
          if ! $ok; then
            echo "dradis: not rebooting"
            exit 1
          fi
          if ! $yes; then
            echo "dradis: checks passed; re-run with --yes to reboot"
            exit 1
          fi
          echo "dradis: rebooting"
          # via the unit manager (polkit lets wheel), since logind's reboot needs a session
          systemctl start --job-mode=replace-irreversibly reboot.target
        '';
      };
    in {
      dradis.commands =
        repoCommands pkgs
        // {
          inherit reboot;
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
                exec /run/current-system/sw/bin/dradis verify --quick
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
}
