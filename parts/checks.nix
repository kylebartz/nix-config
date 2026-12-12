{
  lib,
  self,
  ...
}: {
  perSystem = {
    pkgs,
    system,
    ...
  }: {
    checks =
      # Build every host's system closure, not just evaluate it: `nix flake check` on its own only
      # evaluates nixosConfigurations, so a package that fails to build would still pass.
      lib.mapAttrs' (name: host: lib.nameValuePair "host-${name}" host.config.system.build.toplevel)
      (lib.filterAttrs (_: host: host.pkgs.stdenv.hostPlatform.system == system) self.nixosConfigurations)
      // {
        # Repo hygiene that evaluation can't catch: dead helper files, unused inputs and inputs that
        # pull in a second copy of something the flake already has.
        lint =
          pkgs.runCommand "lint" {
            nativeBuildInputs = [pkgs.jq];
            src = self;
          } ''
            cd "$src"
            status=0
            fail() { echo "lint: $*" >&2; status=1; }

            # 1. import-tree skips paths containing /_ , so such files only exist if something
            #    imports them by name. Anything unreferenced is dead code.
            #    A helper is the first path component starting with "_" (a file or a directory); it
            #    counts as used when some .nix file outside it mentions its name.
            find apps hosts parts -name '*.nix' -path '*/_*' \
              | sed -E 's#^(([^/]+/)*)(_[^/]+).*#\1\3#' | sort -u > "$TMPDIR/helpers"
            while IFS= read -r helper; do
              name=$(basename "$helper")
              if ! grep -rlF --include='*.nix' "$name" . | grep -Ev "^\./$helper(/|$)" | grep -q .; then
                fail "$helper is never imported (paths with /_ are skipped by import-tree)"
              fi
            done < "$TMPDIR/helpers"

            # 2. every flake input must be used: referenced as inputs.<name> in a module, as a
            #    follows target, or by name in flake.nix's outputs function
            sed -n '/^  outputs = /,$p' flake.nix > "$TMPDIR/outputs"
            for input in $(jq -r '.nodes.root.inputs | keys[]' flake.lock); do
              if ! grep -rqE --include='*.nix' --exclude=flake.nix "inputs\.$input([^A-Za-z0-9_-]|$)" . \
                  && ! grep -qF "follows = \"$input\"" flake.nix \
                  && ! grep -qE "(^|[^A-Za-z0-9_-])$input([^A-Za-z0-9_-]|$)" "$TMPDIR/outputs"; then
                fail "flake input '$input' is never used"
              fi
            done

            # 3. no lock node may be a second copy of a repo that is already a root input; add a
            #    follows for it instead (e.g. a dependency's own nixpkgs, systems or flake-parts)
            jq -r '
              def repo: (.original.owner // "" | ascii_downcase) + "/" + (.original.repo // .original.url // "" | ascii_downcase);
              .nodes as $n
              | [.nodes.root.inputs | to_entries[] | select(.value | type == "string")] as $rootEdges
              | ($rootEdges | map(.value)) as $roots
              | ($rootEdges | map({key: ($n[.value] | repo), value: .key}) | reverse | from_entries) as $rootByRepo
              | $n | to_entries[]
              | select(.key != "root")
              | .key as $parent
              | (.value.inputs // {}) | to_entries[]
              | select(.value | type == "string")
              | .value as $node
              | select($roots | index($node) | not)
              | ($n[$node] | repo) as $r
              | select($rootByRepo[$r])
              | "\($parent).inputs.\(.key) is a second copy of \($r); add `\($parent).inputs.\(.key).follows = \"\($rootByRepo[$r])\"` (or follow the parent)"
            ' flake.lock > "$TMPDIR/duplicates"
            while IFS= read -r line; do fail "$line"; done < "$TMPDIR/duplicates"

            [ "$status" -eq 0 ] && touch "$out"
            exit "$status"
          '';
      };
  };
}
