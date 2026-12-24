---
name: babylon
description: Run, inspect and debug Windows games on Babylon, Kyle's Windows gaming PC, from caprica, and the game-modding tools on caprica. Use for any game-modding or reverse-engineering task: one that needs the game running, a Windows debugger, Frida, a look at Babylon's screen, a mod talking to a local Archipelago server, or static analysis (Ghidra).
---

# Babylon

Babylon is the Windows 11 PC that runs the games (RX 7800 XT, auto-logs in). Code, builds and
static analysis stay on caprica; Babylon is only the target. Drive it with `bt` (`bt --help`).

## Commands

- `bt status [--json]`: reachable? Windows-MCP running? SSH shell? Who holds the lock? Which
  `bt tunnel`s are open?
- `bt wake --wait`: Wake-on-LAN, then wait for SSH. Babylon may be asleep; waking it is fine.
- `bt exec '<PowerShell>'`, `bt exec -f script.ps1`, or a script on stdin: runs Windows
  PowerShell 5.1 on Babylon. Quoting, error output and exit codes are handled (exit 254 = the
  script didn't parse). Prefer a script file over long inline commands.
- `bt push <local> C:/dev/<path>`: copy a file over; `bt pull <C:/path> <local> [-r]` copies a
  file (or folder) back, e.g. a game binary into a project's `local/` for analysis.
- `bt forward <port> [--remote P]`: make caprica's `127.0.0.1:<port>` reachable on Babylon as
  `127.0.0.1:<port>` (an SSH reverse tunnel) until Ctrl-C or SIGTERM. Babylon cannot reach
  caprica otherwise, and caprica's firewall must not be changed: this is the only way. Run it
  in the background; it refuses a port already listening on Babylon. For the other direction
  (a port on Babylon reachable on caprica) use `bt tunnel`, below.
- `bt provision`: report drift from Babylon's declared setup; `--apply` only when asked.

## One session at a time

Babylon has one desktop and runs one game at a time, so one agent session drives it at a time.
`bt game <id> start` and `bt dev <id>` take the lock for your session (or renew it), and
`bt game <id> stop` releases it. While another session holds it, those and every other command
that changes a game (`deploy`, `undeploy`, `snippet`, `saves restore`, `mod reload|load|unload`)
exit 4 and say who holds it. Read-only commands (`status`, `game <id> status`, `logs`, `crash`,
`mod status|log`, `saves list`, the `babylon` MCP for looking) always work.

- `bt lock [status|take|release]`: see, take (`--reason`) or release it by hand. Release it
  when you are done with Babylon even if the game keeps running. Releasing (or breaking) the
  lock also closes any `bt tunnel`.
- A lock whose Claude Code session has exited is stale; the next `take` takes it over by
  itself. `bt lock break` removes anyone's lock: only when its session is clearly gone and
  wasn't detected, or Kyle says so. Never break a lock to get your work done faster.

## Games

Each game has a profile (`bt games`; defined in nix-config `apps/gamedev/_games/<id>.nix`): where
it is installed, its saves, logs and crash reports, the plugin loader it uses (pinned in
`_bt/package.nix`), and its mod project's repo, build command and stage.

- `bt game <id> start|stop|status`: start launches through Steam in the desktop session (saves
  are backed up first, unless they haven't changed since the last backup; `--no-backup` to
  skip) and waits for the process; stop kills it.
- `bt dev <id> [-f]`: the inner loop. Builds the mod and deploys the stage. It builds the
  checkout you run it in when that is the profile's repo or a worktree of it (it says so),
  else the profile's repo; `--repo <path>` picks one. If the
  game is running and only files it hasn't locked changed (the mod DLL), they are copied in and
  the hot-reload host reloads the mod; the game keeps running. Otherwise (the host or loader
  changed, files were removed, the game isn't running) it stops, deploys and starts the game.
  `--restart` always restarts; `--no-build` redeploys as is; `-f` then follows the mod's log.
  Builds in different checkouts differ byte for byte (the hot-reload host too), so switching
  between a worktree and the main checkout restarts a running game.
- `bt mod <id> status|reload|load|unload|log [n]`: talk to the hot-reload host in the
  running game (port `devhostPort`, default 27050). Fails at once if nothing listens.
- `bt tunnel <id> [status|up|down]`: the hot-reload host listens on Babylon's 127.0.0.1 only;
  `up` forwards caprica's `127.0.0.1:<devhostPort>` to it, for tools that talk to the host
  themselves (code-vein-ap's `task host -- <command>` and `task game-test`, which default to
  127.0.0.1:27050: no `HOST_PORT` needed; run them in its dev shell, e.g.
  `nix develop --command task game-test`). `bt game <id> start` and `bt dev <id>` open it for
  you, and `bt game <id> stop` (or releasing the lock) closes it, so normally you never call
  it. The forward runs in the user unit `bt-tunnel-<port>` and belongs to the session holding
  the lock: `up` takes the lock, and the forward closes itself once your session no longer
  holds it. `up` is idempotent and replaces a dead forward; `status` says whether the host
  answers through it (exit 1 if it is down or stuck); `down` stops only bt's own forward. Don't
  open one by hand with `ssh -L`: `up` refuses a port something else listens on.
- `bt logs <id> [name] [-n N] [-f]`: tail a log named in the profile (`game`, `host`, `loader`).
- `bt deploy <id> [stage] [--repo <path>]` / `bt undeploy <id>`: put a stage directory (a
  mirror of the game folder; default: the stage of the checkout `bt dev` would build) plus the profile's loader and its `scripts/global.ini` into the game; `--no-stage`
  deploys only the loader. Files it replaces are restored by undeploy. With the game running,
  deploy copies only changed, unlocked files, or exits 3 if the game must stop first. Undeploy
  also removes snippets, the profile's `runtimeFiles` (loader/host logs, crash dumps) and the
  folders deploy created; nothing else.
- `bt snippet <id> <file.cxx> [--remove]`: drop an Ultimate ASI Loader C++ snippet into the
  loader's `scripts/`. UAL compiles and (re)loads it within seconds in the running game; a
  snippet that throws in `Init` is unloaded with a log line, but after that UAL stopped picking
  up snippet changes until the game restarted. Good for quick experiments; real mod code goes
  in the mod.
- `bt frida <id> <script.js> [--for N] [--process name|pid] [-- frida args]`: copies the
  script over, attaches it to the running game (or another process) for N seconds (default
  10; `inf` until Ctrl-C) and streams what it prints: `console.log` lines and each `send()` as
  `message: {...}`. Hook, collect, then `send()` the result before the time is up. Send JSON:
  a binary payload (an ArrayBuffer) prints as `{}`, so hex-encode bytes into the payload. Script errors print and exit 1.
- `bt key <id> <chord>... [--hold ms] [--gap ms]`: hold keys in the running game, e.g.
  `bt key code-vein w+shift --hold 1500` to sprint forward, `bt key code-vein w a --hold 800`
  for two moves in a row. It brings the game to the foreground first (and refuses to press
  anything if it can't), sends scancodes from the desktop session, and always releases what
  it pressed. Names: letters, digits, `f1`-`f12`, `space`, `enter`, `esc`, `tab`, `shift`,
  `ctrl`, `alt`, arrows (`up`...), `home`/`end`/`pageup`/`pagedown`, `insert`/`delete`.
  Windows-MCP's `Shortcut` only taps keys; use this to hold them. If it can't bring the game
  forward, switch to it with Windows-MCP's `App` (mode switch) and retry.
- `bt crash <id>`: the newest crash report: UAL's `CrashDumps/*.log` (readable: module offsets,
  snippet line, stack) or UE's crash folder plus the game log's `LogWindows: Error` lines.
- `bt saves <id> list|backup [label]|restore <name>`: backups live in `C:\dev\bt\<id>\saves`;
  restore first backs up the current saves as `pre-restore`.

If `start` times out, Steam is probably showing a dialog: look with the `babylon` MCP.

### Code Vein

- After "Press Any Key", a click works (Space didn't). The game then asks Online or Offline
  with **Online preselected**: never press Enter twice in a row there. Take a screenshot,
  select Offline, confirm it is highlighted, then press Enter.
- In menus the mouse only moves the cursor; Enter confirms.

Don't hand-roll `ssh babylon ...`: the SSH shell is PowerShell 7, which hides native exit codes,
and `scp` needs `-S $(command -v ssh)` inside Orca's sandbox. `bt` deals with both.

## MCP server

`babylon`: Babylon's desktop (Windows-MCP): `Screenshot`, `Snapshot` (UI tree), `Click`,
`Type`, `Shortcut`, `App` (launch/switch), `Process`. Use it for anything that must happen in
the logged-in session, e.g. launching a game or seeing it. Commands run through `bt exec` are
not in that session and cannot show windows. Prefer `Screenshot` over `Snapshot` when you only
need to see the screen.

## Tools on Babylon

- `C:\dev`: working directory (deployments, dumps), excluded from Defender scans.
- Frida 17.32.1: `frida`, `frida-trace`, `frida-ps` (in `~\.local\bin`, on PATH in
  `bt exec`; not in Windows-MCP's PowerShell). Prefer `bt frida` for scripts; `frida -q`
  alone quits as soon as the script has loaded, so use `-t <seconds>` to stay attached.
- x64dbg, WinDbg, and Sysinternals (`procmon64`, `procexp64`, `procdump64`, `dbgview64`) on PATH.
- Games are under `C:\Games\Steam\steamapps\common\`.

## Testing a mod against a local Archipelago server

The server runs on caprica, the game on Babylon:

1. Archipelago is not on caprica's PATH. game-mod-libs' dev shell has it; otherwise
   `nix shell nixpkgs#archipelago`. Run its programs through the launcher:
   `archipelago --executable=ArchipelagoGenerate|ArchipelagoServer ...`.
2. Generate a seed from player YAMLs in a scratch directory
   (`ArchipelagoGenerate --player_files_path players --outputpath out`), then serve it bound to
   loopback only: `ArchipelagoServer out/<file>.zip --host 127.0.0.1 --port 38281`. Give it a
   scratch `HOME`: Archipelago writes its settings and caches there. game-mod-libs'
   `archipelago/tests/smoke-test.sh` does all of this and is the working example.
3. `bt forward 38281` in the background, then connect the mod to `127.0.0.1:38281`.
4. Stop the server and the forward when done.

A game's own world (`.apworld`) is not in nixpkgs' Archipelago. How the AppImage loads a
custom one has not been tried yet: find out and note it here. Until a game has its world, test
with a built-in one (game-mod-libs' tests use APQuest).

## Static analysis on caprica

- Ghidra (with ReVa) is the disassembler; don't use IDA. Ghidra projects live in the project's
  gitignored `local/`; findings go into the project's `research/` as text, which is the source
  of truth.
- Ghidra runs on demand for you: `bt ghidra start <project> <program>`, then
  `bt ghidra call <tool> '<json>'`, `bt ghidra stop` when done. Read
  [ghidra.md](ghidra.md) before using it: commands, the tools that matter, and pitfalls.
- ImHex for binary files and save formats.
- Game files and anything generated from them (SDK dumps, databases) stay in `local/`, never
  committed. Get them with `bt pull`; never modify the installed game's own files.

## Rules

- Offline and single-player only: never inject into or debug a game while it is online, and
  never touch games with anti-cheat.
- Back up saves (`bt saves <id> backup`) before anything that can modify them outside
  `bt game start`, which does it for you.
- Babylon's installed software is declared in nix-config (`apps/gamedev/babylon/`): change it
  there and `bt provision --apply`, not by installing things ad hoc.
