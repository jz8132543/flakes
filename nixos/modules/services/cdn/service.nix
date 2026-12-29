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
  resolvedServices = lib.mapAttrs (_: rawTarget: cfg.resolveTarget domain rawTarget) cfg.services;
  uniqueTargets = lib.listToAttrs (
    map (target: lib.nameValuePair target.backendName target) (lib.attrValues resolvedServices)
  );
  routesMapText = lib.concatStringsSep "\n" (
    map (name: "${name}.${domain} ${resolvedServices.${name}.backendName}") (
      lib.attrNames resolvedServices
    )
  );
  routesMap = pkgs.writeText "cdn-routes.map" routesMapText;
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
  resolverConfig = ''
    nameserver local 127.0.0.1:53
    resolve_retries 3
    timeout resolve 1s
    timeout retry 1s
    hold valid 60s
    hold other 30s
    hold refused 30s
    hold nx 30s
    hold timeout 30s
    hold obsolete 24h
  '';
  backendConfig = target: ''
    default-server check inter 10s fall 2 rise 3 resolvers cdn_dns init-addr last,libc,none${lib.optionalString target.sendProxyV2 " send-proxy-v2 check-send-proxy"}
    server origin4 ${target.fqdn}:${toString ports.https} resolve-prefer ipv4
    ${lib.optionalString target.hasIpv6 "server origin6 ${target.fqdn}:${toString ports.https} resolve-prefer ipv6 backup"}
  '';
  backendNames = map (rawTarget: (cfg.resolveTarget domain rawTarget).backendName) (
    lib.unique (lib.attrValues cfg.services)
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
      assertion = builtins.length backendNames == builtins.length (lib.unique backendNames);
      message = "CDN target backend names must be unique after normalization.";
    }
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
    resolvers.cdn_dns = resolverConfig;
    ingressTlsInspectRules = lib.optionalString (!shared) ''
      tcp-request content reject if { req.ssl_hello_type 1 } !{ req.ssl_sni,lower,map_str(${routesMap}) -m found }${
        lib.optionalString (
          passthroughNames != [ ]
        ) " !{ req.ssl_sni -i ${lib.concatStringsSep " " passthroughNames} }"
      }
    '';
    frontends.ingress-http = lib.mkBefore (
      lib.optionalString (!shared) ''
        http-request return status 403 unless { req.hdr(host),lower,regsub(:80$,,),map_str(${routesMap}) -m found }
      ''
    );
    frontends.ingress-tcp-443 = lib.mkAfter ''
      use_backend %[req.ssl_sni,lower,map_str(${routesMap})] if { req.ssl_hello_type 1 } { req.ssl_sni,lower,map_str(${routesMap}) -m found }
    '';
    backends = lib.mapAttrs (_: backendConfig) uniqueTargets;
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
