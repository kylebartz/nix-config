{
  flake.modules.homeManager.base = {
    # Shell history in SQLite, local only: no account, no sync server.
    programs.atuin = {
      enable = true;
      settings = {
        auto_sync = false;
        update_check = false;
      };
    };

    # atuin >= 18.24 keeps its database and encryption key in ~/.atuin/data and ignores
    # XDG_DATA_HOME (meta.db lands there even when db_path/key_path are overridden).
    # The config file itself still comes from ~/.config/atuin.
    home.preserve.directories = [".atuin/data"];
  };
}
