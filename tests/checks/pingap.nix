{
  config,
  fra0Pkgs,
  lib,
  ...
}:
let
  pkgs = fra0Pkgs;
  cdn = import ../../nixos/modules/services/pingap/settings.nix { inherit lib; };
  pingapRecipient = lib.concatStrings (lib.replicate 62 "a");
  sopsRules =
    (import ../../nixago/sops-yaml.nix {
      inherit lib;
      pingapSharedRecipient = pingapRecipient;
    }).creation_rules;
  defaultSopsRules = (import ../../nixago/sops-yaml.nix { inherit lib; }).creation_rules;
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
      modules = [ ../../nixos/modules/services/pingap/service.nix ];
    }).config
  ) cdn.edges;
  control =
    (hosts.${cdn.control}.extendModules {
      modules = [
        {
          disabledModules = map (file: ../../nixos/modules/services/atc/${file}.nix) [
            "edge"
            "roles"
            "ops"
            "monitor"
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
  gateway = "127.0.0.1:${toString ports.pingap-config}";
  admin = control.systemd.services.pingap-admin;
  inherit (edges.sjc0.services.traefik.dynamicConfigOptions) tcp;
  route = {
    tcp.routers = { inherit (tcp.routers) pingap-cdn; };
    tcp.services = { inherit (tcp.services) pingap-cdn; };
  };
  edgeContract =
    name:
    let
      c = edges.${name};
      original = hosts.${name}.config;
      active = lib.elem name cdn.prepared;
      shared = lib.elem name [
        "hkg0"
        "sjc0"
      ];
      inherit (c.services) traefik;
      unit = c.systemd.services.pingap;
      routers = traefik.dynamicConfigOptions.tcp.routers or { };
    in
    (original.systemd.services ? pingap) == active
    && (original.sops.secrets ? "pingap/etcd_client_key") == active
    && lib.all (key: c.sops.secrets."pingap/${key}".sopsFile == c.sops-file.get "pingap.yaml") [
      "etcd_client_cert"
      "etcd_client_key"
    ]
    && (active || original.services.traefik.enable == (name != "sjc1"))
    && unit.enable
    && c.systemd.services.shoes.enable
    && lib.elem 8555 c.networking.firewall.allowedTCPPorts
    && lib.elem 8555 c.networking.firewall.allowedUDPPorts
    && !(routers ? xray)
    && !(traefik.dynamicConfigOptions ? tcp.services.xray)
    && (routers ? pingap-cdn) == shared
    && traefik.enable == shared
    && c.services.nginx.enable == shared
    && unit.serviceConfig.AmbientCapabilities == lib.optional (!shared) "CAP_NET_BIND_SERVICE"
    && unit.environment.PINGAP_EDGE_ADDR == (if shared then "127.0.0.1:19443" else "[::]:443")
    && (
      !shared
      || (
        routers.pingap-cdn.tls.passthrough
        && traefik.proxies ? talk-edge-signaling
        && !traefik.staticConfigOptions.entryPoints.https.proxyProtocol.insecure
        && !traefik.staticConfigOptions.entryPoints.https.forwardedHeaders.insecure
      )
    )
    && (name != "sjc0" || traefik.proxies ? derp);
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
    assert
      let
        rule = lib.findFirst (entry: entry.path_regex == "^secrets/pingap\\.yaml$") null sopsRules;
      in
      rule != null
      &&
        rule.key_groups == [
          {
            pgp = [ ];
            age = [ pingapRecipient ];
          }
        ];
    assert !(lib.any (rule: rule.path_regex == "^secrets/pingap\\.yaml$") defaultSopsRules);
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
        ports.pingap-config
      ] control.networking.firewall.allowedTCPPorts == [ ports.pingap-config ];
    pkgs.runCommand "pingap-roles" { } ''touch "$out"'';

  pingap-integration =
    pkgs.runCommand "pingap-integration"
      {
        nativeBuildInputs = with pkgs; [
          (python3.withPackages (ps: [ ps.tomli-w ]))
          openssl
          etcd
          nginx
          traefik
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
