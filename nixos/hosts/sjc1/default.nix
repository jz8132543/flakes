{
  nixosModules,
  ...
}:
let
  server = import ../../profiles/server.nix nixosModules;
in
{
  imports =
    server.base
    ++ nixosModules.services.networking.dn42.all
    ++ [ ./hardware-configuration.nix ]
    ++ server.infiniEdge
    ++ [
      nixosModules.services.haproxy-proxy.relay
      server.shoes
    ];

  services.dn42.enable = true;

  environment.networkTune = {
    enable = true;
    ram = 1945;
    cpus = 2;
  };

  services.kernel-relay =
    (server.kernelRelay [
      {
        listenPort = 8556;
        # The provider's 10.91.42.x interfaces are not on a shared L2:
        # sjc1 cannot resolve sjc2's private address (ARP stays INCOMPLETE).
        # Use sjc2's reachable public endpoint for the TCP relay instead.
        remoteAddr = "sjc2.dora.im";
        remotePort = 8555;
        protocol = "tcp";
      }
    ])
    // {
      udpFallback = "none";
      udpStreamRelay = {
        enable = true;
        routes = [
          {
            name = "hysteria_sjc2";
            listenPort = 8556;
            remoteAddr = "sjc2.dora.im";
            remotePort = 8555;
          }
        ];
      };
    };
}
