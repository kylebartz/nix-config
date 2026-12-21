# bt is a stdlib-only Python script; the wrapper supplies its configuration. ssh and scp come from
# PATH on purpose: Orca's FHS sandbox provides an ssh wrapper that the Nix openssh would bypass.
{
  lib,
  makeWrapper,
  mcp-proxy,
  python3,
  runCommand,
  wakeonlan,
}:
runCommand "bt" {
  nativeBuildInputs = [makeWrapper];
  meta.mainProgram = "bt";
} ''
  install -Dm644 ${./bt.py} $out/libexec/bt.py
  makeWrapper ${lib.getExe python3} $out/bin/bt \
    --add-flags "-I $out/libexec/bt.py" \
    --suffix PATH : ${lib.makeBinPath [wakeonlan]} \
    --set BT_HOST babylon \
    --set BT_MACS "34:5a:60:61:8e:ea 80:61:5f:10:e6:ad" \
    --set BT_WINGET_CONFIG ${../babylon/configuration.winget} \
    --set BT_MCP_PROXY ${lib.getExe mcp-proxy}
''
