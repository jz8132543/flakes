{
  config,
  lib,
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
      nixosModules.services.komari.agent
      nixosModules.services.komari.route-probe-helper
      nixosModules.optimize.minimal
      nixosModules.optimize.ext4
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      # ../../modules/optimize/disk-reliability.nix
      nixosModules.services.traefik
      # nixosModules.services.derp
      nixosModules.services.tsubasa
      (import nixosModules.services.xray { core = "shoes"; })
      nixosModules.nextcloud.talk-edge
    ];

  optimize.brutal.enable = false;

  # ── 分布式 Nextcloud Talk HPB 边缘数据/信令面 ────────────────
  services.nextcloud-talk-edge = {
    enable = true;
    edgePublicIp = (lib.head config.networking.interfaces.eth0.ipv4.addresses).address;
  };

  # The pinned kernel is outside the audited versions for the anti-balloon backend.
  services.anti-balloon = {
    memoryFiller = false;
    kernel.enable = false;
  };

  # Host CPU steal caused a 5-minute activation timeout after only ~4s of CPU.
  systemd.services.home-manager-tippy.serviceConfig.TimeoutStartSec = lib.mkForce "15min";

  environment.networkTune = {
    enable = true;
    bandwidth = 100; # 手动输入
    realBandwidth = 100;
    rtt = 100; # ms，国际线路
    ram = 973; # MiB，远端实测
    cpus = 1;
    highLoss = true; # 高丢包国际线路
  };
}
