# Unlock the LUKS credstore at boot from a plugged-in YubiKey with no touch, so a boot (including
# one an agent triggers) needs nothing but the key. The FIDO2 slot can't do this: the YubiKey's
# FIDO2 applet insists on user presence for the disk secret, so systemd-cryptenroll enables it.
#
# Instead this uses the key's HMAC-SHA1 challenge-response (OTP applet, slot 2 by convention,
# slot 1 also tried), programmed without touch. The response to a fixed challenge is a LUKS
# passphrase. The challenge isn't secret (it sits in the initrd); the secret never leaves the key.
# Each key gets its own keyslot, so a backup key is just another enrollment, and revoking one
# doesn't touch the others. FIDO2 (touch) and the passphrase remain as fallbacks.
#
# Adding a key (also a backup key):
#   1. ykman otp chalresp --generate 2      (no --touch; slot 2 must be free)
#   2. dradis disk-key-add                  (asks for an existing disk passphrase)
#   3. add its serial to allowedSerials in presence-lock.nix and its U2F mapping to
#      u2f-mappings.sops.yaml (locking, autologin, login/sudo).
{
  flake.modules.nixos.yubikey = {
    config,
    lib,
    pkgs,
    ...
  }: let
    luks = config.boot.initrd.luks.devices;
    device = luks.credstore.device;
    challenge = "nix-config/credstore/v1";
    slots = [2 1]; # slots not set up for challenge-response fail in ~1.3 s
    keyFile = "/run/cryptsetup-keys.d/credstore.key";
    ykchalresp = lib.getExe' pkgs.yubikey-personalization "ykchalresp";

    # Prints the response of the first slot whose response opens a keyslot; exit 1 if none.
    findKey = pkgs.writeShellApplication {
      name = "credstore-yubikey-find";
      runtimeInputs = [pkgs.coreutils pkgs.cryptsetup];
      text = ''
        for slot in ${toString slots}; do
          if response=$(${ykchalresp} -"$slot" ${lib.escapeShellArg challenge} 2>/dev/null) &&
            printf '%s' "$response" | cryptsetup open --test-passphrase --key-file - ${device} 2>/dev/null; then
            printf '%s' "$response"
            exit 0
          fi
        done
        exit 1
      '';
    };

    enroll = pkgs.writeShellApplication {
      name = "credstore-yubikey-enroll";
      runtimeInputs = [pkgs.coreutils pkgs.cryptsetup];
      text = ''
        slot=$1
        if ! response=$(${ykchalresp} -"$slot" ${lib.escapeShellArg challenge}); then
          echo "slot $slot of the plugged-in key didn't answer. Program it first (no --touch):"
          echo "  ykman otp chalresp --generate $slot"
          exit 1
        fi
        key=$(mktemp -p /run)
        trap 'rm -f "$key"' EXIT
        printf '%s' "$response" >"$key"
        if cryptsetup open --test-passphrase --key-file "$key" ${device} 2>/dev/null; then
          echo "this key (slot $slot) already unlocks the disk"
          exit 0
        fi
        echo "Adding a keyslot for this key; enter an existing disk passphrase."
        cryptsetup luksAddKey ${device} "$key"
        cryptsetup open --test-passphrase --key-file "$key" ${device}
        echo "done: this key now unlocks the disk at boot without a touch"
      '';
    };
  in
    lib.mkIf (luks ? credstore) {
      boot.initrd.systemd = {
        services.credstore-yubikey = {
          description = "Unlock the credstore with a YubiKey (challenge-response)";
          wantedBy = ["systemd-cryptsetup@credstore.service"];
          before = ["systemd-cryptsetup@credstore.service"];
          after = ["zfs-import-rpool-raw.service" "systemd-udev-trigger.service"];
          unitConfig.DefaultDependencies = "no";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          path = [pkgs.coreutils pkgs.gnugrep findKey];
          script = ''
            # wait up to 10 s for any Yubico device (it enumerates ~1 s after this starts)
            for _ in $(seq 1 20); do
              if grep -qs '^1050$' /sys/bus/usb/devices/*/idVendor; then break; fi
              sleep 0.5
            done
            mkdir -p /run/cryptsetup-keys.d
            if credstore-yubikey-find >${keyFile}; then
              chmod 0400 ${keyFile}
              echo "found an enrolled YubiKey; unlocking without a touch"
            else
              rm -f ${keyFile}
              echo "no enrolled YubiKey answered; falling back to FIDO2 / passphrase"
            fi
          '';
        };
        # the key file is only for this unlock
        services."systemd-cryptsetup@credstore".serviceConfig.ExecStartPost = [
          "-${pkgs.coreutils}/bin/rm -f ${keyFile}"
        ];
        storePaths = [pkgs.coreutils];
      };

      dradis.rebootChecks.disk-unlock = {
        description = "a plugged-in YubiKey unlocks the disk without a touch (dradis disk-key-add)";
        check = lib.getExe findKey;
      };

      dradis.commands.disk-key-add = {
        description = "Enroll the plugged-in YubiKey to unlock the disk at boot without a touch (asks for the disk passphrase)";
        usage = "[--slot N]";
        script = ''
          slot=2
          if [ "''${1-}" = --slot ]; then slot=$2; fi
          exec run0 ${lib.getExe enroll} "$slot"
        '';
      };
    };
}
