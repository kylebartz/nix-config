# Workarounds

Temporary pins, overrides and patches. Each has a removal condition; check them on every flake
update and delete the row (and the workaround) once the condition is met.

| What & where                                                 | Why                                                                                                                                                    | Remove when                                                                                                                                             |
| ------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `stylix.enableReleaseChecks = false`: `apps/base/stylix.nix` | Stylix master declares release 26.11 while Home Manager master is 27.05, so every build warns about mismatched versions and CI's `abort-on-warn` fails | [stylix#2570](https://github.com/nix-community/stylix/pull/2570) ("treewide: update for 27.05 unstable") is merged and the locked Stylix declares 27.05 |
