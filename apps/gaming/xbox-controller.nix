{
  flake.modules.nixos.gaming = {
    config,
    pkgs,
    lib,
    ...
  }: {
    # defining the following instead of using hardware.xone.enable in order to pin versions
    # hardware.xone.enable = true;

    boot = {
      blacklistedKernelModules = [
        "xpad"
        "mt76x2u"
      ];
      extraModulePackages = with config.boot.kernelPackages; [xone];
    };

    hardware.firmware = [pkgs.xone-dongle-firmware];
    hardware.xpad-noone.enable = lib.mkDefault true;
  };
}
