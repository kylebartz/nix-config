{
  flake.modules.homeManager.development = {pkgs, ...}: {
    programs.reaper = {
      enable = false;
      extensions = with pkgs; [
        reaper-sws-extension
        reaper-reapack-extension
        nur.repos.mrtnvgr.js_ReaScriptAPI
        # relearn
        # imgui
      ];
    };
  };
}
