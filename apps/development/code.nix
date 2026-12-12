{
  # ~/Code: project checkouts (Orca projects live here). Not snapshotted: the real copy of a
  # project is its git remote, so push anything worth keeping.
  flake.modules.homeManager.development = {
    home.preserve.nobackup.directories = ["Code"];
  };
}
