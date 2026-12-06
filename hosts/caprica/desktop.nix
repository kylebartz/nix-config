{
  hosts.nixos.caprica = {
    compositor = "hyprland";
    environment = "dms";
    wallpaper-directory = "%h/Pictures/Wallpapers/";

    # 3x ASUS PG32UCDM (4K 240Hz QD-OLED). The RX 7800 XT has 4 display pipes and 4K@240 needs
    # two of them (ODM combine), so only one panel can run 240Hz; the other two get 120Hz.
    monitors = [
      {
        name = "DP-2";
        width = 3840;
        height = 2160;
        refreshRate = 240;
        bitdepth = 10;
        primary = true;
        x = 0;
        y = 0;
      }
      {
        name = "DP-3";
        width = 3840;
        height = 2160;
        refreshRate = 120;
        bitdepth = 10;
        x = 3840;
        y = 0;
      }
      {
        name = "DP-4";
        width = 3840;
        height = 2160;
        refreshRate = 120;
        bitdepth = 10;
        x = -3840;
        y = 0;
      }
      {
        # VGA output of the motherboard's ASPEED BMC (IPMI remote console), not a real screen
        name = "DP-1";
        width = 1024;
        height = 768;
        enabled = false;
      }
    ];
  };
}
