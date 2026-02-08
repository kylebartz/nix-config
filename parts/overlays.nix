{inputs, ...}: {
  flake.overlays = {
    # lazily realized packages
    lazy-app = final: _: {
      inherit (inputs.lazy-apps.packages.${final.stdenv.hostPlatform.system}) lazy-app;
    };

    # adds pkgs.stable for package versions from stable release`
    packages-stable = final: _: {
      stable = inputs.nixpkgs-stable.legacyPackages.${final.stdenv.hostPlatform.system};
    };

    # adds custom lib functions to pkgs.lib
    my-lib = final: _prev: {
      lib = _prev.lib // (import ../libs {pkgs = final;});
    };
  };
}
