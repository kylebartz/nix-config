"""bt: drive Babylon (the Windows game PC) from caprica.

Everything goes over SSH (`ssh babylon`, authenticated by the YubiKey agent key). PowerShell is
always sent as -EncodedCommand, so callers never fight quoting across bash, ssh and PowerShell.

Configuration comes from the wrapper's environment (see package.nix):
  BT_HOST           ssh host alias for Babylon
  BT_MACS           space-separated MACs for Wake-on-LAN
  BT_WINGET_CONFIG  winget configuration applied by `bt provision`
  BT_MCP_PROXY      mcp-proxy binary, for `bt mcp`
  BT_GAMES          JSON file of game profiles (see ../_games), for the game commands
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
        return 0
    cur = read_lock()
    print(f"held by {describe(cur)}" if cur else "free")
    return 0


def cmd_status(a):
    cur = read_lock()
    up = reachable()
    status = {"host": HOST, "reachable": up}
    status["lock"] = describe(cur) if cur else "free"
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
  Copy-Item $src (Join-Path $root $name) -Recurse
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
    if a.action == "stop" and rc == 0:
        release_lock()
    return rc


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
  [pscustomobject]@{ files = $files; dirs = @($dirs | Where-Object { $_ }) } | ConvertTo-Json -Depth 4 | Set-Content $manifest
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
  "in use by the running game: $($locked -join ', ')"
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
    """(is the game running, the deployed files' hashes or None if nothing is deployed)"""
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
        return running, None
    manifest = json.loads(rest)
    if isinstance(manifest, list):  # the first format: no hashes
        return running, {rel: "" for rel in manifest}
    return running, manifest.get("files") or {}


def deploy_ps(g, script, new_files, extra=""):
    pre = (
        f"$NewFilesB64 = {ps_str(base64.b64encode(json.dumps(new_files).encode()).decode())}\n"
        + extra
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


def deploy(g, stage):
    """Deploy; returns (exit code, whether the game was running). The code is NEEDS_RESTART when
    the change can't go into the running game."""
    with tempfile.TemporaryDirectory() as tmp:
        files = collect_deployment(g, stage, tmp)
        hashes = {rel: sha256(path) for rel, path in files.items()}
        running, deployed = remote_state(g)
        if not running:
            push_zip(g, files, sorted(files))
            extra_dirs = []
            if g.get("loader", {}).get("crashDumps"):
                extra_dirs.append(loader_dir(g) + "\\CrashDumps")
            extra = "$ExtraDirs = @(" + ", ".join(ps_str(d) for d in extra_dirs) + ")\n"
            return deploy_ps(g, FULL_DEPLOY_PS, hashes, extra), False
        if deployed is None:
            print("nothing deployed yet: the first deploy needs the game stopped")
            return NEEDS_RESTART, True
        removed = sorted(set(deployed) - set(hashes))
        if removed:
            print(f"removing files needs the game stopped: {', '.join(removed)}")
            return NEEDS_RESTART, True
        changed = sorted(rel for rel in hashes if deployed.get(rel) != hashes[rel])
        if not changed:
            print("nothing changed")
            return 0, True
        push_zip(g, files, changed)
        return deploy_ps(g, LIVE_DEPLOY_PS, hashes), True


def repo_path(g, rel=""):
    return os.path.join(os.path.expanduser(g["repo"]), rel)


def cmd_deploy(a):
    g = game(a.game)
    check_lock()
    stage = None if a.no_stage else a.stage or repo_path(g, g["stage"])
    rc, _ = deploy(g, stage)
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
    if not a.no_build:
        print(f"bt: building: {g['build']}", file=sys.stderr)
        r = subprocess.run(["bash", "-c", g["build"]], cwd=repo_path(g))
        if r.returncode != 0:
            die("build failed", r.returncode)
    stage = repo_path(g, g["stage"])
    launch = " ".join(a.args)
    rc, running = (NEEDS_RESTART, True) if a.restart else deploy(g, stage)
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
            rc, _ = deploy(g, stage)
        if rc == 0:
            rc = game_ctl(g, "start", launch_args=launch)
    if rc != 0:
        return rc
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

    a = p.parse_args()
    sys.exit(a.fn(a))


if __name__ == "__main__":
    main()
