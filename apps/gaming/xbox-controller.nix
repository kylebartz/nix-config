{
  flake.modules.nixos.gaming = {
    config,
    pkgs,
    lib,
    ...
  }: let
    # Firmware for this Xbox Wireless Adapter (045e:02e6). xone 0.4.8 treats
    # 02e6 as a "knockoff" product and requests xow_dongle_045e_02e6.bin; the
    # renamed xone-dongle-firmware package ships it as xone_dongle_02e6.bin, so
    # provide a copy under the old name. (A copy, not a symlink: NixOS's
    # firmware compression breaks the link.)
    xowDongleFirmware = pkgs.runCommand "xow-dongle-firmware-compat" {} ''
      install -Dm444 ${pkgs.xone-dongle-firmware}/lib/firmware/xone_dongle_02e6.bin \
        $out/lib/firmware/xow_dongle_045e_02e6.bin
    '';
  in {
    # defining the following instead of using hardware.xone.enable in order to pin versions
    # hardware.xone.enable = true;

    boot = {
      blacklistedKernelModules = [
        "xpad"
        "mt76x2u"
      ];
      extraModulePackages = with config.boot.kernelPackages; [
        # Keep xone at 0.4.8: with 0.5.x the dongle loads but controllers never
        # connect (seen with 0.5.0 in Dec 2025 and 0.5.8 in Dec 2026). Don't drop
        # this pin in a flake update without testing a controller after a reboot.
        (xone.overrideAttrs (prev: {
          version = "0.4.8";
          src = prev.src.override {
            hash = "sha256-EXJBqzO4e2SJGrPvB0VYzIQf09uo5OfNdBQw5UqskYg=";
          };
        }))
      ];
    };

    hardware.firmware = [pkgs.xone-dongle-firmware xowDongleFirmware];
    hardware.xpad-noone.enable = lib.mkDefault true;
  };
}
