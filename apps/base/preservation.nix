{
  flake.modules.nixos.base = {
    pkgs,
    lib,
    host,
    ...
  }: {
    environment.systemPackages = with pkgs; [
      # `sudo ncdu -x /`
      ncdu
    ];

    # See https://nixos.org/manual/nixos/stable/#ch-system-state for the OS recommended persistence
    # - /boot special ESP partition
    # - /nix, /var/log, /var/lib/nixos, & /var/lib/systemd persistence expected to be managed by zfs
    preserve.system = {
      directories = [
        "/etc/NetworkManager/system-connections"
        # "/var/lib/NetworkManager"
      ];
      # Leases, timestamps and secret_key (so stable-privacy IPv6 addresses change every boot)
      ephemeral = ["/var/lib/NetworkManager/"];
      files = [
        # auto-generated machine ID
        {
          file = "/etc/machine-id";
          inInitrd = true;
        }
        # used by system startup to discover ZFS pools
        {
          file = "/etc/zfs/zpool.cache";
          inInitrd = true;
        }
      ];
    };

    preserve.users = {
      directories = [
        # nix-config repo
        ".nix-config"

        # Nix / Home Manager Profiles
        ".local/share/nix"
        ".local/state/home-manager"
        ".local/state/nix/profiles"

        # vscode server
        ".vscode-server"
      ];
      # NSS db that Chromium/Electron apps create empty on start; only holds certs imported by
      # hand. Declare CAs with security.pki.certificates instead.
      ephemeral = [".local/share/pki/"];
    };

    # let the service commit the transient ID to the persistent volume
    systemd.suppressedSystemUnits = ["systemd-machine-id-commit.service"];
    systemd.services.systemd-machine-id-commit = {
      unitConfig.ConditionPathIsMountPoint = [
        ""
        "/persist/etc/machine-id"
      ];
      serviceConfig.ExecStart = [
        ""
        "systemd-machine-id-setup --commit --root /persist"
      ];
    };

    # Note: https://github.com/nix-community/preservation/issues/20
    # must be group users & mode 0755 for it to generate without conflicts
    systemd.tmpfiles.settings.preservation = let
      paths = user: let
        permission = {
          inherit user;
          group = "users";
          mode = "0755";
        };
      in {
        "/home/${user}/.config".d = permission;
        "/home/${user}/.local".d = permission;
        "/home/${user}/.local/share".d = permission;
        "/home/${user}/.local/state".d = permission;
        "/home/${user}/.mozilla".d = permission; # TODO: delete when moving to v147
      };
    in
      lib.mergeAttrsList (lib.attrsets.mapAttrsToList (name: _: (paths name)) host.users);
  };
}
