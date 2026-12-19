{ nixosModules, ... }:
let
  server = import ../../profiles/server.nix nixosModules;
in
{
  imports =
    server.base
    ++ [ ./hardware-configuration.nix ]
    ++ server.infiniEdge
    ++ [
      (server.shoesFor [
        "speedtest.dora.im"
        "sjc2-cu.speedtest.dora.im"
      ])
    ];

  environment.networkTune = {
    enable = true;
    ram = 961;
    cpus = 1;
  };
}
