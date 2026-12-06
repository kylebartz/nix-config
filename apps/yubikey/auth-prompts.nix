{
  flake.modules.nixos.yubikey = {
    pkgs,
    lib,
    ...
  }: {
    security.polkit.enable = true;
    services.gnome.gnome-keyring.enable = lib.mkForce false;

    systemd = {
      user.services.polkit-gnome-authentication-agent-1 = {
        description = "polkit-gnome-authentication-agent-1";
        wantedBy = ["graphical-session.target"];
        wants = ["graphical-session.target"];
        after = ["graphical-session.target"];
        serviceConfig = {
          Type = "simple";
          ExecStart = "${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1";
          Restart = "on-failure";
          RestartSec = 1;
          TimeoutStopSec = 10;
        };
      };
    };
  };

  flake.modules.homeManager.desktop = {pkgs, ...}: {
    services.gpg-agent.pinentry.package = pkgs.pinentry-gnome3;
    # gcr 3 provides the system prompter used by pinentry-gnome3 (which links gcr 3)
    home.packages = [pkgs.gcr_3];
  };
}
