{
  flake.modules.nixos.base = {
    lib,
    options,
    ...
  }: {
    config = lib.mkMerge [
      {
        # NetworkManager owns every interface, including DHCP (its internal client).
        networking.networkmanager.enable = true;

        services.resolved = {
          enable = true;

          # https://github.com/NixOS/nixpkgs/issues/180175
          # TODO: Unsure if actually necessary. Commenting out for now
          # systemd = {
          #   services.NetworkManager-wait-online.enable = false;
          #   network.wait-online.enable = false;
          # };

          # disables fallback. Always want to go through router DNS for homelab resolution
          settings.Resolve.FallbackDNS = [];
        };
      }

      # The facter hardware module turns on networking.interfaces.<nic>.useDHCP for every NIC it
      # detected, which also ran dhcpcd on the interfaces NetworkManager manages: two DHCP clients
      # holding the same lease. Hosts without facter (the ISO) don't have the option.
      (lib.optionalAttrs (options ? facter) {
        facter.detected.dhcp.enable = false;

        # Handing DHCP over live: stopping dhcpcd deletes the address both clients configured,
        # and NetworkManager doesn't notice until its lease renews. Restarting it in the same
        # switch makes it apply its lease again.
        systemd.services.NetworkManager.restartTriggers = ["dhcp: NetworkManager only"];
      })
    ];
  };
}
