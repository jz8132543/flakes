{ nixosModules, pkgs, ... }:
{
  imports =
    import ../../profiles/desktop.nix nixosModules [
      ./hardware-configuration.nix
      ./hardware.nix
    ]
    ++ [ nixosModules.services.qbittorrent ];

  environment.desktop.dpi = 192;
  desktop.nvidia.mode = "sync";
  environment.networkTune.cca = "bbr";

  environment.systemPackages = with pkgs; [
    efibootmgr
    pciutils
    usbutils
    v4l-utils
  ];
}
