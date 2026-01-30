{
  inputs,
  withSystem,
  ...
}: {
  perSystem = {
    system,
    pkgs,
    ...
  }: {
    _module.args.pkgs = import inputs.nixpkgs {
      inherit system;
      config = {
        allowUnfreePredicate = _pkg: true;
      };
      overlays = [
        inputs.nur.overlays.default
      ];
    };

    legacyPackages = import ../packages {inherit pkgs;};
  };

  flake = {
    overlays.default = final: prev: {
      local = withSystem prev.stdenv.hostPlatform.system ({config, ...}: config.legacyPackages);
      inherit (inputs.nur.overlays.default final prev) nur;
    };
  };
}
