{pkgs, ...}: {
  hideDesktopEntries = package:
    pkgs.symlinkJoin {
      inherit (package) name meta;

      paths = [package];
      buildInputs = [
        pkgs.makeWrapper
      ];

      postBuild = ''
        mkdir -p $out/share/applications

        # iterate through all .desktop files, setting noDisplay to true
        for file in ${package}/share/applications/*.desktop; do
          output=$out/share/applications/$(basename $file)
          rm $output
          ${pkgs.gawk}/bin/awk '/^\[/{if(flag){print "NoDisplay=true"} flag=0} /^\[Desktop Entry\]$/ { flag=1 } { print } END {if(flag) print "NoDisplay=true"}' \
          $file > $output
        done
      '';
    };

  hideDesktopEntries2 = package:
    pkgs.lib.hiPrio (
      pkgs.runCommand "$patched-desktop-entry-for-${package.name}" {} ''
        mkdir -p $out/share/applications
        for file in ${package}/share/applications/*.desktop; do
          ${pkgs.gawk}/bin/awk '/^\[/{if(flag){print "NoDisplay=true"} flag=0} /^\[Desktop Entry\]$/ { flag=1 } { print } END {if(flag) print "NoDisplay=true"}' \
          $file > $out/share/applications/$(basename $file)
        done
      ''
    );

  # Wrap a package's main program so it merges Nix-owned settings into its INI config before
  # every start. For apps that keep settings and runtime state (pairing keys, host lists, ...)
  # in one file, which rules out generating the whole file: only the listed keys are owned,
  # the app keeps writing the rest, and UI edits to owned keys last until the next launch.
  #
  #   wrapWithIniSettings {
  #     package = pkgs.moonlight-qt;
  #     configFile = "Moonlight Game Streaming Project/Moonlight.conf"; # under $XDG_CONFIG_HOME
  #     settings.General.bitrate = 150000;
  #     env.SDL_AUDIODRIVER = "pulse";
  #   }
  wrapWithIniSettings = {
    package,
    configFile,
    settings,
    env ? {},
  }: let
    inherit (pkgs) lib;
    name = package.pname or (lib.getName package);
    ini = (pkgs.formats.ini {}).generate "${name}-settings.ini" settings;
    # --inplace: the file may be a bind mount (preservation), which a rename can't replace
    merge = pkgs.writeShellScript "${name}-merge-settings" ''
      conf="''${XDG_CONFIG_HOME:-$HOME/.config}/${configFile}"
      mkdir -p "$(dirname "$conf")"
      [ -e "$conf" ] || : > "$conf"
      ${lib.getExe pkgs.crudini} --merge --inplace "$conf" < ${ini}
    '';
    setEnv = lib.concatStrings (lib.mapAttrsToList (k: v: " --set ${lib.escapeShellArg k} ${lib.escapeShellArg (toString v)}") env);
  in
    pkgs.symlinkJoin {
      inherit (package) name meta;
      paths = [package];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        wrapProgram $out/bin/${package.meta.mainProgram} --run ${merge}${setEnv}
      '';
    };

  # Helpers for home-manager's Lua Hyprland config (configType = "lua"), where each
  # `settings.<name>` entry renders as an `hl.<name>(...)` call.
  hypr = let
    inline = pkgs.lib.generators.mkLuaInline;
    toLua = pkgs.lib.generators.toLua {};
  in {
    # Dispatcher expression under hl.dsp, e.g. `dsp "window.close()"`
    dsp = expr: inline "hl.dsp.${expr}";

    # Dispatcher that runs a shell command
    exec = cmd: inline "hl.dsp.exec_cmd(${toLua cmd})";

    # Entry for `settings.bind`; opts are HL.BindOptions (repeating, locked, mouse, ...)
    bind = keys: dispatcher: {_args = [keys dispatcher];};
    bindOpts = keys: dispatcher: opts: {_args = [keys dispatcher opts];};

    # Entry for `settings.on` that runs a shell command once at compositor start (exec-once)
    execOnce = cmd: {
      _args = [
        "hyprland.start"
        (inline "function()\n  hl.exec_cmd(${toLua cmd})\nend")
      ];
    };
  };
}
