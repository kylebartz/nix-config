{inputs, ...}: {
  hosts.nixos.caprica.module = {
    imports = [inputs.nixos-facter-modules.nixosModules.facter];
    facter.reportPath = ./facter.json;

    # Early KMS: load amdgpu before the credstore passphrase prompt, otherwise
    # the console handoff from simpledrm to amdgpu can wipe the prompt and the
    # boot looks stuck on "Cryptography Setup for credstore"
    boot.initrd.kernelModules = ["amdgpu"];

    hardware.graphics = {
      enable = true;
      enable32Bit = true;
    };
  };
}
