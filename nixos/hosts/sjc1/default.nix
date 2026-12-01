{
  nixosModules,
  ...
}:
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ nixosModules.services.networking.dn42.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.optimize.infini
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      nixosModules.services.traefik
      nixosModules.services.haproxy-proxy
      (import nixosModules.services.xray { core = "shoes"; })
    ];

  services.dn42.enable = true;

  environment.networkTune = {
    enable = true;
    ram = 1945;
    cpus = 2;
  };

  services.kernel-relay = {
    enable = true;
    dnsInterval = "3min";
    # enableFlowtable = true;
    ipFamily = "ipv4";
    haproxy.stats = {
      enable = true;
      port = 8404; # 仅在 Tailscale 内网 (http://cu.ts:8404) 可访问，不占用公网端口
    };
    mappings = [
      {
        listenPort = 8556;
        # The provider's 10.91.42.x interfaces are not on a shared L2:
        # sjc1 cannot resolve sjc2's private address (ARP stays INCOMPLETE).
        # Use sjc2's reachable public endpoint for the TCP relay instead.
        remoteAddr = "sjc2.dora.im";
        remotePort = 8555;
      }
    ];
  };

  networking.firewall.allowedTCPPorts = [ 8556 ];
  networking.firewall.allowedUDPPorts = [ 8556 ];
}
