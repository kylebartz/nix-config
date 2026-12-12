# Repo commands: act on the nix-config checkout you are in, else ~/.nix-config. Used by every
# host's dradis (apps/base/dradis.nix) and by the flake package for machines that aren't NixOS
# hosts: `nix run .#dradis -- check`.
pkgs: {
  check = {
    group = "repo";
    description = "Build every host and run the lint and format checks; warnings are errors (same as CI)";
    usage = "[nix flake check args]";
    script = ''
      cd "$(dradis_flake)"
      dradis_github_token
      nix flake check --option abort-on-warn true "$@"
    '';
  };
  fmt = {
    group = "repo";
    description = "Format the repository (treefmt)";
    script = ''
      cd "$(dradis_flake)"
      nix fmt "$@"
    '';
  };
  update = {
    group = "repo";
    description = "Update flake inputs, then list the workarounds to re-check";
    usage = "[input...]";
    runtimeInputs = [pkgs.coreutils pkgs.gnugrep pkgs.gnused];
    script = ''
      cd "$(dradis_flake)"
      dradis_github_token
      nix flake update "$@"
      echo
      echo "Re-check WORKAROUNDS.md and remove rows whose condition is met:"
      grep -E '^\| [^-W]' WORKAROUNDS.md | cut -d'|' -f2 | cut -c1-100 | sed 's/^ */  - /' || true
    '';
  };
  iso = {
    group = "repo";
    description = "Build the installer ISO into ./result";
    usage = "[--rebuild]";
    runtimeInputs = [pkgs.coreutils];
    script = ''
      cd "$(dradis_flake)"
      nix build .#nixosConfigurations.iso.config.system.build.isoImage "$@"
      ls -lh result/iso/
    '';
  };
}
