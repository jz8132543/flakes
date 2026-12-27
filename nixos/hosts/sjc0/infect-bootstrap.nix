{ lib, ... }:
{
  fileSystems."/".device = lib.mkForce "/dev/disk/by-uuid/49f4dbbd-3903-43fd-a853-f3182dc12f52";
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/57ca1e72-7b1f-4185-ac6f-14411cb96695";
    fsType = "ext4";
  };
  fileSystems."/boot/efi" = {
    device = "/dev/disk/by-uuid/5FA9-57B3";
    fsType = "vfat";
    options = [ "umask=0077" ];
  };

  boot.growPartition = false;
  boot.loader.grub = {
    enable = true;
    device = "/dev/sda";
    efiSupport = false;
    efiInstallAsRemovable = false;
  };
  zramSwap.enable = true;
  services.qemuGuest.enable = true;

  networking = {
    useDHCP = false;
    interfaces.eth0 = {
      useDHCP = false;
      ipv4.addresses = [
        {
          address = "45.143.130.230";
          prefixLength = 24;
        }
      ];
      ipv6.addresses = [
        {
          address = "2604:a840:101:2d9::a";
          prefixLength = 64;
        }
      ];
    };
    defaultGateway = "45.143.130.254";
    defaultGateway6 = {
      address = "2604:a840:101::abcd:1";
      interface = "eth0";
    };
  };
}
