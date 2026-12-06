{
  flake.modules.homeManager.desktop-hyprland = {host, ...}: {
    wayland.windowManager.hyprland.settings = {
      monitor =
        if builtins.length host.monitors > 0
        then
          map (
            m:
              if m.enabled
              then {
                output = m.name;
                mode = "${toString m.width}x${toString m.height}@${toString m.refreshRate}";
                position = "${toString m.x}x${toString m.y}";
                scale = 1;
                inherit (m) transform bitdepth;
              }
              else {
                output = m.name;
                disabled = true;
              }
          )
          host.monitors
        else [
          {
            output = "";
            mode = "highres";
            position = "auto";
            scale = 1;
          }
        ];
    };
  };
}
