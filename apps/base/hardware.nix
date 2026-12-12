{
  flake.modules.nixos.base = {
    services = {
      dbus.implementation = "broker";
      fwupd.enable = true;
    };
    # LVFS metadata (re-downloaded on refresh) and pending-update state
    preserve.system.ephemeral = ["/var/lib/fwupd/"];

    hardware.enableRedistributableFirmware = true;
  };
}
