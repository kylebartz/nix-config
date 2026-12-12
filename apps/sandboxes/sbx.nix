{
  # Docker Sandboxes (`sbx`): per-project microVMs for coding agents.
  # Device access needs no setup: systemd's udev rules already make /dev/kvm, /dev/vhost-vsock and
  # /dev/net/tun mode 0666. `sbx diagnose` checks the host.
  flake.modules.nixos.sandboxes = {
    config,
    lib,
    ...
  }: {
    # `sbx diagnose` warns that with this on, building a sandbox image on ZFS can take hours.
    # 0 is also OpenZFS's long-standing safe setting (it was the 2023 hole-reporting workaround).
    boot.kernelParams = lib.mkIf config.boot.zfs.enabled ["zfs.zfs_dmu_offset_next_sync=0"];
  };

  flake.modules.homeManager.sandboxes = {pkgs, ...}: {
    home.packages = [pkgs.docker-sbx];

    # Daemon-written settings overrides and Docker login state; small, so backed up. sbx rewrites
    # settings.json itself, so pin settings with DOCKER_SANDBOXES_* env vars, not a managed file.
    # com.docker.sandboxes holds the posixage (age-encrypted file) credential store.
    home.preserve.directories = [".config/sandboxes" ".config/com.docker.sandboxes"];
    # VM disks, images, sandboxd state: big, churny, recreatable
    home.preserve.nobackup.directories = [".local/state/sandboxes"];
    # usage analytics queue
    home.preserve.ephemeral = [".local/share/sandboxes/sandboxes/analyticskit/"];
  };
}
