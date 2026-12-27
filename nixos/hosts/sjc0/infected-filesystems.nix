{ lib, ... }:
{
  # This host was converted in-place from the provider's Ubuntu image. Do not
  # let the cloud Disko module repartition or format the existing disk.
  disko.enableConfig = lib.mkForce false;
  cloud.btrfsSwapPartition.enable = false;
  zramSwap.enable = lib.mkOverride 0 true;
  boot.growPartition = false;

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-uuid/49f4dbbd-3903-43fd-a853-f3182dc12f52";
      fsType = "ext4";
      options = [ "noatime" ];
      neededForBoot = true;
    };
    "/boot" = {
      device = "/dev/disk/by-uuid/57ca1e72-7b1f-4185-ac6f-14411cb96695";
      fsType = "ext4";
      neededForBoot = true;
    };
    "/boot/efi" = {
      device = "/dev/disk/by-uuid/5FA9-57B3";
      fsType = "vfat";
      options = [ "umask=0077" ];
    };
  };

  boot.loader.grub = {
    enable = true;
    device = "/dev/sda";
    efiSupport = false;
    efiInstallAsRemovable = false;
  };
}
