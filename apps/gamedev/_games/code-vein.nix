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
  crashes = "%LOCALAPPDATA%/CodeVein/Saved/Crashes";
  # Installed by `bt deploy` with the mod. The game imports winmm.dll by name, so UAL loads early
  # under that name; as xinput1_3.dll it crashes the game (its export ordinals differ from the
  # real DLL's, and the game looks XInput up by ordinal). Plugins load from scripts/ beside it.
  loader = {
    kind = "ual";
    installAs = "CodeVein/Binaries/Win64/winmm.dll";
    # written to scripts/global.ini; CxxHotReload reloads `bt snippet` files when they change
    settings = {
      CxxHotReload = 1;
      DebugLog = 1;
    };
    crashDumps = true; # UAL writes crash reports only if its CrashDumps folder exists
  };
  # what the loader, the hot-reload host and the mod write next to themselves while running;
  # `bt undeploy` removes these too
  runtimeFiles = [
    "CodeVein/Binaries/Win64/winmm.log"
    "CodeVein/Binaries/Win64/scripts/*.log"
    "CodeVein/Binaries/Win64/CrashDumps"
  ];
  logs = {
    game = "%LOCALAPPDATA%/CodeVein/Saved/Logs/CodeVein.log";
    host = "CodeVein/Binaries/Win64/scripts/hot-reload-host.log"; # hot-reload host, and the mod's own lines
    loader = "CodeVein/Binaries/Win64/winmm.log";
  };
  devhostPort = 27050; # hot-reload host commands (`bt mod`)
  # `bt dev code-vein`: build and stage the mod on caprica, then deploy the stage into installDir
  repo = "~/Code/code-vein-ap";
  # the repo's Taskfile; PRESET pinned so the stage below is where it lands
  build = "nix develop --command task build PRESET=cross";
  stage = "build/cross/stage";
  devLog = "host";
}
