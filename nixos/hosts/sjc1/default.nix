{ nixosModules, config, ... }:
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ nixosModules.services.networking.dn42.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.services.komari.agent
      nixosModules.services.komari.route-probe-helper
      nixosModules.optimize.infini
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      nixosModules.services.haproxy-proxy.relay
      nixosModules.services.tsubasa
      (import nixosModules.services.xray { core = "shoes"; })
    ];

  optimize.brutal.enable = false;
  services.dn42.enable = true;

  environment.networkTune = {
    enable = true;
    ram = 1945;
    cpus = 2;
  };

  services.kernel-relay = {
    enable = true;
    dnsInterval = "3min";
    ipFamily = "ipv4";
    haproxy.stats = {
      enable = true;
      port = 8404; # Tailscale only
    };
    mappings = [
      {
        listenPort = 8556;
        # The provider's 10.91.42.x interfaces are not on a shared L2:
        # sjc1 cannot resolve sjc2's private address (ARP stays INCOMPLETE).
        # Use sjc2's reachable public endpoint for the TCP relay instead.
        remoteAddr = "sjc2.dora.im";
        remotePort = config.ports.proxy-public;
        protocol = "tcp";
      }
    ];
    udpFallback = "none";
    udpStreamRelay = {
      enable = true;
      routes = [
        {
          name = "tsubasa_sjc2";
          listenPort = 8556;
          remoteAddr = "sjc2.dora.im";
          remotePort = config.ports.proxy-public;
        }
      ];
    };
  };
}
