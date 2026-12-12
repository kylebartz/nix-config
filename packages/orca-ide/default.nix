{
  appimageTools,
  buildFHSEnv,
  fetchurl,
  openssh,
  writeShellScriptBin,
}: let
  pname = "orca-ide";
  version = "1.4.293";

  src = fetchurl {
    url = "https://github.com/stablyai/orca/releases/download/v${version}/orca-linux.AppImage";
    hash = "sha256-qxY+wj6WMVDc2i0FnQCCi2n0SkIrrgycLmi1BMoPPzA=";
  };

  contents = appimageTools.extract {inherit pname version src;};

  # bwrap maps only the invoking user, so the root-owned /nix/store target of HM's
  # ~/.ssh/config shows up as `nobody` and OpenSSH rejects it ("Bad owner or permissions").
  # Orca resolves hosts/IdentityAgent via `ssh -G`, so it silently lost the 1Password agent
  # and fell back to password auth. Config passed with -F skips that ownership check.
  extraPkgs = _: [
    (writeShellScriptBin "ssh" ''
      for arg in "$@"; do
        case "$arg" in -F*) exec ${openssh}/bin/ssh "$@" ;; esac
      done
      if [ -e "$HOME/.ssh/config" ]; then
        exec ${openssh}/bin/ssh -F "$HOME/.ssh/config" "$@"
      fi
      exec ${openssh}/bin/ssh "$@"
    '')
  ];

  # The `orca` CLI (incl. `serve`, the headless runtime) in the same FHS environment as the
  # desktop app: it runs Orca's Electron binary, which needs the AppImage's libraries.
  cli = buildFHSEnv (appimageTools.defaultFhsEnvArgs
    // {
      pname = "orca-cli";
      inherit version;
      targetPkgs = pkgs: appimageTools.defaultFhsEnvArgs.targetPkgs pkgs ++ extraPkgs pkgs;
      runScript = "${contents}/resources/bin/orca-ide";
    });
in
  appimageTools.wrapType2 {
    inherit pname version src extraPkgs;

    extraInstallCommands = ''
      install -Dm444 ${contents}/orca-ide.desktop -t $out/share/applications
      substituteInPlace $out/share/applications/orca-ide.desktop \
        --replace-fail 'Exec=AppRun' 'Exec=${pname}'
      cp -r ${contents}/usr/share/icons $out/share
    '';

    passthru = {inherit contents cli;};
  }
