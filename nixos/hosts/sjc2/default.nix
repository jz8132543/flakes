{ nixosModules, ... }:
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.services.komari.agent
      nixosModules.services.komari.route-probe-helper
      nixosModules.optimize.infini
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      nixosModules.services.traefik
      nixosModules.services.tsubasa
      (import nixosModules.services.xray {
        core = "shoes";
        realityServerNames = [
          "speedtest.dora.im"
          "sjc2-cu.speedtest.dora.im"
        ];
      })
    ];

  optimize.brutal.enable = false;

  environment.networkTune = {
    enable = true;
    ram = 961;
    cpus = 1;
  };

}
