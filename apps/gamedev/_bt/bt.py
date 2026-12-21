"""bt: drive Babylon (the Windows game PC) from caprica.

Everything goes over SSH (`ssh babylon`, authenticated by the YubiKey agent key). PowerShell is
always sent as -EncodedCommand, so callers never fight quoting across bash, ssh and PowerShell.

Configuration comes from the wrapper's environment (see package.nix):
  BT_HOST           ssh host alias for Babylon
  BT_MACS           space-separated MACs for Wake-on-LAN
  BT_WINGET_CONFIG  winget configuration applied by `bt provision`
  BT_MCP_PROXY      mcp-proxy binary, for `bt mcp`
"""

import argparse
import base64
import json
import os
import shutil
import socket
import subprocess
import sys
import time

HOST = os.environ.get("BT_HOST", "babylon")
MACS = os.environ.get("BT_MACS", "").split()
WINGET_CONFIG = os.environ.get("BT_WINGET_CONFIG", "")
MCP_PROXY = os.environ.get("BT_MCP_PROXY", "mcp-proxy")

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

    a = p.parse_args()
    sys.exit(a.fn(a))


if __name__ == "__main__":
    main()
