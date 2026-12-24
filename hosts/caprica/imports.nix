{config, ...}: {
  hosts.nixos.caprica.modules = with config.flake.modules.nixos; [
    audio
    user-kyle
    zfs
    desktop
    programs
    development
    browser
    gaming
    yubikey
    tailscale
    sandboxes
  ];

  hosts.nixos.caprica.users = {
    kyle.modules = with config.flake.modules.homeManager; [
      audio
      user-kyle
      desktop
      programs
      development
      gamedev
      messaging
      browser
      gaming
      yubikey
      sandboxes
    ];
  };
}
