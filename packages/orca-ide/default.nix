{
  appimageTools,
  fetchurl,
}: let
  pname = "orca-ide";
  version = "1.4.293";

  src = fetchurl {
    url = "https://github.com/stablyai/orca/releases/download/v${version}/orca-linux.AppImage";
    hash = "sha256-qxY+wj6WMVDc2i0FnQCCi2n0SkIrrgycLmi1BMoPPzA=";
  };

  contents = appimageTools.extractType2 {inherit pname version src;};
in
  appimageTools.wrapType2 {
    inherit pname version src;

    extraInstallCommands = ''
      install -Dm444 ${contents}/orca-ide.desktop -t $out/share/applications
      substituteInPlace $out/share/applications/orca-ide.desktop \
        --replace-fail 'Exec=AppRun' 'Exec=${pname}'
      cp -r ${contents}/usr/share/icons $out/share
    '';

    passthru = {inherit contents;};
  }
