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
import json
import os
import shutil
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


def cmd_status(a):
    up = reachable()
    status = {"host": HOST, "reachable": up}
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


def cmd_mcp(a):
    """stdio MCP server bridged to a server on Babylon. Fails fast (never wakes Babylon), so a
    harness starting it while Babylon sleeps just reports the server as unavailable."""
    server = MCP_SERVERS[a.name]
    if not reachable(timeout=4):
        die(
            f"{HOST} is not reachable (asleep?); run `bt wake --wait`, then reconnect the server"
        )
    port = free_port()
    tunnel = subprocess.Popen(
        [
            "ssh",
            *SSH_OPTS,
            "-N",
            "-o",
            "ExitOnForwardFailure=yes",
            "-L",
            f"127.0.0.1:{port}:127.0.0.1:{server['port']}",
            HOST,
        ],
        stdin=subprocess.DEVNULL,
    )
    try:
        if not wait_for_port(port, tunnel):
            die(f"could not tunnel to {a.name} on {HOST}")
        url = f"http://127.0.0.1:{port}{server['path']}"
        # stdin/stdout are the harness's MCP stream; mcp-proxy logs to stderr
        return subprocess.run(
            [MCP_PROXY, "--transport", "streamablehttp", "--log-level", "WARNING", url]
        ).returncode
    except KeyboardInterrupt:
        return 130
    finally:
        tunnel.terminate()


def cmd_push(a):
    push(a.local, a.remote)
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
  deployed = if (Test-Path $m) { $d = Get-Content $m -Raw | ConvertFrom-Json; $d -join ', ' } else { '' }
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
    return game_ctl(
        game(a.game), a.action, backup=not a.no_backup, launch_args=" ".join(a.args)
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


# Deploying puts every file of a local stage directory (a mirror of the game folder, as the mod
# project's install step lays it out) into the game folder. Files it replaces are kept under
# originals\ and put back by undeploy; deployed.json lists what is in place.
UNDEPLOY_PS = r"""
$manifest = Join-Path $Work 'deployed.json'
$orig = Join-Path $Work 'originals'
if (Test-Path $manifest) {
  # Windows PowerShell passes a JSON array down a pipeline as one object; a variable unrolls it
  $deployed = Get-Content $manifest -Raw | ConvertFrom-Json
  foreach ($rel in $deployed) {
    $t = GamePath $rel
    Remove-Item $t -Force -ErrorAction SilentlyContinue
    $o = Join-Path $orig $rel
    if (Test-Path $o) { Move-Item $o $t -Force; "  restored $rel" } else { "  removed $rel" }
  }
  Remove-Item $manifest
}
"""

DEPLOY_PS = r"""
$stage = Join-Path $Work 'stage'
Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
Expand-Archive (Join-Path $Work 'stage.zip') $stage
Remove-Item (Join-Path $Work 'stage.zip')
$stage = (Resolve-Path $stage).Path
$rels = @()
foreach ($file in Get-ChildItem $stage -Recurse -File) {
  $rel = $file.FullName.Substring($stage.Length + 1)
  $t = GamePath $rel
  if (Test-Path $t) {
    $o = Join-Path $orig $rel
    New-Item -ItemType Directory -Force (Split-Path $o) | Out-Null
    Move-Item $t $o -Force
  }
  New-Item -ItemType Directory -Force (Split-Path $t) | Out-Null
  Copy-Item $file.FullName $t
  $rels += $rel
  "  deployed $rel"
}
ConvertTo-Json -InputObject $rels | Set-Content $manifest
"""


def deploy(g, stage):
    if not os.path.isdir(stage):
        die(f"no stage directory at {stage} (build the mod first)")
    with tempfile.TemporaryDirectory() as tmp:
        archive = os.path.join(tmp, "stage.zip")
        with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
            for root, _, files in os.walk(stage):
                for f in files:
                    path = os.path.join(root, f)
                    z.write(path, os.path.relpath(path, stage))
        push(archive, f"{REMOTE_DIR}/{g['id']}/stage.zip")
    return run_game_ps(g, "NotRunning\n" + UNDEPLOY_PS + DEPLOY_PS).returncode


def repo_path(g, rel=""):
    return os.path.join(os.path.expanduser(g["repo"]), rel)


def cmd_deploy(a):
    g = game(a.game)
    return deploy(g, a.stage or repo_path(g, g["stage"]))


def cmd_undeploy(a):
    g = game(a.game)
    return run_game_ps(g, "NotRunning\n" + UNDEPLOY_PS).returncode


def cmd_dev(a):
    """The inner loop: build and stage on caprica, stop the game, deploy, start it again."""
    g = game(a.game)
    if not a.no_build:
        print(f"bt: building: {g['build']}", file=sys.stderr)
        r = subprocess.run(["bash", "-c", g["build"]], cwd=repo_path(g))
        if r.returncode != 0:
            die("build failed", r.returncode)
    launch_args = " ".join(a.args)
    for step in (
        lambda: game_ctl(g, "stop"),
        lambda: deploy(g, repo_path(g, g["stage"])),
        lambda: game_ctl(g, "start", launch_args=launch_args),
    ):
        rc = step()
        if rc != 0:
            return rc
    if a.follow:
        a.name, a.lines = g.get("devLog", "game"), 50
        return cmd_logs(a)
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

    s = sub.add_parser("push", help="copy a file to Babylon")
    s.add_argument("local")
    s.add_argument("remote", help="e.g. C:/dev/foo.txt")
    s.set_defaults(fn=cmd_push)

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
    s.set_defaults(fn=cmd_deploy)

    s = sub.add_parser(
        "undeploy", help="remove what deploy put in place, restoring replaced files"
    )
    s.add_argument("game", choices=game_ids)
    s.set_defaults(fn=cmd_undeploy)

    s = sub.add_parser(
        "dev", help="build the mod, stop the game, deploy, start it again"
    )
    s.add_argument("game", choices=game_ids)
    s.add_argument("--no-build", action="store_true")
    s.add_argument(
        "-f", "--follow", action="store_true", help="then follow the profile's devLog"
    )
    s.add_argument("args", nargs="*", help="extra launch arguments for the game")
    s.set_defaults(fn=cmd_dev)

    a = p.parse_args()
    sys.exit(a.fn(a))


if __name__ == "__main__":
    main()
