{
  lib,
  modulesPath,
  ...
}:
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  boot.initrd.availableKernelModules = [
    "ata_piix"
    "virtio_pci"
    "virtio_scsi"
    "sd_mod"
    "sr_mod"
  ];
  boot.kernelModules = [ "kvm-amd" ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  utils.disk = "/dev/sda";
  cloud.btrfsSwapPartition.enable = true;

  networking = {
    usePredictableInterfaceNames = false;
    interfaces.eth0 = {
      useDHCP = false;
      ipv4.addresses = [
        {
          address = "68.164.14.193";
          prefixLength = 24;
        }
      ];
      ipv6.addresses = [
        {
          address = "2602:f32b:2:35ff:8941:ad70:d779:1d11";
          prefixLength = 128;
        }
      ];
    };
    defaultGateway = {
      address = "68.164.14.1";
      interface = "eth0";
    };
    defaultGateway6 = {
      address = "fe80::200:5eff:fe00:65";
      interface = "eth0";
    };
  };
}
