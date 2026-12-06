{
  flake.modules.nixos.base.boot = {
    loader = {
      systemd-boot.enable = true;

      # Don't let bootctl rewrite the firmware's boot entries. caprica's AMI firmware drops into
      # setup on the first boot after a systemd-boot update registers a new entry, then
      # recreates its own generic "UEFI OS" entry. bootctl still installs the fallback
      # \EFI\BOOT\BOOTX64.EFI that the firmware boots from, so nothing is lost.
      efi.canTouchEfiVariables = false;
    };

    tmp = {
      useTmpfs = true;
      cleanOnBoot = true;
    };
  };
}
