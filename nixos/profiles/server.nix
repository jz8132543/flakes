nixosModules:
let
  inherit (nixosModules) optimize services;
  tuning = [
    optimize.anti-balloon
    optimize.brutal
  ];
  edge = tuning ++ [ services.traefik ];
in
{
  # Keep imports flat so each host can place hardware and services in order.
  base = nixosModules.cloud.all ++ nixosModules.users.tippy.all;
  inherit tuning edge;
  infiniEdge = [ optimize.infini ] ++ edge;
  minimalExt4Edge = [
    optimize.minimal
    optimize.ext4
  ]
  ++ edge;

  shoes = {
    imports = [
      (import services.xray {
        core = "shoes";
        hysteria2 = true;
      })
    ];
    optimize.brutal.enable = false;
  };
  shoesFor = realityServerNames: {
    imports = [
      (import services.xray {
        core = "shoes";
        hysteria2 = true;
        inherit realityServerNames;
      })
    ];
    optimize.brutal.enable = false;
  };
  proxiedXray = {
    imports = [
      (import services.xray {
        needProxy = true;
        hysteria2 = true;
      })
    ];
    optimize.brutal.enable = false;
  };

  consoleParams = [
    "console=ttyS0"
    "console=tty0"
  ];

  kernelRelay = mappings: {
    enable = true;
    dnsInterval = "3min";
    ipFamily = "ipv4";
    haproxy.stats = {
      enable = true;
      port = 8404; # Tailscale only
    };
    inherit mappings;
  };
}
