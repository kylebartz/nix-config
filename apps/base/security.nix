{
  flake.modules.nixos.base.security = {
    # switch to rust-based sudo implementation
    sudo.enable = false;
    sudo-rs = {
      enable = true;
      execWheelOnly = true;
      wheelNeedsPassword = false; # Use 'sudo' without a password
    };

    # increase file handle limits for sudoers
    pam.loginLimits = [
      {
        domain = "@wheel";
        item = "nofile";
        type = "soft";
        value = "524288";
      }
      {
        domain = "@wheel";
        item = "nofile";
        type = "hard";
        value = "1048576";
      }
    ];

    # realtime scheduling priority to user processes on demand.
    rtkit.enable = true;

    # more granular permission management
    polkit.enable = true;

    # Passwordless run0 for wheel, matching sudo above. Sandboxed apps (bwrap/FHS wrappers such
    # as Orca) set no_new_privs, which breaks setuid sudo for everything they spawn; run0 asks
    # PID 1 over D-Bus instead, so `nh os switch -e run0` still works from inside them.
    polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" && subject.isInGroup("wheel")) {
          return polkit.Result.YES;
        }
      });
    '';
  };
}
