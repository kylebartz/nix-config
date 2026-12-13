# Tie every generation to the commit it was built from, so the boot menu and `dradis generations`
# say which change each one is. The flow commits before building (see AGENTS.md); a build with
# uncommitted changes is marked "-dirty" on top of the commit it started from.
{self, ...}: {
  flake.modules.nixos.base = {
    config,
    pkgs,
    ...
  }: let
    rev = self.shortRev or self.dirtyShortRev or "unknown";
  in {
    # `nixos-version --configuration-revision`; the full hash, for looking the commit up
    system.configurationRevision = self.rev or self.dirtyRev or null;
    # boot menu: "NixOS (Generation 463 NixOS Axolotl git-1a2b3c4-27.05.20261201.c555305 ...)"
    system.nixos.tags = ["git-${rev}"];

    dradis.commands.generations = {
      description = "List system generations: commit, boot status, and which one is running, booted and the default";
      usage = "[count (default 10)]";
      runtimeInputs = [pkgs.coreutils pkgs.jq config.systemd.package];
      script = ''
        count=''${1:-10}
        profiles=/nix/var/nix/profiles
        running=$(readlink -f /run/current-system)
        booted=$(readlink -f /run/booted-system)
        default=$(readlink -f "$profiles/system")
        flake=$(dradis_flake)
        # boot counting state lives on /boot, which only root can read
        entries=$(run0 --no-ask-password bootctl list --json=short 2>/dev/null) || entries=""

        {
          printf 'GEN\tBUILT\tCOMMIT\tBOOT\tNOW\tCHANGE\n'
          gens=()
          for link in "$profiles"/system-*-link; do
            gen=''${link##*/system-}
            gens+=("''${gen%-link}")
          done
          for gen in $(printf '%s\n' "''${gens[@]}" | sort -rn | head -n "$count"); do
            link=$profiles/system-$gen-link
            path=$(readlink -f "$link")
            built=$(stat -c %y "$link" | cut -c1-16)

            rev=$("$path/sw/bin/nixos-version" --configuration-revision 2>/dev/null || true)
            if [ -z "$rev" ]; then
              commit="-"
              change="(built before generations carried their commit)"
            else
              commit=''${rev:0:7}
              change=$(git -C "$flake" log -1 --format=%s "''${rev%-dirty}" 2>/dev/null) ||
                change="(commit not in $flake)"
              case $rev in *-dirty)
                commit="$commit+"
                change="$change, plus uncommitted changes"
                ;;
              esac
            fi

            if [ -z "$entries" ]; then
              boot="?"
            else
              boot=$(jq -r --arg g "$gen" '
                [.[] | select(.version == $g)][0]
                | if . == null then "not in menu"
                  elif .triesLeft == null then "good"
                  elif .triesLeft == 0 then "failed"
                  else "untested" end' <<<"$entries")
            fi

            now=()
            [ "$path" = "$running" ] && now+=(running)
            [ "$path" = "$booted" ] && now+=(booted)
            [ "$path" = "$default" ] && now+=(default)
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$gen" "$built" "$commit" "$boot" \
              "$(IFS=,; echo "''${now[*]:--}")" "$change"
          done
        } | column -t -s $'\t'
        echo
        echo "BOOT: good = booted and passed the health check; untested = gets up to 3 tries;"
        echo "failed = used its tries, the menu skips it. NOW: running = active now, booted = what"
        echo "this boot started with, default = what the next boot picks. + = uncommitted changes."
      '';
    };
  };
}
