{
  nixosModules,
  pkgs,
  lib,
  config,
  ...
}:
let
  tyo1Relay = {
    listenPort = config.ports.cu-relay-tyo1;
    remoteAddr = "tyo1.dora.im";
    remotePort = config.ports.proxy-public;
  };
  hkg5Relay = {
    listenPort = config.ports.cu-relay-hkg5;
    remoteAddr = "hkg5.dora.im";
    remotePort = config.ports.proxy-public;
  };
  # The relay module opens its own TCP and UDP listeners.
  otherMappedPorts = [
    config.ports.cu-ssh-forward
    config.ports.tailscale-peer-relay-cu
    50567
    50568
    50569
  ];
in
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ nixosModules.services.networking.dn42.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.services.komari.agent
      nixosModules.services.komari.route-probe-helper
      nixosModules.optimize.minimal
      nixosModules.optimize.anti-balloon
      nixosModules.nextcloud.talk-edge
      # nixosModules.optimize.infini
      # nixosModules.services.derp
      nixosModules.services.haproxy-proxy.relay
      nixosModules.services.cortendesk.relay
    ];

  services.tailscalePeerRelay = {
    port = config.ports.tailscale-peer-relay-cu;
  };
  services.nextcloud-talk-edge = {
    # cu 拥有独立公网 IPv6 地址，仅启用 IPv6 模式（拓扑参数继承自 data.nix）
    enable = true;
    stunServer = "stun.nextcloud.com";
  };

  boot.loader.grub.device = lib.mkForce "nodev";
  boot.loader.grub.devices = lib.mkForce [ "nodev" ];

  # Public TCP/UDP 50560-50569 mapping plan:
  # 50560: SSH management; 50561-50564 and 50566: per-region TCP/UDP relays;
  # 50567: EasyTier bootstrap; 50568: DN42 NAT-T;
  # 50569: alternate HTTPS; UDP 50565: Tailscale peer relay.
  # Keep each provider-mapped port assigned to exactly one service.
  services.kernel-relay = {
    enable = true;
    dnsInterval = "3min";
    ipFamily = "ipv4";
    haproxy.stats = {
      enable = true;
      port = 8404; # Tailscale only
    };
    tcpFamily = "best"; # Default for TCP mappings without balancing.
    raceIPv6Sources = map (a: a.address) config.networking.interfaces.eth0.ipv6.addresses;
    tcpBalancePaths = [
      {
        name = "unicom-v4";
        ipFamily = "ipv4";
        sourceAddress = "10.105.0.56";
      }
      {
        name = "unicom-v6";
        ipFamily = "ipv6";
        sourceAddress = "2408:8207:25b1:2701:6666:16:3efc:9adf";
      }
      {
        name = "mobile-v6";
        ipFamily = "ipv6";
        sourceAddress = "2409:8a00:272a:2361:6666:16:3efc:9adf";
      }
    ];
    udpStreamRelay = {
      enable = true;
      routes = [
        {
          name = "tsubasa_fra0";
          listenPort = 50561;
          remoteAddr = "fra0.dora.im";
          remotePort = config.ports.proxy-public;
        }
        {
          name = "tsubasa_fra1";
          listenPort = 50562;
          remoteAddr = "fra1.dora.im";
          remotePort = config.ports.proxy-public;
        }
        (tyo1Relay // { name = "tsubasa_tyo1"; })
        {
          name = "tsubasa_sjc2";
          listenPort = 50564;
          remoteAddr = "sjc2.dora.im";
          remotePort = config.ports.proxy-public;
        }
        (hkg5Relay // { name = "tsubasa_hkg5"; })
      ];
    };
    dualStackListen = true;
    segmentMetrics = true;
    mappings = [
      {
        listenPort = 50561;
        remoteAddr = "fra0.dora.im";
        remotePort = config.ports.https;
        tcpLoadBalance = "roundrobin";
        protocol = "tcp";
      }
      {
        listenPort = 50562;
        remoteAddr = "fra1.dora.im";
        remotePort = config.ports.https;
        tcpLoadBalance = "roundrobin";
        protocol = "tcp";
      }
      (
        tyo1Relay
        // {
          remotePort = config.ports.https;
          tcpLoadBalance = "roundrobin";
          protocol = "tcp";
        }
      )
      {
        listenPort = 50564;
        remoteAddr = "sjc2.dora.im";
        remotePort = config.ports.https;
        tcpFamily = "ipv4";
        tcpLoadBalance = "roundrobin";
        tcpBalancePathNames = [ "unicom-v4" ];
        protocol = "tcp";
      }
      (
        hkg5Relay
        // {
          remotePort = config.ports.https;
          tcpLoadBalance = "roundrobin";
          protocol = "tcp";
        }
      )
    ];
  };

  services.openssh.ports = [
    config.ports.ssh
    22
  ];
  # environment.isNAT = true;
  environment.isCN = true;

  services.easytierMesh = {
    publicHosts = [
      "cu.dora.im"
      "cuv6.dora.im"
      "cm.dora.im"
      "cmv6.dora.im"
    ];
    protocols = {
      ws.port = 50567;
      quic.port = 50567;
    };
  };
  # ports.derp-stun = lib.mkForce 50568;
  # services.haproxy.proxies.derp.rule = lib.mkForce "Host(`${config.networking.fqdn}`)";
  # ports.turn-stun = lib.mkForce 50568;
  environment.altHTTPS = 50569;

  nix.settings.substituters = lib.mkForce [ "https://mirrors.ustc.edu.cn/nix-channels/store" ];
  environment.systemPackages = with pkgs; [
    kxy-script
    nexttrace # 选项10: 路由追踪
    gawk # OsMutation.sh / nws.sh 用到 gawk
    fio # 磁盘性能测试（yabs 优先用本地 fio，否则自动下载）
    iperf3 # 网络性能测试（yabs 优先用本地 iperf3，否则自动下载）
    virt-what
    xz # 解压 .tar.xz 格式的系统镜像
  ];
  services.dn42 = {
    enable = true;
    ikePort = 500;
    natTPort = 50568; # Provider-mapped public NAT-T port.
  };

  networking.firewall.allowedTCPPorts = otherMappedPorts;
  networking.firewall.allowedUDPPorts = otherMappedPorts;
  environment.networkTune = {
    enable = true;
    bandwidth = 1000; # Mbps 单向
    realBandwidth = 600; # 持续可用带宽
    rtt = 150; # ms，国际线路
    ram = 2048; # MB，可用内存
    cpus = 1; # vCPU 数
    highLoss = true; # 高丢包国际线路
    # fqMaxrate = realBandwidth × 95% = 570，主动整形防令牌桶尾丢包
    # （已是默认公式，此处显式写出便于各主机理解和覆盖）
    fqMaxrate = 590;
  };
}
