{
  # ~/Code: project checkouts (Orca projects live here; Orca worktrees go to ~/Code/.worktrees).
  # Not snapshotted: the real copy of a project is its git remote, so push anything worth keeping.
  flake.modules.homeManager.development = {config, ...}: {
    home.preserve.nobackup.directories = ["Code"];

    gtk.gtk3.bookmarks = ["file://${config.home.homeDirectory}/Code Code"];
  };
}
