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

  networking.useDHCP = false;
  networking.useNetworkd = true;
  systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.Name = "e*";
      address = [
        "216.23.94.148/24"
        "2401:2660:2:93::a/48"
      ];
      routes = [
        { Gateway = "216.23.94.1"; }
        {
          Gateway = "2401:2660:2::1";
          GatewayOnLink = true;
        }
      ];
    };
    wait-online.anyInterface = true;
  };
}
