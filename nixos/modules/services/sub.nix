{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.subscriptionPublisher;
  domain = config.networking.domain;
  proxyPublicTcp = config.services.mihomo.routing.proxyPublicSsh or false;
  sshPorts = lib.unique (
    [
      22
      (config.ports.ssh or 1022)
    ]
    ++ lib.filter (p: p != 80 && p != 443) (
      lib.mapAttrsToList (_: h: h.port) (config.programs.ssh.customHosts or { })
    )
  );
  subscriptionPathToken = config.sops.placeholder."xray/subscription_path_token";

  # 从 server 字段提取主机名标识符（如 "fra0.dora.im" -> "fra0", "fra0" -> "fra0"）
  serverHost = server: lib.head (lib.splitString "." server);

  # 从主机名或 server 字段提取区域标识（如 "tyo0" -> "TYO", "fra0" -> "FRA", "hkg5" -> "HKG"）
  extractRegion =
    server:
    let
      base = serverHost server;
      matched = builtins.match "^([a-zA-Z]+)[0-9].*" base;
    in
    lib.toUpper (if matched != null then builtins.head matched else base);

  getNodeRegions =
    node: if node.regions != [ ] then node.regions else [ (extractRegion node.server) ];

  # 动态提取并去重的 regionNames 列表（无需手动硬编码）
  regionNames = lib.unique (lib.concatMap getNodeRegions cfg.nodes);

  publicServer = server: if lib.hasInfix "." server then server else "${server}.${domain}";
  nodeServerName =
    node: if (node.serverName or null) == null then cfg.serverName else node.serverName;
  formatFactor =
    factor:
    let
      text = toString factor;
      strip =
        value:
        if lib.hasInfix "." value && lib.hasSuffix "0" value then
          strip (lib.removeSuffix "0" value)
        else
          value;
      stripped = if lib.hasInfix "e" text then text else strip text;
    in
    if lib.hasSuffix "." stripped then lib.removeSuffix "." stripped else stripped;

  ingressVariants =
    node:
    if !(node.entryBalance or false) then
      [
        (
          node
          // {
            ingressPath = null;
            ingressWeight = 1;
            ingressSmartFactor = null;
          }
        )
      ]
    else
      map (
        path:
        node
        // {
          name = "${node.name}-${path.name}";
          inherit (path) server;
          ingressPath = path.name;
          ingressWeight = path.weight or 1;
          ingressSmartFactor = path.smartFactor or null;
          ingressIpFamily = path.ipFamily or "ipv4";
          entryBalance = false;
        }
      ) (cfg.entryBalancePaths or [ ]);

  transportVariants =
    node:
    let
      nodeType = node.type or "vless";
      transports =
        if nodeType == "hysteria2" || nodeType == "tsubasa" then
          [ "udp" ]
        else if nodeType == "ss" then
          [ "tcp" ]
        else
          (if (node.transports or null) == null then cfg.transports else node.transports);
      families =
        if node.ingressPath != null then
          [ null ]
        else
          (node.ipFamilies or [
            "ipv4"
            "ipv6"
          ]
          );
    in
    lib.concatMap (
      transport:
      map (
        family:
        node
        // {
          name =
            if node.ingressPath != null then
              "${node.name}-${transport}-leaf"
            else
              "${node.name}-${transport}-${family}";
          clientTransport = transport;
          ipFamilyVariant = if node.ingressPath != null then node.ingressIpFamily else family;
        }
      ) families
    ) transports;

  expandedNodes = lib.concatMap (
    node: lib.concatMap transportVariants (ingressVariants node)
  ) cfg.nodes;

  mkLoadBalanceGroup = name: proxies: {
    inherit name proxies;
    type = "load-balance";
    strategy = "round-robin";
    url = cfg.healthCheckUrl;
    interval = 300;
    hidden = true;
    visibility = "intermediate";
  };

  mkSmartGroup =
    name: members: factors: hidden:
    let
      priority = lib.concatStringsSep ";" (
        map (member: "${member}:${formatFactor factors.${member}}") members
      );
    in
    {
      inherit name;
      proxies = members;
      type = cfg.smartGroupType;
      url = cfg.healthCheckUrl;
      interval = 30;
      tolerance = 20;
      inherit hidden;
      visibility = if hidden then "intermediate" else "primary";
      _mihomoSmartPolicyPriority = priority;
    }
    // lib.optionalAttrs (cfg.smartGroupType == "smart") {
      prefer-asn = cfg.smartLearning.preferASN;
      uselightgbm = cfg.smartLearning.useLightGBM;
      policy-priority = priority;
    };

  transportGroupName =
    node: ingressPath: transport:
    if ingressPath == null then
      "${node.name}-${transport}"
    else
      "${node.name}-${ingressPath}-${transport}";

  nodeTransportGroups =
    node:
    let
      leaves = lib.concatMap transportVariants (ingressVariants node);
      transports = lib.unique (map (variant: variant.clientTransport) leaves);
      direct = !(node.entryBalance or false);
      ingressPaths = lib.unique (
        map (variant: variant.ingressPath) (lib.filter (variant: variant.ingressPath != null) leaves)
      );
      groupFor =
        ingressPath: transport:
        let
          groupName = transportGroupName node ingressPath transport;
          members = map (variant: variant.name) (
            lib.filter (
              variant:
              variant.clientTransport == transport
              && (if ingressPath == null then variant.ingressPath == null else variant.ingressPath == ingressPath)
            ) leaves
          );
        in
        mkSmartGroup groupName members (lib.genAttrs members (_: 1.0)) true;
      ingressGroup =
        ingressPath:
        let
          members = map (transport: transportGroupName node ingressPath transport) transports;
          factors = lib.genAttrs members (
            member:
            let
              transport = lib.removePrefix "${node.name}-${ingressPath}-" member;
            in
            cfg.transportWeights.${transport}
          );
        in
        mkSmartGroup "${node.name}-${ingressPath}" members factors true;
      logicalMembers =
        if direct then
          map (transport: transportGroupName node null transport) transports
        else
          map (path: "${node.name}-${path}") ingressPaths;
      fairMembers = map (transport: transportGroupName node null transport) transports;
      logicalFactors = lib.genAttrs logicalMembers (
        member:
        if direct then
          let
            transport = lib.removePrefix "${node.name}-" member;
          in
          cfg.transportWeights.${transport}
        else
          let
            pathName = lib.removePrefix "${node.name}-" member;
            path = lib.findFirst (entry: entry.name == pathName) null cfg.entryBalancePaths;
          in
          (if path == null then 1.0 else (path.weight or 1))
          * (
            if path == null || !(path ? smartFactor) || path.smartFactor == null then 1.0 else path.smartFactor
          )
      );
      transportFairGroups = map (
        transport:
        let
          groupName = transportGroupName node null transport;
          leavesForTransport = map (variant: variant.name) (
            lib.filter (variant: variant.clientTransport == transport) leaves
          );
        in
        mkLoadBalanceGroup "${groupName}-FAIR" leavesForTransport
      ) transports;
      autoGroup = {
        name = "${node.name}-AUTO";
        type = "url-test";
        hidden = true;
        visibility = "intermediate";
        url = cfg.healthCheckUrl;
        interval = 300;
        tolerance = 20;
        proxies = map (variant: variant.name) leaves;
      };
    in
    if direct then
      (map (groupFor null) transports)
      ++ [
        (mkSmartGroup node.name logicalMembers logicalFactors true)
        (
          (mkLoadBalanceGroup "${node.name}-FAIR" fairMembers)
          // {
            hidden = true;
            visibility = "intermediate";
          }
        )
      ]
      ++ transportFairGroups
      ++ [ autoGroup ]
    else
      lib.concatMap (path: map (groupFor path) transports ++ [ (ingressGroup path) ]) ingressPaths
      ++ (map (
        transport:
        mkLoadBalanceGroup (transportGroupName node null transport) (
          map (path: transportGroupName node path transport) ingressPaths
        )
      ) transports)
      ++ [
        (mkSmartGroup node.name logicalMembers logicalFactors true)
        (
          (mkLoadBalanceGroup "${node.name}-FAIR" fairMembers)
          // {
            hidden = true;
            visibility = "intermediate";
          }
        )
      ]
      ++ transportFairGroups
      ++ [ autoGroup ];

  generatedNodeGroups = lib.concatMap nodeTransportGroups cfg.nodes;

  # Expand each logical server into VLESS/XHTTP and Hysteria2/QUIC leaves.
  mkPublicNode =
    node:
    let
      server = publicServer node.server;
      serverName = nodeServerName node;
      nodeType =
        if (node.type or "") == "tsubasa" then
          "tsubasa"
        else if node.clientTransport == "udp" then
          "hysteria2"
        else
          node.type or "vless";
      addressFamily = node.ipFamilyVariant or null;
      vlessBase = {
        inherit (node) name port;
        type = "vless";
        inherit server;
        uuid = config.sops.placeholder."xray/uuid";
        network = cfg.transport;
        tls = true;
        udp = false;
        servername = serverName;
        reality-opts = {
          public-key = config.sops.placeholder."xray/public_key";
          short-id = config.sops.placeholder."xray/short_id";
          support-x25519mlkem768 = true;
        };
        client-fingerprint = "chrome";
      };
      xhttpOptions = {
        path = node.xhttpPath or cfg.xhttpPath;
        host = serverName;
        mode = cfg.xhttpMode;
        x-padding-bytes = cfg.xhttpExtra.xPaddingBytes;
        x-padding-obfs-mode =
          if node.xPaddingObfsMode == null then cfg.xhttpExtra.xPaddingObfsMode else node.xPaddingObfsMode;
        x-padding-placement = cfg.xhttpExtra.xPaddingPlacement;
        x-padding-header = cfg.xhttpExtra.xPaddingHeader;
        x-padding-method = cfg.xhttpExtra.xPaddingMethod;
        reuse-settings = {
          max-connections = cfg.xhttpXmux.maxConnections;
          h-max-request-times = cfg.xhttpXmux.hMaxRequestTimes;
          h-max-reusable-secs = cfg.xhttpXmux.hMaxReusableSecs;
          h-keep-alive-period = cfg.xhttpXmux.hKeepAlivePeriod;
        };
        uplink-chunk-size = cfg.xhttpUplinkChunkSize;
        sc-max-each-post-bytes = cfg.xhttpScMaxEachPostBytes;
        sc-min-posts-interval-ms = cfg.xhttpScMinPostsIntervalMs;
      };
    in
    if nodeType == "ss" then
      {
        inherit (node) name port;
        inherit server;
        type = "ss";
        cipher = node.cipher or "2022-blake3-aes-128-gcm";
        password = if node.password != null then node.password else config.sops.placeholder."xray/uuid";
        udp = true;
      }
      // lib.optionalAttrs (addressFamily != null) {
        "ip-version" = addressFamily;
      }
    else if nodeType == "tsubasa" then
      {
        inherit (node) name port;
        inherit server;
        type = "tsubasa";
        password = config.sops.placeholder."proxy/passwd";
        udp = true;
        paths = 1;
        mtu = 1452;
        fec = true;
        obfs = false;
      }
      // lib.optionalAttrs (addressFamily != null) {
        "ip-version" = addressFamily;
      }
    else if nodeType == "hysteria2" then
      {
        inherit (node) name port;
        inherit server;
        type = "hysteria2";
        password = config.sops.placeholder."proxy/passwd";
        sni = serverName;
      }
      // lib.optionalAttrs (addressFamily != null) {
        "ip-version" = addressFamily;
      }
    else
      vlessBase
      // lib.optionalAttrs (cfg.transport == "tcp") {
        flow = "xtls-rprx-vision";
      }
      // lib.optionalAttrs (cfg.transport == "xhttp") {
        xhttp-opts = xhttpOptions;
      }
      // lib.optionalAttrs (addressFamily != null) {
        "ip-version" = addressFamily;
      };

  publicNodes = map mkPublicNode expandedNodes;
  summaryGroupNames = lib.unique (
    lib.filter (name: name != null) (map (node: node.summaryGroup or null) cfg.nodes)
  );
  summaryGroupMembers =
    name: map (node: node.name) (lib.filter (node: (node.summaryGroup or null) == name) cfg.nodes);
  publicNodeNames =
    map (node: node.name) (lib.filter (node: (node.summaryGroup or null) == null) cfg.nodes)
    ++ summaryGroupNames;
  regionNodeNames =
    region:
    map (node: node.name) (lib.filter (node: builtins.elem region (getNodeRegions node)) cfg.nodes);
  summaryGroupDefs = map (
    name:
    mkSchedulableGroup {
      inherit name;
      groupType = "smart";
      proxies = summaryGroupMembers name;
    }
  ) summaryGroupNames;

  # 区域策略组：针对每个 Region 生成 <REGION>
  # 始终使用 url-test：主文档必须保持上游 mihomo 可解析。smart 类型只在
  # mihomoSmartConfig 中由 smartGroupType 决定是否替换。
  mkPublicRegionGroup =
    region:
    mkSchedulableGroup {
      name = region;
      groupType = "url-test";
      proxies = regionNodeNames region;
    };

  publicRegionGroups = lib.filter (g: g.proxies != [ ]) (map mkPublicRegionGroup regionNames);

  allRegionGroupNames = map (g: g.name) publicRegionGroups;

  # 通用成员解析函数：
  # nodes: 手动指定的节点名列表（按用户传入顺序排在前面）
  # groups: 手动指定的群组名列表（支持引用策略组名如 UNLOCK、地区名如 JP，以及 "!HK" 排除语法）
  # expandGroups: 是否将群组展开为其所包含的底层节点
  resolveMembers =
    {
      nodes ? [ ],
      groups ? [ ],
      expandGroups ? false,
    }:
    let
      resolvedGroupNames = lib.concatMap (
        g:
        if lib.hasPrefix "!" g then
          let
            excluded = lib.removePrefix "!" g;
          in
          lib.filter (r: r != excluded) allRegionGroupNames
        else
          [ g ]
      ) groups;

      expandedNodeNames =
        if expandGroups then
          lib.concatMap (
            g:
            if g == "ALL" then
              publicNodeNames
            else if g == "PUBLIC-ONLY" then
              publicNodeNames
            else if builtins.elem g regionNames then
              regionNodeNames g
            else
              [ g ]
          ) resolvedGroupNames
        else
          resolvedGroupNames;
    in
    lib.unique (nodes ++ expandedNodeNames);

  mkUserGroup =
    g:
    let
      resolvedProxies =
        if g.proxies != [ ] then
          g.proxies
        else
          resolveMembers {
            inherit (g) nodes groups expandGroups;
          };
    in
    if resolvedProxies == [ ] then
      null
    else
      {
        inherit (g) name type;
        proxies = resolvedProxies;
      }
      //
        lib.optionalAttrs
          (builtins.elem g.type [
            "url-test"
            "fallback"
            "load-balance"
          ])
          {
            inherit (g) url interval;
          }
      //
        lib.optionalAttrs
          (builtins.elem g.type [
            "url-test"
            "load-balance"
          ])
          {
            inherit (g) tolerance;
          }
      // lib.optionalAttrs (g.type == "load-balance") {
        inherit (g) strategy;
      }
      // lib.optionalAttrs (g.type == "smart") {
        # 仅当组内至少一个节点声明了系数时才下发该键。
        policy-priority = mkPolicyPriority resolvedProxies;
        prefer-asn = cfg.smartLearning.preferASN;
        uselightgbm = cfg.smartLearning.useLightGBM;
      }
      // lib.optionalAttrs (g.type == "smart" && cfg.smartLearning.collectData) {
        collectdata = true;
      };

  userGroupDefs = lib.filter (g: g != null) (map mkUserGroup cfg.groups);
  userGroupRules = lib.concatMap (g: g.rules) cfg.groups;

  # mihomo-smart 的 policy-priority 系数。
  # 源码依据 (vernesong/mihomo adapter/outboundgroup/smart.go)：
  #   - getPriorityFactor() 未命中任何规则时返回 1.0，因此不下发即等价于 1
  #   - 排序比较先看 factor：`a.factor > b.factor`，即 **系数越大越优先**
  #   - 系数必须是正数，<=0 会被拒绝并回退到 1.0
  #   - pattern 优先按 regexp2 正则匹配，失败则退化为子串包含
  # 因此：>1 提高优先级，<1 降低优先级，不写就是 1。
  mkPolicyPriority =
    members:
    let
      # Nix 的 toString 会把 1.2 渲染成 "1.200000"；内核用 ParseFloat 解析，
      # 两种写法等价，但去掉小数部分尾随的 0 更易读。
      # 注意不能把 "0" 整个吃掉，因此只在含小数点时 strip。
      fmtFactor =
        f:
        let
          text = toString f;
          strip = s: if lib.hasInfix "." s && lib.hasSuffix "0" s then strip (lib.removeSuffix "0" s) else s;
        in
        if lib.hasInfix "e" text then text else strip text;
    in
    lib.concatStringsSep ";" (
      lib.filter (s: s != "") (
        map (node: if node.smartFactor == null then "" else "${node.name}:${fmtFactor node.smartFactor}") (
          lib.filter (node: builtins.elem node.name members) cfg.nodes
        )
      )
    );

  # 智能策略组：type 由调用方指定（url-test 或 smart），smart 时附带
  # policy-priority。其余参数与原有 url-test 组保持一致。
  mkSchedulableGroup =
    {
      name,
      proxies,
      groupType ? "url-test",
      interval ? 300,
      tolerance ? 20,
    }:
    {
      inherit name proxies;
      type = groupType;
      url = cfg.healthCheckUrl;
      inherit interval tolerance;
    }
    // lib.optionalAttrs (groupType == "smart") {
      policy-priority = mkPolicyPriority proxies;
      prefer-asn = cfg.smartLearning.preferASN;
      uselightgbm = cfg.smartLearning.useLightGBM;
    }
    // lib.optionalAttrs (groupType == "smart" && cfg.smartLearning.collectData) {
      collectdata = true;
    };

  # 汇总策略组
  summaryGroups = [
    {
      name = "ALL";
      type = "url-test";
      url = cfg.healthCheckUrl;
      interval = 300;
      tolerance = 20;
      proxies = publicNodeNames;
    }
  ];

  proxySelectGroup = {
    name = "PROXY";
    type = "select";
    proxies = [
      "ALL"
    ]
    ++ summaryGroupNames
    ++ (map (group: group.name) userGroupDefs)
    ++ allRegionGroupNames;
  };

  globalGroup = {
    name = "GLOBAL";
    type = "select";
    proxies = [
      "PROXY"
      "DIRECT"
    ];
  };

  # Visible order is intentional: primary selector, summaries, ALL, regions,
  # user groups, and GLOBAL last.
  proxyGroupDefs = [
    proxySelectGroup
  ]
  ++ summaryGroupDefs
  ++ summaryGroups
  ++ publicRegionGroups
  ++ userGroupDefs
  ++ generatedNodeGroups
  ++ [ globalGroup ];

  mihomoConfig = {
    mixed-port = 7890;
    mode = "Rule";
    log-level = "silent";
    allow-lan = true;
    bind-address = "0.0.0.0";
    ipv6 = true;
    udp = true;
    unified-delay = true;
    tcp-concurrent = true;
    find-process-mode = "always";
    external-controller = "0.0.0.0:9090";
    external-ui = "./dashboard";
    redir-port = 9797;
    tproxy-port = 9898;
    secret = config.sops.placeholder.password;

    # Linux 策略路由防火墙标记 (fwmark)：
    # 所有 Mihomo 出站 socket（包括 DIRECT 直连及节点健康检查）均携带 fwmark 1，
    # 结合 route_output 打标与 priority 8995 防回环绝缘墙，确保直连流量直接查 main 表，
    # 彻底越过 TUN 的 table 2022，根除本地 DIRECT 流量环路回流死锁。
    # routing-mark = 1;

    proxies = publicNodes;

    # Ordinary Mihomo does not know the mihomo-smart-only internal priority marker.
    proxy-groups = map (
      group:
      lib.removeAttrs group [
        "_mihomoSmartPolicyPriority"
        "visibility"
      ]
      // lib.optionalAttrs ((group.visibility or null) == "intermediate") {
        hidden = true;
      }
    ) proxyGroupDefs;

    rules = [
      # 绕过本机的 microsocks / sing-box 代理，防止循环或被 mihomo 捕获导致 IP 变成节点 IP
      "UID,999,DIRECT"
      "PROCESS-NAME,microsocks,DIRECT"
      "PROCESS-NAME,sing-box,DIRECT"

      # 防环路与直连放行：IPsec/IKE (charon) 与 BIRD 路由守护进程
      "PROCESS-NAME,charon,DIRECT"
      "PROCESS-NAME,charon-systemd,DIRECT"
      "PROCESS-NAME,bird,DIRECT"
    ]
    # 放行 IPsec 协商与 Babel IGP (6696) 端口
    ++ (map (p: "DST-PORT,${toString p},DIRECT") (
      config.services.dn42.allClusterTunnelPorts or [
        500
        4500
      ]
    ))
    ++ [
      "DST-PORT,6696,DIRECT"
    ]
    ++ lib.optionals (!proxyPublicTcp) [
      "DST-PORT,22,DIRECT"
      "DST-PORT,1022,DIRECT"
    ]
    ++ [
      # 私网内网段直连，交由内核路由表处理，绝不进代理环路
      "IP-CIDR,172.20.0.0/14,DIRECT,no-resolve"
      "IP-CIDR,172.31.0.0/16,DIRECT,no-resolve"
      "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve"
      "IP-CIDR,fd00::/8,DIRECT,no-resolve"
    ]
    ++ lib.optionals proxyPublicTcp (
      [
        # Resolve private destinations before the public SSH/domain overrides.
        "GEOSITE,private,DIRECT"
        "GEOIP,private,DIRECT"
        "IP-CIDR,100.64.0.0/10,DIRECT,no-resolve"
        "IP-CIDR,fc00::/7,DIRECT,no-resolve"
        "DOMAIN-SUFFIX,ts,DIRECT"
        "DOMAIN-SUFFIX,et,DIRECT"
      ]
      # Keep domestic SSH direct (including non-standard custom ports).
      ++ map (p: "AND,((NETWORK,TCP),(DST-PORT,${toString p}),(GEOIP,CN)),DIRECT") sshPorts
      ++ map (p: "AND,((NETWORK,TCP),(DST-PORT,${toString p})),PROXY") sshPorts
    )
    ++ [
      # PT 与特殊业务直连
      "DOMAIN-KEYWORD,m-team,DIRECT"
      "DOMAIN-SUFFIX,m-team.cc,DIRECT"
      "DOMAIN-SUFFIX,m-team.io,DIRECT"
      "DOMAIN-SUFFIX,manfuz.co,DIRECT"
      "DOMAIN-SUFFIX,cloudflare.com,DIRECT"
      "DOMAIN-SUFFIX,nsupdate.info,DIRECT"
      "DOMAIN-SUFFIX,dora.im,DIRECT"
      "DOMAIN-SUFFIX,kxy.ovh,DIRECT"

      # Location lookups must see the local public IP, not the proxy exit.
      "DOMAIN,api.noctalia.dev,DIRECT"
      "DOMAIN,api.beacondb.net,DIRECT"
      "DOMAIN,ipwho.is,DIRECT"
      "DOMAIN,api.open-meteo.com,DIRECT"
      "DOMAIN,tilecache.rainviewer.com,DIRECT"
      "DOMAIN,invite.linuxdo.org,DIRECT"

      # 拦截广告
      "GEOSITE,category-ads-all,REJECT"
      "GEOIP,ad,REJECT,no-resolve"

      # 局域网直连，防误伤
      "GEOSITE,private,DIRECT"
      "GEOIP,private,DIRECT,no-resolve"

      # 阻断海外 QUIC (UDP 443)，强降 TCP 防视频断流
      "AND,((NETWORK,UDP),(DST-PORT,443),(OR,((GEOSITE,geolocation-!cn),(NOT,((GEOIP,cn)))))),REJECT"
    ]
    ++ userGroupRules
    ++ (
      if userGroupRules == [ ] then
        [
          "GEOSITE,openai,PROXY"
          "GEOSITE,anthropic,PROXY"
          "GEOSITE,google-gemini,PROXY"
          "GEOSITE,netflix,PROXY"
        ]
      else
        [ ]
    )
    ++ [
      # 国外域名与非国内 IP，全走代理（当 PROXY 选 DIRECT 时，全部交由内核 L3 路由表按国家就近加速或走 eth0）
      "GEOSITE,geolocation-!cn,PROXY"
      "AND,((NOT,((GEOIP,cn))),(NOT,((GEOIP,private)))),PROXY"
      "GEOSITE,google,PROXY"

      # 已知国内域名与 IP，全部直连
      "GEOSITE,cn,DIRECT"
      "GEOIP,cn,DIRECT"

      # 兜底代理
      "MATCH,PROXY"
    ];

    dns = {
      enable = true;
      listen = "0.0.0.0:1053";
      ipv6 = true;
      prefer-ipv4 = true;

      enhanced-mode = "redir-host";
      default-nameserver = [
        "https://1.12.12.12/dns-query"
        "https://223.5.5.5/dns-query"
        "https://119.29.29.29/dns-query"
      ];
      nameserver = [
        "https://1.1.1.1/dns-query#PROXY"
        "https://8.8.8.8/dns-query#PROXY"
      ];
      nameserver-policy = {
        # "+.et" = "udp://100.100.100.101#EasyTier-Socks";
        "+.${domain}" = [
          "https://1.1.1.1/dns-query#PROXY"
          "https://1.12.12.12/dns-query"
          "https://223.5.5.5/dns-query"
          "https://119.29.29.29/dns-query"
        ];
        "+.ts" = [
          "100.100.100.100:53"
        ];
        "geosite:cn,apple,private,steam,onedrive" = [
          "https://1.12.12.12/dns-query"
          "https://223.5.5.5/dns-query"
          "https://119.29.29.29/dns-query"
        ];
      };
    };

    tun = {
      enable = true;
      device = "Meta";
      stack = "system";
      auto-redirect = true;
      auto-route = true;
      # 必须设为 false：否则 Mihomo 会将所有代理出站强制绑定 (SO_BINDTODEVICE) 到默认网关物理网卡 (如 Wi-Fi/eth0)，
      # 从而直接绕过内核路由表，导致发往内网 SOCKS5 节点的包被错误扔给家用路由器丢弃
      auto-detect-interface = false;
      inet4_route_address = [
        "0.0.0.0/1"
        "128.0.0.0/1"
      ];
      inet6_route_address = [
        "::/1"
        "8000::/1"
      ];
      exclude-interface = [
        "tailscale0"
        "easytier0"
        "dn42"
        "dn42x-+"
        "xfrm+"
        "corplink"
      ];
      # This is a cross-platform subscription. Root modules such as Box manage
      # UID filters per device; publishing a NixOS-specific UID can conflict
      # with their startup-time TUN UID rewrite.
      route-exclude-address = [
        "100.64.0.0/10"
        "100.42.0.0/10"
        # Keep EasyTier's overlay subnet out of Mihomo's TUN.
        "10.100.0.0/24"
        # Keep overlay subnets out of Mihomo's TUN.
        "172.20.0.0/14"
        "172.31.0.0/16"
        "10.0.0.0/8"
        "fd00::/8"
        # 豁免国内公共 DNS IP，避免自解析查询被 TUN 捕获，保障直连极速解析
        "223.5.5.5/32"
        "223.6.6.6/32"
        "119.29.29.29/32"
        "1.12.12.12/32"
        "180.76.76.76/32"
        "114.114.114.114/32"
      ];
    };

    sniffer = {
      enable = true;
      sniff = {
        TLS = {
          ports = [ 443 ];
        };
        HTTP = {
          ports = [ 80 ];
        };
      };
      skip-domain = [
        "*.${domain}"
        "*.ts"
        "*.et"
      ];
    };

    geodata = {
      mode = true;
      loader = "memcache";
    };

    geox-url = {
      geosite = "https://fastly.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@release/geosite.dat";
      geoip = "https://fastly.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@release/geoip.dat";
      mmdb = "https://fastly.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@release/country.mmdb";
      # prefer-asn 依赖 ASN.mmdb；缺失时 smart 只能按目标域名维度学习。
      asn = "https://fastly.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@release/GeoLite2-ASN.mmdb";
    };
  };
  yamlFormat = pkgs.formats.yaml { };

  validateMihomoYaml =
    name: package: source:
    if (source.type or null) != "derivation" then
      source
    else
      let
        validationConfig =
          pkgs.runCommand "${name}-validation-config.yaml"
            {
              nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.pyyaml ])) ];
            }
            ''
              python3 - "${source}" "$out" <<'PY'
              import sys
              import yaml

              with open(sys.argv[1], encoding="utf-8") as stream:
                  config = yaml.safe_load(stream)
              config["secret"] = "build-only-mihomo-password"
              if ${if package == pkgs.meow-rs then "False" else "True"}:
                  config["geo-auto-update"] = False
                  config["lgbm-auto-update"] = False
              for proxy in config.get("proxies", []):
                  if proxy.get("type") == "vless":
                      proxy["uuid"] = "12345678-1234-1234-1234-123456789abc"
                      reality = proxy.setdefault("reality-opts", {})
                      reality["public-key"] = "A" * 43
                      reality["short-id"] = "0123456789abcdef"
                  elif proxy.get("type") == "ss":
                      proxy["password"] = "build-only-mihomo-password"
              with open(sys.argv[2], "w", encoding="utf-8") as stream:
                  yaml.safe_dump(config, stream, allow_unicode=True, sort_keys=False)
              PY
            '';
      in
      pkgs.runCommand "${name}-validated" { } ''
        mkdir -p "$TMPDIR/data"
        ln -s ${pkgs.v2ray-geoip}/share/v2ray/geoip.dat "$TMPDIR/data/GeoIP.dat"
        ln -s ${pkgs.v2ray-domain-list-community}/share/v2ray/geosite.dat "$TMPDIR/data/GeoSite.dat"
        ${lib.optionalString (package == pkgs.meow-rs) ''
          ln -s ${pkgs.v2ray-domain-list-community}/share/v2ray/geosite.dat "$TMPDIR/data/geosite.dat"
        ''}
        ln -s ${pkgs.dbip-country-lite.mmdb} "$TMPDIR/data/Country.mmdb"
        ${lib.getExe package} -t -d "$TMPDIR/data" -f "${validationConfig}" >&2
        cp "${source}" "$out"
      '';

  mihomoMainConfig = mihomoConfig // {
    proxy-groups = map (
      group:
      let
        groupWithVisibility =
          lib.removeAttrs group [ "visibility" ]
          // lib.optionalAttrs ((group.visibility or null) == "intermediate") {
            hidden = true;
          };
      in
      if (group.type or "") == "smart" then
        (lib.removeAttrs groupWithVisibility [
          "policy-priority"
          "prefer-asn"
          "uselightgbm"
          "collectdata"
        ])
        // {
          type = "url-test";
        }
      else
        groupWithVisibility
    ) mihomoConfig.proxy-groups;
  };

  mihomoYamlFile = validateMihomoYaml "mihomo.yaml" pkgs.mihomo (
    yamlFormat.generate "mihomo.yaml" mihomoMainConfig
  );

  # Meow keeps the Mihomo proxy/group structure, with only smart-only fields
  # translated to url-test for compatibility. V2RayNG uses a separate logical feed.
  meowConfig = (removeAttrs mihomoMainConfig [ "udp" ]) // {
    tun = removeAttrs mihomoConfig.tun [
      "auto-redirect"
      "auto-detect-interface"
      "route-exclude-address"
      "exclude-uid"
      "exclude-interface"
      "inet4_route_address"
      "inet6_route_address"
    ];
    sniffer = {
      enable = mihomoConfig.sniffer.enable;
      skip-domain = mihomoConfig.sniffer.skip-domain;
      sniff = {
        TLS = {
          ports = [ 443 ];
        };
        HTTP = {
          ports = [ 80 ];
        };
      };
    };
    dns =
      let
        nameserverWithMeowProxySyntax = map (
          server: lib.replaceStrings [ "#PROXY" ] [ "?proxy=PROXY" ] server
        );
      in
      (removeAttrs mihomoConfig.dns [
        "ipv6"
        "prefer-ipv4"
      ])
      // {
        nameserver = nameserverWithMeowProxySyntax mihomoConfig.dns.nameserver;
        nameserver-policy = lib.mapAttrs (
          _: nameserverWithMeowProxySyntax
        ) mihomoConfig.dns.nameserver-policy;
      };
    geodata = { };
    geox-url = removeAttrs mihomoConfig.geox-url [ "geoip" ];
  };

  meowYamlFile = validateMihomoYaml "meow.yaml" pkgs.meow-rs (
    yamlFormat.generate "meow.yaml" meowConfig
  );

  # Keep legacy feeds compatible with Mihomo; Aster gets Tsubasa variants for
  # every UDP ingress, including relays, and cannot use Mihomo-Smart groups.
  asterConfig = mihomoConfig // {
    # Proxy listeners are local to the client, matching the previous smart
    # subscription rather than exposing port 7890 on every client interface.
    allow-lan = false;
    bind-address = "127.0.0.1";
    proxies = map (
      proxy:
      if (proxy.type or "") == "hysteria2" then
        (lib.removeAttrs proxy [ "sni" ])
        // {
          type = "tsubasa";
          paths = 1;
          mtu = 1452;
          fec = true;
          obfs = false;
          transport = "udp";
          udp = true;
        }
      else
        proxy
    ) mihomoConfig.proxies;
    proxy-groups = map (
      group:
      let
        groupWithVisibility =
          lib.removeAttrs group [ "visibility" ]
          // lib.optionalAttrs ((group.visibility or null) == "intermediate") { hidden = true; };
      in
      (lib.removeAttrs groupWithVisibility [
        "policy-priority"
        "prefer-asn"
        "uselightgbm"
        "collectdata"
        "_mihomoSmartPolicyPriority"
      ])
      // lib.optionalAttrs ((group.type or "") == "smart") { type = "url-test"; }
    ) proxyGroupDefs;
  };

  asterYamlFile = yamlFormat.generate "aster.yaml" asterConfig;

  # mihomo-smart reuses the same proxy definitions, groups and rules; it only
  # needs its own endpoint so clients can select the kernel explicitly. Derived
  # from mihomoConfig so the two documents cannot drift apart.
  mihomoSmartConfig =
    mihomoConfig
    // {
      # Keep proxy listeners off the LAN; protect the all-interface controller with SOPS password.
      allow-lan = false;
      bind-address = "127.0.0.1";
      external-controller = "0.0.0.0:9090";
      # 只有 smart 文档改用 smart 策略组：主文档必须保持上游 mihomo 可解析，
      # 否则普通内核会因 `unsupported type: smart` 直接拒绝启动。
      # 这里只把 url-test 组升级为 smart；用户已显式声明的 smart 组原样保留，
      # 其 policy-priority / prefer-asn / uselightgbm 已在 mkUserGroup 中生成。
      proxy-groups = map (
        rawGroup:
        let
          internalPriority = rawGroup._mihomoSmartPolicyPriority or "";
          group = lib.removeAttrs rawGroup [ "_mihomoSmartPolicyPriority" ];
          groupWithVisibility =
            lib.removeAttrs group [ "visibility" ]
            // lib.optionalAttrs ((group.visibility or null) == "intermediate") {
              hidden = true;
            };
        in
        if internalPriority != "" then
          groupWithVisibility
          // {
            type = "smart";
            prefer-asn = cfg.smartLearning.preferASN;
            uselightgbm = cfg.smartLearning.useLightGBM;
            policy-priority = internalPriority;
          }
        else if cfg.smartGroupType == "smart" && (group.type or "") == "url-test" then
          groupWithVisibility
          // {
            type = "smart";
            prefer-asn = cfg.smartLearning.preferASN;
            uselightgbm = cfg.smartLearning.useLightGBM;
          }
          // lib.optionalAttrs cfg.smartLearning.collectData { collectdata = true; }
          // lib.optionalAttrs ((mkPolicyPriority (group.proxies or [ ])) != "") {
            policy-priority = mkPolicyPriority (group.proxies or [ ]);
          }
        else
          groupWithVisibility
      ) proxyGroupDefs;
    }
    // lib.optionalAttrs cfg.smartLearning.enable {
      # ── mihomo-smart 自动学习（在线学习 + 官方预训练模型）──────────────
      # 在线学习只要 type: smart 就会持续运行并写入工作目录 cache.db，
      # 无需任何开关；以下选项负责 Geo/ASN 数据与模型的自动更新。
      geo-auto-update = true;
      geo-update-interval = 24;

      # 官方通用 LightGBM 模型（只做推理）。内核不会在本地重新训练 Model.bin，
      # 因此这里保持自动更新；本地训练属离线流程，不在此配置内。
      lgbm-auto-update = true;
      lgbm-update-interval = 72;

      # smart-collector-size 限制 smart_weight_data.csv 上限；
      # collectdata 保持 false，不采集离线训练样本，避免持续写大文件。
      profile = {
        store-selected = true;
        store-fake-ip = true;
        smart-collector-size = cfg.smartLearning.collectorSize;
      };
    };

  mihomoSmartYamlFile = validateMihomoYaml "mihomo-smart.yaml" pkgs.nur.repos.zerozawa.mihomo-smart (
    yamlFormat.generate "mihomo-smart.yaml" mihomoSmartConfig
  );
  tsubasaConfigYamlFile = validateMihomoYaml "aster.yaml" pkgs.aster-core asterYamlFile;

  nginxText = ''
    location = /${subscriptionPathToken}/mihomo.yaml {
      alias ${config.sops.templates."subscription/mihomo.yaml".path};
    }

    location = /${subscriptionPathToken}/clash.yaml {
      alias ${config.sops.templates."subscription/mihomo.yaml".path};
    }

    location = /${subscriptionPathToken}/mihomo-smart.yaml {
      alias ${config.sops.templates."subscription/mihomo-smart.yaml".path};
    }

    location = /${subscriptionPathToken}/aster.yaml {
      alias ${config.sops.templates."subscription/aster.yaml".path};
    }

    location = /${subscriptionPathToken}/meow.yaml {
      alias ${config.sops.templates."subscription/meow.yaml".path};
    }

    location = /${subscriptionPathToken}/v2ray.txt {
      alias ${config.sops.templates."subscription/v2ray.txt".path};
    }

    location = /${subscriptionPathToken}/honk.txt {
      alias ${config.sops.templates."subscription/honk.txt".path};
    }
  '';

  # V2RayNG consumes logical nodes, not Mihomo's family/ingress expansion.
  # Emit exactly one REALITY/XHTTP TCP URI and one Hysteria2 QUIC/UDP URI per
  # VLESS server node. Keep password placeholders literal so sops-nix replaces
  # them after template rendering; proxy/passwd must be URL-safe for URI userinfo.
  v2rayUrisForNode =
    node:
    let
      server = publicServer node.server;
      serverName = nodeServerName node;
      safeName = lib.replaceStrings [ " " "#" "%" ] [ "-" "-" "-" ] node.name;
      xhttpExtra = cfg.xhttpExtra // {
        xPaddingObfsMode =
          if (node.xPaddingObfsMode or null) == null then
            cfg.xhttpExtra.xPaddingObfsMode
          else
            node.xPaddingObfsMode;
      };
      transportQuery =
        if cfg.transport == "xhttp" then
          "type=xhttp&path=${
            lib.escapeURL (node.xhttpPath or cfg.xhttpPath)
          }&host=${lib.escapeURL serverName}&mode=${cfg.xhttpMode}&extra=${lib.escapeURL (builtins.toJSON xhttpExtra)}"
        else
          "type=tcp&flow=xtls-rprx-vision";
      realityUri = "vless://${
        config.sops.placeholder."xray/uuid"
      }@${server}:${toString node.port}?encryption=none&security=reality&sni=${lib.escapeURL serverName}&fp=chrome&${transportQuery}&pbk=${
        config.sops.placeholder."xray/public_key"
      }&sid=${config.sops.placeholder."xray/short_id"}#${lib.escapeURL "${safeName}-TCP"}";
    in
    [ realityUri ];

  v2rayText = lib.concatStringsSep "\n" (
    lib.concatMap v2rayUrisForNode (lib.filter (node: node.type == "vless") cfg.nodes)
  );

  # honk accepts XHTTP share links, but rejects Xray/Mihomo-specific padding
  # settings. Publish only the subset of `extra` that its parser supports.
  honkText = lib.concatStringsSep "\n" (
    map (
      node:
      let
        server = publicServer node.server;
        serverName = nodeServerName node;
        safeName = lib.replaceStrings [ " " "#" "%" ] [ "-" "-" "-" ] node.name;
        honkExtra = {
          xPaddingBytes = cfg.xhttpExtra.xPaddingBytes;
          scMaxEachPostBytes = cfg.xhttpScMaxEachPostBytes;
          scMinPostsIntervalMs = cfg.xhttpScMinPostsIntervalMs;
        };
        transportQuery =
          if cfg.transport == "xhttp" then
            "type=xhttp&path=${lib.escapeURL cfg.xhttpPath}&host=${lib.escapeURL serverName}&mode=${cfg.xhttpMode}&extra=${lib.escapeURL (builtins.toJSON honkExtra)}"
          else
            "type=tcp&flow=xtls-rprx-vision";
      in
      "vless://${
        config.sops.placeholder."xray/uuid"
      }@${server}:${toString node.port}?encryption=none&security=reality&sni=${lib.escapeURL serverName}&fp=chrome&${transportQuery}&pbk=${
        config.sops.placeholder."xray/public_key"
      }&sid=${config.sops.placeholder."xray/short_id"}#${safeName}"
    ) (lib.filter (node: node.type == "vless" && node.clientTransport == "tcp") expandedNodes)
  );
in
{
  options.services.subscriptionPublisher = {
    enable = lib.mkEnableOption "Publish Mihomo and V2Ray subscriptions";

    subdomain = lib.mkOption {
      type = lib.types.str;
      default = "sub";
      description = "Subdomain used to expose the subscription endpoints.";
    };

    serverName = lib.mkOption {
      type = lib.types.str;
      default = "speedtest.dora.im";
      description = "SNI/serverName used by all VLESS Reality nodes.";
    };

    transport = lib.mkOption {
      type = lib.types.enum [
        "tcp"
        "xhttp"
      ];
      default = "xhttp";
      description = "VLESS transport; select tcp when rolling all servers back to the legacy sing-box configuration.";
    };

    smartGroupType = lib.mkOption {
      type = lib.types.enum [
        "url-test"
        "smart"
      ];
      default = "url-test";
      description = ''
        区域策略组的调度类型。
        - url-test：上游默认，按测速延迟选节点
        - smart：mihomo-smart 专属，多维度权重 + 可选 policy-priority 系数

        设为 smart 需要客户端内核为 mihomo-smart；上游 mihomo 会直接报
        `unsupported type: smart` 而拒绝启动。
      '';
    };

    smartLearning = lib.mkOption {
      type = lib.types.submodule {
        options = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              在 mihomo-smart.yaml 中开启自动学习所需的 Geo/ASN 数据与
              LightGBM 模型自动更新，并持久化学习状态。

              注意：学习状态（cache.db）保存在 mihomo 的工作目录，
              该目录必须是持久化的，否则重启后回到冷启动状态。
            '';
          };
          collectorSize = lib.mkOption {
            type = lib.types.number;
            default = 100;
            description = "smart_weight_data.csv 的最大体积（MB）。";
          };
          preferASN = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              smart 策略组的 prefer-asn：按目标 ASN 维度聚合历史最优节点，
              访问全新子域名也能复用同 ASN 的学习结果。依赖 GeoLite2-ASN.mmdb。
            '';
          };
          useLightGBM = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              smart 策略组的 uselightgbm：用官方预训练模型把实时统计特征
              换算成权重。只做推理，不在本地重新训练。
            '';
          };
          collectData = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              是否采集 smart_weight_data.csv 用于离线训练。日常使用建议
              false：会持续写磁盘，且写满 collectorSize 后停止而不循环覆盖。
            '';
          };
        };
      };
      default = { };
      description = "mihomo-smart 自动学习相关设置，仅作用于 mihomo-smart.yaml。";
    };

    xhttpPath = lib.mkOption {
      type = lib.types.str;
      default = "/speedtest";
      description = "XHTTP path, which must match the server module's xhttpPath.";
    };

    xhttpMode = lib.mkOption {
      type = lib.types.enum [
        "stream-one"
        "stream-up"
        "packet-up"
      ];
      default = "stream-one";
      description = "XHTTP mode, which must match the server module's xhttpMode.";
    };

    xhttpExtra = lib.mkOption {
      type = lib.types.submodule {
        options = {
          xPaddingBytes = lib.mkOption {
            type = lib.types.str;
            default = "100-1000";
            description = "XHTTP padding length range, shared with the server module.";
          };
          xPaddingObfsMode = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Disable XHTTP padding obfuscation for compatibility across proxy cores.";
          };
          xPaddingPlacement = lib.mkOption {
            type = lib.types.str;
            default = "header";
            description = "Explicit padding placement, required because the two clients have different defaults.";
          };
          xPaddingHeader = lib.mkOption {
            type = lib.types.str;
            default = "X-Padding";
            description = "Shared HTTP header used for XHTTP padding.";
          };
          xPaddingMethod = lib.mkOption {
            type = lib.types.str;
            default = "repeat-x";
            description = "Shared XHTTP padding encoding method.";
          };
        };
      };
      default = { };
      description = "XHTTP padding settings shared by the selected server core and Mihomo.";
    };

    xhttpXmux = lib.mkOption {
      type = lib.types.submodule {
        options = {
          maxConnections = lib.mkOption {
            type = lib.types.str;
            default = "8-8";
            description = "Target HTTP connection pool size range; balances loss isolation with low-memory client/server costs. Do not also set maxConcurrency.";
          };
          hMaxRequestTimes = lib.mkOption {
            type = lib.types.str;
            default = "1800-3000";
            description = "Requests served per connection before retirement.";
          };
          hMaxReusableSecs = lib.mkOption {
            type = lib.types.str;
            default = "1800-3000";
            description = "Connection reuse lifetime range in seconds, not an idle timeout or a deadline for active streams.";
          };
          hKeepAlivePeriod = lib.mkOption {
            type = lib.types.int;
            default = 30;
            description = "HTTP/2 idle interval before sending a keep-alive ping, in seconds.";
          };
        };
      };
      default = { };
      description = "Bounded XHTTP client connection reuse; this does not eliminate TCP head-of-line blocking.";
    };

    xhttpUplinkChunkSize = lib.mkOption {
      type = lib.types.str;
      default = "524288-1048576";
      description = "Packet-up uplink chunk size range in bytes; inactive in stream-one and not a packet-loss recovery mechanism.";
    };

    xhttpScMaxEachPostBytes = lib.mkOption {
      type = lib.types.str;
      default = "524288-1048576";
      description = "Maximum size of a single packet-up POST in bytes, shared with the server module.";
    };

    xhttpScMinPostsIntervalMs = lib.mkOption {
      type = lib.types.str;
      default = "10-30";
      description = "Minimum interval between packet-up POSTs in milliseconds (anti-burst), shared with the server module.";
    };

    healthCheckUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://www.gstatic.com/generate_204";
      description = "URL used by URL-test and load-balance groups.";
    };

    transports = lib.mkOption {
      type = lib.types.listOf (
        lib.types.enum [
          "tcp"
          "udp"
        ]
      );
      default = [
        "tcp"
        "udp"
      ];
      description = "Transports generated for VLESS nodes. UDP uses Tsubasa on Tsubasa-enabled hosts.";
    };

    transportWeights = lib.mkOption {
      type = lib.types.attrsOf lib.types.float;
      default = {
        tcp = 1.2;
        udp = 1.0;
      };
      description = "mihomo-smart initial ranking factors; actual connection scheduling remains smart-group adaptive, not fixed bandwidth reservation.";
    };

    nodes = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule (
          { ... }: {
            options = {
              name = lib.mkOption { type = lib.types.str; };
              server = lib.mkOption {
                type = lib.types.str;
                description = "Server hostname (e.g. fra0) or FQDN (e.g. cu.dora.im)";
              };
              serverName = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Per-node TLS SNI override; defaults to services.subscriptionPublisher.serverName.";
              };
              summaryGroup = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Optional generic summary group; ALL contains this group instead of the individual node.";
              };
              entryBalance = lib.mkEnableOption "Expand this logical node into fixed ingress variants and a round-robin group";
              transports = lib.mkOption {
                type = lib.types.nullOr (
                  lib.types.listOf (
                    lib.types.enum [
                      "tcp"
                      "udp"
                    ]
                  )
                );
                default = null;
                description = "Per-node TCP/UDP transports; null uses the publisher-wide list.";
              };
              ipFamilies = lib.mkOption {
                type = lib.types.listOf (
                  lib.types.enum [
                    "ipv4"
                    "ipv6"
                  ]
                );
                default = [
                  "ipv4"
                  "ipv6"
                ];
                description = "Direct endpoint address families generated as separate Mihomo outbound variants.";
              };
              port = lib.mkOption {
                type = lib.types.port;
                description = "Direct listener or relay port. HTTPS entry points no longer forward to Xray.";
              };
              type = lib.mkOption {
                type = lib.types.enum [
                  "vless"
                  "ss"
                  "hysteria2"
                  "tsubasa"
                ];
                default = "vless";
                description = "Public proxy protocol";
              };
              cipher = lib.mkOption {
                type = lib.types.str;
                default = "2022-blake3-aes-128-gcm";
                description = "Shadowsocks cipher if type is ss";
              };
              password = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Shadowsocks password if type is ss";
              };
              regions = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "所属地区（如 HK, JP, EU, US 等）";
              };
              xPaddingObfsMode = lib.mkOption {
                type = lib.types.nullOr lib.types.bool;
                default = null;
                description = "Per-node XHTTP padding mode override for server compatibility.";
              };
              smartFactor = lib.mkOption {
                type = lib.types.nullOr lib.types.float;
                default = null;
                description = ''
                  mihomo-smart `policy-priority` 系数，仅对 type: smart 策略组生效。
                  未设置时不下发该项，等价于源码默认值 1.0。
                '';
              };
            };
          }
        )
      );
      default = [ ];
      description = "Node definitions to publish.";
    };

    entryBalancePaths = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Stable suffix used in the generated proxy variant name.";
            };
            server = lib.mkOption {
              type = lib.types.str;
              description = "Fixed hostname/address for one client ingress path.";
            };
            ipFamily = lib.mkOption {
              type = lib.types.enum [
                "ipv4"
                "ipv6"
              ];
              description = "Address family of the fixed ingress endpoint.";
            };
            weight = lib.mkOption {
              type = lib.types.ints.positive;
              default = 1;
              description = "Relative smart policy preference for this ingress group.";
            };
            smartFactor = lib.mkOption {
              type = lib.types.nullOr lib.types.float;
              default = null;
              description = "Optional extra mihomo-smart priority factor for this path.";
            };
          };
        }
      );
      default = [ ];
      description = "Client-side ingress endpoints expanded for logical nodes with entryBalance enabled.";
    };

    groups = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule (
          { ... }: {
            options = {
              name = lib.mkOption {
                type = lib.types.str;
                description = "策略组名称，例如 UNLOCK, AI, STREAMING 等";
              };
              type = lib.mkOption {
                type = lib.types.enum [
                  "url-test"
                  "smart"
                  "fallback"
                  "select"
                  "load-balance"
                ];
                default = "url-test";
                description = "策略组类型，默认 url-test；smart 为 mihomo-smart 专属";
              };
              strategy = lib.mkOption {
                type = lib.types.enum [
                  "round-robin"
                  "consistent-hashing"
                  "sticky-sessions"
                ];
                default = "round-robin";
                description = "Mihomo load-balance strategy.";
              };
              url = lib.mkOption {
                type = lib.types.str;
                default = cfg.healthCheckUrl;
                description = "健康检查 URL，默认继承 healthCheckUrl";
              };
              interval = lib.mkOption {
                type = lib.types.int;
                default = 300;
                description = "健康检查间隔 (秒)，默认 300";
              };
              tolerance = lib.mkOption {
                type = lib.types.int;
                default = 20;
                description = "容差延迟 (ms)，默认 20";
              };
              nodes = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "手动指定的机器节点列表（排在最前面，可作为高优先级）";
              };
              groups = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "手动指定的群组列表，支持策略组名、地区名、以及 \"!HK\" 排除语法";
              };
              expandGroups = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = "是否将群组展开为底层节点机器。默认 false (直接引用策略组名)";
              };
              proxies = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "自定义 proxies 列表（若显式指定则优先使用，为空则由 nodes + groups 自动生成）";
              };
              rules = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "绑定至该策略组的分流规则列表，随 groups 列表定义顺序依次排入 rules";
              };
            };
          }
        )
      );
      default = [ ];
      description = "用户自定义策略组列表，定义顺序在 YAML 中严格保持。";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.nodes != [ ];
        message = "services.subscriptionPublisher.nodes must not be empty";
      }
      {
        assertion = lib.all (
          node:
          node.type != "vless"
          || !(config.lib.self.data.hosts ? ${serverHost node.server})
          || !(lib.elem node.port [
            config.ports.https
            config.environment.altHTTPS
          ])
        ) cfg.nodes;
        message = "Managed VLESS nodes must use their direct listener or relay, not a Traefik HTTPS port.";
      }
      {
        assertion = lib.all (node: node.type != "hysteria2") cfg.nodes;
        message = "Hysteria2 nodes are no longer published; use the Tsubasa UDP transport.";
      }
      {
        assertion = lib.hasPrefix "/" cfg.xhttpPath;
        message = "services.subscriptionPublisher.xhttpPath must begin with /";
      }
      {
        assertion =
          !(lib.any (node: node.entryBalance or false) cfg.nodes)
          || builtins.length (cfg.entryBalancePaths or [ ]) >= 2;
        message = "entry-balanced nodes require at least two subscriptionPublisher.entryBalancePaths.";
      }
      {
        assertion =
          builtins.length (lib.unique (map (path: path.name) (cfg.entryBalancePaths or [ ])))
          == builtins.length (cfg.entryBalancePaths or [ ]);
        message = "subscriptionPublisher.entryBalancePaths names must be unique.";
      }
      {
        assertion =
          builtins.length (lib.unique (map (node: node.name) cfg.nodes)) == builtins.length cfg.nodes;
        message = "subscriptionPublisher node names must be unique.";
      }
    ];

    sops.secrets."xray/subscription_path_token" = {
      sopsFile = config.sops-file.namespace "xray";
      mode = "0400";
    };

    services.nginx = {
      enable = lib.mkDefault true;
      defaultHTTPListenPort = lib.mkDefault config.ports.nginx;
      virtualHosts."${cfg.subdomain}.${config.networking.domain}" = {
        extraConfig = ''
          include ${config.sops.templates."subscription/nginx.conf".path};
        '';
      };
    };

    services.traefik.proxies.subscription-publisher = {
      rule = "Host(`${cfg.subdomain}.${config.networking.domain}`)";
      priority = 1000;
      target = "http://127.0.0.1:${toString config.ports.nginx}";
    };

    sops.secrets.password = { };

    sops.templates."subscription/mihomo.yaml" = {
      owner = "nginx";
      mode = "0400";
      file = mihomoYamlFile;
    };

    sops.templates."subscription/mihomo-smart.yaml" = {
      owner = "nginx";
      mode = "0400";
      file = mihomoSmartYamlFile;
    };

    sops.templates."subscription/aster.yaml" = {
      owner = "nginx";
      mode = "0400";
      file = tsubasaConfigYamlFile;
    };

    sops.templates."subscription/meow.yaml" = {
      owner = "nginx";
      mode = "0400";
      file = meowYamlFile;
    };

    sops.templates."subscription/nginx.conf" = {
      owner = "nginx";
      mode = "0400";
      restartUnits = [ "nginx.service" ];
      content = nginxText;
    };

    sops.templates."subscription/v2ray.txt" = {
      owner = "nginx";
      mode = "0400";
      content = v2rayText;
    };

    sops.templates."subscription/honk.txt" = {
      owner = "nginx";
      mode = "0400";
      content = honkText;
    };
  };
}
