"""bt: drive Babylon (the Windows game PC) from caprica.

Everything goes over SSH (`ssh babylon`, authenticated by the YubiKey agent key). PowerShell is
always sent as -EncodedCommand, so callers never fight quoting across bash, ssh and PowerShell.

Configuration comes from the wrapper's environment (see package.nix):
  BT_HOST           ssh host alias for Babylon
  BT_MACS           space-separated MACs for Wake-on-LAN
  BT_WINGET_CONFIG  winget configuration applied by `bt provision`
  BT_MCP_PROXY      mcp-proxy binary, for `bt mcp`
  BT_GAMES          JSON file of game profiles (see ../_games), for the game commands
  BT_GHIDRA_HEADLESS  Ghidra's analyzeHeadless (with ReVa), for `bt ghidra`
  BT_GHIDRA_SCRIPTS   folder holding BtRevaServe.java (./ghidra), for `bt ghidra`
  BT_SH             a POSIX shell, for the Ghidra unit's ExecStop
"""

import argparse
import base64
import contextlib
import datetime
import fcntl
import hashlib
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import zipfile

HOST = os.environ.get("BT_HOST", "babylon")
MACS = os.environ.get("BT_MACS", "").split()
WINGET_CONFIG = os.environ.get("BT_WINGET_CONFIG", "")
MCP_PROXY = os.environ.get("BT_MCP_PROXY", "mcp-proxy")
GAMES = {}
if os.environ.get("BT_GAMES"):
    with open(os.environ["BT_GAMES"], encoding="utf-8") as f:
        GAMES = json.load(f)

# MCP servers that run on Babylon over streamable HTTP, bound to its localhost. `bt mcp <name>`
# tunnels to one and serves it on stdio, so every AI harness can use it as a plain command.
MCP_SERVERS = {
    # Windows-MCP: Babylon's desktop (screenshots, UI tree, input, apps); runs in the logged-in
    # session, started at logon by the winget configuration
    "windows": {"port": 8000, "path": "/mcp"},
}
REMOTE_DIR = "C:/dev/bt"
# Babylon's sshd runs remote commands through its DefaultShell (PowerShell 7 once provisioned),
# which reports any failure of a native command as exit code 1; pass the real code through.
# Set BT_REMOTE_SHELL=cmd to bootstrap a machine whose DefaultShell is still cmd.exe.
REMOTE_SHELL = os.environ.get("BT_REMOTE_SHELL", "pwsh")

# Babylon's OpenSSH 9.5 has no post-quantum key exchange; the warning is known and noisy.
SSH_OPTS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "WarnWeakCrypto=no"]

# Windows PowerShell serializes its error stream as CLIXML when stderr isn't a console. The
# script is written to a temp .ps1 (a script file's `exit N` reaches the caller as $LASTEXITCODE,
# a script block's does not), syntax-checked first (exit 254 with plain messages if it doesn't
# parse), then run with errors merged into the pipeline and printed as plain text on stderr.
PS_WRAPPER = """$ProgressPreference = 'SilentlyContinue'
# uv installs tools (Frida, Windows-MCP) here without adding it to the user's PATH
$__bin = Join-Path $env:USERPROFILE '.local\\bin'
if ((Test-Path $__bin) -and (($env:Path -split ';') -notcontains $__bin)) {{ $env:Path = "$__bin;$env:Path" }}
$__f = Join-Path $env:TEMP ('bt-' + [guid]::NewGuid() + '.ps1')
$__src = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{script_b64}'))
[IO.File]::WriteAllText($__f, $__src, (New-Object Text.UTF8Encoding $true))
$__errs = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($__f, [ref]$null, [ref]$__errs)
if ($__errs) {{
  $__errs | ForEach-Object {{ [Console]::Error.WriteLine("line $($_.Extent.StartLineNumber): $($_.Message)") }}
  Remove-Item $__f
  exit 254
}}
$global:LASTEXITCODE = 0
try {{
  & $__f 2>&1 | ForEach-Object {{
    if ($_ -is [System.Management.Automation.ErrorRecord]) {{ [Console]::Error.WriteLine($_.ToString()) }}
    else {{ $_ }}
  }}
}} catch {{
  # a terminating error (throw, -ErrorAction Stop) ends the script with exit code 1
  [Console]::Error.WriteLine($_.ToString())
  $global:LASTEXITCODE = 1
}} finally {{
  Remove-Item $__f -ErrorAction SilentlyContinue
}}
exit $LASTEXITCODE
"""


def die(msg, code=1):
    print(f"bt: {msg}", file=sys.stderr)
    sys.exit(code)


def ssh(args, **kw):
    # ssh forwards its stdin to the remote command unless told otherwise. Under `bt mcp` stdin is
    # the harness's MCP stream: the reachability probe would swallow the client's `initialize`
    # and mcp-proxy would wait for it until the harness gives up (30 s).
    kw.setdefault("stdin", subprocess.DEVNULL)
    return subprocess.run(["ssh", *SSH_OPTS, HOST, *args], **kw)


def run_ps(script, capture=False, timeout=None):
    """Run a PowerShell script on Babylon; returns CompletedProcess."""
    encoded = base64.b64encode(
        PS_WRAPPER.format(script_b64=base64.b64encode(script.encode()).decode()).encode(
            "utf-16-le"
        )
    ).decode()
    cmd = [
        "powershell.exe",
        "-NoProfile",
        "-NonInteractive",
        "-ExecutionPolicy",
        "Bypass",
        "-OutputFormat",
        "Text",
        "-EncodedCommand",
        encoded,
    ]
    if REMOTE_SHELL == "pwsh":
        cmd += ["; exit $LASTEXITCODE"]
    return ssh(cmd, capture_output=capture, text=capture, timeout=timeout)


def reachable(timeout=10):
    try:
        r = ssh(["exit"], capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return False
    return r.returncode == 0


def push(local, remote):
    """Copy a local file to Babylon (remote path with forward slashes)."""
    run_ps(
        f"New-Item -ItemType Directory -Force -Path '{os.path.dirname(remote)}' | Out-Null",
        capture=True,
    )
    # -S: scp would otherwise exec its own ssh by absolute path, skipping any ssh wrapper on PATH
    ssh_bin = shutil.which("ssh") or "ssh"
    r = subprocess.run(
        ["scp", "-q", "-S", ssh_bin, *SSH_OPTS, local, f"{HOST}:{remote}"]
    )
    if r.returncode != 0:
        die(f"copying {local} to {remote} failed")


# --- the Babylon lock --------------------------------------------------------------------------
#
# Babylon has one desktop and one game running at a time, so only one agent session drives it.
# `bt game <id> start` and `bt dev` take the lock, `bt game <id> stop` releases it; the other
# commands that change the game (deploy, undeploy, snippet, saves restore, mod reload/load/unload)
# refuse while another session holds it. The lock lives on caprica, where every session runs bt,
# in XDG_RUNTIME_DIR: a reboot, which ends every session, clears it.

LOCK_DIR = os.path.join(
    os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir(), "bt"
)
LOCK_FILE = os.path.join(LOCK_DIR, f"{HOST}.lock.json")
LOCK_HELD = 4  # exit code: another session holds the lock


def pid_start(pid):
    """A process's start time (clock ticks since boot), or None if it doesn't exist. With the
    pid, it identifies the process even after the pid is reused."""
    try:
        with open(f"/proc/{pid}/stat", encoding="utf-8") as f:
            # field 22; the command name (field 2) may contain spaces, so split after it
            return int(f.read().rpartition(")")[2].split()[19])
    except (OSError, ValueError, IndexError):
        return None


def me():
    """Who is calling: an id stable across one agent session's bt calls, and a long-lived
    process whose exit means the session is gone (if one is known)."""
    for var in ("BT_SESSION", "ORCA_AGENT_SESSION_ID", "CLAUDE_CODE_SESSION_ID"):
        if os.environ.get(var):
            session = os.environ[var]
            break
    else:
        # a person at a terminal: their shell
        session = f"terminal-{os.getppid()}"
    pid = os.environ.get("CLAUDE_PID") or (
        str(os.getppid()) if session.startswith("terminal-") else None
    )
    owner = {
        "session": session,
        "agent": os.environ.get("AI_AGENT")
        or ("terminal" if session.startswith("terminal-") else "agent"),
        "cwd": os.getcwd(),
    }
    if pid and pid.isdigit() and pid_start(int(pid)) is not None:
        owner["pid"] = int(pid)
        owner["pidStart"] = pid_start(int(pid))
    return owner


@contextlib.contextmanager
def locked():
    """Serializes reading and writing the lock file between bt processes."""
    os.makedirs(LOCK_DIR, exist_ok=True)
    with open(LOCK_FILE + ".flock", "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


def read_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def read_lock():
    return read_json(LOCK_FILE)


def write_lock(owner):
    tmp = LOCK_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(owner, f)
    os.replace(tmp, LOCK_FILE)


def stale(owner):
    """The owner's session is gone: its process exited. Without a known process, never."""
    pid = owner.get("pid")
    return pid is not None and pid_start(pid) != owner.get("pidStart")


def describe(owner):
    since = owner.get("since", "?")
    what = f", for {owner['for']}" if owner.get("for") else ""
    gone = " (its session has ended: stale)" if stale(owner) else ""
    return f"{owner['agent']} session {owner['session']} in {owner['cwd']}, since {since}{what}{gone}"


def held_by_other(cur, mine):
    return cur and cur["session"] != mine["session"] and not stale(cur)


def refuse(cur):
    die(
        f"{HOST} is in use by {describe(cur)}.\n"
        "bt: wait until that session is done with it (bt status shows the lock). Only if it is "
        "gone, or Kyle says so: bt lock break",
        LOCK_HELD,
    )


def take_lock(what=None):
    """Take the lock for this session (or renew it), or exit LOCK_HELD. `what` says what for;
    a renewal without one keeps the earlier reason."""
    with locked():
        cur, mine = read_lock(), me()
        if held_by_other(cur, mine):
            refuse(cur)
        if cur and cur["session"] != mine["session"]:
            print(f"bt: taking over a stale lock: {describe(cur)}", file=sys.stderr)
        renewal = cur and cur["session"] == mine["session"]
        mine["since"] = (
            cur["since"]
            if renewal
            else datetime.datetime.now().astimezone().isoformat(timespec="seconds")
        )
        what = what or (cur.get("for") if renewal else None)
        if what:
            mine["for"] = what
        write_lock(mine)


def check_lock():
    """Exit LOCK_HELD if another session holds the lock; never takes it."""
    with locked():
        cur = read_lock()
        if held_by_other(cur, me()):
            refuse(cur)


def release_lock():
    """Release the lock if this session (or a gone one) holds it."""
    with locked():
        cur = read_lock()
        if held_by_other(cur, me()):
            refuse(cur)
        if cur:
            os.remove(LOCK_FILE)
            print(f"bt: released the {HOST} lock", file=sys.stderr)
    close_tunnels()


def cmd_lock(a):
    if a.action == "take":
        take_lock(a.reason)
    elif a.action == "release":
        release_lock()
    elif a.action == "break":
        with locked():
            cur = read_lock()
            if cur:
                os.remove(LOCK_FILE)
                print(f"broke the lock of {describe(cur)}")
            else:
                print("nobody holds the lock")
        close_tunnels()
        return 0
    cur = read_lock()
    print(f"held by {describe(cur)}" if cur else "free")
    return 0


def cmd_status(a):
    cur = read_lock()
    up = reachable()
    status = {"host": HOST, "reachable": up}
    status["lock"] = describe(cur) if cur else "free"
    status["tunnels"] = (
        ", ".join(
            f"{gid} (127.0.0.1:{g['devhostPort']})"
            for gid, g in sorted(GAMES.items())
            if g.get("devhostPort") and unit_active(tunnel_unit(g["devhostPort"]))
        )
        or "none"
    )
    if up:
        r = run_ps(
            "$t = Get-ScheduledTask -TaskName 'windows-mcp-server' -ErrorAction SilentlyContinue\n"
            "[pscustomobject]@{\n"
            "  sshShell = (Get-ItemProperty HKLM:\\SOFTWARE\\OpenSSH -ErrorAction SilentlyContinue).DefaultShell\n"
            "  windowsMcp = if ($t) { $t.State.ToString() } else { 'missing' }\n"
            "  uptimeHours = [math]::Round(((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalHours, 1)\n"
            "} | ConvertTo-Json -Compress",
            capture=True,
            timeout=60,
        )
        try:
            status.update(json.loads(r.stdout.strip().splitlines()[-1]))
        except (ValueError, IndexError):
            status["error"] = (r.stderr or r.stdout).strip()
    if a.json:
        status["lock"] = dict(cur, stale=stale(cur)) if cur else None
        print(json.dumps(status))
    else:
        for k, v in status.items():
            print(f"{k:12} {v}")
    return 0 if up else 1


def cmd_wake(a):
    if reachable(timeout=5):
        print(f"{HOST} is already up")
        return 0
    if not MACS:
        die("no MAC addresses configured (BT_MACS)")
    # broadcast to every NIC: only one of them may be wake-capable
    subprocess.run(
        ["wakeonlan", "-i", "255.255.255.255", *MACS],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    if not a.wait:
        return 0
    deadline = time.monotonic() + a.timeout
    while time.monotonic() < deadline:
        if reachable(timeout=5):
            print(f"{HOST} is up")
            return 0
        time.sleep(3)
    die(f"{HOST} did not come up within {a.timeout}s")


def cmd_exec(a):
    if a.file:
        script = open(a.file, encoding="utf-8").read()
    elif a.command:
        script = " ".join(a.command)
    else:
        script = sys.stdin.read()
    return run_ps(script).returncode


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def wait_for_port(port, proc, timeout=10):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return False
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=1):
                return True
        except OSError:
            time.sleep(0.1)
    return False


@contextlib.contextmanager
def tunnel(remote_port, what):
    """Forward a free local port to 127.0.0.1:<remote_port> on Babylon for the with-block; yields
    the local port."""
    port = free_port()
    proc = subprocess.Popen(
        [
            "ssh",
            *SSH_OPTS,
            "-N",
            "-o",
            "ExitOnForwardFailure=yes",
            "-L",
            f"127.0.0.1:{port}:127.0.0.1:{remote_port}",
            HOST,
        ],
        stdin=subprocess.DEVNULL,
    )
    try:
        if not wait_for_port(port, proc):
            die(f"could not tunnel to {what} on {HOST}")
        yield port
    finally:
        proc.terminate()


def cmd_mcp(a):
    """stdio MCP server bridged to a server on Babylon. Fails fast (never wakes Babylon), so a
    harness starting it while Babylon sleeps just reports the server as unavailable."""
    server = MCP_SERVERS[a.name]
    if not reachable(timeout=4):
        die(
            f"{HOST} is not reachable (asleep?); run `bt wake --wait`, then reconnect the server"
        )
    try:
        with tunnel(server["port"], a.name) as port:
            url = f"http://127.0.0.1:{port}{server['path']}"
            # stdin/stdout are the harness's MCP stream; mcp-proxy logs to stderr
            return subprocess.run(
                [
                    MCP_PROXY,
                    "--transport",
                    "streamablehttp",
                    "--log-level",
                    "WARNING",
                    url,
                ]
            ).returncode
    except KeyboardInterrupt:
        return 130


def cmd_forward(a):
    """Make caprica's 127.0.0.1:<port> reachable on Babylon as 127.0.0.1:<port> (an SSH reverse
    tunnel) until interrupted or terminated. Babylon cannot reach caprica directly, and caprica's
    firewall stays as it is."""
    remote = a.remote or a.port
    # Windows lets a second listener bind the same port, so ssh would not notice a clash
    busy = run_ps(
        f"if (Get-NetTCPConnection -LocalPort {remote} -State Listen "
        "-ErrorAction SilentlyContinue) { exit 1 }"
    )
    if busy.returncode == 1:
        die(f"port {remote} is already in use on {HOST} (another bt forward?)")
    if busy.returncode != 0:
        die(f"could not check port {remote} on {HOST}")

    # stop the tunnel on SIGTERM/SIGHUP too (a harness stopping a background job), not only Ctrl-C
    def stop(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, stop)
    proc = subprocess.Popen(
        [
            "ssh",
            *SSH_OPTS,
            "-N",
            "-o",
            "ExitOnForwardFailure=yes",
            "-o",
            "ServerAliveInterval=15",
            "-R",
            f"127.0.0.1:{remote}:127.0.0.1:{a.port}",
            HOST,
        ],
        stdin=subprocess.DEVNULL,
    )
    try:
        try:
            proc.wait(timeout=5)
            die(f"could not forward port {remote} on {HOST}")
        except subprocess.TimeoutExpired:
            pass
        print(
            f"{HOST} 127.0.0.1:{remote} -> caprica 127.0.0.1:{a.port}; Ctrl-C to stop",
            flush=True,
        )
        return proc.wait()
    except KeyboardInterrupt:
        return 0
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait()


def cmd_push(a):
    push(a.local, a.remote)
    return 0


def cmd_pull(a):
    """Copy a file (or with -r a folder) from Babylon; remote path with forward slashes."""
    ssh_bin = shutil.which("ssh") or "ssh"
    flags = ["-r"] if a.recursive else []
    r = subprocess.run(
        ["scp", "-q", *flags, "-S", ssh_bin, *SSH_OPTS, f"{HOST}:{a.remote}", a.local]
    )
    if r.returncode != 0:
        die(f"copying {a.remote} to {a.local} failed")
    return 0


def cmd_provision(a):
    """Dry run (report drift) by default; --apply makes Babylon match the configuration."""
    if not WINGET_CONFIG:
        die("no winget configuration set (BT_WINGET_CONFIG)")
    remote = f"{REMOTE_DIR}/configuration.winget"
    push(WINGET_CONFIG, remote)
    win_remote = remote.replace("/", "\\")
    flags = "--accept-configuration-agreements --disable-interactivity"
    # `winget configure test` exits non-zero when the machine has drifted
    verb = "configure" if a.apply else "configure test"
    rc = run_ps(
        f"winget {verb} -f '{win_remote}' {flags}\nexit $LASTEXITCODE"
    ).returncode
    if not a.apply and rc != 0:
        print(
            "bt: Babylon differs from its configuration; `bt provision --apply` to fix"
        )
    return rc


# --- games -------------------------------------------------------------------------------------
#
# A game profile (../_games/<id>.nix) says where a game lives on Babylon and how its mod project
# builds on caprica. Everything bt keeps for a game is under C:\dev\bt\<id>: save backups, the
# files a deploy replaced, and the manifest of what it put into the game folder.

GAME_PRELUDE = r"""$G = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{profile_b64}')) | ConvertFrom-Json
function GamePath([string]$p) {{
  $p = [Environment]::ExpandEnvironmentVariables($p).Replace('/', '\')
  if ([IO.Path]::IsPathRooted($p)) {{ $p }} else {{ Join-Path $G.installDir.Replace('/', '\') $p }}
}}
$Work = 'C:\dev\bt\' + $G.id
New-Item -ItemType Directory -Force $Work | Out-Null
$ProcName = [IO.Path]::GetFileNameWithoutExtension($G.exe)
function GameProc {{ Get-Process -Name $ProcName -ErrorAction SilentlyContinue }}
# helpers that outlive the game, e.g. UE4's crash reporter; Steam counts them as the game running
function Leftovers {{ @($G.leftovers) | Where-Object {{ $_ }} | ForEach-Object {{ Get-Process -Name $_ -ErrorAction SilentlyContinue }} }}
function NotRunning {{
  if (GameProc) {{ throw "$($G.name) is running; stop it first: bt game $($G.id) stop" }}
}}
function BackupSaves([string]$label) {{
  if (-not $G.saves) {{ return }}
  $src = GamePath $G.saves
  if (-not (Test-Path $src)) {{ "no saves at $src"; return }}
  $name = (Get-Date -Format 'yyyyMMdd-HHmmss') + $(if ($label) {{ "-$label" }})
  $root = Join-Path $Work 'saves'
  New-Item -ItemType Directory -Force $root | Out-Null
  # what the saves looked like at the last backup: an automatic one is skipped if nothing changed
  $state = Join-Path $root 'last-backup.json'
  $files = @(Get-ChildItem $src -Recurse -File | Sort-Object FullName | ForEach-Object {{
    '{{0}}|{{1}}|{{2}}' -f $_.FullName.Substring($src.Length), $_.Length, $_.LastWriteTimeUtc.Ticks }})
  $sha = [Security.Cryptography.SHA256]::Create()
  $print = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($files -join "`n")))
  $last = if (Test-Path $state) {{ Get-Content $state -Raw | ConvertFrom-Json }}
  if ($label -eq 'auto' -and $last -and $last.print -eq $print -and (Test-Path (Join-Path $root $last.name))) {{
    "saves unchanged since backup $($last.name); not backing up again"
    return
  }}
  Copy-Item $src (Join-Path $root $name) -Recurse
  [pscustomobject]@{{ name = $name; print = $print }} | ConvertTo-Json | Set-Content $state
  "saves backed up: $name"
  # keep the 20 newest automatic backups; labelled ones stay until removed by hand
  Get-ChildItem $root -Directory -Filter '*-auto' | Sort-Object Name -Descending |
    Select-Object -Skip 20 | Remove-Item -Recurse -Force
}}
"""


def game(gid):
    if gid not in GAMES:
        die(f"unknown game {gid!r}; known: {', '.join(sorted(GAMES)) or 'none'}")
    return {"id": gid, **GAMES[gid]}


def run_game_ps(g, script, **kw):
    profile = base64.b64encode(json.dumps(g).encode()).decode()
    return run_ps(GAME_PRELUDE.format(profile_b64=profile) + script, **kw)


def ps_str(s):
    """A PowerShell single-quoted string literal."""
    return "'" + s.replace("'", "''") + "'"


def cmd_games(a):
    for gid, g in sorted(GAMES.items()):
        print(f"{gid:16} {g['name']}")
    return 0


GAME_SCRIPTS = {
    "status": r"""
$p = GameProc
$m = Join-Path $Work 'deployed.json'
[pscustomobject]@{
  running = [bool]$p
  pid = if ($p) { $p.Id } else { $null }
  session = if ($p) { $p.SessionId } else { $null }
  deployed = if (Test-Path $m) {
    $d = Get-Content $m -Raw | ConvertFrom-Json
    if ($d.files) { $d.files.PSObject.Properties.Name -join ', ' } else { $d -join ', ' }
  } else { '' }
  lastSaveBackup = (Get-ChildItem (Join-Path $Work 'saves') -Directory -ErrorAction SilentlyContinue |
    Sort-Object Name | Select-Object -Last 1).Name
} | Format-List
""",
    # Processes started over SSH land in session 0, where a game has no desktop. A scheduled
    # task for the logged-in user runs in their desktop session instead; Steam (already running
    # there) does the launch, as it would for a player.
    "start": r"""
if (GameProc) { "$($G.name) is already running (pid $((GameProc).Id))"; exit 0 }
if (Leftovers) { throw "$((Leftovers).Name -join ', ') is still running (crashed earlier?); bt game $($G.id) stop clears it" }
if ($BackupFirst) { BackupSaves 'auto' }
$user = (Get-CimInstance Win32_ComputerSystem).UserName
if (-not $user) { throw 'nobody is logged in to the desktop' }
$steam = (Get-ItemProperty HKCU:\Software\Valve\Steam).SteamExe
$launch = "-applaunch $($G.steamAppId) $LaunchArgs".Trim()
$action = New-ScheduledTaskAction -Execute $steam -Argument $launch
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskPath '\bt\' -TaskName 'launch' -Action $action -Principal $principal -Force | Out-Null
Start-ScheduledTask -TaskPath '\bt\' -TaskName 'launch'
$deadline = (Get-Date).AddSeconds(120)
while (-not (GameProc)) {
  if ((Get-Date) -gt $deadline) { throw "$($G.name) did not start within 120s (a Steam dialog? look with the babylon MCP)" }
  Start-Sleep 1
}
"$($G.name) started (pid $((GameProc).Id))"
""",
    # A hard kill: UE4 games save at checkpoints, not on exit, and a request to close the window
    # can't reach another session's desktop from here.
    "stop": r"""
$p = @(GameProc) + @(Leftovers)
if (-not $p) { "$($G.name) is not running"; exit 0 }
$p | Stop-Process -Force
$p | Wait-Process -Timeout 30
"stopped: $(($p | ForEach-Object Name | Sort-Object -Unique) -join ', ')"
""",
}


def game_ctl(g, action, backup=True, launch_args=""):
    pre = (
        f"$BackupFirst = ${str(backup).lower()}\n$LaunchArgs = {ps_str(launch_args)}\n"
    )
    return run_game_ps(g, pre + GAME_SCRIPTS[action]).returncode


def cmd_game(a):
    g = game(a.game)
    if a.action == "start":
        take_lock(f"`bt game {g['id']} start`")
    elif a.action == "stop":
        check_lock()
    rc = game_ctl(g, a.action, backup=not a.no_backup, launch_args=" ".join(a.args))
    if a.action == "start" and rc == 0:
        auto_tunnel(g)
    if a.action == "stop" and rc == 0:
        release_lock()  # closes the tunnel too
    return rc


def auto_tunnel(g):
    """Open the hot-reload host's forward after the game started; a failure is only a warning."""
    if not g.get("devhostPort"):
        return
    try:
        tunnel_up(g)
    except SystemExit:
        print(
            f"bt: the game runs, but bt tunnel {g['id']} up failed (above)",
            file=sys.stderr,
        )


def cmd_logs(a):
    g = game(a.game)
    logs = g.get("logs", {})
    name = a.name or "game"
    if name not in logs:
        die(f"{g['name']} has no log {name!r}; known: {', '.join(logs)}")
    wait = " -Wait" if a.follow else ""
    script = (
        f"$f = GamePath {ps_str(logs[name])}\n"
        'if (-not (Test-Path $f)) { throw "no log yet at $f" }\n'
        f"Get-Content $f -Tail {a.lines}{wait}\n"
    )
    try:
        return run_game_ps(g, script).returncode
    except KeyboardInterrupt:
        return 130


def cmd_saves(a):
    g = game(a.game)
    root = "(Join-Path $Work 'saves')"
    if a.action == "list":
        script = (
            f"Get-ChildItem {root} -Directory -ErrorAction SilentlyContinue | Sort-Object Name |"
            " ForEach-Object { '{0}  {1,6:N1} MB' -f $_.Name,"
            " ((Get-ChildItem $_.FullName -Recurse -File | Measure-Object Length -Sum).Sum / 1MB) }"
        )
    elif a.action == "backup":
        script = f"BackupSaves {ps_str(a.name or 'manual')}"
    else:
        if not a.name:
            die("which backup? see `bt saves <game> list`")
        check_lock()
        script = (
            "NotRunning\n"
            f"$b = Join-Path {root} {ps_str(a.name)}\n"
            'if (-not (Test-Path $b)) { throw "no backup named $(Split-Path $b -Leaf)" }\n'
            "BackupSaves 'pre-restore'\n"
            "$src = GamePath $G.saves\n"
            "Remove-Item (Join-Path $src '*') -Recurse -Force\n"
            "Copy-Item (Join-Path $b '*') $src -Recurse\n"
            '"restored $(Split-Path $b -Leaf) (Steam Cloud may offer its own copy at the next launch)"\n'
        )
    return run_game_ps(g, script).returncode


# Deploying puts every file of a deployment into the game folder: the mod's stage directory (a
# mirror of the game folder, as the mod project's install step lays it out), plus the profile's
# loader and its settings. Files it replaces are kept under originals\ and put back by undeploy.
# deployed.json records what is in place: each file's sha256 and the folders deploy created.
#
# With the game stopped, a deploy replaces everything. With it running, only changed files are
# copied, and only if none of them is locked: the hot-reload host loads a copy of the mod, so
# the mod DLL can be overwritten (the host notices and reloads it), but the loader and the host
# themselves are mapped into the game.

NEEDS_RESTART = 3  # exit code: the change can't be applied to the running game

MANIFEST_PS = r"""
$manifest = Join-Path $Work 'deployed.json'
$orig = Join-Path $Work 'originals'
# Windows PowerShell passes JSON arrays down a pipeline as one object; variables unroll them
function ReadManifest {
  if (-not (Test-Path $manifest)) { return [pscustomobject]@{ files = [pscustomobject]@{}; dirs = @() } }
  $m = Get-Content $manifest -Raw | ConvertFrom-Json
  if ($m -is [array] -or $m -is [string]) {
    # the first manifest format: a list of paths, no hashes
    $files = [pscustomobject]@{}
    foreach ($rel in $m) { $files | Add-Member -NotePropertyName $rel -NotePropertyValue '' }
    return [pscustomobject]@{ files = $files; dirs = @() }
  }
  if (-not $m.dirs) { $m | Add-Member -NotePropertyName dirs -NotePropertyValue @() -Force }
  $m
}
function WriteManifest($files, $dirs) {
  # source: the caprica checkout the deployment was built in, for bt's messages
  [pscustomobject]@{ files = $files; dirs = @($dirs | Where-Object { $_ }); source = $Source } | ConvertTo-Json -Depth 4 | Set-Content $manifest
}
# creates a folder and any missing parents, recording each one it created in $script:created
function EnsureDir([string]$dir) {
  $missing = @()
  $p = $dir
  while ($p -and -not (Test-Path $p)) { $missing = ,$p + $missing; $p = Split-Path $p }
  foreach ($d in $missing) {
    New-Item -ItemType Directory $d | Out-Null
    $script:created += $d
  }
}
function ExpandStage {
  $stage = Join-Path $Work 'stage'
  Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
  Expand-Archive (Join-Path $Work 'stage.zip') $stage
  Remove-Item (Join-Path $Work 'stage.zip')
  (Resolve-Path $stage).Path
}
# the deployment's new manifest entries, sent by bt
$New = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($NewFilesB64)) | ConvertFrom-Json
"""

# removes what the last deploy put in place, restoring the files it replaced
UNDEPLOY_FILES_PS = r"""
$m = ReadManifest
foreach ($rel in $m.files.PSObject.Properties.Name) {
  $t = GamePath $rel
  Remove-Item $t -Force -ErrorAction SilentlyContinue
  $o = Join-Path $orig $rel
  if (Test-Path $o) { Move-Item $o $t -Force; "  restored $rel" } else { "  removed $rel" }
}
Remove-Item $manifest -ErrorAction SilentlyContinue
"""

# folders deploy created, deepest first, once they are empty
REMOVE_DIRS_PS = r"""
foreach ($d in @($m.dirs) | Sort-Object Length -Descending) {
  if ((Test-Path $d) -and -not (Get-ChildItem $d -Force)) { Remove-Item $d; "  removed folder $d" }
}
"""

# the snippets `bt snippet` added, and what the loader, host and mod wrote while running
CLEAN_RUNTIME_PS = r"""
$snippets = Join-Path $Work 'snippets.json'
if (Test-Path $snippets) {
  $list = Get-Content $snippets -Raw | ConvertFrom-Json
  foreach ($rel in $list) { Remove-Item (GamePath $rel) -Force -ErrorAction SilentlyContinue; "  removed snippet $rel" }
  Remove-Item $snippets
}
foreach ($pattern in @($G.runtimeFiles)) {
  if (-not $pattern) { continue }
  foreach ($item in Get-Item -Path (GamePath $pattern) -Force -ErrorAction SilentlyContinue) {
    Remove-Item $item.FullName -Recurse -Force
    "  removed $($item.FullName.Substring($G.installDir.Length + 1))"
  }
}
"""

FULL_DEPLOY_PS = r"""
$m = ReadManifest
# keep the record of folders an earlier deploy created (runtime files may keep them non-empty)
$script:created = @(@($m.dirs) | Where-Object { $_ -and (Test-Path $_) })
UNDEPLOY_FILES
$stage = ExpandStage
$files = [pscustomobject]@{}
foreach ($file in Get-ChildItem $stage -Recurse -File) {
  $rel = $file.FullName.Substring($stage.Length + 1)
  $t = GamePath $rel
  if (Test-Path $t) {
    $o = Join-Path $orig $rel
    New-Item -ItemType Directory -Force (Split-Path $o) | Out-Null
    Move-Item $t $o -Force
  }
  EnsureDir (Split-Path $t)
  Copy-Item $file.FullName $t
  $files | Add-Member -NotePropertyName $rel -NotePropertyValue $New.$rel
  "  deployed $rel"
}
foreach ($rel in @($ExtraDirs)) { if ($rel) { EnsureDir (GamePath $rel) } }
WriteManifest $files ($script:created | Select-Object -Unique)
"""

LIVE_DEPLOY_PS = r"""
$m = ReadManifest
$script:created = @(@($m.dirs) | Where-Object { $_ })
$changed = @($New.PSObject.Properties.Name | Where-Object { $m.files.$_ -ne $New.$_ })
# a file the game has loaded (the loader, the host) can't be overwritten: check all first
$locked = @()
foreach ($rel in $changed) {
  $t = GamePath $rel
  if (-not (Test-Path $t)) { continue }
  try { ([IO.File]::Open($t, 'Open', 'ReadWrite', 'None')).Close() } catch { $locked += $rel }
}
if ($locked) {
  "in use by the running game, so it needs a restart: $($locked -join ', ')"
  exit NEEDS_RESTART
}
$stage = ExpandStage
foreach ($rel in $changed) {
  $t = GamePath $rel
  if ((Test-Path $t) -and -not ($m.files.PSObject.Properties.Name -contains $rel)) {
    # a game file this deploy replaces for the first time
    $o = Join-Path $orig $rel
    New-Item -ItemType Directory -Force (Split-Path $o) | Out-Null
    Move-Item $t $o -Force
  }
  EnsureDir (Split-Path $t)
  Copy-Item (Join-Path $stage $rel) $t -Force
  "  updated $rel"
}
WriteManifest $New ($script:created | Select-Object -Unique)
"""


def win_rel(path):
    return path.replace("/", "\\")


def collect_deployment(g, stage, tmp):
    """{relative path (backslashes): local file} for everything a deploy puts in place."""
    files = {}
    if stage:
        if not os.path.isdir(stage):
            die(f"no stage directory at {stage} (build the mod first)")
        for root, _, names in os.walk(stage):
            for name in names:
                path = os.path.join(root, name)
                files[win_rel(os.path.relpath(path, stage))] = path
    loader = g.get("loader")
    if loader:
        target = win_rel(loader["installAs"])
        files[target] = loader["file"]
        settings = loader.get("settings") or {}
        if settings:
            ini = os.path.join(tmp, "global.ini")
            with open(ini, "w", newline="\r\n") as f:
                f.write("[GlobalSets]\n")
                for key, value in sorted(settings.items()):
                    f.write(f"{key}={value}\n")
            files[loader_dir(g) + "\\scripts\\global.ini"] = ini
    return files


def loader_dir(g):
    return win_rel(os.path.dirname(g["loader"]["installAs"]))


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def remote_state(g):
    """(is the game running, the deployed files' hashes or None if nothing is deployed, the
    checkout they were built in or None)"""
    script = (
        "if (GameProc) { 'running' } else { 'stopped' }\n"
        "$m = Join-Path $Work 'deployed.json'\n"
        "if (Test-Path $m) { Get-Content $m -Raw }\n"
    )
    r = run_game_ps(g, script, capture=True, timeout=60)
    if r.returncode != 0:
        die(f"reading {g['name']}'s state on {HOST} failed: {r.stderr.strip()}")
    first, _, rest = r.stdout.partition("\n")
    running = first.strip() == "running"
    if not rest.strip():
        return running, None, None
    manifest = json.loads(rest)
    if isinstance(manifest, list):  # the first format: no hashes
        return running, {rel: "" for rel in manifest}, None
    return running, manifest.get("files") or {}, manifest.get("source")


def deploy_ps(g, script, new_files, extra="", source=None):
    pre = (
        f"$NewFilesB64 = {ps_str(base64.b64encode(json.dumps(new_files).encode()).decode())}\n"
        f"$Source = {ps_str(source or '')}\n" + extra
    )
    body = MANIFEST_PS + script.replace("UNDEPLOY_FILES", UNDEPLOY_FILES_PS).replace(
        "NEEDS_RESTART", str(NEEDS_RESTART)
    )
    return run_game_ps(g, pre + body).returncode


def push_zip(g, files, rels):
    with tempfile.TemporaryDirectory() as tmp:
        archive = os.path.join(tmp, "stage.zip")
        with zipfile.ZipFile(
            # files from the Nix store are dated 1970, before zip's epoch
            archive,
            "w",
            zipfile.ZIP_DEFLATED,
            strict_timestamps=False,
        ) as z:
            for rel in rels:
                z.write(files[rel], rel.replace("\\", "/"))
        push(archive, f"{REMOTE_DIR}/{g['id']}/stage.zip")


def deploy(g, stage, source=None):
    """Deploy; returns (exit code, whether the game was running). The code is NEEDS_RESTART when
    the change can't go into the running game. `source` is the checkout the stage was built in."""
    with tempfile.TemporaryDirectory() as tmp:
        files = collect_deployment(g, stage, tmp)
        hashes = {rel: sha256(path) for rel, path in files.items()}
        running, deployed, deployed_from = remote_state(g)
        if not running:
            push_zip(g, files, sorted(files))
            extra_dirs = []
            if g.get("loader", {}).get("crashDumps"):
                extra_dirs.append(loader_dir(g) + "\\CrashDumps")
            extra = "$ExtraDirs = @(" + ", ".join(ps_str(d) for d in extra_dirs) + ")\n"
            return deploy_ps(g, FULL_DEPLOY_PS, hashes, extra, source), False
        if deployed is None:
            print("nothing deployed by bt yet: the first deploy needs the game stopped")
            return NEEDS_RESTART, True
        removed = sorted(set(deployed) - set(hashes))
        if removed:
            print(f"removing files needs the game stopped: {', '.join(removed)}")
            return NEEDS_RESTART, True
        changed = sorted(rel for rel in hashes if deployed.get(rel) != hashes[rel])
        if not changed:
            print("nothing changed")
            return 0, True
        if (
            deployed_from
            and source
            and os.path.realpath(deployed_from) != os.path.realpath(source)
        ):
            # e.g. a worktree's hot-reload host vs the main checkout's: the same code, but built in
            # another directory, so not the same bytes, and the game has it loaded
            print(
                f"note: the deployed build came from {deployed_from}, this one from {source}; files "
                "built in another tree differ byte for byte, so locked ones need a restart"
            )
        push_zip(g, files, changed)
        return deploy_ps(g, LIVE_DEPLOY_PS, hashes, source=source), True


def git_lines(path, *args):
    r = subprocess.run(
        ["git", "-C", path, *args], capture_output=True, text=True, check=False
    )
    return r.stdout.split("\n") if r.returncode == 0 else None


def checkout(g, explicit=None):
    """The checkout of the game's mod project to build and deploy: --repo if given, else the
    one bt runs in when it is the profile's repo or a worktree of it, else the profile's repo."""
    main = os.path.expanduser(g["repo"])
    if explicit:
        return os.path.abspath(os.path.expanduser(explicit))
    here = git_lines(
        os.getcwd(),
        "rev-parse",
        "--path-format=absolute",
        "--show-toplevel",
        "--git-common-dir",
    )
    theirs = git_lines(main, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if here and theirs and os.path.realpath(here[1]) == os.path.realpath(theirs[0]):
        if os.path.realpath(here[0]) != os.path.realpath(main):
            print(f"bt: using this worktree: {here[0]}", file=sys.stderr)
        return here[0]
    return main


def cmd_deploy(a):
    g = game(a.game)
    check_lock()
    repo = checkout(g, a.repo)
    stage = None if a.no_stage else a.stage or os.path.join(repo, g["stage"])
    rc, _ = deploy(g, stage, repo)
    if rc == NEEDS_RESTART:
        print(
            f"bt: stop the game first (bt game {g['id']} stop), or use bt dev {g['id']}",
            file=sys.stderr,
        )
    return rc


def cmd_undeploy(a):
    g = game(a.game)
    check_lock()
    script = (
        "NotRunning\n"
        + UNDEPLOY_FILES_PS
        + CLEAN_RUNTIME_PS
        + REMOVE_DIRS_PS
        + "Remove-Item (Join-Path $Work 'stage') -Recurse -Force -ErrorAction SilentlyContinue\n"
    )
    return deploy_ps(g, script, {})


def cmd_dev(a):
    """The inner loop: build and stage on caprica, then put the result into the game. A running
    game keeps running when only reloadable files changed (the host reloads the mod itself);
    otherwise it is stopped, deployed to and started again."""
    g = game(a.game)
    take_lock(f"`bt dev {g['id']}`")
    repo = checkout(g, a.repo)
    if not a.no_build:
        print(f"bt: building in {repo}: {g['build']}", file=sys.stderr)
        r = subprocess.run(["bash", "-c", g["build"]], cwd=repo)
        if r.returncode != 0:
            die("build failed", r.returncode)
    stage = os.path.join(repo, g["stage"])
    launch = " ".join(a.args)
    rc, running = (NEEDS_RESTART, True) if a.restart else deploy(g, stage, repo)
    if rc == 0 and running:
        print(
            f"deployed into the running game; the host reloads the mod (bt mod {g['id']} status)"
        )
    elif rc == 0:
        rc = game_ctl(g, "start", launch_args=launch)
    elif rc == NEEDS_RESTART:
        print("bt: restarting the game", file=sys.stderr)
        rc = game_ctl(g, "stop")
        if rc == 0:
            rc, _ = deploy(g, stage, repo)
        if rc == 0:
            rc = game_ctl(g, "start", launch_args=launch)
    if rc != 0:
        return rc
    auto_tunnel(g)
    if a.follow:
        a.name, a.lines = g.get("devLog", "game"), 50
        return cmd_logs(a)
    return 0


# --- the hot-reload host ---------------------------------------------------------------------


def host_command(g, line, port=None):
    """Send one command to the hot-reload host in the game; returns its reply."""
    port = port or g.get("devhostPort", 27050)
    with tunnel(port, "the hot-reload host") as local:
        try:
            with socket.create_connection(("127.0.0.1", local), timeout=10) as sock:
                sock.sendall(line.encode() + b"\n")
                chunks = []
                while chunk := sock.recv(65536):
                    chunks.append(chunk)
        except OSError:
            chunks = []
    reply = b"".join(chunks).decode(errors="replace")
    if not reply:
        # ssh accepts the local connection and closes it when nothing listens on Babylon
        die(
            f"nothing answered on {HOST}'s 127.0.0.1:{port}: is {g['name']} running with the "
            "hot-reload host deployed?"
        )
    return reply


def cmd_mod(a):
    g = game(a.game)
    if a.command not in ("status", "log"):
        check_lock()
    line = a.command + (f" {a.lines}" if a.command == "log" else "")
    reply = host_command(g, line, a.port)
    if a.command == "status":
        try:
            print(json.dumps(json.loads(reply), indent=2))
            return 0
        except ValueError:
            pass
    print(reply, end="" if reply.endswith("\n") else "\n")
    return 1 if reply.startswith("error:") else 0


# --- the hot-reload host's port on caprica -----------------------------------------------------
#
# The host listens on Babylon's 127.0.0.1 only. Tools on caprica that talk to it themselves (a mod
# repo's test tasks) need it on caprica's 127.0.0.1:<devhostPort>: `bt tunnel` runs that ssh -L
# forward in a transient user unit, bt-tunnel-<port>, so it outlives the shell that opened it and
# can be found and stopped by name. The forward belongs to the session holding the lock: the
# unit's own process ends the forward as soon as that session no longer holds it (released,
# broken, or its session ended), and `bt game <id> stop` closes it at once.

TUNNEL_PROBE_TIMEOUT = 10


def tunnel_port(g):
    port = g.get("devhostPort")
    if not port:
        die(f"{g['name']} has no devhostPort in its profile")
    return port


def tunnel_unit(port):
    return f"bt-tunnel-{port}"


def tunnel_state_file(port):
    return os.path.join(LOCK_DIR, f"tunnel-{port}.json")


def unit_active(unit):
    r = systemctl("show", unit, "-p", "ActiveState", capture_output=True, text=True)
    return r.stdout.strip() in ("ActiveState=active", "ActiveState=activating")


def probe(port):
    """What answers on caprica's 127.0.0.1:<port>: 'refused' (nothing listens here), 'answers'
    (the host replied to `status`), 'closed' (the forward is up but ssh found nothing listening on
    Babylon) or 'stuck' (no reply: the connection to Babylon is dead, or the host is hung)."""
    try:
        sock = socket.create_connection(("127.0.0.1", port), timeout=1)
    except OSError:
        return "refused"
    with sock:
        sock.settimeout(TUNNEL_PROBE_TIMEOUT)
        try:
            sock.sendall(b"status\n")
            return "answers" if sock.recv(1) else "closed"
        except TimeoutError:
            return "stuck"
        except OSError:
            return "closed"


def listener(port):
    """Who listens on caprica's 127.0.0.1:<port>, as ss prints it (for an error message)."""
    r = subprocess.run(
        ["ss", "-Hltnp", f"sport = :{port}"], capture_output=True, text=True
    )
    return " ".join(r.stdout.split()) or "unknown"


def tunnel_report(g, port, state):
    where = f"caprica 127.0.0.1:{port} -> {HOST} 127.0.0.1:{port}"
    return {
        "answers": f"up: {where}; the hot-reload host answers",
        "closed": f"up: {where}; nothing listens on {HOST} yet (is {g['name']} running "
        "with the hot-reload host deployed?)",
        "stuck": f"up: {where}; but no reply within {TUNNEL_PROBE_TIMEOUT}s (host busy, "
        "or the connection is dead: bt tunnel up replaces it)",
    }[state]


def tunnel_up(g, quiet=False):
    """Open the forward for this session (idempotent), taking the lock; returns 0 if it is up."""
    port = tunnel_port(g)
    unit = tunnel_unit(port)
    with locked():
        cur = read_lock()
        mine = cur and cur["session"] == me()["session"]
    take_lock(None if mine else f"`bt tunnel {g['id']} up`")
    session = me()["session"]
    if unit_active(unit):
        cur = read_json(tunnel_state_file(port)) or {}
        state = probe(port)
        if cur.get("session") == session and state in ("answers", "closed"):
            if not quiet:
                print(tunnel_report(g, port, state))
            return 0
        why = (
            "it belongs to another session"
            if cur.get("session") != session
            else f"it does not work ({state})"
        )
        print(f"bt: replacing the forward on port {port}: {why}", file=sys.stderr)
        systemctl("stop", unit)
    if port_open(port):
        die(
            f"something else already listens on caprica's 127.0.0.1:{port}: {listener(port)}\n"
            "bt: a hand-made ssh -L? Stop it (bt tunnel down only stops bt's own forward)"
        )
    systemctl("reset-failed", unit, stderr=subprocess.DEVNULL)
    r = subprocess.run(
        [
            "systemd-run",
            "--user",
            "--collect",
            "--quiet",
            f"--unit={unit}",
            f"--description=bt tunnel: {g['name']} hot-reload host, caprica "
            f"127.0.0.1:{port} -> {HOST} 127.0.0.1:{port}, for {session}",
            f"--setenv=BT_HOST={HOST}",
            sys.executable,
            "-I",
            os.path.abspath(__file__),
            "_tunnel-serve",
            str(port),
            session,
        ]
    )
    if r.returncode != 0:
        die(f"could not start the {unit} unit")
    with open(tunnel_state_file(port), "w", encoding="utf-8") as f:
        json.dump(
            {
                "game": g["id"],
                "session": session,
                "since": datetime.datetime.now()
                .astimezone()
                .isoformat(timespec="seconds"),
            },
            f,
        )
    deadline = time.monotonic() + 15
    while not port_open(port):
        if not unit_active(unit) or time.monotonic() > deadline:
            systemctl("stop", unit, stderr=subprocess.DEVNULL)
            log = subprocess.run(
                ["journalctl", "--user", "-u", unit, "-n", "20", "-o", "cat"],
                capture_output=True,
                text=True,
            ).stdout
            print(log, file=sys.stderr, end="")
            die(f"could not open the forward to {HOST}'s port {port}")
        time.sleep(0.2)
    if not quiet:
        print(tunnel_report(g, port, probe(port)))
    return 0


def tunnel_down(port, quiet=False):
    """Close bt's forward on <port>, if one is open; never touches anything else."""
    unit = tunnel_unit(port)
    was = unit_active(unit)
    if was:
        systemctl("stop", unit)
    with contextlib.suppress(FileNotFoundError):
        os.remove(tunnel_state_file(port))
    if not quiet or was:
        print(
            f"closed the forward on caprica's 127.0.0.1:{port}"
            if was
            else f"no forward of bt's is open on port {port}"
        )
    if port_open(port):
        print(
            f"bt: something else still listens on 127.0.0.1:{port}: {listener(port)}",
            file=sys.stderr,
        )
        return 1
    return 0


def close_tunnels():
    """Close every bt forward (when the lock is released: nothing may use Babylon any more)."""
    for g in GAMES.values():
        port = g.get("devhostPort")
        if port and unit_active(tunnel_unit(port)):
            tunnel_down(port, quiet=True)


def cmd_tunnel(a):
    g = game(a.game)
    port = tunnel_port(g)
    if a.action == "up":
        return tunnel_up(g)
    if a.action == "down":
        if unit_active(tunnel_unit(port)):
            check_lock()
        return tunnel_down(port)
    if not unit_active(tunnel_unit(port)):
        other = (
            f"; but something else listens there: {listener(port)}"
            if port_open(port)
            else ""
        )
        print(f"down: no forward of bt's on caprica's 127.0.0.1:{port}{other}")
        return 1
    state = probe(port)
    owner = (read_json(tunnel_state_file(port)) or {}).get("session", "?")
    print(
        f"{tunnel_report(g, port, state)} (session {owner})"
        if state != "refused"
        else f"starting or failing: {tunnel_unit(port)} is active but nothing listens yet"
    )
    return 0 if state in ("answers", "closed") else 1


def cmd_tunnel_serve(a):
    """The unit's process: run the ssh forward while session <a.session> holds the lock."""

    def stop(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, stop)
    proc = subprocess.Popen(
        [
            "ssh",
            *SSH_OPTS,
            "-N",
            "-o",
            "ExitOnForwardFailure=yes",
            # a dead connection (Babylon asleep or rebooted) ends ssh within ~30 s
            "-o",
            "ServerAliveInterval=10",
            "-o",
            "ServerAliveCountMax=3",
            "-L",
            f"127.0.0.1:{a.port}:127.0.0.1:{a.port}",
            HOST,
        ],
        stdin=subprocess.DEVNULL,
    )
    try:
        while proc.poll() is None:
            cur = read_lock()
            if not cur or cur["session"] != a.session or stale(cur):
                print(
                    f"session {a.session} no longer holds the lock; closing the forward"
                )
                return 0
            time.sleep(2)
        print(f"ssh exited ({proc.returncode})")
        return proc.returncode or 1
    except KeyboardInterrupt:
        return 0
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.wait()


# --- UAL C++ snippets --------------------------------------------------------------------------

SNIPPET_PS = r"""
$snippets = Join-Path $Work 'snippets.json'
# plain string arrays: Windows PowerShell serializes the arrays @() makes with extra properties
[string[]]$list = @()
if (Test-Path $snippets) { $read = Get-Content $snippets -Raw | ConvertFrom-Json; [string[]]$list = $read }
if ($Remove) {
  Remove-Item (GamePath $Rel) -Force -ErrorAction SilentlyContinue
  [string[]]$list = $list | Where-Object { $_ -ne $Rel }
  "removed $Rel"
} else {
  if ($list -notcontains $Rel) { $list += $Rel }
  "copied to $Rel (UAL reloads it within seconds when CxxHotReload is on)"
}
ConvertTo-Json -InputObject ([string[]]$list) | Set-Content $snippets
"""


def cmd_snippet(a):
    g = game(a.game)
    if not g.get("loader"):
        die(f"{g['name']} has no loader in its profile")
    name = os.path.basename(a.file)
    if not name.endswith(".cxx"):
        die("UAL snippets are .cxx files")
    rel = loader_dir(g) + "\\scripts\\" + name
    check_lock()
    if not a.remove:
        if not os.path.isfile(a.file):
            die(f"no such file: {a.file}")
        push(a.file, g["installDir"] + "/" + rel.replace("\\", "/"))
    pre = f"$Rel = {ps_str(rel)}\n$Remove = ${str(a.remove).lower()}\n"
    return run_game_ps(g, pre + SNIPPET_PS).returncode


# --- crashes -----------------------------------------------------------------------------------

CRASH_PS = r"""
# UAL writes a report when its handler sees the crash first (with a CrashDumps folder, it did for
# crashes on threads UE doesn't guard); UE's CrashReportClient writes one for its own threads.
# Show whichever is newer.
$ual = $null
if ($G.loader) {
  $dumps = GamePath ((Split-Path $G.loader.installAs) + '\CrashDumps')
  $ual = Get-ChildItem $dumps -Filter *.log -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
}
$ue = $null
if ($G.crashes) {
  $ue = Get-ChildItem (GamePath $G.crashes) -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
}
if ($ual -and (-not $ue -or $ual.LastWriteTime -ge $ue.LastWriteTime)) {
  "UAL crash report: $($ual.FullName) ($($ual.LastWriteTime))"
  Get-Content $ual.FullName -TotalCount $Lines
  exit 0
}
if ($ue) {
  "newest crash folder: $($ue.FullName) ($($ue.LastWriteTime))"
  Get-ChildItem $ue.FullName | ForEach-Object { "  {0,10}  {1}" -f $_.Length, $_.Name }
} else { "no crash reports" }
if ($G.logs.game) {
  $log = GamePath $G.logs.game
  $errors = @(Get-Content $log -ErrorAction SilentlyContinue | Select-String 'LogWindows: Error')
  if ($errors) { "--- crash lines from the last run's game log"; $errors | Select-Object -Last $Lines | ForEach-Object Line }
  else { "no crash in the last run's game log" }
}
"""


def cmd_crash(a):
    g = game(a.game)
    return run_game_ps(g, f"$Lines = {a.lines}\n" + CRASH_PS).returncode


# --- keyboard input ----------------------------------------------------------------------------
#
# Holding keys in the game (walking, sprinting), which Windows-MCP's Shortcut can't: it only taps.
# SendInput only reaches the desktop from the logged-in session, so the key script runs there as
# a scheduled task (like `bt game start`), brings the game to the foreground, presses, waits and
# releases. Keys go by scancode: games read those, not virtual keys.

# set 1 scancodes; (code, extended)
SCANCODES = {
    **{c: (0x10 + i, False) for i, c in enumerate("qwertyuiop")},
    **{c: (0x1E + i, False) for i, c in enumerate("asdfghjkl")},
    **{c: (0x2C + i, False) for i, c in enumerate("zxcvbnm")},
    **{str((i + 1) % 10): (0x02 + i, False) for i in range(10)},
    **{f"f{i + 1}": (0x3B + i, False) for i in range(10)},
    "f11": (0x57, False),
    "f12": (0x58, False),
    "esc": (0x01, False),
    "minus": (0x0C, False),
    "equals": (0x0D, False),
    "backspace": (0x0E, False),
    "tab": (0x0F, False),
    "enter": (0x1C, False),
    "ctrl": (0x1D, False),
    "shift": (0x2A, False),
    "rshift": (0x36, False),
    "alt": (0x38, False),
    "space": (0x39, False),
    "capslock": (0x3A, False),
    "rctrl": (0x1D, True),
    "ralt": (0x38, True),
    "up": (0x48, True),
    "left": (0x4B, True),
    "right": (0x4D, True),
    "down": (0x50, True),
    "home": (0x47, True),
    "end": (0x4F, True),
    "pageup": (0x49, True),
    "pagedown": (0x51, True),
    "insert": (0x52, True),
    "delete": (0x53, True),
}

# runs in the desktop session; writes "ok" or "error: ..." to $Out
KEY_TASK_PS = r"""
$ErrorActionPreference = 'Stop'
$result = 'error: did not finish'
try {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BtKeys {
  [StructLayout(LayoutKind.Sequential)]
  struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Explicit, Size = 40)]
  struct INPUT { [FieldOffset(0)] public uint type; [FieldOffset(8)] public KEYBDINPUT ki; }
  [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] inputs, int size);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  public static uint Key(ushort scan, bool extended, bool up) {
    var i = new INPUT();
    i.type = 1;
    i.ki.wScan = scan;
    i.ki.dwFlags = 0x8u | (extended ? 0x1u : 0u) | (up ? 0x2u : 0u);
    return SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT)));
  }
}
'@
  $p = Get-Process -Id $GamePid
  [void](New-Object -ComObject WScript.Shell).AppActivate($p.Id)
  [void][BtKeys]::SetForegroundWindow($p.MainWindowHandle)
  Start-Sleep -Milliseconds 300
  # keys sent to another window would type into it: refuse
  if ([BtKeys]::GetForegroundWindow() -ne $p.MainWindowHandle) { throw 'could not bring the game to the foreground' }
  foreach ($chord in $Chords) {
    $down = New-Object Collections.ArrayList
    try {
      foreach ($k in $chord) {
        if ([BtKeys]::Key($k[0], $k[1], $false) -ne 1) { throw "SendInput refused key $($k[0])" }
        [void]$down.Add($k)
      }
      Start-Sleep -Milliseconds $Hold
    } finally {
      # release whatever went down, last first, even if something failed
      for ($i = $down.Count - 1; $i -ge 0; $i--) { [void][BtKeys]::Key($down[$i][0], $down[$i][1], $true) }
    }
    Start-Sleep -Milliseconds $Gap
  }
  $result = 'ok'
} catch {
  $result = "error: $_"
} finally {
  Set-Content -Path $Out -Value $result
}
"""

# runs over SSH: hands KEY_TASK_PS to the desktop session and waits for its result
KEY_PS = r"""
$p = GameProc | Select-Object -First 1
if (-not $p) { throw "$($G.name) is not running: bt game $($G.id) start" }
$user = (Get-CimInstance Win32_ComputerSystem).UserName
if (-not $user) { throw 'nobody is logged in to the desktop' }
$script = Join-Path $Work 'key.ps1'
$out = Join-Path $Work 'key.out'
Remove-Item $out -ErrorAction SilentlyContinue
$body = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($TaskB64))
$head = "`$GamePid = $($p.Id)`n`$Out = '$out'`n"
[IO.File]::WriteAllText($script, $head + $body, (New-Object Text.UTF8Encoding $true))
$ps = Join-Path $PSHOME 'powershell.exe'
$action = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskPath '\bt\' -TaskName 'key' -Action $action -Principal $principal -Force | Out-Null
Start-ScheduledTask -TaskPath '\bt\' -TaskName 'key'
$deadline = (Get-Date).AddSeconds($WaitSeconds)
while (-not (Test-Path $out)) {
  if ((Get-Date) -gt $deadline) { throw "the key task did not finish within $WaitSeconds s" }
  Start-Sleep -Milliseconds 200
}
$r = (Get-Content $out -Raw).Trim()
if ($r -ne 'ok') { throw $r }
"pressed: $KeysText"
"""


def parse_chord(text):
    keys = []
    for name in text.lower().split("+"):
        if name not in SCANCODES:
            die(f"unknown key {name!r}; known: {', '.join(sorted(SCANCODES))}")
        keys.append(SCANCODES[name])
    return keys


def cmd_key(a):
    g = game(a.game)
    check_lock()
    chords = [parse_chord(c) for c in a.keys]
    # chords: [[[scancode, extended], ...], ...]
    task = (
        f"$Chords = {ps_str(json.dumps(chords))} | ConvertFrom-Json\n"
        f"$Hold = {a.hold}\n$Gap = {a.gap}\n" + KEY_TASK_PS
    )
    wait = 30 + len(chords) * (a.hold + a.gap) // 1000
    pre = (
        f"$TaskB64 = {ps_str(base64.b64encode(task.encode()).decode())}\n"
        f"$WaitSeconds = {wait}\n$KeysText = {ps_str(' '.join(a.keys))}\n"
    )
    return run_game_ps(g, pre + KEY_PS).returncode


# --- Frida -------------------------------------------------------------------------------------

# Frida's REPL in quiet mode (-q) prints each send() as a `message:` line and quits once the
# script has loaded, unless -t keeps it attached: that is what makes "hook for N seconds, then
# report" work. After -t runs out it can take ~30 s more to exit, and a helper it starts keeps its
# output pipes open as long, so bt streams both, and ends it a few seconds after the time is up.
# Attaches by pid: the game's, unless --process.
FRIDA_PS = r"""
$frida = Join-Path $env:USERPROFILE '.local\bin\frida.exe'
if (-not (Test-Path $frida)) { throw "no Frida at $frida (bt provision)" }
if ($Target) {
  $p = if ($Target -match '^\d+$') { Get-Process -Id $Target -ErrorAction SilentlyContinue }
       else { Get-Process -Name $Target -ErrorAction SilentlyContinue | Select-Object -First 1 }
  if (-not $p) { throw "no process $Target" }
} else {
  $p = GameProc | Select-Object -First 1
  if (-not $p) { throw "$($G.name) is not running: bt game $($G.id) start" }
}
"attached to $($p.Name) (pid $($p.Id)) for $(if ($For -eq 'inf') { 'ever, Ctrl-C to stop' } else { "$For s" })"
$psi = New-Object Diagnostics.ProcessStartInfo $frida
$psi.Arguments = (@('-p', $p.Id, '-l', $Script, '-q', '-t', $For) + $Extra | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
$psi.UseShellExecute = $false
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$proc = [Diagnostics.Process]::Start($psi)
# both streams line by line; their pipes can stay open after frida is gone (its helper holds
# them), so stop at the deadline or a moment after frida has exited, not at end of file
$streams = @{ out = $proc.StandardOutput; err = $proc.StandardError }
$pending = @{}
foreach ($k in $streams.Keys) { $pending[$k] = $streams[$k].ReadLineAsync() }
$deadline = if ($For -eq 'inf') { [DateTime]::MaxValue } else { (Get-Date).AddSeconds([double]$For + 5) }
$exited = $null
try {
  while ($pending.Count -and (Get-Date) -lt $deadline) {
    $any = $false
    foreach ($k in @($pending.Keys)) {
      if (-not $pending[$k].IsCompleted) { continue }
      $any = $true
      $line = $pending[$k].Result
      if ($null -eq $line) { $pending.Remove($k); continue }
      if ($k -eq 'out') { $line } else { [Console]::Error.WriteLine($line) }
      $pending[$k] = $streams[$k].ReadLineAsync()
    }
    if ($any) { continue }
    if ($proc.HasExited) {
      if (-not $exited) { $exited = Get-Date } elseif (((Get-Date) - $exited).TotalSeconds -gt 1) { break }
    }
    Start-Sleep -Milliseconds 100
  }
} finally {
  if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit(); $code = 0 } else { $code = $proc.ExitCode }
}
exit $code
"""


def cmd_frida(a):
    """Push a Frida script, attach it to the game (or --process) for --for seconds, and stream
    what it prints and send()s."""
    g = game(a.game)
    check_lock()
    if not os.path.isfile(a.script):
        die(f"no such file: {a.script}")
    if a.duration != "inf" and not a.duration.replace(".", "", 1).isdigit():
        die("--for takes seconds, or inf")
    remote = f"{REMOTE_DIR}/{g['id']}/frida/{os.path.basename(a.script)}"
    push(a.script, remote)
    pre = (
        f"$Script = {ps_str(win_rel(remote))}\n"
        f"$For = {ps_str(a.duration)}\n"
        f"$Target = {ps_str(a.process or '')}\n"
        "$Extra = @(" + ", ".join(ps_str(x) for x in a.frida_args) + ")\n"
    )
    try:
        return run_game_ps(g, pre + FRIDA_PS).returncode
    except KeyboardInterrupt:
        return 130


# --- Ghidra on caprica -------------------------------------------------------------------------
#
# ReVa (Ghidra's MCP server) headless, for agents: analyzeHeadless opens one program of a Ghidra
# project and runs BtRevaServe.java, which serves ReVa on 127.0.0.1:8080 until asked to stop;
# then analyzeHeadless saves the program. It runs as a transient user unit, so it outlives the
# agent's shell, stops cleanly with it, and costs nothing while not started. Agents call its tools
# with `bt ghidra call`, which also reaches ReVa in the Ghidra GUI (same port): no harness has an
# MCP entry for it, since harnesses connect those only when a session starts.

GHIDRA_HEADLESS = os.environ.get("BT_GHIDRA_HEADLESS", "ghidra-analyzeHeadless")
GHIDRA_SCRIPTS = os.environ.get("BT_GHIDRA_SCRIPTS", "")
GHIDRA_UNIT = "bt-ghidra"
GHIDRA_PORT = 8080  # ReVa's default, in the GUI too
GHIDRA_STATE = os.path.join(LOCK_DIR, "ghidra.json")
GHIDRA_STOP = os.path.join(LOCK_DIR, "ghidra.stop")
SH = os.environ.get("BT_SH", "sh")


def port_open(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            return True
    except OSError:
        return False


def systemctl(*args, **kw):
    return subprocess.run(["systemctl", "--user", *args], **kw)


def ghidra_unit():
    r = systemctl(
        "show",
        GHIDRA_UNIT,
        "-p",
        "ActiveState",
        "-p",
        "MainPID",
        "-p",
        "MemoryCurrent",
        "-p",
        "ActiveEnterTimestamp",
        capture_output=True,
        text=True,
    )
    return dict(line.split("=", 1) for line in r.stdout.splitlines() if "=" in line)


def ghidra_running():
    return ghidra_unit().get("ActiveState") in ("active", "activating", "deactivating")


def ghidra_journal(lines):
    r = subprocess.run(
        [
            "journalctl",
            "--user",
            "-u",
            GHIDRA_UNIT,
            "-n",
            str(lines),
            "-o",
            "cat",
            "--no-pager",
        ],
        capture_output=True,
        text=True,
    )
    return r.stdout


def find_project(path):
    """(folder, name) of a Ghidra project given as its .gpr file or the folder holding it."""
    path = os.path.abspath(os.path.expanduser(path))
    if path.endswith(".gpr"):
        if not os.path.isfile(path):
            die(f"no Ghidra project at {path}")
        return os.path.dirname(path), os.path.basename(path)[: -len(".gpr")]
    if not os.path.isdir(path):
        die(f"no Ghidra project at {path}")
    gprs = sorted(f for f in os.listdir(path) if f.endswith(".gpr"))
    if len(gprs) != 1:
        die(
            f"{path} holds {len(gprs)} Ghidra projects ({', '.join(gprs) or 'none'}): name the .gpr"
        )
    return path, gprs[0][: -len(".gpr")]


def ghidra_start(a):
    folder, name = find_project(a.project)
    program = "/" + a.program.strip("/")
    state = {
        "project": os.path.join(folder, name + ".gpr"),
        "program": program,
        "url": f"http://127.0.0.1:{GHIDRA_PORT}/mcp/message",
    }
    if ghidra_running():
        cur = read_json(GHIDRA_STATE) or {}
        if (cur.get("project"), cur.get("program")) == (
            state["project"],
            program,
        ):
            print(f"already serving {program} of {state['project']}")
            return 0
        die(
            f"already serving {cur.get('program')} of {cur.get('project')}: bt ghidra stop first"
        )
    if port_open(GHIDRA_PORT):
        die(
            f"something already listens on 127.0.0.1:{GHIDRA_PORT}: Ghidra's GUI with ReVa? "
            "Use that, or close it first"
        )
    if not GHIDRA_SCRIPTS:
        die("BtRevaServe.java's folder is not configured (BT_GHIDRA_SCRIPTS)")
    os.makedirs(LOCK_DIR, exist_ok=True)
    with contextlib.suppress(FileNotFoundError):
        os.remove(GHIDRA_STOP)
    # analyzeHeadless takes the program's folder after the project name
    parent, _, file = program.rpartition("/")
    # ExecStop asks the script to stop and waits for analyzeHeadless to save and exit; systemd
    # only signals what is left after that (or after TimeoutStopSec)
    stop = f"{SH} -c ': > {GHIDRA_STOP}; while kill -0 $MAINPID 2>/dev/null; do sleep 0.2; done'"
    systemctl("reset-failed", GHIDRA_UNIT, stderr=subprocess.DEVNULL)
    cmd = [
        "systemd-run",
        "--user",
        "--collect",
        "--quiet",
        f"--unit={GHIDRA_UNIT}",
        f"--description=bt ghidra: {program} of {state['project']}",
        "-p",
        "TimeoutStopSec=180",
        "-p",
        f"ExecStop={stop}",
        f"--setenv=BT_GHIDRA_STOP={GHIDRA_STOP}",
        GHIDRA_HEADLESS,
        folder,
        name + parent,
        "-process",
        file,
        "-scriptPath",
        GHIDRA_SCRIPTS,
        "-postScript",
        "BtRevaServe.java",
    ]
    if not a.analyze:
        cmd.append("-noanalysis")
    if subprocess.run(cmd).returncode != 0:
        die("could not start the Ghidra unit")
    state["since"] = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
    with open(GHIDRA_STATE, "w", encoding="utf-8") as f:
        json.dump(state, f)
    deadline = time.monotonic() + a.timeout
    while not port_open(GHIDRA_PORT):
        if not ghidra_running():
            print(ghidra_journal(30), file=sys.stderr, end="")
            die(f"Ghidra exited before serving {program} (its log is above)")
        if time.monotonic() > deadline:
            die(
                f"ReVa did not come up within {a.timeout}s; see bt ghidra log, then bt ghidra stop"
            )
        time.sleep(1)
    print(
        f"serving {program} of {state['project']} on {state['url']}: bt ghidra call <tool> "
        "'<json>'; bt ghidra stop when done"
    )
    return 0


class Mcp:
    """A minimal client for ReVa's streamable-HTTP MCP endpoint, for `bt ghidra tools|call`."""

    def __init__(self, url):
        self.url, self.session, self.next_id = url, None, 1
        self.request(
            "initialize",
            {
                "protocolVersion": "2025-06-18",
                "capabilities": {},
                "clientInfo": {"name": "bt", "version": "1"},
            },
        )
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def send(self, msg):
        import urllib.request

        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        req = urllib.request.Request(self.url, json.dumps(msg).encode(), headers)
        with urllib.request.urlopen(req, timeout=600) as r:
            self.session = r.headers.get("Mcp-Session-Id") or self.session
            body = r.read().decode()
            if r.headers.get("Content-Type", "").startswith("text/event-stream"):
                data = [
                    line[5:] for line in body.splitlines() if line.startswith("data:")
                ]
                body = data[-1] if data else ""
        return json.loads(body) if body.strip() else None

    def request(self, method, params=None):
        msg = {"jsonrpc": "2.0", "id": self.next_id, "method": method}
        if params is not None:
            msg["params"] = params
        self.next_id += 1
        reply = self.send(msg)
        if reply is None or "error" in reply:
            die(f"{method}: {(reply or {}).get('error', 'no reply')}")
        return reply["result"]


def ghidra_client():
    if not port_open(GHIDRA_PORT):
        die(
            "nothing serves ReVa on 127.0.0.1:8080: bt ghidra start <project> <program> first"
        )
    return Mcp(f"http://127.0.0.1:{GHIDRA_PORT}/mcp/message")


def cmd_ghidra(a):
    if a.action == "start":
        return ghidra_start(a)
    if a.action == "tools":
        for tool in ghidra_client().request("tools/list")["tools"]:
            if a.verbose:
                print(f"{tool['name']}\n  {tool.get('description', '').strip()}")
                print(
                    "  arguments: "
                    + json.dumps(tool.get("inputSchema", {}).get("properties", {}))
                )
            else:
                print(
                    f"{tool['name']:34} {tool.get('description', '').strip().splitlines()[0][:90]}"
                )
        return 0
    if a.action == "call":
        try:
            args = json.loads(a.arguments)
        except ValueError as e:
            die(f"arguments are not JSON: {e}")
        result = ghidra_client().request(
            "tools/call", {"name": a.tool, "arguments": args}
        )
        for item in result.get("content", []):
            print(item.get("text", json.dumps(item)))
        return 1 if result.get("isError") else 0
    if a.action == "stop":
        if not ghidra_running():
            print("Ghidra (headless) is not running")
            return 0
        # blocks until analyzeHeadless has saved and exited (the unit's ExecStop)
        rc = systemctl("stop", GHIDRA_UNIT).returncode
        saved = "Save succeeded" in ghidra_journal(15)
        print("stopped" + (", program saved" if saved else ""))
        with contextlib.suppress(FileNotFoundError):
            os.remove(GHIDRA_STATE)
        return rc
    if a.action == "log":
        if a.follow:
            try:
                return subprocess.run(
                    [
                        "journalctl",
                        "--user",
                        "-u",
                        GHIDRA_UNIT,
                        "-o",
                        "cat",
                        "-n",
                        str(a.lines),
                        "-f",
                    ]
                ).returncode
            except KeyboardInterrupt:
                return 130
        print(ghidra_journal(a.lines), end="")
        return 0
    unit = ghidra_unit()
    running = ghidra_running()
    status = {"running": running}
    if running:
        status.update(read_json(GHIDRA_STATE) or {})
        status["serving"] = port_open(GHIDRA_PORT)
        status["pid"] = int(unit.get("MainPID") or 0)
        mem = unit.get("MemoryCurrent", "")
        if mem.isdigit():
            status["memoryMB"] = int(mem) // (1 << 20)
    if a.json:
        print(json.dumps(status))
    else:
        for k, v in status.items():
            print(f"{k:10} {v}")
    return 0


def main():
    p = argparse.ArgumentParser(
        prog="bt", description="Drive Babylon, the Windows game PC."
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("status", help="is Babylon up, and what state is it in")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_status)

    s = sub.add_parser("wake", help="Wake-on-LAN")
    s.add_argument("--wait", action="store_true", help="block until SSH answers")
    s.add_argument("--timeout", type=int, default=180)
    s.set_defaults(fn=cmd_wake)

    s = sub.add_parser(
        "exec", help="run PowerShell on Babylon (args, -f file, or stdin)"
    )
    s.add_argument("-f", "--file")
    s.add_argument("command", nargs=argparse.REMAINDER)
    s.set_defaults(fn=cmd_exec)

    s = sub.add_parser("mcp", help="serve one of Babylon's MCP servers on stdio")
    s.add_argument("name", choices=sorted(MCP_SERVERS))
    s.set_defaults(fn=cmd_mcp)

    s = sub.add_parser(
        "forward",
        help="make a port on caprica's 127.0.0.1 reachable on Babylon's, until Ctrl-C",
    )
    s.add_argument("port", type=int, help="caprica's port, e.g. a local test server's")
    s.add_argument("--remote", type=int, help="port on Babylon (default: the same)")
    s.set_defaults(fn=cmd_forward)

    s = sub.add_parser("push", help="copy a file to Babylon")
    s.add_argument("local")
    s.add_argument("remote", help="e.g. C:/dev/foo.txt")
    s.set_defaults(fn=cmd_push)

    s = sub.add_parser("pull", help="copy a file (or -r a folder) from Babylon")
    s.add_argument("remote", help="e.g. C:/Games/foo/bar.exe")
    s.add_argument("local")
    s.add_argument("-r", "--recursive", action="store_true")
    s.set_defaults(fn=cmd_pull)

    s = sub.add_parser(
        "provision",
        help="compare Babylon with its winget configuration (dry run), or --apply it",
    )
    mode = s.add_mutually_exclusive_group()
    mode.add_argument("--dry", action="store_true", help="only report drift (default)")
    mode.add_argument("--apply", action="store_true", help="make Babylon match")
    s.set_defaults(fn=cmd_provision)

    s = sub.add_parser("games", help="list the game profiles")
    s.set_defaults(fn=cmd_games)

    game_ids = sorted(GAMES)
    s = sub.add_parser(
        "game", help="start, stop or inspect a game on Babylon's desktop"
    )
    s.add_argument("game", choices=game_ids)
    s.add_argument("action", choices=["status", "start", "stop"])
    s.add_argument(
        "--no-backup", action="store_true", help="start without backing up saves first"
    )
    s.add_argument("args", nargs="*", help="extra launch arguments for the game")
    s.set_defaults(fn=cmd_game)

    s = sub.add_parser("logs", help="show (or -f follow) one of a game's logs")
    s.add_argument("game", choices=game_ids)
    s.add_argument("name", nargs="?", help="log name from the profile (default: game)")
    s.add_argument("-f", "--follow", action="store_true")
    s.add_argument("-n", "--lines", type=int, default=50)
    s.set_defaults(fn=cmd_logs)

    s = sub.add_parser("saves", help="back up, list or restore a game's saves")
    s.add_argument("game", choices=game_ids)
    s.add_argument("action", choices=["list", "backup", "restore"])
    s.add_argument("name", nargs="?", help="backup label, or the backup to restore")
    s.set_defaults(fn=cmd_saves)

    s = sub.add_parser(
        "deploy", help="copy a mod's stage directory into the game folder"
    )
    s.add_argument("game", choices=game_ids)
    s.add_argument("stage", nargs="?", help="default: the profile's repo/stage")
    s.add_argument(
        "--no-stage", action="store_true", help="deploy only the profile's loader"
    )
    s.add_argument(
        "--repo",
        help="checkout whose stage to deploy (default: as for bt dev)",
    )
    s.set_defaults(fn=cmd_deploy)

    s = sub.add_parser(
        "undeploy", help="remove what deploy put in place, restoring replaced files"
    )
    s.add_argument("game", choices=game_ids)
    s.set_defaults(fn=cmd_undeploy)

    s = sub.add_parser(
        "dev",
        help="build the mod and put it into the game: live if only reloadable files "
        "changed, else stop, deploy and start",
    )
    s.add_argument("game", choices=game_ids)
    s.add_argument("--no-build", action="store_true")
    s.add_argument(
        "--repo",
        help="checkout to build (default: the one you are in if it is the profile's repo or a "
        "worktree of it, else the profile's repo)",
    )
    s.add_argument(
        "--restart", action="store_true", help="always stop, deploy and start"
    )
    s.add_argument(
        "-f", "--follow", action="store_true", help="then follow the profile's devLog"
    )
    s.add_argument("args", nargs="*", help="extra launch arguments for the game")
    s.set_defaults(fn=cmd_dev)

    s = sub.add_parser("mod", help="talk to the hot-reload host in the running game")
    s.add_argument("game", choices=game_ids)
    s.add_argument("command", choices=["status", "reload", "load", "unload", "log"])
    s.add_argument(
        "lines", nargs="?", type=int, default=50, help="for log: how many lines"
    )
    s.add_argument(
        "--port", type=int, help="default: the profile's devhostPort (27050)"
    )
    s.set_defaults(fn=cmd_mod)

    s = sub.add_parser(
        "tunnel",
        help="open (up), check (status) or close (down) the hot-reload host's port on caprica's "
        "127.0.0.1, for tools that talk to it themselves",
    )
    s.add_argument("game", choices=game_ids)
    s.add_argument(
        "action", nargs="?", default="status", choices=["status", "up", "down"]
    )
    s.set_defaults(fn=cmd_tunnel)

    # the process of a bt-tunnel-<port> unit (bt tunnel up starts it)
    s = sub.add_parser("_tunnel-serve")
    s.add_argument("port", type=int)
    s.add_argument("session")
    s.set_defaults(fn=cmd_tunnel_serve)

    s = sub.add_parser(
        "snippet", help="put a UAL .cxx snippet into the loader's scripts folder"
    )
    s.add_argument("game", choices=game_ids)
    s.add_argument("file")
    s.add_argument("--remove", action="store_true")
    s.set_defaults(fn=cmd_snippet)

    s = sub.add_parser("crash", help="show the newest crash report of a game")
    s.add_argument("game", choices=game_ids)
    s.add_argument("-n", "--lines", type=int, default=60)
    s.set_defaults(fn=cmd_crash)

    s = sub.add_parser(
        "key",
        help="hold keys in the running game (brought to the foreground), e.g. w+shift",
    )
    s.add_argument("game", choices=game_ids)
    s.add_argument(
        "keys",
        nargs="+",
        help="chords pressed one after another; + joins keys held together (w+shift)",
    )
    s.add_argument(
        "--hold", type=int, default=100, help="ms to hold each chord (default 100)"
    )
    s.add_argument(
        "--gap", type=int, default=100, help="ms between chords (default 100)"
    )
    s.set_defaults(fn=cmd_key)

    s = sub.add_parser(
        "frida",
        help="attach a Frida script to the running game for a while, streaming its output",
    )
    s.add_argument("game", choices=game_ids)
    s.add_argument("script", help="a .js file on caprica")
    s.add_argument(
        "--for",
        dest="duration",
        default="10",
        help="seconds to stay attached, or inf (default 10)",
    )
    s.add_argument(
        "--process", help="attach to this process (name or pid) instead of the game"
    )
    s.add_argument("frida_args", nargs="*", help="after --: more arguments for frida")
    s.set_defaults(fn=cmd_frida)

    s = sub.add_parser(
        "lock",
        help="show, take or release the lock that gives one session Babylon at a time",
    )
    s.add_argument(
        "action",
        nargs="?",
        default="status",
        choices=["status", "take", "release", "break"],
        help="break: remove another session's lock (only when it is gone, or Kyle says so)",
    )
    s.add_argument("--reason", help="for take: what the lock is for")
    s.set_defaults(fn=cmd_lock)

    s = sub.add_parser(
        "ghidra",
        help="serve a program of a Ghidra project to agents (ReVa, headless) on caprica",
    )
    gsub = s.add_subparsers(dest="action", required=True)
    g = gsub.add_parser("start", help="open a program and serve ReVa on 127.0.0.1:8080")
    g.add_argument("project", help="the project's .gpr, or the folder holding it")
    g.add_argument("program", help="the program's path in the project, e.g. /Game.exe")
    g.add_argument(
        "--analyze", action="store_true", help="run Ghidra's auto-analysis first"
    )
    g.add_argument(
        "--timeout",
        type=int,
        default=600,
        help="seconds to wait for ReVa (default 600)",
    )
    g = gsub.add_parser("stop", help="save the program and stop")
    g = gsub.add_parser("status", help="is it running, on what, and how big")
    g.add_argument("--json", action="store_true")
    g = gsub.add_parser(
        "tools", help="list ReVa's tools (-v: with descriptions and arguments)"
    )
    g.add_argument("-v", "--verbose", action="store_true")
    g = gsub.add_parser(
        "call",
        help="call a ReVa tool (headless or in the GUI), print its result",
    )
    g.add_argument("tool", help="e.g. get-decompilation")
    g.add_argument("arguments", nargs="?", default="{}", help="JSON object")
    g = gsub.add_parser("log", help="show (or -f follow) Ghidra's output")
    g.add_argument("-f", "--follow", action="store_true")
    g.add_argument("-n", "--lines", type=int, default=50)
    s.set_defaults(fn=cmd_ghidra)

    a = p.parse_args()
    # ssh and the build write straight to the terminal or pipe; bt's own lines must not wait in
    # a buffer and come out after them (a pipe is block-buffered otherwise)
    sys.stdout.reconfigure(line_buffering=True)
    sys.exit(a.fn(a))


if __name__ == "__main__":
    main()
