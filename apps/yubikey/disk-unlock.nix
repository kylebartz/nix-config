# Unlock the LUKS credstore at boot from a plugged-in YubiKey with no touch, so a boot (including
# one an agent triggers) needs nothing but the key. The FIDO2 slot can't do this: the YubiKey's
# FIDO2 applet insists on user presence for the disk secret, so systemd-cryptenroll enables it.
#
# Instead this uses the key's HMAC-SHA1 challenge-response (OTP applet, slot 2 by convention,
# slot 1 also tried), programmed without touch. The response to a fixed challenge is a LUKS
# passphrase. The challenge isn't secret (it sits in the initrd); the secret never leaves the key.
# Each key gets its own keyslot, so a backup key is just another enrollment, and revoking one
# doesn't touch the others.
#
# How it reaches the unlock: the crypttab key file is an AF_UNIX socket. systemd-cryptsetup
# connects when it gets to the credstore, and a socket-activated service answers with the
# response. Nothing is ordered in front of the unlock, and the service has a hard time limit, so a
# missing or busy key only costs a delay before the passphrase prompt; it can never hang the boot.
# (The first version ran a unit before systemd-cryptsetup with no timeout and kept
# fido2-device=auto, which makes systemd-cryptsetup ignore key files and wait for a FIDO2 touch:
# both waited on the key forever.) With a key file, systemd-cryptsetup falls back to the
# passphrase, not to FIDO2; the FIDO2 keyslot stays usable by hand.
#
# Adding a key (also a backup key):
#   1. sudo ykman otp chalresp --generate 2      (no --touch; slot 2 must be free)
#   2. dradis disk-key-add                       (asks for an existing disk passphrase)
#   3. add its serial to allowedSerials in presence-lock.nix and its U2F mapping to
#      u2f-mappings.sops.yaml (locking, autologin, login/sudo).
# Never print a response: it is a disk passphrase.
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
    keySocket = "/run/credstore-yubikey.sock";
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
        if ! response=$(${ykchalresp} -"$slot" ${lib.escapeShellArg challenge} 2>/dev/null); then
          echo "slot $slot of the plugged-in key didn't answer. Program it first (no --touch):"
          echo "  sudo ykman otp chalresp --generate $slot"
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
    # the credstore comes with the zfs aspect (apps/zfs/boot.nix)
    lib.mkIf config.boot.zfs.enabled {
      boot.initrd.luks.devices.credstore = {
        keyFile = keySocket;
        # fido2-device=auto (zfs aspect default) would make systemd-cryptsetup skip the key file
        crypttabExtraOpts = [];
      };

      boot.initrd.systemd = {
        sockets.credstore-yubikey = {
          description = "YubiKey challenge-response key for the credstore";
          wantedBy = ["systemd-cryptsetup@credstore.service"];
          before = ["systemd-cryptsetup@credstore.service"];
          unitConfig.DefaultDependencies = "no";
          listenStreams = [keySocket];
          socketConfig = {
            Accept = true;
            SocketMode = "0600";
          };
        };
        # One instance per connection; whatever it prints is the key (stdout is the socket).
        services."credstore-yubikey@" = {
          description = "Answer the credstore key socket from a YubiKey";
          unitConfig.DefaultDependencies = "no";
          serviceConfig = {
            StandardInput = "socket";
            StandardOutput = "socket";
            StandardError = "journal";
            # never hold up the unlock: on timeout the socket closes and the passphrase prompt follows
            RuntimeMaxSec = 25;
          };
          path = [pkgs.coreutils pkgs.gnugrep findKey];
          script = ''
            # wait up to 10 s for any Yubico device (it enumerates ~1 s into the initrd)
            for _ in $(seq 1 20); do
              if grep -qs '^1050$' /sys/bus/usb/devices/*/idVendor; then break; fi
              sleep 0.5
            done
            # The USB device shows up ~0.3 s before the key answers challenges (seen 2026-12-18:
            # one immediate try failed and the boot fell back to the passphrase), so keep trying
            # for up to 12 s. RuntimeMaxSec still bounds the whole wait.
            deadline=$((SECONDS + 12))
            until credstore-yubikey-find; do
              if [ "$SECONDS" -ge "$deadline" ]; then
                echo "no enrolled YubiKey answered; the passphrase prompt follows" >&2
                exit 1
              fi
              sleep 1
            done
            echo "found an enrolled YubiKey; unlocking without a touch" >&2
          '';
        };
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
