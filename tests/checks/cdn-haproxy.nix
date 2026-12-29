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
  edgeHosts = lib.getAttrs (lib.attrNames cdn.edges) hosts;
  control = hosts.${cdn.control}.config;
  controlTimeout = control.services.haproxy.timeouts;
  edgeTimeout = edgeHosts.fra1.config.services.haproxy.timeouts;
  zoneFile =
    lib.findFirst (file: lib.hasSuffix ".zone" (toString file))
      (throw "missing PowerDNS zone file in pdns.restartTriggers")
      control.systemd.services.pdns.restartTriggers;
  expectedMaxConn = ram: lib.min 32768 (lib.max 1024 (ram * 4));
  edgeContract =
    name:
    let
      c = edgeHosts.${name}.config;
      routesText = lib.concatStringsSep "\n" (
        map (name: "${name}.${c.networking.domain} cdn_${cdn.services.${name}}") (
          lib.attrNames cdn.services
        )
      );
      expectedRoutes = builtins.unsafeDiscardStringContext (
        toString (pkgs.writeText "cdn-routes.map" routesText)
      );
      frontend = c.services.haproxy.frontends.ingress-tcp-443;
      backend = c.services.haproxy.backends.cdn_fra0;
    in
    c.services.cdn-haproxy.enable
    && !(c.systemd.services ? cdn-sync)
    && !(c.users.users ? cdn-sync)
    && c.services.haproxy.user == "haproxy"
    && c.services.haproxy.group == "haproxy"
    && c.services.haproxy.maxConnections == expectedMaxConn (c.environment.networkTune.ram or null)
    && c.services.haproxy.stats.address == "127.0.0.1:${toString c.ports.cdn-haproxy-metrics}"
    && c.systemd.services.haproxy.reloadIfChanged
    && lib.hasInfix "map_str(${expectedRoutes})" frontend
    && lib.hasInfix "option splice-auto" c.services.haproxy.config
    && lib.hasInfix "check-send-proxy" backend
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
        direct = edgeHosts.lax0.config.environment.etc."haproxy.cfg".source;
        shared = edgeHosts.hkg0.config.environment.etc."haproxy.cfg".source;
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
          if ! grep -Fq 'stats socket /run/haproxy/haproxy.sock mode 660 expose-fd listeners level admin' "$TMPDIR/haproxy.cfg"; then
            printf '%s\n' "missing shared HAProxy admin socket in $config" >&2
            exit 1
          fi
          haproxy -c -f "$TMPDIR/haproxy.cfg" -f "$TMPDIR/auth.cfg"
        done
        touch "$out"
      '';

  cdn-haproxy-roles =
    assert lib.all (edge: edge.weight >= 1 && edge.ipv4 != null) (lib.attrValues cdn.edges);
    assert !edgeHosts.fra1.config.services.nginx.enable;
    assert lib.all edgeContract expectedEdges;
    assert control.services.cdn-haproxy.control;
    assert control.services.powerdns.enable;
    assert control.boot.kernel.sysctl."net.ipv6.ip_nonlocal_bind" == 1;
    assert
      control.services.haproxy.maxConnections
      == expectedMaxConn (control.environment.networkTune.ram or null);
    assert lib.hasInfix "option splice-auto" control.services.haproxy.config;
    assert controlTimeout.client == "15m";
    assert controlTimeout.httpRequest == "10s";
    assert controlTimeout.clientFin == "15s";
    assert controlTimeout.serverFin == "15s";
    assert edgeTimeout.client == "15m";
    assert edgeTimeout.httpRequest == "10s";
    assert edgeTimeout.clientFin == "15s";
    assert edgeTimeout.serverFin == "15s";
    assert lib.elem "network-online.target" control.systemd.services.pdns.after;
    assert lib.hasInfix "ifurlup('https://m.dora.im/_cdn_healthz'" (builtins.readFile zoneFile);
    assert lib.hasInfix "stringmatch='ok'" (builtins.readFile zoneFile);
    assert control.services.haproxy.proxies ? komari;
    assert lib.elem "haproxy" control.users.users.acme.extraGroups;
    assert lib.all (edge: lib.elem "${edge.ipv4}/32" control.services.haproxy.trustedProxyCIDRs) (
      lib.attrValues cdn.edges
    );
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
    assert lib.hasInfix "ok"
      control.services.nginx.virtualHosts."m.${control.networking.domain}".locations."= /_cdn_healthz".return;
    pkgs.runCommand "cdn-haproxy-roles" { } ''touch "$out"'';

  cdn-powerdns-zone-check =
    let
      namedConf = pkgs.writeText "cdn-zone-check-named.conf" ''
        zone "cdn.dora.im" {
          type master;
          file "${zoneFile}";
        };
      '';
    in
    pkgs.runCommand "cdn-powerdns-zone-check"
      {
        nativeBuildInputs = [ pkgs.pdns ];
      }
      ''
        mkdir -p "$TMPDIR/pdns"
        cat > "$TMPDIR/pdns/pdns.conf" <<EOF
        launch=bind
        bind-config=${namedConf}
        local-address=127.0.0.1
        local-port=15354
        enable-lua-records=yes
        EOF
        ${pkgs.pdns}/bin/pdnsutil --config-dir="$TMPDIR/pdns" zone check cdn.dora.im
        touch "$out"
      '';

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
