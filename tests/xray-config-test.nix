{ pkgs }:
let
  inherit (pkgs) lib;
  singBoxBuildTags = [
    "with_utls"
    "badlinkname"
    "tfogo_checklinkname0"
  ];
  extendedPackage = pkgs.nur.repos.ataraxiasjel.sing-box-extended.overrideAttrs (_: {
    tags = singBoxBuildTags;
    GOAMD64 = "v2";
  });
  secretNames = [
    "uuid"
    "private_key"
    "public_key"
    "short_id"
    "cf_tunnel_token"
  ];
  fixtureSops = {
    options.ports = lib.mkOption {
      type = lib.types.attrsOf lib.types.port;
      default = { };
    };
    options.sops-file.namespace = lib.mkOption {
      type = lib.types.raw;
    };
    options.services.haproxy.tcpProxies = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            target = lib.mkOption { type = lib.types.str; };
            entryPoints = lib.mkOption { type = lib.types.listOf lib.types.str; };
            passthrough = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            splice = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            serverNames = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
          };
        }
      );
      default = { };
    };
    options.sops = lib.mkOption {
      type = lib.types.submodule {
        options = {
          placeholder = lib.mkOption { type = lib.types.attrsOf lib.types.str; };
          secrets = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  sopsFile = lib.mkOption { type = lib.types.str; };
                  mode = lib.mkOption { type = lib.types.str; };
                  restartUnits = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                  };
                };
              }
            );
          };
          templates = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule (
                { name, ... }: {
                  options = {
                    content = lib.mkOption { type = lib.types.str; };
                    mode = lib.mkOption { type = lib.types.str; };
                    restartUnits = lib.mkOption { type = lib.types.listOf lib.types.str; };
                    path = lib.mkOption {
                      type = lib.types.str;
                      default = "/run/secrets/rendered/${name}";
                    };
                  };
                }
              )
            );
          };
        };
      };
    };
    config = {
      sops-file.namespace = namespace: "/tmp/${namespace}.yaml";
      ports.proxy-public = 8555;
      security.acme.certs."main".domain = "*.dora.im";
      sops.placeholder = lib.genAttrs (map (name: "xray/${name}") secretNames) (name: "@${name}@") // {
        "proxy/passwd" = "@proxy/passwd@";
      };
      lib.self.data.dn42 = {
        ipv4 = "172.20.232.0/26";
        ipv6 = "fd53:90fd:4bb6::/48";
      };
    };
  };
  cases = {
    default = { };
    noBinaryLock = {
      singBoxLockExecutable = false;
    };
    packageOverride = {
      singBoxBuildTags = singBoxBuildTags ++ [ "with_clash_api" ];
      singBoxGoAMD64 = "v1";
    };
    resourceOverride = { };
    proxy = {
      needProxy = true;
    };
    single = {
      needProxy = true;
      proxyHosts = [ "relay.example" ];
    };
    noSocks = {
      socks = false;
    };
    xray = {
      core = "xray";
    };
    xrayAliases = {
      core = "xray";
      realityServerNames = [
        "speedtest.dora.im"
        "fra0-cu.speedtest.dora.im"
      ];
    };
    shoes = {
      core = "shoes";
    };
    shoesAliases = {
      core = "shoes";
      realityServerNames = [
        "speedtest.dora.im"
        "fra0-cu.speedtest.dora.im"
        "fra0-fra1-cu.speedtest.dora.im"
      ];
    };
    shoesNoBinaryLock = {
      core = "shoes";
      shoesLockExecutable = false;
    };
    xrayProxy = {
      core = "xray";
      needProxy = true;
    };
    xraySingle = {
      core = "xray";
      needProxy = true;
      proxyHosts = [ "relay.example" ];
    };
    xrayNoSocks = {
      core = "xray";
      socks = false;
    };
    xrayPacket = {
      core = "xray";
      xhttpMode = "packet-up";
    };
    xrayAlternate = {
      core = "xray";
      xrayPort = 16811;
      xhttpPath = "/alternate";
      serverName = "alternate.example";
    };
    packet = {
      xhttpMode = "packet-up";
    };
    alternate = {
      xrayPort = 16811;
      xhttpPath = "/alternate";
      serverName = "alternate.example";
    };
    alternateProxy = {
      needProxy = true;
      xhttpXmux = {
        maxConnections = "2-4";
        hMaxRequestTimes = "100-200";
        hMaxReusableSecs = "300-600";
        hKeepAlivePeriod = 30;
      };
      realityMaxTimeDifference = "30s";
    };
    paced = {
      needProxy = true;
      xhttpUplinkChunkSize = "131072-262144";
      xhttpScMaxEachPostBytes = "131072-262144";
      xhttpScMinPostsIntervalMs = "20-50";
    };
    xrayAlternateProxy = {
      core = "xray";
      needProxy = true;
      xhttpXmux = cases.alternateProxy.xhttpXmux;
    };
    legacy = {
      core = "sing-box";
    };
    legacyProxy = {
      core = "sing-box";
      needProxy = true;
    };
  };
  evaluate =
    name: args:
    let
      cfg =
        (import "${pkgs.path}/nixos/lib/eval-config.nix" {
          inherit pkgs;
          system = pkgs.stdenv.hostPlatform.system;
          modules = [
            fixtureSops
            (import ../nixos/modules/services/proxy/settings.nix args)
            {
              ports.proxy-public = 8555;
              networking.nftables.enable = name != "default";
              systemd.services.${serviceName} = lib.mkIf (name == "resourceOverride") {
                serviceConfig = {
                  MemoryMax = "128M";
                  MemoryHigh = "96M";
                };
                environment = {
                  GOMEMLIMIT = "64MiB";
                  GOGC = "80";
                };
              };
            }
          ];
        }).config;
      core = args.core or "sing-box-extended";
      serviceName =
        if core == "xray" then
          "xray"
        else if core == "shoes" then
          "shoes"
        else
          "sing-box";
      templateName =
        if core == "shoes" then "shoes-config-current.yaml" else "${serviceName}-config.json";
      template = cfg.sops.templates.${templateName};
      service =
        if core == "shoes" then cfg.systemd.services.shoes else cfg.systemd.services.${serviceName};
      package =
        if core == "xray" then
          cfg.services.xray.package
        else if core == "shoes" then
          null
        else
          cfg.services.sing-box.package;
      packageExecutable =
        if core == "shoes" then
          lib.head (lib.splitString " " service.serviceConfig.ExecStart)
        else
          lib.getExe package;
      moduleAssertions =
        ((import ../nixos/modules/services/proxy/vless.nix args) {
          config = cfg;
          inherit pkgs lib;
        }).assertions;
    in
    assert lib.all (entry: entry.assertion) moduleAssertions;
    {
      inherit args core serviceName;
      config = builtins.fromJSON template.content;
      templateMode = template.mode;
      templatePath = template.path;
      templateNames = builtins.attrNames cfg.sops.templates;
      inherit (template) restartUnits;
      secretModes = lib.mapAttrs (_: secret: secret.mode) cfg.sops.secrets;
      service = service.serviceConfig;
      requiredUnits = service.requires or [ ];
      afterUnits = service.after or [ ];
      binaryLockService = cfg.systemd.services."sing-box-binary-lock".serviceConfig or null;
      shoesBinaryLockService = cfg.systemd.services."shoes-binary-lock".serviceConfig or null;
      environment = service.environment or { };
      serviceNames = builtins.attrNames cfg.systemd.services;
      package = packageExecutable;
      buildTags = if package == null then [ ] else package.tags or [ ];
      goAMD64 = if package == null then null else package.GOAMD64 or null;
      xrayEnabled = cfg.services.xray.enable;
      singBoxEnabled = cfg.services.sing-box.enable;
      restartCommand = cfg.systemd.services.proxy-restart.serviceConfig.ExecStart;
      firewall = {
        tcp = cfg.networking.firewall.allowedTCPPorts;
        udp = cfg.networking.firewall.allowedUDPPorts;
        trustedInterfaces = cfg.networking.firewall.trustedInterfaces;
        extraCommands = cfg.networking.firewall.extraCommands;
        extraInputRules = cfg.networking.firewall.extraInputRules;
      };
      haproxy = cfg.services.haproxy.tcpProxies;
      tsubasaEnabled = cfg.services.tsubasa.enable or false;
    };
  fixtures = builtins.toJSON (lib.mapAttrs evaluate cases);
in
pkgs.runCommand "xray-config-test"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.openssl
      pkgs.xray
      pkgs.mihomo
      pkgs.sing-box
    ];
    fixturesFile = pkgs.writeText "xray-config-fixtures.json" fixtures;
    extended = lib.getExe extendedPackage;
  }
  ''
    python3 ${./xray-config-test.py} "$fixturesFile"
    touch "$out"
  ''
