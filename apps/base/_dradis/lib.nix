# dradis: the system's own CLI, generated from commands that aspects register.
# `commandType` is the shape of one command; `mkPackage` turns a set of them into the `dradis`
# executable, its help text and fish completions.
{lib}: let
  inherit (lib) mkOption types;

  groups = [
    {
      name = "system";
      title = "System";
    }
    {
      name = "storage";
      title = "Storage";
    }
    {
      name = "persist";
      title = "Preservation";
    }
    {
      name = "repo";
      title = "Repository (needs a nix-config checkout)";
    }
  ];
in {
  commandType = types.submodule {
    options = {
      group = mkOption {
        type = types.enum (map (g: g.name) groups);
        default = "system";
      };
      description = mkOption {
        type = types.str;
        description = "One line, shown in `dradis help`.";
      };
      usage = mkOption {
        type = types.str;
        default = "";
        description = "Arguments, e.g. `[--strict]`.";
      };
      runtimeInputs = mkOption {
        type = types.listOf types.package;
        default = [];
      };
      script = mkOption {
        type = types.lines;
        description = "Bash body; arguments after the command name are in \"$@\".";
      };
    };
  };

  # forward: for the dev shell build, which only has repo commands. Anything else goes to the
  # installed dradis (when there is one), so the dev shell doesn't hide the system commands.
  mkPackage = {
    pkgs,
    commands,
    forward ? false,
  }: let
    # Shared by every command. The flake is the checkout we are standing in when it is a
    # nix-config one (worktrees included), otherwise $DRADIS_FLAKE, $NH_FLAKE or ~/.nix-config.
    prelude = ''
      dradis_flake() {
        local top
        if top=$(git rev-parse --show-toplevel 2>/dev/null) && [ -f "$top/apps/base/dradis.nix" ]; then
          printf '%s\n' "$top"
        else
          printf '%s\n' "''${DRADIS_FLAKE:-''${NH_FLAKE:-$HOME/.nix-config}}"
        fi
      }
      # GitHub token for nix (rate limits), passed via the environment rather than argv
      dradis_github_token() {
        local token
        if command -v gh >/dev/null && token=$(gh auth token 2>/dev/null); then
          export NIX_CONFIG="access-tokens = github.com=$token''${NIX_CONFIG:+
      $NIX_CONFIG}"
        fi
      }
    '';

    bins = lib.mapAttrs (name: c:
      pkgs.writeShellApplication {
        name = "dradis-${name}";
        runtimeInputs = c.runtimeInputs ++ [pkgs.git];
        text = prelude + c.script;
      })
    commands;

    inGroup = g: lib.filterAttrs (_: c: c.group == g) commands;
    usedGroups = lib.filter (g: inGroup g.name != {}) groups;

    help = lib.concatMapStringsSep "\n" (g:
      "echo; echo ${lib.escapeShellArg "${g.title}:"}\n"
      + lib.concatStringsSep "\n" (lib.mapAttrsToList (name: c: "printf '  %-12s %-26s %s\\n' ${lib.escapeShellArgs [name c.usage c.description]}")
        (inGroup g.name)))
    usedGroups;

    main = pkgs.writeShellApplication {
      name = "dradis";
      text = ''
        forward=${lib.boolToString forward}
        system=/run/current-system/sw/bin/dradis
        can_forward() { $forward && [ -x "$system" ]; }
        usage() {
          echo "usage: dradis <command> [args...]    dradis help <command>"
          if can_forward; then
            # the installed system's own groups; repo commands below come from this checkout
            echo
            "$system" help | sed -n '/^System:/,/^Repository/{/^Repository/!p}' | sed '$d'
          fi
          ${help}
        }
        command_help() {
          case $1 in
          ${lib.concatStrings (lib.mapAttrsToList (name: c: ''
            ${name}) printf '%s\n\n  %s\n' ${lib.escapeShellArgs ["dradis ${name} ${c.usage}" c.description]} ;;
          '')
          commands)}
          *)
            if can_forward; then exec "$system" help "$1"; fi
            echo "dradis: unknown command '$1'" >&2
            exit 2
            ;;
          esac
        }
        case ''${1-help} in
        help | -h | --help)
          if [ $# -ge 2 ]; then command_help "$2"; else usage; fi
          ;;
        ${lib.concatStrings (lib.mapAttrsToList (name: bin: ''
            ${name}) shift; exec ${lib.getExe bin} "$@" ;;
          '')
          bins)}
        *)
          if can_forward; then exec "$system" "$@"; fi
          echo "dradis: unknown command '$1'" >&2
          usage >&2
          exit 2
          ;;
        esac
      '';
    };

    completions = pkgs.writeText "dradis.fish" (''
        complete -c dradis -f
        complete -c dradis -n __fish_use_subcommand -a help -d 'Show help'
        complete -c dradis -n '__fish_seen_subcommand_from help' -a ${lib.escapeShellArg (lib.concatStringsSep " " (lib.attrNames commands))}
      ''
      + lib.concatStrings (lib.mapAttrsToList (name: c: ''
          complete -c dradis -n __fish_use_subcommand -a ${lib.escapeShellArg name} -d ${lib.escapeShellArg c.description}
        '')
        commands));

    # Commands run on every host, CLI-only ones included: no GUI toolkit may end up in the
    # closure. Desktop integrations consume dradis' output from desktop aspects instead.
    headless = map (p: builtins.unsafeDiscardStringContext (lib.getLib p).outPath) (with pkgs; [
      gtk3
      gtk4
      qt6.qtbase
      libnotify
      wayland
      libx11
    ]);
  in
    pkgs.runCommand "dradis" {
      meta.mainProgram = "dradis";
      disallowedRequisites = headless;
    } ''
      mkdir -p $out/bin $out/share/fish/vendor_completions.d
      ln -s ${lib.getExe main} $out/bin/dradis
      cp ${completions} $out/share/fish/vendor_completions.d/dradis.fish
    '';
}
