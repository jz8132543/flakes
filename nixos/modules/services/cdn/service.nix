{
  config,
  lib,
  nixosModules,
  pkgs,
  ...
}:
let
  cfg = import ./settings.nix { inherit lib; };
  inherit (config) ports;
  inherit (config.networking) domain hostName;
  inherit (cfg.edges.${hostName}) shared;
  routesMap = pkgs.writeText "cdn-routes.map" (cfg.routesMapText domain);
  upstreams = cfg.upstreams ports;
  trustedProxyAddresses = cfg.trustedProxies cfg.prepared;
  ramMB = config.environment.networkTune.ram or null;
  autoMaxConn = if ramMB == null then 4096 else lib.min 32768 (lib.max 1024 (ramMB * 4));
  passthroughNames = lib.unique (
    lib.concatMap (
      proxy:
      if proxy.passthrough && builtins.elem "https" proxy.entryPoints then
        if proxy.serverNames != [ ] then
          proxy.serverNames
        else
          let
            match = builtins.match "^HostSNI\\(`(.*)`\\)$" proxy.rule;
          in
          lib.optional (match != null && builtins.head match != "*") (builtins.head match)
      else
        [ ]
    ) (lib.attrValues config.services.haproxy.tcpProxies)
  );
in
{
  imports = [
    ./options.nix
    nixosModules.services.haproxy
  ];
  services.cdn-haproxy.enable = true;
  assertions = [
    {
      assertion = lib.versionAtLeast pkgs.haproxy.version "3.2";
      message = "The CDN HAProxy route path requires HAProxy >=3.2.";
    }
    {
      assertion =
        shared || (config.services.haproxy.proxies == { } && !config.services.easytierMesh.enable);
      message = "Direct CDN edges cannot have local HTTP routes or EasyTier web services.";
    }
  ];
  # Direct edges may still use Nginx stream for existing UDP relays. Only
  # disable Nginx when it has no stream listener that must remain available.
  services.nginx.enable = lib.mkIf (!shared && config.services.nginx.streamConfig == "") (
    lib.mkForce false
  );
  services.haproxy = {
    maxConnections = lib.mkDefault autoMaxConn;
    trustedProxyCIDRs = lib.mkDefault trustedProxyAddresses;
    defaultsConfig = ''
      timeout connect 4s
      timeout client 15m
      timeout server 15m
      timeout tunnel 15m
      timeout http-request 10s
    '';
    frontends.ingress-http = lib.mkBefore (
      lib.optionalString (!shared) ''
        http-request return status 403 unless { req.hdr(host),lower,regsub(:80$,,),map_str(${routesMap}) -m found }
      ''
    );
    frontends.ingress-tcp-443 = lib.mkMerge [
      (lib.mkBefore (
        lib.optionalString (!shared) ''
          tcp-request content reject if { req.ssl_hello_type 1 } !{ req.ssl_sni,lower,map_str(${routesMap}) -m found }${
            lib.optionalString (
              passthroughNames != [ ]
            ) " !{ req.ssl_sni -i ${lib.concatStringsSep " " passthroughNames} }"
          }
        ''
      ))
      (lib.mkAfter ''
        use_backend %[req.ssl_sni,lower,map_str(${routesMap})] if { req.ssl_hello_type 1 } { req.ssl_sni,lower,map_str(${routesMap}) -m found }
      '')
    ];
    backends = lib.mapAttrs' (
      name: upstream:
      lib.nameValuePair "cdn_${name}" ''
        option splice-auto
        default-server check inter ${toString upstream.check_seconds}s fall 2 rise 3 send-proxy-v2
        server origin4 ${upstream.ipv4}:${toString upstream.port}
        ${lib.optionalString (
          upstream.ipv6 != null
        ) "server origin6 [${upstream.ipv6}]:${toString upstream.port} backup"}
      ''
    ) upstreams;
    stats = {
      enable = true;
      address = "127.0.0.1:${toString ports.cdn-haproxy-metrics}";
    };
  };
  services.cluster-monitoring.client.extraScrapeTargets = [
    {
      job_name = "cdn-haproxy";
      static_configs = [
        {
          targets = [ "127.0.0.1:${toString ports.cdn-haproxy-metrics}" ];
          labels.instance = hostName;
        }
      ];
    }
  ];
}
