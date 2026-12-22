# Agent guide

NixOS + Home Manager flake for Kyle's machines. Read this before changing anything.

## Hosts

| Host      | What                                                                                         |
| --------- | -------------------------------------------------------------------------------------------- |
| `caprica` | Primary desktop and **the machine you are probably running on**. Hyprland + DMS, 3 monitors. |
| `mars`    | Real NixOS host that is usually offline. Must still evaluate; never deploy to it.            |
| `iso`     | Installer image (`dradis iso`).                                                              |

## Layout (dendritic flake-parts)

`flake.nix` runs `import-tree` over `parts/`, `hosts/` and `apps/`: **every `.nix` file there is a
flake-parts module, imported automatically**. Paths containing `/_` are skipped: use
them for plain helper files that another module imports by path (the `lint` check fails on any
that nothing imports).

- `apps/<feature>/*.nix` define aspects: `flake.modules.nixos.<name>` and
  `flake.modules.homeManager.<name>`. Files assigning the same name merge, so one file can hold
  both the NixOS and HM side of a feature.
- `base` (nixos + homeManager) is applied to every host. Every other aspect is opt-in per host in
  `hosts/<host>/imports.nix`. A new aspect does nothing until a host lists it.
- `hosts/<host>/*.nix` set `hosts.nixos.<host>.{modules,users,module,...}`; wiring is in
  `parts/host-configurations.nix`. Host-level knobs are declared via `hosts.options`
  (e.g. `apps/desktop/options.nix`: `monitors`, `compositor`, `environment`) and read inside
  modules through the `host` special arg.
- `desktop` is a selector: it imports `desktop-${host.compositor}` and `desktop-${host.environment}`.
- `modules/` holds traditional option modules (currently `preserve`), injected by
  `parts/modules.nix`.
- `libs/` is merged into `pkgs.lib` (e.g. `pkgs.lib.hypr.*` helpers); `packages/` is exposed as
  `pkgs.local.*`; `pkgs.stable` is nixos-26.11; `pkgs.nur` is NUR. Unfree is allowed.
- Hyprland is configured in **Lua** (Hyprland 0.57, HM `configType = "lua"`): `settings.<name>`
  renders as `hl.<name>(...)`. Use `pkgs.lib.hypr` helpers and `lib.generators.mkLuaInline`.

## Things that will bite you

- **Root and home are ephemeral** (ZFS rollback + preservation). Anything that must survive a
  reboot needs persisting: HM side `home.preserve.directories = [...]`, NixOS side
  `preserve.system` / `preserve.users` (see `apps/base/preservation.nix`). Forgetting this looks
  fine until the next reboot. Pick the tier deliberately: the plain lists go to `/persist`
  (snapshotted by sanoid); the `.nobackup` lists (`home.preserve.nobackup.directories`, ...) go
  to `preserve.nobackup.at` (`/nobackup` on caprica, never snapshotted) for big, churny or
  recreatable data: caches, VM/sandbox disks, `~/Code`. State that is deliberately _not_ kept
  goes in the same place as `ephemeral` (`home.preserve.ephemeral`, `preserve.system.ephemeral`,
  ...), next to the app's other preserve settings in its aspect.
- **Flake eval only sees files git knows about.** `git add` (or `git add -N`) new files before
  building, or they silently don't exist.
- `allow-import-from-derivation = false`; don't introduce IFD.
- Home Manager refuses to activate if a managed file was replaced by a real file
  ("would be clobbered"). Find what rewrote it and fix the cause; don't just add `force = true`.
- Secrets are `sops-nix` (`*.sops.yaml`, recipients in `.sops.yaml`, host keys derived from SSH
  host keys). **Never decrypt, print or read secrets, and never touch private keys.** If a secret
  needs changing, tell Kyle what to edit.
- The `apps/desktop/environment/*` shells (DMS, noctalia, simple) are alternatives; only the one
  the host selects is active.

## Validate

```sh
nix fmt                                   # treefmt: alejandra, deadnix, statix, prettier, ...
nix build --no-link .#nixosConfigurations.caprica.config.system.build.toplevel
nix eval  .#nixosConfigurations.caprica.config.<path>
nix eval  .#nixosConfigurations.caprica.config.home-manager.users.kyle.<path>
dradis check                              # builds all hosts + lint; warnings are errors (same as CI)
```

When touching `base` or anything `mars` imports, also build `mars` (eval is enough if it's slow).
The pre-commit hook runs treefmt; if it rewrites files, re-stage and commit again.

## Deploy

- `dradis` is this repo's CLI, installed on every host (`dradis help`). Commands are registered by
  aspects via `dradis.commands` (see `apps/base/dradis.nix`). Repo commands
  (`apps/base/_dradis/repo-commands.nix`) act on the checkout you are in, else `~/.nix-config`;
  on a machine that isn't one of these hosts, use `nix run .#dradis -- <command>`.
- Agents **may** run `dradis switch` on caprica to apply and verify a change. Build first; switch
  only from a config you have built. It builds the checkout you are in (worktrees too) and
  activates it from a transient root unit (`dradis-switch`, started via polkit, so it works under
  Orca's no_new_privs and survives the caller dying). That unit snapshots health (NIC addresses,
  default route, gateway, DNS, display manager, sshd/tailscale, seat sessions), activates, and
  **rolls back to the previous generation by itself** if health doesn't hold within ~45 s; only a
  healthy generation becomes the boot default. Then it runs `dradis verify --quick`: failed units,
  reachability, journal errors and coredumps since the switch. Then actually check the thing you
  changed works (launch the app, inspect the generated file, `systemctl --user status ...`). If
  the change can write state (new app, new preserve entry), also run the full `dradis verify`
  (~10 s: it adds preservation drift). Don't leave new findings behind: preserve the path, or mark it
  disposable with an `ephemeral` entry in the app's aspect. Only add an entry for a path you saw
  written; `dradis audit` lists every entry with its defining file and flags ones that matched
  nothing this boot.
- Before switching a change to networking, login, ssh or the display manager, run
  `switch-to-configuration dry-activate` on the build to see which units it touches, and tell Kyle
  first. Auto-rollback covers the machine staying reachable, not every way such a change can go
  wrong.
- Adding a preserve entry for a directory an app is already using mounts an empty copy over it
  (`dradis verify` reports the old files as hidden). Stop the app and copy the data into the
  preserve root before switching. If the directory holds Home Manager links, the mount hides them
  too and HM doesn't re-run when only the NixOS side changed: after the switch,
  `run0 systemctl restart home-manager-<user>` and check the links are back.
- Leftovers in the preserve roots ("Not claimed by any preserve entry": data of removed entries)
  go through `dradis prune`, never a hand-run `rm` under `/persist` or `/nobackup`. Plain
  `dradis prune` lists them with sizes and the commit that last mentioned each one; find out why
  the entry went away, show Kyle the list, and run `dradis prune --yes [path...]` only once he
  has said which to delete. That command asks him again in the permission prompt. It snapshots
  first; `dradis prune --undo <path>` restores for 30 days. Tell Kyle before pruning networking
  state such as `/persist/var/lib/NetworkManager`.
- Never deploy to other hosts. Never run `task bootstrap:*` or `disko`; they wipe disks.
- Boots are assessed too (`apps/base/boot-assessment.nix`): a new generation gets 3 boot tries
  and is only marked good once `dradis-boot-health` passes; a watchdog reboots unhealthy counted
  boots, and after 3 failures systemd-boot falls back to the previous generation. A reboot is a
  clean slate whoever triggers it: your session ends and nothing resumes. Reboot only with
  `dradis reboot`, which runs safety checks (no switch running, `dradis.rebootChecks` such as
  the disk-unlock YubiKey being present) and needs `--yes`; pass `--yes` only after Kyle has
  confirmed. After boot the headless Orca server (`orca-serve` user unit, started by linger, no
  login needed) is what Kyle reconnects to. Opening the desktop app (`orca-desktop` user unit)
  takes over from it, and it comes back when the app exits (`apps/development/orca.nix`).
- If activation fails or rolls back, the boot default is unchanged; read the output
  (`journalctl -u dradis-switch`), fix, rebuild.

## Git

- Work directly on `main`. Flow: **commit → build → push → switch**. Commit first so the
  generation carries the commit (boot menu, `dradis generations`); push before switching so
  GitHub has a record of the change even if the switch or the next boot takes caprica down.
  Never push something that doesn't build. If the switch rolls back, push a revert or a fix
  right away, with the reason, so `main` matches a working system again.
- Commit subjects are past-tense sentences describing the change
  (`Pinned Discord to 1.0.168 until ...`, `Lock on YubiKey removal ...`), with a short body
  explaining _why_ when it isn't obvious.
- Keep commits focused. If the tree has unrelated uncommitted changes from Kyle, ask before
  including them.

## Upstream breakage

When a package breaks after `nix flake update`:

1. Reproduce and get the real error (many GUI apps only log with a TTY, e.g. `script -qc <app>`).
2. Search nixpkgs: `gh search issues --repo NixOS/nixpkgs "<error>"` and `gh search prs`.
3. If a fix is merged, check whether the channel has it yet. The flake tracks `nixos-unstable`,
   which only advances when Hydra's gating jobs pass and can lag `master` by days:
   `gh api repos/NixOS/nixpkgs/compare/<fix-commit>...nixos-unstable --jq .status`
   (`ahead`/`identical` = has the fix, `behind`/`diverged` = not yet).
4. Prefer the narrowest workaround (package `override`, `pkgs.stable.<pkg>`) over pinning all of
   nixpkgs, and **record it in [WORKAROUNDS.md](./WORKAROUNDS.md) in the same commit** with a
   removal condition.

On every flake update, check WORKAROUNDS.md and remove entries whose condition is met.
