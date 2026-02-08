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
}
