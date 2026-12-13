{
  flake.modules.nixos.zfs = {
    config,
    host,
    lib,
    utils,
    ...
  }: {
    boot.kernelParams = [
      "rd.systemd.debug_shell=1"
    ];

    boot.initrd = {
      systemd.emergencyAccess = true;

      # /credstore is an ext4 filesystem that needs to be mounted
      supportedFilesystems.ext4 = true;

      # Creates systemd-cryptsetup@credstore
      #
      # FIDO2 unlock with the YubiKey, no PIN and no touch, so boots need no one at the console;
      # the passphrase slot stays as the fallback. Enrolled per-key, not declaratively:
      #   sudo systemd-cryptenroll /dev/zvol/rpool/credstore --fido2-device=auto \
      #     --fido2-with-client-pin=no --fido2-with-user-presence=no
      # Check the token's flags (`fido2-up-required` must be false) with
      #   sudo cryptsetup luksDump --dump-json-metadata /dev/zvol/rpool/credstore | jq .tokens
      # List/remove slots with `sudo systemd-cryptenroll /dev/zvol/rpool/credstore [--wipe-slot=N]`
      luks.devices.credstore = {
        device = "/dev/zvol/rpool/credstore";
        # Without fido2-device=auto, cryptsetup tries tokens once at start; the key enumerates
        # ~1 s later, so it went straight to the passphrase prompt. Now it waits for the key.
        # mkDefault: with this option set, systemd-cryptsetup ignores any key file, so hosts with
        # the yubikey aspect drop it in favour of its challenge-response key socket.
        crypttabExtraOpts = lib.mkDefault ["fido2-device=auto" "token-timeout=30"];
      };

      # Manually mount the LUKS credstore before rpool import to have the encryption secret available
      systemd.mounts = [
        {
          description = "Secrets storage for stage 1 boot";
          where = "/credstore";
          what = "/dev/mapper/credstore";
          options = "nofail,noauto,noexec,ro";
          bindsTo = [
            "systemd-cryptsetup@credstore.service"
          ];
          after = [
            "systemd-cryptsetup@credstore.service"
          ];
          wantedBy = ["zfs-import-rpool.service"];
          before = [
            "zfs-import-rpool.service"
            "initrd-switch-root.target"
          ];
          conflicts = ["initrd-switch-root.target"];
        }
      ];

      systemd.services = {
        zfs-import-rpool-raw = let
          devices = map (p: utils.escapeSystemdPath p + ".device") host.zfs.devices;
        in {
          # Devices are added to 'wants' instead of 'requires' so that a degraded import may be
          # attempted if one of them times out. We want this to finish before
          # 'systemd-cryptsetup@.service' instances begin running.
          requires = ["modprobe@zfs.service"];
          after = ["modprobe@zfs.service"] ++ devices;
          wants = ["cryptsetup.target"] ++ devices;
          before = [
            "cryptsetup.target"
            "shutdown.target"
          ];
          wantedBy = ["cryptsetup.target"];
          conflicts = ["shutdown.target"];

          unitConfig.DefaultDependencies = "no";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          enableStrictShellChecks = true;
          path = [config.boot.zfs.package];
          script = ''
            zpool import -d ${config.boot.zfs.devNodes} rpool
          '';
        };

        # We only need the credstore for importing zfs, so lock it back up before switching root.
        # Declared as Conflicts instead of a script calling systemctl: nested systemctl stop/disable
        # (and the daemon-reloads from mask) during the initrd-switch-root isolate could deadlock
        # the job queue and hang the boot.
        "systemd-cryptsetup@credstore" = {
          overrideStrategy = "asDropin";
          conflicts = ["initrd-switch-root.target"];
          before = ["initrd-switch-root.target"];
        };
      };
    };
  };
}
