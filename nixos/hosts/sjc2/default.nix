{ nixosModules, ... }: {
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.optimize.infini
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      nixosModules.services.traefik
      (import nixosModules.services.xray { core = "shoes"; })
    ];

  environment.networkTune = {
    enable = true;
    ram = 961;
    cpus = 1;
  };
}
