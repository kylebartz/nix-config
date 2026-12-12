{lib, ...}: let
  inherit (lib) mkOption types;
  inherit (types) listOf raw submodule;

  paths = {
    directories = mkOption {
      type = listOf raw;
      default = [];
    };
    files = mkOption {
      type = listOf raw;
      default = [];
    };
  };
in {
  options =
    paths
    // {
      # Survives reboots like everything else here, but lives on `preserve.nobackup.at`, which is
      # not snapshotted. For data that is big, churny or recreatable (caches, VM/sandbox disks,
      # git checkouts whose real copy is the remote).
      nobackup = mkOption {
        default = {};
        type = submodule {options = paths;};
      };
    };
}
