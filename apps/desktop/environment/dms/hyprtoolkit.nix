{
  # Stylix has no hyprtoolkit target, so theme hyprtoolkit apps (e.g. Hyprland's permission popup,
  # hyprland-dialog) from the Stylix palette ourselves.
  flake.modules.homeManager.desktop-dms = {config, ...}: let
    c = config.lib.stylix.colors;
    inherit (config.stylix) fonts;
    rgb = name: "rgb(${c.${name}})";
  in {
    xdg.configFile."hypr/hyprtoolkit.conf".text = ''
      background = ${rgb "base00"}
      base = ${rgb "base01"}
      alternate_base = ${rgb "base02"}
      text = ${rgb "base05"}
      bright_text = ${rgb "base07"}
      accent = ${rgb "base0D"}
      accent_secondary = ${rgb "base0E"}

      font_family = ${fonts.sansSerif.name}
      font_family_monospace = ${fonts.monospace.name}
      icon_theme = ${config.stylix.icons.dark}
    '';
  };
}
