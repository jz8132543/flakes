{ lib, pkgs }:
let
  # Capture the YAML value without building it or reading any secrets.
  mkSubscription =
    publisher:
    let
      testPkgs = pkgs // {
        formats = pkgs.formats // {
          yaml = _: { generate = _: value: value; };
        };
      };
      config = {
        networking.domain = "example.test";
        ports.ssh = 1022;
        users.users.mihomo.uid = 998;
        sops.placeholder = {
          "proxy/passwd" = "@proxy/passwd@";
          "xray/uuid" = "@xray/uuid@";
          "xray/public_key" = "@xray/public_key@";
          "xray/short_id" = "@xray/short_id@";
          tailscale_preauth_key_u = "@tailscale_preauth_key_u@";
        };
        services = {
          mihomo = {
            enable = true;
            routing.proxyPublicSsh = false;
          };
          dn42 = {
            enable = true;
            ikePort = 500;
            natTPort = 4500;
            allClusterTunnelPorts = [
              500
              4500
            ];
          };
          # 以独立模块方式导入时不经过模块系统，选项默认值不会自动生效，
          # 因此在此提供 common.nix 中被引用的默认值；调用方的取值优先。
          subscriptionPublisher = {
            enable = true;
            healthCheckUrl = "https://www.gstatic.com/generate_204";
            smartGroupType = "url-test";
            smartLearning = {
              enable = true;
              collectorSize = 100;
              preferASN = true;
              useLightGBM = true;
              collectData = false;
            };
            serverName = "example.test";
            transport = "xhttp";
            transports =
              publisher.transports or [
                "tcp"
                "udp"
              ];
            transportWeights =
              publisher.transportWeights or {
                tcp = 1.2;
                udp = 1.0;
              };
            xhttpPath = "/speedtest";
            xhttpMode = "stream-one";
            xhttpExtra = {
              xPaddingBytes = "100-1000";
              xPaddingObfsMode = true;
              xPaddingPlacement = "header";
              xPaddingHeader = "X-Padding";
              xPaddingMethod = "repeat-x";
            };
            xhttpXmux = {
              maxConnections = "8-8";
              hMaxRequestTimes = "1800-3000";
              hMaxReusableSecs = "1800-3000";
              hKeepAlivePeriod = 30;
            };
            xhttpUplinkChunkSize = "524288-1048576";
            xhttpScMaxEachPostBytes = "524288-1048576";
            xhttpScMinPostsIntervalMs = "10-30";
          }
          // publisher;
        };
      };
      protocolConfig = lib.foldl' lib.recursiveUpdate { } (
        map
          (
            path:
            (import path {
              inherit config lib;
              pkgs = testPkgs;
            }).config
          )
          [
            ../nixos/modules/services/sub/vless.nix
            ../nixos/modules/services/sub/hysteria2.nix
            ../nixos/modules/services/sub/tsubasa.nix
            ../nixos/modules/services/sub/shadowsocks.nix
          ]
      );
      configWithProtocols = lib.recursiveUpdate config protocolConfig;
      common =
        (import ../nixos/modules/services/sub/common.nix {
          config = configWithProtocols;
          inherit lib;
          pkgs = testPkgs;
        }).config.content;
      generatedConfig = lib.recursiveUpdate configWithProtocols {
        services.subscriptionPublisher._generated = common.services.subscriptionPublisher._generated;
      };
      outputModules =
        map
          (
            path:
            import path {
              inherit generatedConfig lib;
              config = generatedConfig;
              pkgs = testPkgs;
            }
          )
          [
            ../nixos/modules/services/sub/mihomo.nix
            ../nixos/modules/services/sub/mihomo-smart.nix
            ../nixos/modules/services/sub/aster.nix
            ../nixos/modules/services/sub/meow.nix
            ../nixos/modules/services/sub/v2ray.nix
            ../nixos/modules/services/sub/honk.nix
          ];
      outputs = lib.foldl' lib.recursiveUpdate { } (map (module: module.config.content) outputModules);
    in
    lib.recursiveUpdate common outputs;

  nodes = [
    {
      name = "fra0";
      server = "fra0";
      port = 8555;
      regions = [ "EU" ];
      type = "vless";
      smartFactor = null;
    }
    {
      name = "sjc0";
      server = "sjc0";
      port = 8555;
      regions = [ "US" ];
      type = "vless";
      smartFactor = 1.2;
    }
    {
      name = "hkg5";
      server = "hkg5";
      port = 8555;
      regions = [ "HK" ];
      type = "vless";
      smartFactor = 0.8;
    }
    {
      name = "tyo0";
      server = "tyo0";
      port = 8555;
      regions = [ "JP" ];
      type = "vless";
      # 故意使用会被内核拒绝的值，用于验证断言不会静默放过。
      smartFactor = 0;
    }
  ];

  # 主文档：必须保持上游 mihomo 可解析，因此区域组恒为 url-test。
  mainGroups = document: document.sops.templates."subscription/mihomo.yaml".file.proxy-groups;
  # smart 文档：由 smartGroupType 决定是否把 url-test 组升级为 smart。
  smartGroups = document: document.sops.templates."subscription/mihomo-smart.yaml".file.proxy-groups;
  mainConfig = urlTest.sops.templates."subscription/mihomo.yaml".file;
  smartConfig = smart.sops.templates."subscription/mihomo-smart.yaml".file;
  meowConfig = urlTest.sops.templates."subscription/meow.yaml".file;
  asterConfig = urlTest.sops.templates."subscription/aster.yaml".file;
  byProxyName = document: name: lib.lists.findFirst (proxy: proxy.name == name) null document.proxies;
  indexOf =
    rules: target:
    (lib.findFirst (entry: entry.rule == target) { index = builtins.length rules; } (
      lib.imap0 (index: rule: { inherit index rule; }) rules
    )).index;
  byMainName = document: name: lib.lists.findFirst (g: g.name == name) null (mainGroups document);
  bySmartName = document: name: lib.lists.findFirst (g: g.name == name) null (smartGroups document);

  urlTest = mkSubscription {
    inherit nodes;
    groups = [ ];
  };

  smart = mkSubscription {
    inherit nodes;
    smartGroupType = "smart";
    groups = [ ];
  };

  # 用户自定义组也可以单独启用 smart。
  smartUserGroup = mkSubscription {
    inherit nodes;
    groups = [
      {
        name = "UNLOCK";
        type = "smart";
        nodes = [
          "fra0"
          "sjc0"
        ];
        proxies = [ ];
        url = "https://www.gstatic.com/generate_204";
        interval = 300;
        tolerance = 50;
        groups = [ ];
        expandGroups = false;
      }
    ];
  };
  balancedIngress = mkSubscription {
    smartGroupType = "smart";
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
    nodes = [
      {
        name = "fra0-cu";
        server = "cu";
        summaryGroup = "cu";
        port = 50561;
        serverName = "speedtest.dora.im";
        entryBalance = true;
        regions = [ "EU" ];
        type = "vless";
        smartFactor = null;
      }
      {
        name = "fra0";
        server = "fra0";
        port = 8555;
        regions = [ "EU" ];
        type = "vless";
        smartFactor = null;
      }
      {
        name = "fra1-cu";
        server = "cu";
        summaryGroup = "cu";
        port = 50562;
        serverName = "speedtest.dora.im";
        entryBalance = true;
        regions = [ "EU" ];
        type = "vless";
        smartFactor = 1.1;
      }
    ];
    groups = [ ];
  };
  balancedMihomo = balancedIngress.sops.templates."subscription/mihomo-smart.yaml".file;
  balancedMeow = balancedIngress.sops.templates."subscription/meow.yaml".file;
  balancedV2rayLines = lib.filter (line: line != "") (
    lib.splitString "\n" balancedIngress.sops.templates."subscription/v2ray.txt".content
  );
  balancedProxies = balancedMihomo.proxies;
  balancedGroups = balancedMihomo.proxy-groups;
  balancedIngressGroup = lib.lists.findFirst (group: group.name == "fra0-cu") null balancedGroups;
  balancedCuGroup = lib.lists.findFirst (group: group.name == "cu") null balancedGroups;
  balancedPathGroup = lib.lists.findFirst (group: group.name == "fra0-cu-cu-v4") null balancedGroups;
  balancedTcpChild = lib.lists.findFirst (
    group: group.name == "fra0-cu-cu-v4-tcp"
  ) null balancedGroups;
  balancedFairGroup = lib.lists.findFirst (group: group.name == "fra0-cu-FAIR") null balancedGroups;
  balancedTcpProxy = lib.lists.findFirst (
    proxy: proxy.name == "fra0-cu-cu-v4-tcp-leaf"
  ) null balancedProxies;
  balancedHy2Proxy = lib.lists.findFirst (
    proxy: proxy.name == "fra0-cu-cu-v4-udp-leaf"
  ) null balancedProxies;
  balancedHy2MeowProxy = lib.lists.findFirst (
    proxy: proxy.name == "fra0-cu-cu-v4-udp-leaf"
  ) null balancedMeow.proxies;

  urlTestUserGroup = mkSubscription {
    inherit nodes;
    groups = [
      {
        name = "UNLOCK";
        nodes = [
          "fra0"
          "sjc0"
        ];
        proxies = [ ];
        type = "url-test";
        url = "https://www.gstatic.com/generate_204";
        interval = 300;
        tolerance = 50;
        groups = [ ];
        expandGroups = false;
      }
    ];
  };
in
{
  tailscaleOutboundIsSharedAndPersistent = {
    expected = {
      name = "Tailscale";
      type = "tailscale";
      control-url = "https://ts.example.test";
      auth-key = "@tailscale_preauth_key_u@";
      state-dir = "./tailscale";
      ephemeral = false;
      udp = true;
      accept-routes = true;
      hostnameUnset = true;
    };
    result =
      let
        proxy = byProxyName mainConfig "Tailscale";
      in
      {
        inherit (proxy)
          name
          type
          control-url
          auth-key
          state-dir
          ephemeral
          udp
          accept-routes
          ;
        hostnameUnset = !(proxy ? hostname);
      };
  };

  awavenueAndTailnetRulesArePublished = {
    expected = {
      provider = {
        type = "http";
        behavior = "domain";
        format = "mrs";
        url = "https://fastly.jsdelivr.net/gh/TG-Twilight/AWAvenue-Ads-Rule@main/Filters/AWAvenue-Ads-Rule-Clash.mrs";
        path = "./ruleset/AWAvenue-Ads-Rule-Clash.mrs";
        interval = 86400;
      };
      tailnetRulesBeforePrivateFallback = true;
      awavenueBeforeGeositeAds = true;
      magicDnsUsesEmbeddedTailnet = true;
    };
    result = {
      provider = mainConfig."rule-providers".awavenue-ads;
      tailnetRulesBeforePrivateFallback =
        indexOf mainConfig.rules "IP-CIDR,fd7a:115c:a1e0::/48,Tailscale,no-resolve"
        < indexOf mainConfig.rules "IP-CIDR,fd00::/8,DIRECT,no-resolve";
      awavenueBeforeGeositeAds =
        indexOf mainConfig.rules "RULE-SET,awavenue-ads,REJECT"
        < indexOf mainConfig.rules "GEOSITE,category-ads-all,REJECT";
      magicDnsUsesEmbeddedTailnet = mainConfig.dns.nameserver-policy."+.ts" == [ "ts://Tailscale" ];
    };
  };

  sharedTunLeavesTailnetReachable = {
    expected = {
      tailscaleInterfaceExcluded = true;
      ipv4TailnetAddressNotExcluded = true;
      ulaRangeNotExcluded = true;
    };
    result = {
      tailscaleInterfaceExcluded = builtins.elem "tailscale0" mainConfig.tun.exclude-interface;
      ipv4TailnetAddressNotExcluded =
        !(builtins.elem "100.64.0.0/10" mainConfig.tun.route-exclude-address);
      ulaRangeNotExcluded = !(builtins.elem "fd00::/8" mainConfig.tun.route-exclude-address);
    };
  };

  meowRemovesUnsupportedTailnetOutbound = {
    expected = {
      hasTailscaleOutbound = false;
      tailnetRulesUseDirectFallback = true;
      awavenueRuleSetKept = true;
      magicDnsUsesNativeResolver = [ "100.100.100.100:53" ];
    };
    result = {
      hasTailscaleOutbound = byProxyName meowConfig "Tailscale" != null;
      tailnetRulesUseDirectFallback = builtins.elem "DOMAIN-SUFFIX,ts,DIRECT" meowConfig.rules;
      awavenueRuleSetKept =
        meowConfig."rule-providers".awavenue-ads == mainConfig."rule-providers".awavenue-ads;
      magicDnsUsesNativeResolver = meowConfig.dns.nameserver-policy."+.ts";
    };
  };

  asterAndSmartKeepTailnetOutbound = {
    expected = true;
    result = byProxyName smartConfig "Tailscale" != null && byProxyName asterConfig "Tailscale" != null;
  };

  # 主文档必须保持上游 mihomo 可解析：区域组恒为 url-test，
  # 且不出现任何 smart 专属键，否则普通内核会拒绝启动。
  mainDocumentStaysUpstreamCompatible = {
    expected = [
      "url-test"
      "url-test"
      "url-test"
      "url-test"
    ];
    result = map (g: g.type) (
      lib.filter (
        g:
        lib.elem g.name [
          "US"
          "HK"
          "JP"
          "EU"
        ]
      ) (mainGroups urlTest)
    );
  };

  mainDocumentHasNoSmartKeys = {
    expected = [ ];
    result = lib.lists.filter (
      g: g ? policy-priority || g ? prefer-asn || g ? uselightgbm || g.type == "smart"
    ) (mainGroups urlTest);
  };

  # smart 文档：smartGroupType = "smart" 时区域组升级为 smart。
  smartDocumentUpgradesRegionGroups = {
    expected = [
      true
      true
      true
      true
    ];
    result = map (g: g.type == "smart" && g ? prefer-asn && g ? uselightgbm) (
      lib.filter (
        g:
        lib.elem g.name [
          "US"
          "HK"
          "JP"
          "EU"
        ]
      ) (smartGroups smart)
    );
  };

  # smart 文档在 smartGroupType = "url-test" 时不升级，保持与主文档一致。
  smartDocumentRespectsUrlTest = {
    expected = [
      "url-test"
      "url-test"
      "url-test"
      "url-test"
    ];
    result = map (g: g.type) (
      lib.filter (
        g:
        lib.elem g.name [
          "US"
          "HK"
          "JP"
          "EU"
        ]
      ) (smartGroups urlTest)
    );
  };

  # 系数只对声明了 smartFactor 的节点生成；未声明的整条省略，
  # 而不是补成 name:1（源码 getPriorityFactor 未命中即返回 1.0）。
  smartRegionPolicyPriority = {
    expected = {
      US = "sjc0:1.2";
      HK = "hkg5:0.8";
      JP = "tyo0:0";
      EU = "";
    };
    result = lib.genAttrs [ "US" "HK" "JP" "EU" ] (
      region: (bySmartName smart region).policy-priority or ""
    );
  };

  # 主文档同区域组不应带 policy-priority。
  mainRegionHasNoPolicyPriority = {
    expected = {
      US = "";
      HK = "";
      JP = "";
      EU = "";
    };
    result = lib.genAttrs [ "US" "HK" "JP" "EU" ] (
      region: (byMainName urlTest region).policy-priority or ""
    );
  };

  # 用户显式声明的 smart 组：系数与 prefer-asn / uselightgbm 一并生成。
  smartUserGroupFields = {
    expected = {
      type = "smart";
      policy-priority = "sjc0:1.2";
      prefer-asn = true;
      uselightgbm = true;
    };
    result = {
      inherit ((bySmartName smartUserGroup "UNLOCK")) type;
      inherit ((bySmartName smartUserGroup "UNLOCK")) policy-priority;
      inherit ((bySmartName smartUserGroup "UNLOCK")) prefer-asn;
      inherit ((bySmartName smartUserGroup "UNLOCK")) uselightgbm;
    };
  };

  # 未声明 smart 类型的用户组不下发 smart 专属键。
  userGroupWithoutSmartHasNoKeys = {
    expected = false;
    result = (byMainName urlTestUserGroup "UNLOCK") ? policy-priority;
  };

  # 升级为 smart 后仍保留原有调度参数，迁移是最小改动。
  smartGroupKeepsSchedulingFields = {
    expected = {
      url = "https://www.gstatic.com/generate_204";
      interval = 300;
      tolerance = 20;
    };
    result = {
      inherit ((bySmartName smart "US")) url interval tolerance;
    };
  };

  # 主文档与 smart 文档的成员和顺序必须一致，只有调度字段允许不同。
  documentsShareMembers = {
    expected = map (g: {
      inherit (g) name;
      proxies = g.proxies or [ ];
    }) (mainGroups urlTest);
    result = map (g: {
      inherit (g) name;
      proxies = g.proxies or [ ];
    }) (smartGroups urlTest);
  };

  fourIngressTransportHierarchy = {
    expected = {
      proxyNames = [
        "fra0-cu-cu-v4-tcp-leaf"
        "fra0-cu-cu-v4-udp-leaf"
        "fra0-cu-cm-v4-tcp-leaf"
        "fra0-cu-cm-v4-udp-leaf"
        "fra0-cu-cuv6-tcp-leaf"
        "fra0-cu-cuv6-udp-leaf"
        "fra0-cu-cmv6-tcp-leaf"
        "fra0-cu-cmv6-udp-leaf"
        "fra0-tcp-ipv4"
        "fra0-tcp-ipv6"
        "fra0-udp-ipv4"
        "fra0-udp-ipv6"
      ];
      group = {
        type = "smart";
        hidden = true;
        proxies = [
          "fra0-cu-cu-v4"
          "fra0-cu-cm-v4"
          "fra0-cu-cuv6"
          "fra0-cu-cmv6"
        ];
        policy-priority = "fra0-cu-cu-v4:2.7;fra0-cu-cm-v4:1;fra0-cu-cuv6:1;fra0-cu-cmv6:1";
      };
      pathGroup = {
        type = "smart";
        hidden = true;
        proxies = [
          "fra0-cu-cu-v4-tcp"
          "fra0-cu-cu-v4-udp"
        ];
        policy-priority = "fra0-cu-cu-v4-tcp:1.2;fra0-cu-cu-v4-udp:1";
      };
      tcpChildHidden = true;
      fairAlternativeHidden = true;
      autoAlternativeHidden = true;
      tcpLeaf = {
        type = "vless";
        name = "fra0-cu-cu-v4-tcp-leaf";
        server = "cu.dora.im";
        port = 50561;
        ip-version = "ipv4";
        servername = "speedtest.dora.im";
        udp = false;
      };
      udpLeaf = {
        type = "hysteria2";
        name = "fra0-cu-cu-v4-udp-leaf";
        server = "cu.dora.im";
        port = 50561;
        sni = "speedtest.dora.im";
        ip-version = "ipv4";
        password = "@proxy/passwd@";
        hasBrutalBandwidthCap = false;
      };
      meowLogicalGroup = {
        name = "fra0-cu";
        type = "url-test";
        proxies = [
          "fra0-cu-cu-v4"
          "fra0-cu-cm-v4"
          "fra0-cu-cuv6"
          "fra0-cu-cmv6"
        ];
      };
      meowContainsHysteria2 = true;
      v2rayLineCount = 3;
      v2rayTcpCount = 3;
      v2rayHysteria2Count = 0;
      v2rayUsesXhttpAndReality = true;
      v2rayHysteriaUsesTlsAndH3 = true;
      v2rayHasNoIngressLeafNames = true;
      cuGroup = {
        name = "cu";
        type = "smart";
        proxies = [
          "fra0-cu"
          "fra1-cu"
        ];
      };
      allContainsCuGroup = true;
      allContainsLogicalNode = false;
      allMembers = [
        "fra0"
        "cu"
      ];
      proxyMembers = [
        "ALL"
        "cu"
        "EU"
      ];
      allGroupVisible = true;
      globalMembers = [
        "PROXY"
        "DIRECT"
      ];
      visibleGroupOrder = [
        "PROXY"
        "cu"
        "ALL"
        "EU"
        "GLOBAL"
      ];
      globalAvailableMembers = [
        "PROXY"
        "cu"
        "ALL"
        "EU"
        "GLOBAL"
      ];
      euGroupContainsLogicalNode = true;
    };
    result = {
      proxyNames = map (proxy: proxy.name) (
        lib.filter (
          proxy: lib.hasPrefix "fra0-cu-" proxy.name || lib.hasPrefix "fra0-" proxy.name
        ) balancedProxies
      );
      group = {
        inherit (balancedIngressGroup) type proxies;
        inherit (balancedIngressGroup) policy-priority;
        inherit (balancedIngressGroup) hidden;
      };
      pathGroup = {
        inherit (balancedPathGroup) type proxies;
        inherit (balancedPathGroup) policy-priority;
        inherit (balancedPathGroup) hidden;
      };
      tcpChildHidden = balancedTcpChild.hidden;
      fairAlternativeHidden = balancedFairGroup.hidden;
      autoAlternativeHidden =
        (lib.lists.findFirst (group: group.name == "fra0-cu-AUTO") null balancedGroups).hidden;
      tcpLeaf = {
        inherit (balancedTcpProxy)
          type
          name
          server
          port
          ip-version
          servername
          udp
          ;
      };
      udpLeaf = {
        inherit (balancedHy2Proxy)
          type
          name
          server
          port
          sni
          ip-version
          password
          ;
        hasBrutalBandwidthCap = balancedHy2Proxy ? up || balancedHy2Proxy ? down;
      };
      meowContainsHysteria2 = balancedHy2MeowProxy != null;
      v2rayLineCount = builtins.length balancedV2rayLines;
      v2rayTcpCount = builtins.length (
        lib.filter (line: lib.hasPrefix "vless://" line) balancedV2rayLines
      );
      v2rayHysteria2Count = builtins.length (
        lib.filter (line: lib.hasPrefix "hysteria2://" line) balancedV2rayLines
      );
      v2rayUsesXhttpAndReality = lib.all (
        line: lib.hasInfix "security=reality" line && lib.hasInfix "type=xhttp" line
      ) (lib.filter (line: lib.hasPrefix "vless://" line) balancedV2rayLines);
      v2rayHysteriaUsesTlsAndH3 = lib.all (
        line: lib.hasInfix "security=tls" line && lib.hasInfix "alpn=h3" line
      ) (lib.filter (line: lib.hasPrefix "hysteria2://" line) balancedV2rayLines);
      v2rayHasNoIngressLeafNames =
        !(lib.any (
          line:
          lib.any (marker: lib.hasInfix marker line) [
            "cu-v4"
            "cm-v4"
            "cuv6"
            "cmv6"
          ]
        ) balancedV2rayLines);
      allContainsLogicalNode =
        builtins.elem "fra0-cu"
          (lib.lists.findFirst (group: group.name == "ALL") null balancedGroups).proxies;
      cuGroup = {
        inherit (balancedCuGroup) name type proxies;
      };
      allContainsCuGroup =
        builtins.elem "cu"
          (lib.lists.findFirst (group: group.name == "ALL") null balancedGroups).proxies;
      allMembers = (lib.lists.findFirst (group: group.name == "ALL") null balancedGroups).proxies;
      proxyMembers = (lib.lists.findFirst (group: group.name == "PROXY") null balancedGroups).proxies;
      allGroupVisible =
        !((lib.lists.findFirst (group: group.name == "ALL") null balancedGroups).hidden or false);
      globalMembers = (lib.lists.findFirst (group: group.name == "GLOBAL") null balancedGroups).proxies;
      visibleGroupOrder = map (group: group.name) (
        lib.filter (group: !(group.hidden or false)) balancedGroups
      );
      globalAvailableMembers = map (group: group.name) (
        builtins.filter (
          group:
          group.name == "PROXY"
          || group.name == "ALL"
          || group.name == "cu"
          || group.name == "EU"
          || group.name == "GLOBAL"
        ) balancedGroups
      );
      euGroupContainsLogicalNode =
        builtins.elem "fra0-cu"
          (lib.lists.findFirst (group: group.name == "EU") null balancedGroups).proxies;
      meowLogicalGroup =
        let
          group = lib.lists.findFirst (item: item.name == "fra0-cu") null balancedMeow.proxy-groups;
        in
        {
          inherit (group) name type proxies;
        };
    };
  };
}
