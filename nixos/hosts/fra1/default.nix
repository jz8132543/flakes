{
  nixosModules,
  config,
  lib,
  ...
}:
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.services.networking.dn42.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.services.komari.agent
      nixosModules.services.komari.route-probe-helper
      nixosModules.users.tippy-server
      nixosModules.optimize.infini
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      nixosModules.services.tsubasa
      (import nixosModules.services.xray {
        core = "shoes";
        realityServerNames = [
          "speedtest.dora.im"
          "fra1-cu.speedtest.dora.im"
        ];
      })
      nixosModules.services.haproxy-proxy.relay
    ];

  optimize.brutal.enable = false;
  cloud.btrfsCompression = "no";

  # The fra1 system closure exceeds the shared 6 GiB image default.
  disko.devices.disk.main.imageSize = lib.mkForce "10G";

  services.dnsmasq.settings.server = lib.mkBefore [ "10.10.10.10" ];
  # Relay TCP and Tsubasa/UDP to fra0 on separate sockets sharing port 8554.
  services.kernel-relay = {
    enable = true;
    ipFamily = "ipv4";
    udpFallback = "none";
    udpStreamRelay = {
      enable = true;
      routes = [
        {
          name = "tsubasa_fra0";
          listenPort = 8554;
          remoteAddr = "fra0.dora.im";
          remotePort = config.ports.proxy-public;
        }
      ];
    };
    mappings = [
      {
        listenPort = 8554;
        remoteAddr = "fra0.dora.im";
        remotePort = config.ports.proxy-public;
        protocol = "tcp";
        ipFamily = "both";
      }
    ];
  };

  systemd.services.sshd.serviceConfig = {
    CPUWeight = 10000;
    Nice = -10;
    OOMScoreAdjust = -900;
  };

  environment.networkTune = {
    enable = true;
    bandwidth = 500; # Mbps 单向
    realBandwidth = 500;
    rtt = 200; # ms
    ram = 425; # MB，可用内存预算
    cpus = 1; # vCPU 数
    highLoss = true;
    # 禁用 FQ 速率整形墙，配合 BBRv1 的野蛮发包，不受任何人工带宽限制
    fqMaxrate = 0;
  };
}
