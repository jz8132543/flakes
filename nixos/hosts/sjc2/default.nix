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
      nixosModules.services.haproxy
      (import nixosModules.services.proxy.settings {
        protocols = [
          "tsubasa"
          "vless"
        ];
        core = "shoes";
        realityServerNames = [
          "speedtest.dora.im"
          "sjc2-cu.speedtest.dora.im"
        ];
      })
    ];

  environment.networkTune = {
    enable = true;
    ram = 961;
    cpus = 1;
  };

}
