{
  flake.modules.nixos.zfs = {
    boot = {
      supportedFilesystems.zfs = true;

      zfs = {
        unsafeAllowHibernation = false;
        forceImportRoot = false;
      };
    };

    services.zfs = {
      autoScrub.enable = true;
      trim.enable = true;
    };
  };
}
