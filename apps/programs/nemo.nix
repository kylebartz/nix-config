{
  flake.modules.nixos.programs = {pkgs, ...}: {
    environment.systemPackages = with pkgs; [
      nemo-with-extensions
    ];
  };

  flake.modules.homeManager.programs = {
    pkgs,
    lib,
    config,
    ...
  }: {
    programs.yazi = {
      enable = true;
      shellWrapperName = "y";
    };
    stylix.targets.yazi.enable = true;

    # Hides the desktop entries created by yazi
    home.packages = [(pkgs.lib.hideDesktopEntries2 pkgs.yazi)];

    xdg.desktopEntries.nemo = {
      name = "File Manager";
      exec = "${pkgs.nemo-with-extensions}/bin/nemo";
      icon = "nemo";
      genericName = "File Manager";
    };

    xdg.mimeApps.defaultApplications = {
      "inode/directory" = ["nemo.desktop"];
      "inode/mount-point" = ["nemo.desktop"]; # preservation makes some directories show up as mount points
      "application/x-gnome-saved-search" = ["nemo.desktop"];
    };

    # Sidebar entries (Nemo and GTK file dialogs); other aspects append their own. All of them sit
    # under "My Computer" (see sidebar-bookmark-breakpoint below); Nix stays first.
    gtk.gtk3.bookmarks = lib.mkBefore ["file://${config.home.homeDirectory}/.nix-config Nix"];

    # Disable Recent files
    gtk.gtk3.extraConfig = {
      gtk-recent-files-max-age = 0;
      gtk-recent-files-limit = 0;
    };

    home.preserve.ephemeral = [
      ".local/share/recently-used.xbel" # still written despite the settings above
      ".local/share/gvfs-metadata/" # per-file view settings and emblems
      ".config/dconf/user" # GTK/GNOME settings: declare them in dconf.settings instead
    ];

    xdg.dataFile."nemo/actions/vscode.nemo_action".text = ''
      [Nemo Action]
      Active=true
      Name=Open in VS Code
      Comment=Open Visual Studio Code in the current directory.
      Exec=code %F
      Icon-Name=com.visualstudio.code
      Selection=any
      Extensions=dir;
      Quote=double
      Dependencies=code;
    '';

    # use dconf2nix to extract configured preferences
    dconf.settings = {
      "org/cinnamon/desktop/applications/terminal" = {
        # TODO: this should use xdg-terminal-exec instead, but have problems with this
        # and ghostty due to gtk-single-instance
        exec = "ghostty";
        exec-arg = "--window-inherit-working-directory=true";
      };

      "org/nemo/plugins" = {
        disabled-actions = [
          "set-as-background.nemo_action"
          "set-resolution.nemo_action"
          "change-background.nemo_action"
          "add-desklets.nemo_action"
          "90_new-launcher.nemo_action"
        ];
      };

      # How many of the gtk bookmarks sit under "My Computer" (the rest go under "Bookmarks"):
      # all of them. Dragging in the sidebar changes this, so pin it.
      "org/nemo/window-state" = {
        sidebar-bookmark-breakpoint = lib.length config.gtk.gtk3.bookmarks;
      };

      "org/nemo/desktop" = {
        show-desktop-icons = false;
      };

      "org/nemo/preferences" = {
        default-folder-viewer = "icon-view";
        "inherit-folder-viewer" = true;
        show-compact-view-icon-toolbar = false;
        show-computer-icon-toolbar = false;
        show-edit-icon-toolbar = true;
        show-home-icon-toolbar = false;
        show-open-in-terminal-toolbar = false;
        show-reload-icon-toolbar = true;
        show-show-thumbnails-toolbar = false;
        thumbnail-limit = lib.gvariant.mkUint64 34359738368;
      };

      "org/nemo/preferences/menu-config" = {
        background-menu-open-as-root = false;
      };
    };

    wayland.windowManager.hyprland.settings = {
      bind = [
        (pkgs.lib.hypr.bind "SUPER + E" (pkgs.lib.hypr.exec "app2unit -- nemo"))
      ];

      window_rule = [
        # Every Nemo window floats, centred at a size that fits a few columns of icons
        {
          match.class = "nemo";
          float = true;
          size = "(monitor_w*0.45) (monitor_h*0.6)";
          center = true;
        }
        # Later rules win: keep Properties dialogs small
        {
          match = {
            class = "nemo";
            title = "^(.* Properties)";
          };
          size = "(monitor_w*0.2) (monitor_h*0.45)";
        }
      ];
    };
  };
}
