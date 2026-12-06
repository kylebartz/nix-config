{
  flake.modules.nixos.zfs = {
    config,
    host,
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
      # FIDO2 unlock: systemd-cryptsetup automatically tries any FIDO2 token enrolled in the
      # LUKS2 header (initrd FIDO2 support is on by default), falling back to the passphrase.
      # Enrolled per-key, not declaratively:
      #   sudo systemd-cryptenroll /dev/zvol/rpool/credstore --fido2-device=auto \
      #     --fido2-with-client-pin=no --fido2-with-user-presence=no
      # List/remove slots with `sudo systemd-cryptenroll /dev/zvol/rpool/credstore [--wipe-slot=N]`
      luks.devices.credstore.device = "/dev/zvol/rpool/credstore";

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
