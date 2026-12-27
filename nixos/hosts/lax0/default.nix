{ nixosModules, ... }:
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.services.komari.agent
      nixosModules.services.komari.route-probe-helper
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      nixosModules.services.tsubasa
      (import nixosModules.services.xray { core = "shoes"; })
    ];

  optimize.brutal.enable = false;

  environment.networkTune = {
    enable = true;
    ram = 698; # MiB，远端实测
    cpus = 1;
  };
}
