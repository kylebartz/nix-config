{
  lib,
  config,
  host,
  options,
  ...
}: let
  inherit
    (lib)
    mkOption
    mkEnableOption
    types
    mapAttrs
    flatten
    mkMerge
    mkIf
    ;
  inherit
    (types)
    submodule
    str
    ;

  cfg = config.preserve;

  settingsModule = mkOption {
    default = {};
    type = submodule (
      import ./submodule.nix {inherit lib;}
    );
  };

  # A tier picks the directories/files lists out of a preserve settings value:
  # `backup` is the top level (preserve.at), `nobackup` the nested one (preserve.nobackup.at).
  tiers = {
    backup = s: {inherit (s) directories files;};
    nobackup = s: s.nobackup;
  };

  # Per-user lists for one tier, merged from the NixOS side (`preserve.users`, applied to every
  # host user) and each user's Home Manager `home.preserve`.
  # TODO: change this syntax to be defining per user instead of global
  # Should remove dependency on host as input
  usersFor = tier: let
    nixosUsers = mapAttrs (_name: _value: tier cfg.users) host.users;
    homeManagerUsers =
      lib.mapAttrs' (name: value:
        lib.nameValuePair name (tier value.home.preserve))
      (lib.filterAttrs (_name: value: value ? home.preserve) (config.home-manager.users or {}));
  in
    builtins.zipAttrsWith (_user: userConfigs:
      builtins.zipAttrsWith (_: flatten) userConfigs)
    [nixosUsers homeManagerUsers];

  preserveAt = tier:
    tier cfg.system
    // {
      users =
        mapAttrs (_name: value: {
          commonMountOptions = [
            "x-gvfs-hide"
          ];

          directories = value.directories or [];
          files = value.files or [];
        })
        (usersFor tier);
    };
in {
  options.preserve = {
    enable = mkEnableOption "Enables preservation";

    at = mkOption {
      type = str;
      default = "/persist";
    };

    nobackup.at = mkOption {
      type = str;
      default = cfg.at;
      defaultText = lib.literalExpression "config.preserve.at";
      description = ''
        Root for the `nobackup` lists: storage that survives reboots but is not snapshotted.
        Hosts without such a dataset fall back to `at` (the data is then backed up too).
      '';
    };

    system = settingsModule;
    users = settingsModule;
  };

  config = mkMerge [
    (lib.optionalAttrs (options ? home-manager.sharedModules) {
      home-manager.sharedModules = [
        ./home-manager.nix
      ];
    })
    (mkIf cfg.enable {
      preservation.enable = cfg.enable;
      # mkMerge so both tiers still combine when nobackup.at falls back to the same root
      preservation.preserveAt = mkMerge [
        {${cfg.at} = preserveAt tiers.backup;}
        {${cfg.nobackup.at} = preserveAt tiers.nobackup;}
      ];
    })
  ];
}
