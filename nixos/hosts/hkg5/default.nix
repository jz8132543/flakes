{ nixosModules, ... }:
let
  server = import ../../profiles/server.nix nixosModules;
in
{
  imports =
    server.base
    ++ [ ./hardware-configuration.nix ]
    ++ server.minimalExt4Edge
    ++ [
      # ../../modules/optimize/disk-reliability.nix
      # nixosModules.services.derp
      server.proxiedXray
      nixosModules.nextcloud.talk-edge
    ];

  # ── 分布式 Nextcloud Talk HPB 边缘数据/信令面 ────────────────
  services.nextcloud-talk-edge = {
    enable = true;
  };

  # ── 350MB 超小内存节点：开机内核级物理内存着色（0 运行期内存开销）──
  services.anti-balloon = {
    bootMemtest = true;
  };

  boot.kernelParams = server.consoleParams;

  environment.networkTune = {
    enable = true;
    bandwidth = 700; # 手动输入
    realBandwidth = 500;
    rtt = 60; # ms，国际线路
    ram = 350; # MB，可用内存
    cpus = 1; # vCPU 数
    highLoss = true; # 高丢包国际线路
  };
}
