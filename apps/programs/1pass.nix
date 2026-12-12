{
  flake.modules.nixos.programs = {
    programs._1password-gui = {
      enable = true;
      polkitPolicyOwners = ["kyle"];
    };

    preserve.users.directories = [
      {
        directory = ".config/1Password";
        mode = "0700";
      }
    ];

    # 1Password rewrites its browser-integration manifest into every known browser on launch
    preserve.users.ephemeral =
      map (dir: "${dir}/com.1password.1password.json")
      ([".mozilla/native-messaging-hosts"]
        ++ map (b: ".config/${b}/NativeMessagingHosts") [
          "BraveSoftware/Brave-Browser"
          "BraveSoftware/Brave-Browser-Beta"
          "BraveSoftware/Brave-Browser-Development"
          "BraveSoftware/Brave-Browser-Nightly"
          "BraveSoftware/Brave-Origin"
          "BraveSoftware/Brave-Origin-Beta"
          "BraveSoftware/Brave-Origin-Development"
          "BraveSoftware/Brave-Origin-Nightly"
          "chromium"
          "google-chrome"
          "google-chrome-beta"
          "google-chrome-unstable"
          "microsoft-edge-dev"
          "vivaldi"
          "vivaldi-snapshot"
        ]);
  };

  flake.modules.homeManager.programs = {pkgs, ...}: {
    # For desktop users, enable 1pass as the default SSH agent
    # NOTE: the ssh agent needs to be manually started in the 1pass gui once
    programs.ssh = {
      settings = {
        "*" = {
          IdentityAgent = "~/.1password/agent.sock";
        };
      };
    };
    # IdentityAgent only covers OpenSSH; ssh-add, git ssh signing and libssh/go-ssh tools read this
    home.sessionVariables.SSH_AUTH_SOCK = "$HOME/.1password/agent.sock";

    # Hyprland configuration options + bindings
    wayland.windowManager.hyprland.settings = {
      on = [
        (pkgs.lib.hypr.execOnce "sleep 1 && app2unit -s s -- 1password --silent")
      ];

      window_rule = [
        {
          match.class = "1password";
          float = true;
        }
      ];

      bind = [
        (pkgs.lib.hypr.bind "CTRL + SHIFT + Space" (pkgs.lib.hypr.exec "app2unit -- 1password --quick-access"))
      ];
    };
  };
}
