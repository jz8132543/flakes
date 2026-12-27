{
  lib,
  nixosModules,
  options,
  config,
  ...
}:
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ nixosModules.services.media.all
    ++ nixosModules.services.ctyun-dashboard.all
    ++ nixosModules.matrix.all
    ++ nixosModules.services.networking.dn42.all
    ++ nixosModules.services.ai.all # AI 服务器全栈：gateway, mcp, companion, openhands
    ++ [
      ./hardware-configuration.nix
      nixosModules.services.komari.agent
      nixosModules.services.komari.route-probe-helper
      nixosModules.services.traefik
      nixosModules.services.koofr.mount
      nixosModules.services.immich
      nixosModules.services.cortendesk.central
      (import nixosModules.services.hydra { PG = "127.0.0.1"; })
      nixosModules.optimize.dev
      nixosModules.optimize.anti-balloon
      nixosModules.optimize.brutal
      nixosModules.services.headscale
      # nixosModules.services.derp
      nixosModules.services.postgres
      nixosModules.services.ntfy
      nixosModules.services.degoog
      (import nixosModules.services.atuin { })
      nixosModules.services.vscode
      # nixosModules.services.ollama
      nixosModules.services.storage.syncthing
      # nixosModules.services.lobechat  # Disabled; chat.dora.im redirects to OpenHands
      nixosModules.services.obsidian-livesync
      nixosModules.services.zotero-sync-server
      # nixosModules.services.reader
      nixosModules.services.tsubasa
      (import nixosModules.services.xray {
        core = "shoes";
        realityServerNames = [
          "speedtest.dora.im"
          "fra0-cu.speedtest.dora.im"
          "fra0-fra1-cu.speedtest.dora.im"
        ];
      })
      nixosModules.services.sub
      nixosModules.services.cookiecloud
      nixosModules.services.moviepilot
      nixosModules.services.homepage.dashboard
      # nixosModules.services.home-assistant
      nixosModules.services.observability.komari
      # nixosModules.services.plex # Replaced by Jellyfin/Infuse stack
      # nixosModules.services.authentik
      # (import nixosModules.services.ebook-sender { })
      # (import nixosModules.services.kindle-sender { })
      (import nixosModules.services.keycloak { PG = "postgres.ts"; })
      # nixosModules.services.grimmory
      # ../../modules/services/mas.nix
      (import nixosModules.services.vaultwarden { PG = "127.0.0.1"; })
      (import nixosModules.services.alist { PG = "127.0.0.1"; })
      # (import nixosModules.services.office { }) # 已由 nextcloud.nix 导入
      (import nixosModules.nextcloud.core { PG = "127.0.0.1"; })
      nixosModules.nextcloud.talk-central
      # Coturn TURN 服务器由 nixosModules.matrix.all 中的 stun.nix 配置，Talk 复用它
      (import nixosModules.services.mastodon { PG = "127.0.0.1"; })
      nixosModules.services.pastebin
      nixosModules.services.linkwarden
      # nixosModules.services.easytier-web
      nixosModules.services.save-restricted-content-bot

      nixosModules.services.tailscale-proxy-pool

      # 📊 监控服务 (alertmanager 已合并到 prometheus, postgres-exporter 已合并到 postgres)
      nixosModules.services.observability.telegraf
      nixosModules.services.observability.monitoring
      nixosModules.services.observability.grafana.service
      nixosModules.services.homepage.machine
      nixosModules.services.adguard-mosdns
    ];

  services.moviepilot.enable = true;
  services.ctyun-dashboard.enable = true;
  services.ai.deepseek-harness.enable = true;
  systemd.services.btrfsBalance.enable = lib.mkForce false;
  systemd.timers.btrfsBalance.enable = lib.mkForce false;
  services.cluster-monitoring.server.publicEndpoints = lib.mkForce (
    lib.filter (
      endpoint:
      !(builtins.elem endpoint [
        "https://search.dora.im"
        "https://reader.dora.im"
        "https://metrics.dora.im"
        "https://api.dora.im"
        "https://photos.dora.im"
      ])
    ) options.services.cluster-monitoring.server.publicEndpoints.default
    ++ [
      "https://ctyun.dora.im/"
      "https://rustdesk.dora.im/"
      "https://api.dora.im/manifest.json"
      "https://metapi.dora.im/"
      "https://monitor.dora.im"
      "https://photos.dora.im/"
      "https://dsh.dora.im/"
    ]
  );
  services.cluster-monitoring.server.exemptedEndpoints =
    options.services.cluster-monitoring.server.exemptedEndpoints.default
    ++ [ "metrics.dora.im" ];
  services.ai.openhands = {
    enable = true;
    aliasDomains = [ "chat.dora.im" ];
    network = {
      enable = true;
      publicInterface = "eth0";
    };
  };
  # services.ai.litellm.enable = true;

  # Local MCP bridges remain available without a central MCP gateway.
  services.ai.mcp.enable = true;
  services.ai.companion = {
    enable = true;
    domain = "persona.dora.im";
    qq = {
      enable = false;
      domain = "bot.dora.im";
    };
  };
  services.new-api = {
    enable = true;
    domain = "metapi.dora.im";
    lobeChat.enable = false;
    oidc = {
      enable = true; # 后续在 Keycloak 创建 Client 并添加 sops 密钥 (new-api/oidc_client_secret) 后取消注释即可
    };
  };
  services.cpa.enable = true;
  services.workbuddy2api-hub.enable = true;
  services.degoog.enable = true;
  services.magpie = {
    enable = true;
    domain = "api.dora.im";
    providersWithoutUpstreamStreaming = [ "api-casa-gpt" ];
  };
  services.easytierMesh.role = "bootstrap";
  services.easytierMesh.web.enable = true;
  services.obsidianLiveSync.enable = true;

  # ── 分布式 Nextcloud Talk HPB 中心控制面 ─────────────────────
  services.nextcloud-talk-central = {
    enable = true;
    natsListen = "0.0.0.0";
    # talk.dora.im（中心节点）没有 Janus MCU，若注册为 Talk 信令服务器，
    # 客户端连上去后无法发起视频通话。禁用后清理脚本会自动从 Nextcloud 中删除它，
    # 用户将被路由到边缘节点（sjc0 或 cu）。
    enableLocalSignaling = false;
  };

  services.tailscale-proxy-pool = {
    enable = true;
    exitNodes = [
      "surface.ts"
      "arx8.ts"
      "shg0.ts"
      "cu.ts"
      # "op13.ts"
    ];

    poolPort = 10080;
  };

  environment.seedbox = {
    enable = true;
    proxyHost = "127.0.0.1";
    proxyPort = 10080;
  };
  environment.networkTune = {
    bandwidth = 2500; # Mbps 单向
    realBandwidth = 2500;
    rtt = 180; # ms，国际线路
    ram = 4096; # MB，可用内存
  };

  services.subscriptionPublisher = {
    enable = true;
    # 区域策略组改用 mihomo-smart 的智能调度，配合各节点的 smartFactor。
    smartGroupType = "smart";
    nodes = [
      {
        name = "fra0";
        server = "fra0";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        transports = [ "tcp" ];
        regions = [ "EU" ];
      }
      {
        name = "fra0-cu";
        server = "cu";
        summaryGroup = "cu";
        port = 50561;
        serverName = "speedtest.dora.im";
        entryBalance = true;
        xPaddingObfsMode = false;
        regions = [ "EU" ];
      }
      {
        name = "fra0-fra1";
        server = "fra1";
        port = 8554;
        xPaddingObfsMode = false;
        regions = [ "EU" ];
      }
      {
        name = "fra1";
        server = "fra1";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        transports = [ "tcp" ];
        regions = [ "EU" ];
      }
      {
        name = "fra1-cu";
        server = "cu";
        summaryGroup = "cu";
        port = 50562;
        serverName = "speedtest.dora.im";
        entryBalance = true;
        xPaddingObfsMode = false;
        regions = [ "EU" ];
      }
      {
        name = "tyo0";
        server = "tyo0";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        regions = [ "JP" ];
      }
      {
        name = "tyo1";
        server = "tyo1";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        regions = [ "JP" ];
      }
      {
        name = "tyo1-cu";
        server = "cu";
        summaryGroup = "cu";
        port = config.ports.cu-relay-tyo1;
        serverName = "speedtest.dora.im";
        entryBalance = true;
        xPaddingObfsMode = false;
        regions = [ "JP" ];
      }
      {
        name = "hkg5";
        server = "hkg5";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        regions = [ "HK" ];
      }
      {
        name = "hkg0";
        server = "hkg0";
        port = config.ports.proxy-public;
        ipFamilies = [ "ipv4" ];
        xPaddingObfsMode = false;
        transports = [ "tcp" ];
        regions = [ "HK" ];
      }
      {
        name = "hkg5-cu";
        server = "cu";
        summaryGroup = "cu";
        port = config.ports.cu-relay-hkg5;
        serverName = "speedtest.dora.im";
        entryBalance = true;
        xPaddingObfsMode = false;
        regions = [ "HK" ];
      }
      {
        name = "sjc0";
        server = "sjc0";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        regions = [ "US" ];
      }
      {
        name = "sjc1";
        server = "sjc1";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        regions = [ "US" ];
        # mihomo-smart policy-priority 系数：仅在策略组 type = "smart" 时生效。
        #   > 1 提高优先级，< 1 降低优先级，不写等价于源码默认值 1.0。
        #   例：sjc0 带宽最好但延迟偏高，给 1.2 让 smart 在权重相近时优先选它；
        #       若想尽量不用某节点，给 0.8（必须为正数，<=0 会被内核拒绝）。
        smartFactor = 1.2;
      }
      {
        name = "sjc2-cu";
        server = "cu";
        summaryGroup = "cu";
        port = 50564;
        serverName = "speedtest.dora.im";
        entryBalance = true;
        xPaddingObfsMode = false;
        regions = [ "US" ];
        smartFactor = 2.0;
      }
      {
        name = "sjc2-sjc1";
        server = "sjc1";
        port = 8556;
        regions = [ "US" ];
        smartFactor = 1.8;
      }
      {
        name = "sjc2";
        server = "sjc2";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        regions = [ "US" ];
      }
      {
        name = "lax0";
        server = "lax0";
        port = config.ports.proxy-public;
        xPaddingObfsMode = false;
        regions = [ "US" ];
        smartFactor = 2.1;
      }
    ];
    entryBalancePaths = [
      {
        name = "cu-v4";
        server = "cu.dora.im";
        ipFamily = "ipv4";
        weight = 2;
        smartFactor = 1.35;
      }
      {
        name = "cm-v4";
        server = "cm.dora.im";
        ipFamily = "ipv4";
      }
      {
        name = "cuv6";
        server = "cuv6.dora.im";
        ipFamily = "ipv6";
      }
      {
        name = "cmv6";
        server = "cmv6.dora.im";
        ipFamily = "ipv6";
      }
    ];
    groups = [
      # UNLOCK 组：排在最前面，优先截获 Meta / Muse 及流媒体
      {
        name = "UNLOCK";
        type = "fallback"; # 默认即 url-test，可省略
        nodes = [
          "sjc2-sjc1"
          "sjc2-cu"
          "fra1-cu"
          "sjc2"
          "fra1"
        ]; # 手动放入机器
        groups = [ "ALL" ]; # 手动放入 US 群组
        # expandGroups = true; # 将 US 展开为具体的 sjc0 机器，在组内进行测速选优
        rules = [
          # 流媒体解锁
          "GEOSITE,category-entertainment,UNLOCK"
          "GEOSITE,category-media,UNLOCK"
          "DOMAIN-SUFFIX,zdf.de,UNLOCK"
          "DOMAIN-SUFFIX,joyn.de,UNLOCK"
          "DOMAIN-SUFFIX,sky.de,UNLOCK"
          "GEOSITE,reddit,UNLOCK"
        ];
      }
    ];
  };

  # 仅为 fra0 配置 4GiB 独立 Swapfile（置于持久化 /var/lib 下，规避 rootfs 每次开机重置）
  # NixOS 的 swap 模块会自动检测 Btrfs 并调用 btrfs filesystem mkswapfile，自动禁用 CoW (chattr +C) 与压缩
  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 4 * 1024;
    }
  ];

  optimize.brutal.enable = false;
}
