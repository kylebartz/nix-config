### TODO

#### nix-config repo maintenance

- rename parts -> flake-parts or flakes?
- renovate bot for automated updates
- preservation-diff package (use python or golang or shell?)
- libs
  - mkWindowsApp or wrapWine for declaritive windows programs
- flake-apps
- write the README file
- private repo vs better sops/secret management?
- reduce persist usage/increase package declaratives
  - Ideal/Blessed Preservation
    - NixOS system (what is required for the OS to function)
    - Home (blessed XDG)
      - Documents
      - Pictures
      - Videos
      - Music
      - Games
      - Code / Workspaces / Projects

#### Music Hobby things

- reaper
  - home module
  - reaper-sws-extension
  - reaper-reapack-extension
  - reaper-imgui-extension
  - reaper-reascript-extension
- amplesound guitar declaritive install
- openutau
  - home module (copy config on home activation?)
  - move singers to packages
  - hardcode audio settings
  - create packages for the remaining singers (advanced packaging for multiple accents?)

#### Desktop Setup Things

- thunderbird
- GIMP -> krita
- Official "Code" or "Workspaces" or "Projects" repo?
- /preserve cleanup (need `preservation-diff` script?)
- gpg key / ssh -> gpg for beter secrets management (centralizes around 1pass?)

#### Game Development Hobby Things

- godot install
- blender install
- material maker install

# nix-config

## Types

### Class

- `nixos`
- `homeManager`
-

### Module

### Part

### Host

### User (TODO)

### Overlay (TODO)

### Package (TODO)

## Insipred by

- https://github.com/hyperparabolic/nix-config
- https://github.com/drupol/infra
- https://github.com/mightyiam/infra
- https://codeberg.org/quasigod/nixconfig
- https://github.com/ryan4yin/nix-config
- https://github.com/nazarewk-iac/nix-configs
- https://github.com/linuxmobile/kaku
- https://github.com/MaySeikatsu/nixos
- https://github.com/kenanpelit/nixosc

https://github.com/mrtnvgr/systems/tree/master/modules/desktop/audio
https://github.com/HumXC/nixos/blob/master/lib/default.nix
