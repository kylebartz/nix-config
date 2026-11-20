## stuff

short term:

- create <singer>.nix file for every singer
- each <singer>.nix defines their own derivation
- home.file.".local/share/OpenUtau/Singers/<singer>".source = derivation

Long Term:

- openutau flake module (NUR vs separate repo?)
- openutau flake accepts list for singers, resamplers, & wavtools
- pkgs.openutau-singers.<name> for each singer drv
  - flattens all singers w/ pkgs.buildEnv, setting .local/share/openUtau/Singers to the drv

# Nurse Robot Type T (very complex)

https://www.krnr.top/blank

https://github.com/stakira/OpenUtau/wiki/Resamplers-and-Wavtools

https://discourse.nixos.org/t/what-is-your-approach-to-packaging-wine-applications-with-nix-derivations/12799

https://github.com/stakira/OpenUtau/wiki/Legacy-Plugins

# Yamine Renri 1.5 (needs gdown) + character.yaml (can steal from https://github.com/stakira/OpenUtau/wiki/tech-note-%E2%80%90-character.yaml)

https://drive.google.com/uc?export=download&id=1utYuWF6FFAEJiWX5L1LTXjYh5UD-K5kp&confirm=1#yaminerenri_1.5-1.zip

# Fuwa Maria (needs gdown)

https://drive.google.com/file/d/1vfR8CYQwahhNotmn6rn11njDnKuqD1iY/view?usp=drive_link

# Milk, need to create character.yaml

https://e8d04a7e-3ed2-436f-99cf-b884586f8d53.filesusr.com/archives/57a605_3d37144098a44226ae9abafcdbc46a44.rar?dn=Milk.rar
