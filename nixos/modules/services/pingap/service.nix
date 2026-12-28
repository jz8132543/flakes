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
  endpoint = "${cfg.control}.${domain}:${toString ports.cdn-config}";
in
{
  assertions = [
    {
      assertion = config.services.haproxy.enable;
      message = "Pingap requires the shared HAProxy public ingress.";
    }
    {
      assertion =
        shared || (config.services.haproxy.proxies == { } && !config.services.easytierMesh.enable);
      message = "An edge with local HTTP services needs the shared HAProxy ingress.";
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
  services.haproxy.tcpProxies.pingap-cdn = lib.mkIf shared {
    entryPoints = [ "https" ];
    passthrough = true;
    priority = 1000;
    rule = lib.concatMapStringsSep " || " (name: "HostSNI(`${name}`)") (
      lib.attrNames (cfg.routes domain)
    );
    target = listeners.PINGAP_EDGE_ADDR;
  };
  services.cluster-monitoring.client.extraScrapeTargets = [
    {
      job_name = "pingap";
      static_configs = [
        {
          targets = [ "127.0.0.1:${toString ports.cdn-haproxy-metrics}" ];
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
