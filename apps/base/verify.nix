# `dradis verify` / `dradis audit`: checks the *running* system after a switch, catching what a
# successful build cannot: failed units, new journal errors and coredumps, and preservation drift
# (writes that vanish at the next rollback, data hidden under preservation mounts, and leftovers in
# the preserve roots that nothing claims any more).
{
  flake.modules.nixos.base = {
    config,
    options,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.verify;

    normalUsers = lib.filterAttrs (_: u: u.isNormalUser) config.users.users;

    # --- Audit entries: every preserve / ephemeral / claimed path with the file that defines it.
    # Built from the raw definitions, so mkIf/mkMerge/mkOverride/mkOrder are resolved by hand.
    resolve = v:
      if lib.isType "if" v
      then lib.optionals v.condition (resolve v.content)
      else if lib.isType "merge" v
      then lib.concatMap resolve v.contents
      else if lib.isType "override" v || lib.isType "order" v
      then resolve v.content
      else if builtins.isList v
      then lib.concatMap resolve v
      else [v];
    entryPath = e:
      if builtins.isString e
      then e
      else e.directory or e.file;
    # "/nix/store/…-source/apps/x.nix, via option flake.modules…" -> "apps/x.nix"
    shortFile = f: let
      noVia = builtins.head (lib.splitString ", via option" f);
      m = builtins.match "/nix/store/[^/]+-source/(.*)" noVia;
    in
      if m == null
      then noVia
      else builtins.head m;
    # One settings value (preserve.system / preserve.users / home.preserve) defined in one file.
    # `prefix` maps a written path to absolute ones (one per user for per-user settings).
    fromSettings = prefix: def:
      lib.concatMap (settings: let
        field = name: resolve (settings.${name} or []);
        nobackup = lib.concatMap (n: resolve (n.directories or []) ++ resolve (n.files or [])) (resolve (settings.nobackup or {}));
        mk = kind: root: e:
          map (path: {
            inherit kind path;
            file = shortFile def.file;
            how = e.how or "bindmount";
            location =
              if root == null
              then null
              else root + path;
          }) (prefix (entryPath e));
      in
        lib.concatMap (mk "backup" config.preserve.at) (field "directories" ++ field "files")
        ++ lib.concatMap (mk "nobackup" config.preserve.nobackup.at) nobackup
        ++ lib.concatMap (mk "ephemeral" null) (field "ephemeral"))
      (resolve def.value);
    perUser = users: p: lib.mapAttrsToList (_: u: "${u.home}/${p}") users;
    audit =
      lib.concatMap (fromSettings lib.singleton) options.preserve.system.definitionsWithLocations
      ++ lib.concatMap (fromSettings (perUser normalUsers)) options.preserve.users.definitionsWithLocations
      ++ lib.concatLists (lib.mapAttrsToList (name: meta:
          lib.concatMap (fromSettings (perUser {${name} = normalUsers.${name};}))
          meta.configuration.options.home.preserve.definitionsWithLocations)
        (lib.filterAttrs (name: _: normalUsers ? ${name})
          (options.home-manager.users.valueMeta.attrs or {})))
      ++ lib.concatMap (def:
        map (path: {
          inherit path;
          kind = "claimed";
          file = shortFile def.file;
          how = "direct";
          location = path;
        }) (resolve def.value))
      options.verify.claimed.definitionsWithLocations;

    # Paths that are fine to lose: `preserve.system.ephemeral` as is, `preserve.users.ephemeral` for
    # every user and each user's own `home.preserve.ephemeral`, both relative to the home directory.
    ephemeral =
      config.preserve.system.ephemeral
      ++ lib.concatLists (lib.mapAttrsToList (name: user:
          map (p: "${user.home}/${p}") (config.preserve.users.ephemeral
            ++ ((config.home-manager.users or {}).${name}.home.preserve.ephemeral or [])))
        normalUsers);

    # Preserved paths per preserve root, minus the `_intermediate` parents preservation adds itself.
    preserved = lib.mapAttrs (_root: v: let
      real = lib.filter (e: (e.how or "") != "_intermediate");
      users = lib.attrValues v.users;
    in {
      directories = map (d: d.directory) (real (v.directories ++ lib.concatMap (u: u.directories) users));
      files = map (f: f.file) (real (v.files ++ lib.concatMap (u: u.files) users));
    }) (lib.optionalAttrs (config.preservation.enable or false) config.preservation.preserveAt);

    data = pkgs.writeText "verify-system.json" (builtins.toJSON {
      inherit preserved ephemeral audit;
      inherit (cfg) rollbackSnapshot journalIgnore claimed;
    });

    rootPart = pkgs.writeShellApplication {
      name = "verify-system-root";
      runtimeInputs = with pkgs; [coreutils diffutils gawk jq util-linux] ++ lib.optional config.boot.zfs.enabled config.boot.zfs.package;
      text = builtins.readFile ./_verify/root.sh;
      runtimeEnv.VERIFY_DATA = data;
    };

    # `dradis prune`: deletes leftovers in the preserve roots, after snapshotting them (_verify/prune.sh)
    pruneKeepDays = 30;
    prunePart = pkgs.writeShellApplication {
      name = "dradis-prune-root";
      runtimeInputs = with pkgs; [coreutils gawk util-linux config.boot.zfs.package];
      text = builtins.readFile ./_verify/prune.sh;
      runtimeEnv = {
        VERIFY_ROOT_PART = lib.getExe rootPart;
        PRUNE_KEEP_DAYS = toString pruneKeepDays;
      };
    };
    pruneEnabled = (config.preservation.enable or false) && config.boot.zfs.enabled;

    verify-system = pkgs.writeShellApplication {
      name = "verify-system";
      runtimeInputs = with pkgs; [coreutils gawk jq util-linux config.systemd.package];
      text = builtins.readFile ./_verify/user.sh;
      runtimeEnv = {
        VERIFY_DATA = data;
        VERIFY_ROOT_PART = lib.getExe rootPart;
        VERIFY_HEALTH = lib.getExe config.dradis.health;
      };
    };
  in {
    options.verify = {
      rollbackSnapshot = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Snapshot the root dataset is rolled back to on boot; enables the unpreserved-writes check.";
      };

      claimed = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        description = "Paths inside a preserve root that are used directly rather than through preservation.";
      };

      journalIgnore = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        description = "jq regexes for journal messages that are known noise.";
      };
    };

    config = lib.mkMerge [
      (lib.mkIf pruneEnabled {
        dradis.commands.prune = {
          group = "persist";
          description = "List leftovers in the preserve roots; --yes snapshots, then deletes them (agents: only once Kyle has confirmed)";
          usage = "[--yes [path...]] | --snapshots | --undo <path>...";
          runtimeInputs = with pkgs; [coreutils git];
          script = ''
            root() { run0 --no-ask-password ${lib.getExe prunePart} "$@"; }
            case "''${1-}" in
            "")
              list=$(root --list)
              if [ -z "$list" ]; then
                echo "Nothing to prune: everything in the preserve roots is claimed"
                exit 0
              fi
              repo=$HOME/.nix-config
              echo "Leftovers in the preserve roots (no preserve entry claims them):"
              while IFS=$'\t' read -r size path; do
                # the entry as a module would write it: relative to the home directory, else absolute
                rel=$path
                roots=(${lib.escapeShellArgs (lib.attrNames config.preservation.preserveAt)})
                for r in "''${roots[@]}"; do
                  rel=''${rel#"$r"}
                done
                case $rel in /home/*/*) rel=''${rel#/home/*/} ;; esac
                printf '  %6s  %s\n' "$size" "$path"
                if [ -d "$repo/.git" ]; then
                  commit=$(git -C "$repo" log -1 --format='%h %as %s' -S"\"$rel" -- '*.nix' 2>/dev/null || true)
                  [ -n "$commit" ] && echo "          last change mentioning \"$rel: $commit"
                fi
              done <<<"$list"
              echo "Delete with: dradis prune --yes [path...] (all of them without paths); undoable for ${toString pruneKeepDays} days"
              ;;
            --yes)
              shift
              root --delete "$@"
              ;;
            --snapshots)
              root --snapshots
              ;;
            --undo)
              shift
              root --undo "$@"
              ;;
            *)
              echo "usage: dradis prune [--yes [path...]] | --snapshots | --undo <path>..." >&2
              exit 2
              ;;
            esac
          '';
        };

        # Snapshots taken by `dradis prune --yes` keep the deleted data for pruneKeepDays.
        systemd.services.dradis-prune-expire = {
          description = "Destroy expired dradis prune snapshots";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe prunePart} --expire";
          };
        };
        systemd.timers.dradis-prune-expire = {
          wantedBy = ["timers.target"];
          timerConfig = {
            OnCalendar = "daily";
            Persistent = true;
          };
        };
      })
      {
        # Generic noise on every host; app-specific entries belong next to the app's other
        # preserve settings in its aspect.
        preserve.users.ephemeral = [
          ".cache/"
          ".local/share/systemd/timers/"
        ];
        preserve.system.ephemeral = [
          "/root/.cache/"
          "/var/tmp/"
          "/var/cache/"
          "/var/.updated"
          "/var/lib/lastlog/"
          "/var/lib/logrotate.status"
          # regenerated by activation on every boot
          "/etc/.clean"
          "/etc/.pwd.lock"
          "/etc/.updated"
          "/etc/NIXOS"
          "/etc/group"
          "/etc/passwd"
          "/etc/shadow"
          "/etc/subgid"
          "/etc/subuid"
          "/etc/sudoers"
          "/etc/logrotate.conf"
          "/etc/fwupd/fwupd.conf"
          "/etc/ssh/authorized_keys.d/"
          "/etc/wpa_supplicant/imperative.conf"
        ];

        verify.claimed = lib.concatMap (k: [k.path "${k.path}.pub"]) config.services.openssh.hostKeys;

        # dbus-broker logs these at error level whenever a package is in services.dbus.packages twice
        verify.journalIgnore = ["^Ignoring duplicate name '.*' in service file"];

        dradis.commands = {
          verify = {
            description = "Check the running system: failed units, new journal errors and coredumps, preservation drift";
            usage = "[--strict] [--quick]";
            script = ''exec ${lib.getExe verify-system} "$@"'';
          };
          audit = {
            group = "persist";
            description = "Every preserve/ephemeral entry with its defining file and this boot's evidence";
            usage = "[--json]";
            script = ''exec ${lib.getExe verify-system} --audit "$@"'';
          };
        };
      }
    ];
  };
}
