{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = import ./settings.nix { inherit lib; };
  inherit (config) ports;
  inherit (config.networking) domain fqdn;
  api = "127.0.0.1:${toString ports.etcd-client}";
  peer = "http://127.0.0.1:${toString ports.etcd-peer}";
  release = pkgs.writeText "cdn-release.json" (builtins.toJSON (cfg.release domain ports));
  releaseData = cfg.release domain ports;
  stateTemplate = pkgs.writeText "cdn-state-template.json" (
    builtins.toJSON {
      nodes = lib.filter (name: name != cfg.control) cfg.prepared;
      routes = lib.attrNames releaseData.sni;
    }
  );
  python = pkgs.python3;
  sandbox = cfg.sandbox // {
    User = "cdn-control";
    Group = "cdn-control";
    PrivateTmp = true;
    ProtectHome = true;
    ProtectSystem = "strict";
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
  };
  edgeAddresses = cfg.trustedProxies cfg.prepared;
  stateFile = "/var/lib/cdn-control/state.json";
  stateScript = "${python}/bin/python3 -B ${./scripts/control.py}";
  cdnctl = pkgs.writeShellScriptBin "cdnctl" ''
    exec ${stateScript} "$@" \
      --state ${stateFile} \
      --template ${stateTemplate} \
      --etcdctl ${pkgs.etcd}/bin/etcdctl \
      --etcd-endpoint ${api} \
      --systemctl ${pkgs.systemd}/bin/systemctl
  '';
in
{
  imports = [
    ./options.nix
    ../atc/router.nix
    ../atc/tuning.nix
    ./grafana.nix
  ];
  services.cdn-haproxy = {
    enable = true;
    control = true;
    trustedProxies = edgeAddresses;
  };
  services.haproxy.trustedProxyCIDRs = lib.mkDefault edgeAddresses;
  services.atc.router = {
    enable = true;
    haproxy.enable = true;
  };
  # The prior ATC control role enables this existing host tuning. Preserve it
  # when the prepared host replaces the old Ops/Monitor role graph.
  services.atc.tuning.enable = lib.mkDefault true;
  services.cluster-monitoring.client.extraScrapeTargets = [
    {
      job_name = "cdn-dns-steering";
      static_configs = [
        {
          targets = [ "127.0.0.1:${toString config.services.atc.router.steering.statusPort}" ];
          labels.instance = config.networking.hostName;
        }
      ];
    }
  ];
  environment.systemPackages = [ cdnctl ];
  assertions = [
    {
      assertion = config.networking.nftables.enable && config.services.nginx.enable;
      message = "CDN control requires the existing nginx gateway and nftables loopback isolation.";
    }
  ];
  users.groups.cdn-control = { };
  users.users.cdn-control = {
    isSystemUser = true;
    group = "cdn-control";
  };
  services.etcd = {
    enable = true;
    listenClientUrls = [ "http://${api}" ];
    listenPeerUrls = [ peer ];
    initialCluster = [ "${cfg.control}=${peer}" ];
    openFirewall = false;
    extraConf = {
      AUTO_COMPACTION_RETENTION = "24h";
      QUOTA_BACKEND_BYTES = "134217728";
      MAX_WALS = "2";
      MAX_SNAPSHOTS = "2";
    };
  };
  systemd.services.etcd = {
    requires = [ "nftables.service" ];
    after = [ "nftables.service" ];
  };
  networking.nftables.tables.cdn-control = {
    family = "inet";
    content = ''
      chain output {
        type filter hook output priority -20; policy accept;
        ip daddr 127.0.0.1 tcp dport ${toString ports.etcd-client} meta skuid != { 0, "cdn-control", "nginx" } reject
        ip daddr 127.0.0.1 tcp dport ${toString ports.etcd-peer} meta skuid != { 0, "etcd" } reject
      }
    '';
  };
  networking.nftables.preCheckRuleset = ''
    substitute ruleset.conf ruleset.conf --replace-fail 'meta skuid != { 0, "cdn-control", "nginx" }' 'meta skuid != { 0, 1, 2 }' \
      --replace-fail 'meta skuid != { 0, "etcd" }' 'meta skuid != { 0, 3 }'
  '';
  sops.secrets."cdn/etcd_ca" = {
    sopsFile = config.sops-file.get "cdn-hosts/${config.networking.hostName}.yaml";
    owner = "nginx";
    mode = "0400";
    reloadUnits = [ "nginx.service" ];
  };
  users.users.nginx.extraGroups = [
    "acme"
    "haproxy"
  ];
  services.nginx.virtualHosts.${fqdn} = {
    listen =
      map
        (addr: {
          inherit addr;
          port = ports.cdn-config;
          ssl = true;
        })
        [
          "0.0.0.0"
          "[::]"
        ];
    onlySSL = true;
    http2 = true;
    useACMEHost = "main";
    extraConfig = import ./gateway.nix {
      inherit api;
      ca = config.sops.secrets."cdn/etcd_ca".path;
    };
  };
  systemd.services.nginx.after = [ "sops-install-secrets.service" ];
  networking.firewall.allowedTCPPorts = [ ports.cdn-config ];
  # This route is deliberately independent of Matrix/Synapse and is the only
  # application-level health check used by the CDN scheduler.
  services.nginx.virtualHosts."m.${domain}" = {
    listen = [
      {
        addr = "127.0.0.1";
        port = ports.cdn-health;
      }
    ];
    locations."= /_cdn_healthz" = {
      return = ''200 '{"status":"ok"}' '';
      extraConfig = "default_type application/json; add_header Cache-Control no-store;";
    };
  };
  services.haproxy.proxies.cdn-health = {
    rule = "Host(`m.${domain}`) && Path(`/_cdn_healthz`)";
    target = "http://127.0.0.1:${toString ports.cdn-health}";
    entryPoints = [ "https" ];
    priority = 2000;
  };
  systemd.services.cdn-seed = {
    description = "Publish the declarative CDN snapshot to etcd";
    wantedBy = [ "multi-user.target" ];
    requires = [ "etcd.service" ];
    after = [ "etcd.service" ];
    serviceConfig = sandbox // {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${python}/bin/python3 -B ${./scripts/publish.py} --api ${api} --input ${release}";
      TimeoutStartSec = "30s";
    };
  };
  systemd.services.cdn-state = {
    description = "Maintain the atomic CDN DNS control snapshot";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = sandbox // {
      Type = "simple";
      StateDirectory = "cdn-control";
      StateDirectoryMode = "0755";
      ExecStart = "${stateScript} ensure --state ${stateFile} --template ${stateTemplate} --interval 15";
      Restart = "always";
      RestartSec = "2s";
    };
  };
  systemd.services.atc-dns-steering = {
    wants = [ "cdn-state.service" ];
    after = [ "cdn-state.service" ];
  };
}
