{
  nixosModules,
  lib,
  ...
}:
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.services.komari.agent
      nixosModules.services.komari.route-probe-helper
      ./infected-filesystems.nix
      nixosModules.optimize.infini
      nixosModules.optimize.ext4
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      nixosModules.services.traefik
      # nixosModules.services.derp
      nixosModules.services.tsubasa
      (import nixosModules.services.xray { core = "shoes"; })
    ];

  optimize.brutal.enable = false;

  # Shoes needs the wildcard certificate even though infini disables web servers and ACME.
  systemd.services.acme-order-renew-main.enable = lib.mkOverride 40 true;
  systemd.timers.acme-renew-main.enable = lib.mkOverride 40 true;
  boot.loader.grub.configurationLimit = lib.mkOverride 40 3;

  networking.useNetworkd = true;
  systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.Name = "e*";
      address = [
        "13.141.79.159/24"
        "2a12:4041:7:1dd::a/48"
      ];
      routes = [
        { Gateway = "13.141.79.1"; }
        {
          Gateway = "2a12:4041:7::1";
          GatewayOnLink = true;
        }
      ];
    };
  };

  boot.kernelParams = [
    "console=ttyS0"
    "console=tty0"
  ];

  environment.networkTune = {
    enable = true;
    bandwidth = 500; # Mbps 单向
    realBandwidth = 500;
    rtt = 200; # ms
    ram = 250; # MB，预留内存给 Shoes
    cpus = 1; # vCPU 数
    highLoss = true;
    # 禁用 FQ 速率整形墙，配合 BBRv1 的野蛮发包，不受任何人工带宽限制
    fqMaxrate = 0;

    # 强制使用内核原生的 bbr (即 BBRv1，因为我们在 LTS 内核上)，
    # 绕开可能加载失败的 out-of-tree 模块
    cca = "bbr";
  };

  # tyo1 单核 CPU 护栏：让渡 CPU 给用户态的 Shoes 加解密
  boot.kernel.sysctl = {
    # 适当放开 NAPI 批处理窗口，CPU目前依然充裕（空闲>90%）
    "net.core.netdev_budget" = lib.mkOverride 60 300;
    "net.core.netdev_budget_usecs" = lib.mkOverride 60 12000;
    "net.core.dev_weight" = lib.mkOverride 60 128;

    # 禁用 busy-poll，释放 CPU 给 Shoes
    "net.core.busy_poll" = lib.mkOverride 60 0;
    "net.core.busy_read" = lib.mkOverride 60 0;

    # 放大单连接发送积压。限制太死会导致单流最高测速上不去。
    "net.core.rps_sock_flow_entries" = lib.mkOverride 60 32768;
    "net.ipv4.tcp_limit_output_bytes" = lib.mkOverride 60 1048576;
  };
}
