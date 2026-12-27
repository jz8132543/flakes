{ nixosModules, pkgs, ... }:
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ nixosModules.desktop.all
    ++ nixosModules.services.networking.dn42.all
    ++ [
      ./hardware-configuration.nix
      ./hardware.nix
      nixosModules.optimize.network-desktop
      nixosModules.optimize.brutal
      nixosModules.services.traefik
      nixosModules.optimize.dev
      nixosModules.services.qbittorrent
    ];

  optimize.brutal.target = "!cn";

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
