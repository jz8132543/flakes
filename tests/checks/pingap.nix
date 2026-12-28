{
  config,
  fra0Pkgs,
  lib,
  ...
}:
let
  pkgs = fra0Pkgs;
  cdn = import ../../nixos/modules/services/pingap/settings.nix { inherit lib; };
  defaultSopsRules = (import ../../nixago/sops-yaml.nix { inherit lib; }).creation_rules;
  sopsRules = defaultSopsRules;
  namespaceFiles = [
    "alist"
    "cortendesk"
    "dkim"
    "dsh"
    "hydra"
    "matrix"
    "mastodon"
    "media"
    "openclaw"
    "ssh"
    "telegram"
    "traefik"
    "xray"
  ];
  hosts = config.flake.nixosConfigurations;
  # Exercise the future roles without changing the real deployment lists.
  edges = lib.mapAttrs (
    name: _:
    (hosts.${name}.extendModules {
      modules = [
        {
          disabledModules = [ ../../nixos/modules/services/cdn/service.nix ];
        }
        ../../nixos/modules/services/pingap/service.nix
      ];
    }).config
  ) cdn.edges;
  control =
    (hosts.${cdn.control}.extendModules {
      modules = [
        {
          disabledModules = [
            ../../nixos/modules/services/cdn/control.nix
            ../../nixos/modules/services/atc/edge.nix
            ../../nixos/modules/services/atc/roles.nix
            ../../nixos/modules/services/atc/ops.nix
            ../../nixos/modules/services/atc/monitor.nix
          ];
        }
        ../../nixos/modules/services/pingap/control.nix
      ];
    }).config;
  inherit (edges.sjc0.networking) domain;
  inherit (edges.sjc0) ports;
  host = "${cdn.probe.service}.${domain}";
  settings = (pkgs.formats.toml { }).generate "pingap-test-settings.toml" (cdn.settings domain ports);
  api = "127.0.0.1:${toString ports.etcd-client}";
  gateway = "127.0.0.1:${toString ports.cdn-config}";
  admin = control.systemd.services.pingap-admin;
  tcpProxies = edges.sjc0.services.haproxy.tcpProxies;
  route = {
    inherit (tcpProxies) pingap-cdn;
  };
  edgeContract =
    name:
    let
      c = edges.${name};
      original = hosts.${name}.config;
      active = false;
      inherit (cdn.edges.${name}) shared;
      inherit (c.services) haproxy;
      unit = c.systemd.services.pingap;
      routers = haproxy.tcpProxies;
    in
    (original.systemd.services ? pingap) == active
    && (original.sops.secrets ? "pingap/etcd_client_key") == active
    && lib.all (key: c.sops.secrets."pingap/${key}".sopsFile == c.sops-file.get "pingap.yaml") [
      "etcd_client_cert"
      "etcd_client_key"
    ]
    && original.services.haproxy.enable
    && unit.enable
    && c.systemd.services.shoes.enable
    && lib.elem 8555 c.networking.firewall.allowedTCPPorts
    && lib.elem 8555 c.networking.firewall.allowedUDPPorts
    && !(routers ? xray)
    && !(haproxy.tcpProxies ? xray)
    && (routers ? pingap-cdn) == shared
    && haproxy.enable
    && unit.serviceConfig.AmbientCapabilities == lib.optional (!shared) "CAP_NET_BIND_SERVICE"
    && unit.environment.PINGAP_EDGE_ADDR == (if shared then "127.0.0.1:19443" else "[::]:443")
    && (
      !shared
      || (
        routers.pingap-cdn.passthrough && lib.hasInfix "backend tcp_pingap_cdn" c.services.haproxy.config
      )
    )
    && (name != "hkg0" && name != "sjc0" || haproxy.proxies ? talk-edge-signaling)
    && (name != "sjc0" || haproxy.proxies ? derp);
in
{
  pingap-roles =
    assert lib.all edgeContract [
      "hkg0"
      "lax0"
      "sjc0"
      "sjc1"
    ];
    assert control.services.etcd.listenClientUrls == [ "http://127.0.0.1:2379" ];
    assert control.services.etcd.listenPeerUrls == [ "http://127.0.0.1:2380" ];
    assert lib.all (name: control.systemd.services.${name}.enable) [
      "etcd"
      "pingap-seed"
      "pingap-admin"
      "traffic-router"
      "atc-dns-steering"
    ];
    assert !(control.systemd.services ? traffic-ops || control.systemd.services ? traffic-monitor);
    assert control.sops.secrets."pingap/etcd_ca".sopsFile == control.sops-file.get "pingap.yaml";
    assert
      let
        matrixFile = control.sops-file.get "matrix.yaml";
      in
      control.sops-file.namespace "matrix"
      == (if builtins.pathExists matrixFile then matrixFile else control.sops-file.get "common.yaml");
    assert !(lib.any (rule: rule.path_regex == "^secrets/cdn\\.yaml$") sopsRules);
    assert !(lib.any (rule: rule.path_regex == "^secrets/pingap\\.yaml$") sopsRules);
    assert lib.all (
      name: lib.any (rule: rule.path_regex == "^secrets/${name}\\.yaml$") sopsRules
    ) namespaceFiles;
    assert
      control.systemd.services.pingap-admin.environment.PINGAP_ADMIN_ADDR == "127.0.0.1:3018/pingap";
    assert
      lib.intersectLists [
        ports.etcd-client
        ports.etcd-peer
        ports.pingap-admin
        ports.cdn-config
      ] control.networking.firewall.allowedTCPPorts == [ ports.cdn-config ];
    pkgs.runCommand "pingap-roles" { } ''touch "$out"'';

  pingap-integration =
    pkgs.runCommand "pingap-integration"
      {
        nativeBuildInputs = with pkgs; [
          (python3.withPackages (ps: [ ps.tomli-w ]))
          openssl
          etcd
          nginx
          haproxy
          pkgs.pingap
          coreutils
        ];
        fixture = pkgs.writeText "pingap-test.json" (
          builtins.toJSON {
            inherit
              api
              gateway
              route
              settings
              host
              ;
            inherit (cdn) prefix;
            peer = "127.0.0.1:${toString ports.etcd-peer}";
            etcd = control.services.etcd.extraConf;
            publisher = ../../nixos/modules/services/pingap/scripts/publish.py;
            gatewayConfig = import ../../nixos/modules/services/pingap/gateway.nix {
              inherit api;
              ca = "@CA@";
            };
            clientUrl = cdn.clientUrl gateway "@CERT@" "@KEY@";
            admin = pkgs.writeShellScript "pingap-admin-test" admin.script;
            adminEnv = { inherit (admin.environment) PINGAP_ADMIN_ADDR PINGAP_ADMIN_USER PINGAP_CONF; };
            shared = cdn.listeners ports true;
            # Use unprivileged ports in the build's private network namespace.
            direct = cdn.listeners (
              ports
              // {
                https = 20443;
                http = 20080;
              }
            ) false;
          }
        );
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        python3 -B ${../pingap-integration.py} "$fixture"
        touch "$out"
      '';
}
