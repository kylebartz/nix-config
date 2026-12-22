# bt is a stdlib-only Python script; the wrapper supplies its configuration. ssh and scp come from
# PATH on purpose: Orca's FHS sandbox provides an ssh wrapper that the Nix openssh would bypass.
{
  bash,
  fetchurl,
  ghidra,
  lib,
  makeWrapper,
  mcp-proxy,
  python3,
  runCommand,
  unzip,
  wakeonlan,
  writeText,
}: let
  # DLL loaders a game profile can ask `bt deploy` to install (profile field `loader.kind`)
  loaders = {
    # Ultimate ASI Loader: one universal x64 DLL that works under any of its supported names
    ual = let
      version = "10.1.4";
    in
      runCommand "ultimate-asi-loader-${version}" {
        src = fetchurl {
          url = "https://github.com/ThirteenAG/Ultimate-ASI-Loader/releases/download/v${version}/Ultimate-ASI-Loader_x64.zip";
          hash = "sha256-Z/jo53W4FEMB5pw4E5rCMb9Jak3MdmwS5I2GTtqGCNM=";
        };
        nativeBuildInputs = [unzip];
      } ''
        unzip -q $src dinput8.dll
        install -Dm644 dinput8.dll $out
      '';
  };

  withLoader = profile:
    profile
    // lib.optionalAttrs (profile ? loader) {
      loader = profile.loader // {file = "${loaders.${profile.loader.kind}}";};
    };

  # Ghidra with ReVa (its MCP server), for `bt ghidra`; ../tools.nix puts this one on PATH too
  ghidraReva = ghidra.withExtensions (e: [e.reva]);

  # game profiles: ../_games/<id>.nix, one per game
  games = lib.mapAttrs' (file: _: lib.nameValuePair (lib.removeSuffix ".nix" file) (withLoader (import ../_games/${file}))) (builtins.readDir ../_games);
in
  runCommand "bt" {
    nativeBuildInputs = [makeWrapper];
    meta.mainProgram = "bt";
    passthru.ghidra = ghidraReva;
  } ''
    install -Dm644 ${./bt.py} $out/libexec/bt.py
    install -Dm644 ${./ghidra/BtRevaServe.java} $out/libexec/ghidra/BtRevaServe.java
    makeWrapper ${lib.getExe python3} $out/bin/bt \
      --add-flags "-I $out/libexec/bt.py" \
      --suffix PATH : ${lib.makeBinPath [wakeonlan]} \
      --set BT_HOST babylon \
      --set BT_MACS "34:5a:60:61:8e:ea 80:61:5f:10:e6:ad" \
      --set BT_WINGET_CONFIG ${../babylon/configuration.winget} \
      --set BT_MCP_PROXY ${lib.getExe mcp-proxy} \
      --set BT_GHIDRA_HEADLESS ${ghidraReva}/bin/ghidra-analyzeHeadless \
      --set BT_GHIDRA_SCRIPTS $out/libexec/ghidra \
      --set BT_SH ${lib.getExe bash} \
      --set-default BT_GAMES ${writeText "bt-games.json" (builtins.toJSON games)}
  ''
