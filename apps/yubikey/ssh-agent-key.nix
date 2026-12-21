# SSH key on the YubiKey that works whenever the key is plugged in: no touch, no PIN, no 1Password
# prompt. Lets agents on caprica reach the machines we work on (babylon, dev, the NixOS hosts)
# while Kyle is away; unplugging the key revokes it, same as the presence lock.
#
# Created once by Kyle (the private half never leaves the YubiKey; the file is only a handle):
#   ssh-keygen -t ed25519-sk -O no-touch-required -C caprica-agents -f ~/.ssh/id_caprica_agents -N ""
# Servers must allow it with `no-touch-required`, limited to caprica's addresses: NixOS hosts in
# apps/users/kyle.nix; dev in ~dev/.ssh/authorized_keys; babylon (an admin account) in
# C:\ProgramData\ssh\administrators_authorized_keys.
#
# IdentitiesOnly keeps 1Password from being asked to sign for these hosts, while it stays the
# IdentityAgent, so agent forwarding (and Orca's ssh -G lookup) behave as before.
{
  flake.modules.homeManager.yubikey = let
    agentKey = {
      IdentityFile = "~/.ssh/id_caprica_agents";
      IdentitiesOnly = true;
    };
  in {
    programs.ssh.settings = {
      babylon = agentKey;
      dev = agentKey;
      net = agentKey;
    };
  };
}
