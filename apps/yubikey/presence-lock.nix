# YubiKey presence = unlocked.
#
# Removing an allowed YubiKey locks every session (`loginctl lock-sessions`); plugging it back in
# unlocks them (`loginctl unlock-sessions`). The desktop's locker (DMS) follows logind's
# Lock/Unlock signals, so no locker-specific glue is needed here.
#
# The key doesn't expose its serial over USB, so udev only matches "a Yubico device" and the
# services ask `ykman` (no touch required) which serials are actually present.
# Note: a USB serial check is spoofable with custom hardware; fine for a home desktop.
{
  flake.modules.nixos.yubikey = {
    pkgs,
    lib,
    ...
  }: let
    allowedSerials = [
      "33980871" # YubiKey 5 Nano
    ];

    # exit 0 if any allowed key is currently plugged in
    allowedKeyPresent = pkgs.writeShellScript "yubikey-allowed-present" ''
      present=$(${lib.getExe pkgs.yubikey-manager} list --serials 2>/dev/null)
      for serial in ${lib.escapeShellArgs allowedSerials}; do
        if ${lib.getExe pkgs.gnugrep} -qx "$serial" <<<"$present"; then
          exit 0
        fi
      done
      exit 1
    '';

    loginctl = lib.getExe' pkgs.systemd "loginctl";
    systemctl = lib.getExe' pkgs.systemd "systemctl";
  in {
    # ykman (run as root by the services below) keeps a command history
    preserve.system.ephemeral = ["/root/.local/share/ykman/"];

    # The key also unlocks the disk at boot (FIDO2 on the LUKS credstore); without it a reboot
    # waits at the passphrase prompt.
    dradis.rebootChecks.yubikey = {
      description = "an allowed YubiKey is plugged in (it unlocks the disk at boot)";
      check = allowedKeyPresent;
    };

    systemd.services = {
      # Key present = unlocked, at boot too: let greetd autologin (apps/desktop/common/greetd.nix)
      # only when an allowed key is plugged in. Runs as root, since nobody's logged in yet to
      # have access to the key.
      yubikey-autologin-gate = {
        description = "Allow autologin when an allowed YubiKey is plugged in";
        wantedBy = ["display-manager.service"];
        before = ["display-manager.service"];
        serviceConfig.Type = "oneshot";
        script = ''
          rm -f /run/autologin-allowed
          for _ in 1 2 3 4 5; do
            if ${allowedKeyPresent}; then
              touch /run/autologin-allowed
              exit 0
            fi
            sleep 1
          done
          echo "no allowed YubiKey present; the greeter will ask for a login"
        '';
      };

      yubikey-presence-lock = {
        description = "Lock sessions when the YubiKey is removed";
        serviceConfig.Type = "oneshot";
        script = ''
          # another Yubico device may have been the one removed
          if ${allowedKeyPresent}; then exit 0; fi
          ${loginctl} lock-sessions
        '';
      };

      yubikey-presence-unlock = {
        description = "Unlock sessions when the YubiKey is inserted";
        serviceConfig.Type = "oneshot";
        script = ''
          # give the key a moment to finish enumerating all of its interfaces
          for _ in 1 2 3 4 5; do
            if ${allowedKeyPresent}; then
              exec ${loginctl} unlock-sessions
            fi
            sleep 1
          done
        '';
      };
    };

    # PRODUCT (vendor/product/bcd) is provided by the kernel on both add and remove events
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{PRODUCT}=="1050/*", RUN+="${systemctl} start --no-block yubikey-presence-unlock.service"
      ACTION=="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ENV{PRODUCT}=="1050/*", RUN+="${systemctl} start --no-block yubikey-presence-lock.service"
    '';
  };
}
