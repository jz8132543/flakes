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
  control = hosts.${cdn.control}.config;
  cdnModule =
    (hosts.${cdn.control}.extendModules {
      modules = [ ../../nixos/modules/services/cdn/control.nix ];
    }).config;
  expectedMaxConn = ram: lib.min 32768 (lib.max 1024 (ram * 4));
  edgeContract =
    name:
    let
      c = edge.${name};
      expectedRoutes = builtins.unsafeDiscardStringContext (
        toString (pkgs.writeText "cdn-routes.map" (cdn.routesMapText c.networking.domain))
      );
      frontend = c.services.haproxy.frontends.ingress-tcp-443;
      backend = c.services.haproxy.backends.cdn_fra0;
    in
    c.services.cdn-haproxy.enable
    && !(c.systemd.services ? cdn-sync)
    && !(c.users.users ? cdn-sync)
    && c.services.haproxy.user == "haproxy"
    && c.services.haproxy.group == "haproxy"
    && c.services.haproxy.maxConnections == expectedMaxConn c.environment.networkTune.ram
    && c.services.haproxy.stats.address == "127.0.0.1:${toString c.ports.cdn-haproxy-metrics}"
    && c.systemd.services.haproxy.reloadIfChanged
    && lib.hasInfix "map_str(${expectedRoutes})" frontend
    && lib.hasInfix "option splice-auto" backend
    && lib.hasInfix "send-proxy-v2" backend
    &&
      c.systemd.services.haproxy.serviceConfig.LimitNOFILE
      == toString (c.services.haproxy.maxConnections * 4);
  expectedEdges = lib.attrNames cdn.edges;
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
        controlConfig = control.environment.etc."haproxy.cfg".source;
      }
      ''
        mkdir -p "$TMPDIR"
        openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 1 \
          -subj /CN=cdn-haproxy-check -keyout "$TMPDIR/key.pem" -out "$TMPDIR/cert.pem"
        printf '%s\n' 'userlist haproxy-auth' > "$TMPDIR/auth.cfg"
        cat "$TMPDIR/cert.pem" "$TMPDIR/key.pem" > "$TMPDIR/haproxy.pem"
        for config in "$direct" "$shared" "$controlConfig"; do
          sed "s#/var/lib/acme/main/haproxy.pem#$TMPDIR/haproxy.pem#g" \
            "$config" > "$TMPDIR/haproxy.cfg"
          haproxy -c -f "$TMPDIR/haproxy.cfg" -f "$TMPDIR/auth.cfg"
        done
        touch "$out"
      '';

  cdn-haproxy-roles =
    assert cdn.prepared == [ cdn.control ] ++ expectedEdges;
    assert cdn.published == expectedEdges;
    assert cdn.edges.sjc0.weight == 8;
    assert cdn.edges.lax0.weight == 4;
    assert cdn.edges.hkg0.weight == 2;
    assert lib.all edgeContract expectedEdges;
    assert control.services.cdn-haproxy.control;
    assert control.services.powerdns.enable;
    assert control.services.atc.tuning.enable;
    assert control.services.haproxy.proxies ? komari;
    assert lib.elem "haproxy" cdnModule.users.users.acme.extraGroups;
    assert control.services.haproxy.trustedProxyCIDRs == cdn.trustedProxies cdn.prepared;
    assert !(control.systemd.services ? cdn-sync);
    assert !(control.systemd.services ? cdn-seed);
    assert !(control.systemd.services ? cdn-state);
    assert !(control.systemd.services ? traffic-router);
    assert !(control.systemd.services ? atc-dns-steering);
    assert !(control.sops.secrets ? "cdn/etcd_ca");
    assert lib.hasInfix "local-address=94.249.174.75,2a0e:6a80:3:b60::"
      control.services.powerdns.extraConfig;
    assert !(lib.hasInfix "local-address=0.0.0.0" control.services.powerdns.extraConfig);
    assert !(lib.hasInfix "local-address=::" control.services.powerdns.extraConfig);
    assert lib.elem 53 control.networking.firewall.allowedTCPPorts;
    assert lib.elem 53 control.networking.firewall.allowedUDPPorts;
    assert lib.elem "127.0.0.1" control.services.dnsmasq.settings.listen-address;
    assert
      control.services.nginx.virtualHosts."m.${control.networking.domain}".locations ? "= /_cdn_healthz";
    assert lib.hasInfix "status"
      control.services.nginx.virtualHosts."m.${control.networking.domain}".locations."= /_cdn_healthz".return;
    pkgs.runCommand "cdn-haproxy-roles" { } ''touch "$out"'';

  cdn-haproxy-integration =
    pkgs.runCommand "cdn-haproxy-integration"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.haproxy
          pkgs.openssl
        ];
        CDN_HAPROXY = "${pkgs.haproxy}/bin/haproxy";
        OPENSSL = "${pkgs.openssl}/bin/openssl";
      }
      ''
        python3 -B ${../cdn-haproxy-static-integration.py}
        touch "$out"
      '';
}
