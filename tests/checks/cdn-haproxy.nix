{
  config,
  fra0Pkgs,
  lib,
  ...
}:
let
  pkgs = fra0Pkgs;
  cdn = import ../../nixos/modules/services/cdn/settings.nix { inherit lib; };
  hosts = config.flake.nixosConfigurations;
  edge = lib.mapAttrs (
    name: _:
    (hosts.${name}.extendModules {
      modules = [ ../../nixos/modules/services/cdn/service.nix ];
    }).config
  ) cdn.edges;
  integrationEdge =
    (hosts.lax0.extendModules {
      modules = [
        ../../nixos/modules/services/cdn/service.nix
        (
          { lib, ... }:
          {
            ports.http = lib.mkForce 20080;
            ports.https = lib.mkForce 24443;
            ports.cdn-haproxy-metrics = lib.mkForce 29132;
            ports.ssh = lib.mkForce 22022;
            environment.altHTTPS = lib.mkForce 28443;
            services.haproxy.backends.cdn_fra0 = lib.mkForce ''
              option splice-auto
              default-server check inter 15s fall 2 rise 3 send-proxy-v2
              server origin4 127.0.0.1:24444
            '';
          }
        )
      ];
    }).config;
  control = hosts.${cdn.control}.config;
  originConfig = control.environment.etc."haproxy.cfg".source;
  edgeContract =
    name:
    let
      c = edge.${name};
      shared = cdn.edges.${name}.shared;
      unit = c.systemd.services.haproxy;
      hasStreamRelay = c.services.nginx.streamConfig != "";
    in
    unit.enable
    && !(c.systemd.services ? cdn-haproxy)
    && c.services.cdn-haproxy.enable
    && c.systemd.services.cdn-sync.enable
    && lib.all (key: c.sops.secrets."cdn/${key}".sopsFile == c.sops-file.get "cdn-hosts/${name}.yaml") [
      "etcd_ca"
      "etcd_client_cert"
      "etcd_client_key"
    ]
    && lib.all (port: lib.elem port c.networking.firewall.allowedTCPPorts) [
      80
      443
    ]
    && !(c.systemd.services ? traefik)
    && (shared || !c.services.nginx.enable || hasStreamRelay)
    && (name != "fra1" && name != "sjc1" || hasStreamRelay)
    && unit.serviceConfig.User == "cdn-sync"
    && unit.serviceConfig.Group == "cdn-sync"
    && c.services.haproxy.user == "cdn-sync"
    && c.services.haproxy.group == "cdn-sync"
    && c.services.haproxy.stats.address == "127.0.0.1:${toString c.ports.cdn-haproxy-metrics}"
    && lib.elem "haproxy.service" c.systemd.services.cdn-sync.after
    && lib.hasInfix "option splice-auto" c.services.haproxy.frontends.ingress-tcp-443
    && lib.hasInfix "req.ssl_sni,lower,map_str" c.services.haproxy.frontends.ingress-tcp-443
    && lib.hasInfix "use_backend ssh-ingress" c.services.haproxy.frontends.ingress-tcp-443
    && lib.hasInfix "use_backend tcp_shoes" c.services.haproxy.frontends.ingress-tcp-443
    && c.services.haproxy.tcpProxies.shoes.passthrough
    && c.services.haproxy.tcpProxies.shoes.splice
    && c.services.haproxy.tcpProxies.shoes.serverNames != [ ]
    && c.systemd.services.shoes.enable
    && c.systemd.services.tsubasa.enable
    && lib.elem c.ports.proxy-public c.networking.firewall.allowedTCPPorts
    && lib.elem c.ports.proxy-public c.networking.firewall.allowedUDPPorts
    && !(c.systemd.services ? pingap);
in
{
  cdn-haproxy-config =
    pkgs.runCommand "cdn-haproxy-config"
      {
        nativeBuildInputs = [
          pkgs.haproxy
          pkgs.openssl
        ];
        direct = edge.lax0.environment.etc."haproxy.cfg".source;
        shared = edge.hkg0.environment.etc."haproxy.cfg".source;
        origin = originConfig;
      }
      ''
        mkdir -p "$TMPDIR"
        openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 1 \
          -subj /CN=cdn-haproxy-check -keyout "$TMPDIR/key.pem" -out "$TMPDIR/cert.pem"
        cat "$TMPDIR/cert.pem" "$TMPDIR/key.pem" > "$TMPDIR/haproxy.pem"
        printf '%s\n' 'userlist haproxy-auth' > "$TMPDIR/auth.cfg"
        printf '%s\n' 'm.dora.im cdn_fra0' 'hkg0.dora.im cdn_fra0' > "$TMPDIR/routes.map"
        for config in "$direct" "$shared" "$origin"; do
          sed -e "s#/var/lib/cdn-haproxy/routes.map#$TMPDIR/routes.map#g" \
              -e "s#/run/haproxy/haproxy.sock#$TMPDIR/admin.sock#g" \
              -e "s#/var/lib/acme/main/haproxy.pem#$TMPDIR/haproxy.pem#g" \
              "$config" > "$TMPDIR/haproxy.cfg"
          haproxy -c -f "$TMPDIR/haproxy.cfg" -f "$TMPDIR/auth.cfg"
        done
        touch "$out"
      '';

  cdn-haproxy-hosts =
    assert builtins.length config.flake.hostNames == 13;
    assert lib.all (name: hosts.${name}.config.services.haproxy.enable) config.flake.hostNames;
    pkgs.runCommand "cdn-haproxy-hosts" { } ''touch "$out"'';

  cdn-haproxy-roles =
    assert
      cdn.prepared == [
        "fra0"
        "sjc0"
      ];
    assert cdn.published == [ ];
    assert edgeContract "sjc0";
    assert lib.all (
      route: route.remotePort == 8555
    ) hosts.cu.config.services.kernel-relay.udpStreamRelay.routes;
    assert hosts.cu.config.services.kernel-relay.udpStreamRelay.enable;
    assert hosts.cu.config.services.kernel-relay.udpStreamRelay.routes != [ ];
    assert control.services.cdn-haproxy.control;
    assert control.services.atc.tuning.enable;
    assert
      control.sops.secrets."cdn/etcd_ca".sopsFile
      == control.sops-file.get "cdn-hosts/${cdn.control}.yaml";
    assert control.services.etcd.listenClientUrls == [ "http://127.0.0.1:2379" ];
    assert control.services.etcd.listenPeerUrls == [ "http://127.0.0.1:2380" ];
    assert lib.all (name: control.systemd.services.${name}.enable) [
      "etcd"
      "cdn-seed"
      "cdn-state"
      "traffic-router"
      "atc-dns-steering"
    ];
    assert control.services.nginx.virtualHosts.${control.networking.fqdn}.listen != [ ];
    assert control.networking.nftables.tables ? cdn-control;
    assert control.services.haproxy.proxies ? cdn-health;
    assert lib.hasInfix "expect-proxy layer4 if cdn_edge"
      control.services.haproxy.frontends.ingress-tcp-443;
    assert lib.hasInfix "acl cdn_edge src" control.services.haproxy.frontends.ingress-tcp-443;
    pkgs.runCommand "cdn-haproxy-roles" { } ''touch "$out"'';

  cdn-haproxy-integration =
    pkgs.runCommand "cdn-haproxy-integration"
      {
        nativeBuildInputs = with pkgs; [
          (python3.withPackages (_: [ ]))
          openssl
          haproxy
          etcd
          nginx
          coreutils
        ];
        CDN_HAPROXY = "${pkgs.haproxy}/bin/haproxy";
        CDN_SCRIPTS = ../../nixos/modules/services/cdn/scripts;
        CDN_CONFIG = integrationEdge.environment.etc."haproxy.cfg".source;
        CDN_GATEWAY = pkgs.writeText "cdn-haproxy-gateway.conf" (
          import ../../nixos/modules/services/cdn/gateway.nix {
            api = "127.0.0.1:23791";
            ca = "@CA@";
          }
        );
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        python3 -B ${../cdn-haproxy-integration.py}
        touch "$out"
      '';

  cdn-haproxy-publish =
    pkgs.runCommand "cdn-haproxy-publish"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (_: [ ])) ];
        PUBLISH_TEST_SOURCE = ../cdn-haproxy-publish.py;
        PUBLISH_SOURCE = ../../nixos/modules/services/cdn/scripts/publish.py;
      }
      ''
        mkdir -p "$TMPDIR/tests" "$TMPDIR/nixos/modules/services/cdn/scripts"
        cp "$PUBLISH_TEST_SOURCE" "$TMPDIR/tests/cdn-haproxy-publish.py"
        cp "$PUBLISH_SOURCE" "$TMPDIR/nixos/modules/services/cdn/scripts/publish.py"
        python3 -B "$TMPDIR/tests/cdn-haproxy-publish.py"
        touch "$out"
      '';

  cdn-haproxy-sync =
    pkgs.runCommand "cdn-haproxy-sync"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (_: [ ])) ];
        SYNC_TEST_SOURCE = ../cdn-haproxy-sync.py;
        PUBLISH_TEST_SOURCE = ../cdn-haproxy-publish.py;
        SYNC_SOURCE = ../../nixos/modules/services/cdn/scripts/sync.py;
        PUBLISH_SOURCE = ../../nixos/modules/services/cdn/scripts/publish.py;
      }
      ''
        mkdir -p "$TMPDIR/tests" "$TMPDIR/nixos/modules/services/cdn/scripts"
        cp "$SYNC_TEST_SOURCE" "$TMPDIR/tests/cdn-haproxy-sync.py"
        cp "$PUBLISH_TEST_SOURCE" "$TMPDIR/tests/cdn-haproxy-publish.py"
        cp "$SYNC_SOURCE" "$TMPDIR/nixos/modules/services/cdn/scripts/sync.py"
        cp "$PUBLISH_SOURCE" "$TMPDIR/nixos/modules/services/cdn/scripts/publish.py"
        python3 -B "$TMPDIR/tests/cdn-haproxy-sync.py"
        touch "$out"
      '';

  cdn-control =
    pkgs.runCommand "cdn-control"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (_: [ ])) ];
        CONTROL_TEST_SOURCE = ../cdn-control.py;
        CONTROL_SOURCE = ../../nixos/modules/services/cdn/scripts/control.py;
      }
      ''
        mkdir -p "$TMPDIR/tests" "$TMPDIR/nixos/modules/services/cdn/scripts"
        cp "$CONTROL_TEST_SOURCE" "$TMPDIR/tests/cdn-control.py"
        cp "$CONTROL_SOURCE" "$TMPDIR/nixos/modules/services/cdn/scripts/control.py"
        python3 -B "$TMPDIR/tests/cdn-control.py"
        touch "$out"
      '';

  cdn-quality =
    pkgs.runCommand "cdn-quality"
      {
        nativeBuildInputs = [ (pkgs.python3.withPackages (_: [ ])) ];
        QUALITY_TEST_SOURCE = ../cdn-quality.py;
        QUALITY_SOURCE = ../../nixos/modules/services/cdn/quality.py;
      }
      ''
        mkdir -p "$TMPDIR/tests" "$TMPDIR/nixos/modules/services/cdn"
        cp "$QUALITY_TEST_SOURCE" "$TMPDIR/tests/cdn-quality.py"
        cp "$QUALITY_SOURCE" "$TMPDIR/nixos/modules/services/cdn/quality.py"
        export PYTHONPATH="$TMPDIR/nixos/modules/services/cdn"
        python3 -B "$TMPDIR/tests/cdn-quality.py"
        touch "$out"
      '';
}
