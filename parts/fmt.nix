{
  inputs,
  lib,
  ...
}: {
  imports = [
    inputs.treefmt-nix.flakeModule
    inputs.git-hooks.flakeModule
  ];

  perSystem = {self', ...}: {
    treefmt = {
      projectRootFile = "flake.nix";
      programs = {
        alejandra.enable = true;
        deadnix.enable = true;
        jsonfmt.enable = true;
        prettier.enable = true;
        ruff-format.enable = true;
        shfmt.enable = true;
        statix.enable = true;
        yamlfmt.enable = true;
      };
      settings = {
        on-unmatched = "fatal";
        # winget configuration files (apps/gamedev/babylon) are YAML
        formatter.yamlfmt.includes = ["*.winget"];
        global.excludes = [
          "*.envrc"
          ".editorconfig"
          "*.directory"
          "*.face"
          "*.fish"
          "*.png"
          "*.jpg"
          "*.toml"
          "*.svg"
          "*.xml"
          "*.java"
          "*.pub"
          "*.ustx"
          "*.colortheme"
          "*/.gitignore"
          "LICENSE"
        ];
      };
    };

    pre-commit.settings.hooks.nix-fmt = {
      enable = true;
      entry = lib.getExe self'.formatter;
      # treefmt locks its cache db; parallel batches time out on it ("failed to open cache")
      require_serial = true;
    };
  };
}
