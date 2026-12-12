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
      # Not preserved, deliberately: paths that are fine to lose on rollback. Only read by
      # verify-system (apps/base/verify.nix), which reports every other write to the rolled-back
      # root. Same path style as `directories`; a trailing `/` covers everything below it,
      # otherwise the path must match exactly.
      ephemeral = mkOption {
        type = listOf types.str;
        default = [];
      };

      # Survives reboots like everything else here, but lives on `preserve.nobackup.at`, which is
      # not snapshotted. For data that is big, churny or recreatable (caches, VM/sandbox disks,
      # git checkouts whose real copy is the remote).
      nobackup = mkOption {
        default = {};
        type = submodule {options = paths;};
      };
    };
}
