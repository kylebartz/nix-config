# Code Vein (Bandai Namco, 2019): modified Unreal Engine 4.18. Mod project: code-vein-ap.
{
  name = "Code Vein";
  steamAppId = 678960;
  installDir = "C:/Games/Steam/steamapps/common/CODE VEIN";
  # relative paths are relative to installDir; %VARS% are expanded on Babylon
  exe = "CodeVein/Binaries/Win64/CodeVein-Win64-Shipping.exe";
  # process names `bt game stop` also ends (Steam counts them as the game still running)
  leftovers = ["CrashReportClient"];
  saves = "%LOCALAPPDATA%/CodeVein/Saved/SaveGames";
  logs = {
    game = "%LOCALAPPDATA%/CodeVein/Saved/Logs/CodeVein.log";
    mod = "CodeVein/Binaries/Win64/code-vein-ap.log";
  };
  # `bt dev code-vein`: build and stage the mod on caprica, then deploy the stage into installDir
  repo = "~/Code/code-vein-ap";
  build = "nix develop --command cmake --workflow --preset cross";
  stage = "build/cross/stage";
  devLog = "mod";
}
