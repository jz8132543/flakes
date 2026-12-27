{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = import ./settings.nix { inherit lib; };
  inherit (config) ports;
  inherit (config.networking) domain hostName;
  inherit (cfg.edges.${hostName}) shared;
  listeners = cfg.listeners ports shared;
  capabilities = lib.optional (!shared) "CAP_NET_BIND_SERVICE";
  client = {
    sopsFile = config.sops-file.get "pingap.yaml";
    owner = "pingap";
    mode = "0400";
    restartUnits = [ "pingap.service" ];
  };
  endpoint = "${cfg.control}.${domain}:${toString ports.pingap-config}";
  localProxy = {
    insecure = lib.mkForce false;
    trustedIPs = lib.mkForce [
      "127.0.0.1/32"
      "::1/128"
    ];
  };
in
{
  # EasyTier imports Traefik even when disabled. Only an active direct edge
  # takes over its public sockets; shared edges still serve local HTTP apps.
  services.traefik.enable = lib.mkIf (!shared) (lib.mkForce false);
  systemd.services.traefik-certs-dumper.enable = lib.mkIf (!shared) (lib.mkForce false);
  services.nginx.enable = lib.mkIf (!shared) (lib.mkForce false);
  assertions = [
    {
      assertion = shared == config.services.traefik.enable;
      message = "Pingap and Traefik must have exactly one public HTTPS listener.";
    }
    {
      assertion =
        shared || (config.services.traefik.proxies == { } && !config.services.easytierMesh.enable);
      message = "An edge with local HTTP services needs the shared Traefik entrance.";
    }
  ];
  users.groups.pingap = { };
  users.users.pingap = {
    isSystemUser = true;
    group = "pingap";
  };
  sops.secrets = {
    "pingap/etcd_client_cert" = client;
    "pingap/etcd_client_key" = client;
  };
  services.traefik.staticConfigOptions.entryPoints = lib.mkIf shared (
    lib.genAttrs [ "http" "https" ] (_: {
      forwardedHeaders = localProxy;
      proxyProtocol = localProxy;
    })
  );
  services.traefik.tcpProxies.pingap-cdn = lib.mkIf shared {
    entryPoints = [ "https" ];
    passthrough = true;
    priority = 1000;
    rule = lib.concatMapStringsSep " || " (name: "HostSNI(`${name}`)") (
      lib.attrNames (cfg.routes domain)
    );
    target = listeners.PINGAP_EDGE_ADDR;
  };
  networking.firewall.allowedTCPPorts = lib.optionals (!shared) [
    ports.http
    ports.https
  ];
  services.cluster-monitoring.client.extraScrapeTargets = [
    {
      job_name = "pingap";
      static_configs = [
        {
          targets = [ "127.0.0.1:${toString ports.pingap-metrics}" ];
          labels.instance = hostName;
        }
      ];
    }
  ];
  systemd.services.pingap = {
    description = "Pingap CDN SNI passthrough";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "sops-install-secrets.service"
    ];
    requires = [ "sops-install-secrets.service" ];
    environment = listeners // {
      PINGAP_CONF =
        cfg.clientUrl endpoint config.sops.secrets."pingap/etcd_client_cert".path
          config.sops.secrets."pingap/etcd_client_key".path;
      SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      TOKIO_WORKER_THREADS = "1";
    };
    serviceConfig = cfg.resources (config.environment.networkTune.ram < 1024) // {
      User = "pingap";
      Group = "pingap";
      ExecStart = "${lib.getExe pkgs.pingap} --autoreload --strict";
      Restart = "on-failure";
      RestartSec = "10s";
      TimeoutStopSec = "35s";
      AmbientCapabilities = capabilities;
      CapabilityBoundingSet = capabilities;
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
    };
  };
}
