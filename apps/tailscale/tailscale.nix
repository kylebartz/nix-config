let
  # Orca's runtime/pairing port (`orca serve` default); the only thing reachable over the tailnet
  orcaPort = 6768;
in {
  flake.modules.nixos.tailscale = {
    services.tailscale = {
      enable = true;
      # UDP 41641 on the physical interfaces, for direct (non-DERP) connections
      openFirewall = true;
      # Tailscale's own ts-input chain accepts everything arriving on tailscale0 ahead of
      # nixos-fw. nodivert keeps its chains but doesn't jump to them, so nixos-fw decides.
      extraSetFlags = ["--netfilter-mode=nodivert"];
    };

    networking.firewall = {
      interfaces.tailscale0.allowedTCPPorts = [orcaPort];
      # Global openings (e.g. sshd's 22) would otherwise also apply to tailscale0:
      # refuse every new tailnet connection that isn't for Orca.
      extraCommands = ''
        ip46tables -I nixos-fw 1 -i tailscale0 -p tcp -m conntrack --ctstate NEW ! --dport ${toString orcaPort} -j nixos-fw-refuse
        ip46tables -I nixos-fw 2 -i tailscale0 -p udp -m conntrack --ctstate NEW -j nixos-fw-refuse
      '';
    };

    # Node key and login state
    preserve.system.directories = ["/var/lib/tailscale"];
  };
}
