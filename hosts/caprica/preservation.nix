{
  hosts.nixos.caprica.module = {
    preserve.enable = true;
    # crypt/local/nobackup (see fs.nix)
    preserve.nobackup.at = "/nobackup";
  };
}
