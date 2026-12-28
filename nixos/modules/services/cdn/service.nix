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
  upstreams = cfg.upstreams ports;
  trustedProxyAddresses = cfg.trustedProxies cfg.prepared;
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
  client = {
    sopsFile = config.sops-file.get "cdn-hosts/${hostName}.yaml";
    owner = "cdn-sync";
    mode = "0400";
    restartUnits = [ "cdn-sync.service" ];
  };
  sync = pkgs.writeText "cdn-edge.json" (
    builtins.toJSON {
      inherit upstreams;
      nodes = lib.filter (name: name != cfg.control) cfg.prepared;
      inherit (cfg) map socket;
      node = hostName;
      endpoint = "https://${cfg.control}.${domain}:${toString ports.cdn-config}";
      # The gateway presents the public ACME certificate. The mTLS CA below is
      # used by nginx to authenticate clients, not to verify its server cert.
      ca = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      cert = config.sops.secrets."cdn/etcd_client_cert".path;
      key = config.sops.secrets."cdn/etcd_client_key".path;
      heartbeat = "/run/cdn-sync/heartbeat.prom";
    }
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
      message = "The CDN HAProxy runtime-map path requires HAProxy >=3.2.";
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
  users.groups.cdn-sync = { };
  users.users.cdn-sync = {
    isSystemUser = true;
    group = "cdn-sync";
  };
  sops.secrets = {
    "cdn/etcd_ca" = client;
    "cdn/etcd_client_cert" = client;
    "cdn/etcd_client_key" = client;
  };
  services.haproxy = {
    trustedProxyCIDRs = lib.mkDefault trustedProxyAddresses;
    user = "cdn-sync";
    group = "cdn-sync";
    defaultsConfig = ''
      timeout connect 4s
      timeout client 15m
      timeout server 15m
      timeout http-request 10s
    '';
    frontends.ingress-http = lib.mkBefore (
      lib.optionalString (!shared) ''
        http-request return status 403 unless { req.hdr(host),lower,regsub(:80$,,),map_str(${cfg.map}) -m found }
      ''
    );
    frontends.ingress-tcp-443 = lib.mkMerge [
      (lib.mkBefore (
        lib.optionalString (!shared) ''
          tcp-request content reject if { req.ssl_hello_type 1 } !{ req.ssl_sni,lower,map_str(${cfg.map}) -m found }${
            lib.optionalString (
              passthroughNames != [ ]
            ) " !{ req.ssl_sni -i ${lib.concatStringsSep " " passthroughNames} }"
          }
        ''
      ))
      (lib.mkAfter ''
        use_backend %[req.ssl_sni,lower,map_str(${cfg.map})] if { req.ssl_hello_type 1 } { req.ssl_sni,lower,map_str(${cfg.map}) -m found }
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
  systemd.services.haproxy.serviceConfig = {
    StateDirectory = "cdn-haproxy";
    StateDirectoryMode = "0700";
    ExecStartPre = lib.mkAfter [ "${pkgs.coreutils}/bin/touch ${cfg.map}" ];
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
  systemd.tmpfiles.rules = [
    "L+ /run/prometheus-node-exporter/cdn-sync.prom - - - - /run/cdn-sync/heartbeat.prom"
  ];
  systemd.services.cdn-sync = {
    description = "Reconcile verified etcd snapshots with the CDN runtime map";
    wantedBy = [ "multi-user.target" ];
    after = [
      "haproxy.service"
      "sops-install-secrets.service"
    ];
    wants = [ "haproxy.service" ];
    path = [ pkgs.etcd ];
    environment.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
    serviceConfig = cfg.sandbox // {
      User = "cdn-sync";
      Group = "cdn-sync";
      RuntimeDirectory = "cdn-sync";
      StateDirectory = "cdn-haproxy";
      StateDirectoryMode = "0700";
      ExecStart = "${pkgs.python3}/bin/python3 -B ${./scripts}/sync.py ${sync}";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };
}
