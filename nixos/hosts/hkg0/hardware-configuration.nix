{
  modulesPath,
  lib,
  ...
}:
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
  ];

  boot.initrd.availableKernelModules = [
    "ata_piix"
    "uhci_hcd"
    "virtio_pci"
    "virtio_scsi"
    "sd_mod"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ "kvm-intel" ];
  boot.extraModulePackages = [ ];

  networking = {
    usePredictableInterfaceNames = false;

    interfaces.eth0 = {
      useDHCP = false;
      ipv4.addresses = [
        {
          address = "154.51.28.186";
          prefixLength = 24;
        }
      ];
    };

    defaultGateway = {
      address = "154.51.28.1";
      interface = "eth0";
    };
  };

  utils.disk = "/dev/sda";
  cloud.btrfsSwapPartition.enable = true;
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  nix.gc.automatic = lib.mkForce true;
}
