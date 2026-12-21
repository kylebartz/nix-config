---
name: babylon
description: Run, inspect and debug Windows games on Babylon, Kyle's Windows gaming PC, from caprica. Use for any game-modding or reverse-engineering task that needs the game running, a Windows debugger, Frida, or a look at Babylon's screen.
---

# Babylon

Babylon is the Windows 11 PC that runs the games (RX 7800 XT, auto-logs in). Code, builds and
static analysis stay on caprica; Babylon is only the target. Drive it with `bt` (`bt --help`).

## Commands

- `bt status [--json]`: reachable? Windows-MCP running? SSH shell?
- `bt wake --wait`: Wake-on-LAN, then wait for SSH. Babylon may be asleep; waking it is fine.
- `bt exec '<PowerShell>'`, `bt exec -f script.ps1`, or a script on stdin: runs Windows
  PowerShell 5.1 on Babylon. Quoting, error output and exit codes are handled (exit 254 = the
  script didn't parse). Prefer a script file over long inline commands.
- `bt push <local> C:/dev/<path>`: copy a file over.
- `bt provision`: report drift from Babylon's declared setup; `--apply` only when asked.

## Games

Each game has a profile (`bt games`; defined in nix-config `apps/gamedev/_games/<id>.nix`): where
it is installed, its saves and logs, and its mod project's repo, build command and stage.

- `bt game <id> start|stop|status`: start launches through Steam in the desktop session (saves
  are backed up first; `--no-backup` to skip) and waits for the process; stop kills it.
- `bt dev <id> [-f]`: the inner loop. Builds the mod in its repo, stops the game, deploys the
  stage, starts the game; `-f` then follows the mod's log. `--no-build` to redeploy as is.
- `bt logs <id> [game|mod] [-n N] [-f]`: tail a log named in the profile.
- `bt deploy <id> [stage]` / `bt undeploy <id>`: copy a stage directory (a mirror of the game
  folder) into the game; files it replaces are restored by undeploy. The game must be stopped.
- `bt saves <id> list|backup [label]|restore <name>`: backups live in `C:\dev\bt\<id>\saves`;
  restore first backs up the current saves as `pre-restore`.

If `start` times out, Steam is probably showing a dialog: look with the `babylon` MCP.

Don't hand-roll `ssh babylon ...`: the SSH shell is PowerShell 7, which hides native exit codes,
and `scp` needs `-S $(command -v ssh)` inside Orca's sandbox. `bt` deals with both.

## MCP servers

- `babylon`: Babylon's desktop (Windows-MCP): `Screenshot`, `Snapshot` (UI tree), `Click`,
  `Type`, `Shortcut`, `App` (launch/switch), `Process`. Use it for anything that must happen in
  the logged-in session, e.g. launching a game or seeing it. Commands run through `bt exec`
  are not in that session and cannot show windows. Prefer `Screenshot` over `Snapshot` when you
  only need to see the screen.
- `ghidra`: ReVa inside Ghidra on caprica. Only available while Kyle has Ghidra open.

## Tools on Babylon

- `C:\dev`: working directory (deployments, dumps), excluded from Defender scans.
- Frida 17.32.1: `frida`, `frida-trace`, `frida-ps` (in `~\.local\bin`). Attach by process
  name, e.g. `frida -n CodeVein-Win64-Shipping.exe -l C:\dev\x.js`. Copy scripts with `bt push`.
- x64dbg, WinDbg, and Sysinternals (`procmon64`, `procexp64`, `procdump64`, `dbgview64`) on PATH.
- Games are under `C:\Games\Steam\steamapps\common\`.

## Rules

- Offline and single-player only: never inject into or debug a game while it is online, and
  never touch games with anti-cheat.
- Back up saves (`bt saves <id> backup`) before anything that can modify them outside
  `bt game start`, which does it for you.
- Babylon's installed software is declared in nix-config (`apps/gamedev/babylon/`): change it
  there and `bt provision --apply`, not by installing things ad hoc.
