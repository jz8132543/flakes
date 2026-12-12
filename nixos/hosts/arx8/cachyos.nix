{
  inputs,
  nixosModules,
  pkgs,
  ...
}:
{
  imports = [ nixosModules.caches.lantian ];

  nixpkgs.overlays = [ inputs.nix-cachyos-kernel.overlays.pinned ];
  boot.kernelPackages = pkgs.cachyosKernels.linuxPackages-cachyos-bore-lto-zen4;
}
