{
  flake.modules.nixos.base = {
    lib,
    config,
    outputs,
    ...
  }: let
    inherit (config.networking) hostName;
    excludeHosts = ["iso"];
    hosts = lib.attrsets.filterAttrs (n: _v: !builtins.elem n excludeHosts) outputs.nixosConfigurations;
    pubKey = host: ../../hosts/${host}/ssh_host_ed25519_key.pub;

    hasPersistDir = config.preserve.enable;
  in {
    services.openssh = {
      enable = true;
      openFirewall = true;
      settings = {
        PermitRootLogin = "no";
        PasswordAuthentication = false;
        # agent forwarding management
        # remove stale sockets
        StreamLocalBindUnlink = "yes";
        # Allow forwarding ports to everywhere
        GatewayPorts = "clientspecified";
        X11Forwarding = true;
      };

      hostKeys = [
        {
          path = "${lib.optionalString hasPersistDir "/persist"}/etc/ssh/ssh_host_ed25519_key";
          type = "ed25519";
        }
      ];
    };

    # Add terminfo database of all known terminals to the system profile.
    # https://github.com/NixOS/nixpkgs/blob/nixos-25.05/nixos/modules/config/terminfo.nix
    #
    # TODO: disabling since broken with 26.05 https://github.com/NixOS/nixpkgs/issues/465358
    environment.enableAllTerminfo = false;

    programs.ssh = {
      knownHosts =
        builtins.mapAttrs (name: _: {
          publicKeyFile = pubKey name;
          # Alias for localhost if it's the same host
          extraHostNames = lib.optional (name == hostName) "localhost";
        })
        hosts
        // {
          # https://api.github.com/meta (ssh_keys); remotes are HTTPS, this is for the odd ssh clone
          github = {
            hostNames = ["github.com"];
            publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
          };
        };
    };

    preserve.users.directories = [".ssh"];
  };

  flake.modules.homeManager.base = {outputs, ...}: let
    hostnames = builtins.attrNames outputs.nixosConfigurations;
  in {
    programs.ssh = {
      enable = true;
      enableDefaultConfig = false;
      settings = {
        net = {
          header = "Host ${builtins.concatStringsSep " " hostnames}";
          ForwardAgent = true;
        };
        mac = {
          HostName = "192.168.1.197";
          Port = 22;
          User = "kyle";
        };
        # Windows server (OpenSSH for Windows), woken via `babylon-wake`
        babylon = {
          HostName = "192.168.1.230";
          User = "kyle";
        };
        # Debian dev box (Proxmox LXC 122); homelab/infra work happens here
        dev = {
          HostName = "dev.kyle.fail";
          User = "dev";
          ForwardAgent = true;
        };
        "*" = {
          AddKeysToAgent = "no";
        };
      };
    };
  };
}
