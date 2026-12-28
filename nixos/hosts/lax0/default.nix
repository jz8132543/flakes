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
      (import nixosModules.services.proxy.settings {
        protocols = [
          "tsubasa"
          "vless"
        ];
        core = "shoes";
      })
    ];

  environment.networkTune = {
    enable = true;
    ram = 698; # MiB，远端实测
    cpus = 1;
  };
}
