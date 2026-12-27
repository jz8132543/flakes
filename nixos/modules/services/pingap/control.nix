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
  settings = (pkgs.formats.toml { }).generate "pingap.toml" (cfg.settings domain ports);
  python = pkgs.python3.withPackages (ps: [ ps.tomli-w ]);
  sandbox = {
    User = "pingap";
    Group = "pingap";
    PrivateTmp = true;
    NoNewPrivileges = true;
    ProtectHome = true;
    ProtectSystem = "strict";
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
  };
in
{
  imports = [
    ../atc/router.nix
    ../atc/tuning.nix
  ];
  config = {
    services.atc.tuning.enable = true;
    assertions = [
      {
        assertion = config.networking.nftables.enable && config.services.nginx.enable;
        message = "Pingap requires the existing nginx gateway and nftables loopback isolation.";
      }
    ];
    users.groups.pingap = { };
    users.users.pingap = {
      isSystemUser = true;
      group = "pingap";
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
    # Range/Watch expose all keys, not just one prefix. This instance is
    # exclusively for non-secret Pingap settings and their release history.
    systemd.services.etcd = {
      requires = [ "nftables.service" ];
      after = [ "nftables.service" ];
    };
    # Do not give other local applications the publisher's write access.
    networking.nftables.tables.pingap = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority -20; policy accept;
          ip daddr 127.0.0.1 tcp dport ${toString ports.etcd-client} meta skuid != { 0, "pingap", "nginx" } reject
          ip daddr 127.0.0.1 tcp dport ${toString ports.etcd-peer} meta skuid != { 0, "etcd" } reject
        }
      '';
    };
    # The build sandbox does not have the target's dynamically assigned service UIDs.
    networking.nftables.preCheckRuleset = ''
      substitute ruleset.conf ruleset.conf --replace-fail 'meta skuid != { 0, "pingap", "nginx" }' 'meta skuid != { 0, 1, 2 }' \
        --replace-fail 'meta skuid != { 0, "etcd" }' 'meta skuid != { 0, 3 }'
    '';

    # Pingap uses only these two gRPC methods to load and watch the configuration.
    # A client certificate must never confer write or cluster admin permissions.
    sops.secrets."pingap/etcd_ca" = {
      sopsFile = config.sops-file.get "pingap.yaml";
      owner = "nginx";
      mode = "0400";
      reloadUnits = [ "nginx.service" ];
    };
    users.users.nginx.extraGroups = [ "acme" ];
    services.nginx.virtualHosts.${fqdn} = {
      listen =
        map
          (addr: {
            inherit addr;
            port = ports.pingap-config;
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
        ca = config.sops.secrets."pingap/etcd_ca".path;
      };
    };
    systemd.services.nginx.after = [ "sops-install-secrets.service" ];
    networking.firewall.allowedTCPPorts = [ ports.pingap-config ];

    systemd.services.pingap-seed = {
      description = "Validate and atomically publish the Pingap edge configuration";
      wantedBy = [ "multi-user.target" ];
      requires = [ "etcd.service" ];
      after = [ "etcd.service" ];
      environment = cfg.listeners ports true;
      serviceConfig = sandbox // {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStartPre = "${lib.getExe pkgs.pingap} -t --strict -c ${settings}";
        ExecStart = "${python}/bin/python3 ${./scripts/publish.py} ${api} ${cfg.prefix} ${settings}";
        TimeoutStartSec = "30s";
      };
    };

    sops.secrets."password".restartUnits = [ "pingap-admin.service" ];
    systemd.services.pingap-admin = {
      description = "Loopback-only Pingap control panel";
      wantedBy = [ "multi-user.target" ];
      after = [
        "pingap-seed.service"
        "sops-install-secrets.service"
      ];
      requires = [
        "pingap-seed.service"
        "sops-install-secrets.service"
      ];
      environment = cfg.listeners ports true // {
        PINGAP_CONF = "etcd://${api}${cfg.prefix}?enable_history=true";
        PINGAP_ADMIN_ADDR = "127.0.0.1:${toString ports.pingap-admin}/pingap";
        PINGAP_ADMIN_USER = "i";
        TOKIO_WORKER_THREADS = "1";
      };
      serviceConfig = sandbox // {
        LoadCredential = [ "admin:${config.sops.secrets."password".path}" ];
        Restart = "on-failure";
        RestartSec = "10s";
      };
      script = ''
        set -eu
        PINGAP_ADMIN_PASSWORD=$(<"$CREDENTIALS_DIRECTORY/admin")
        test -n "$PINGAP_ADMIN_PASSWORD"
        export PINGAP_ADMIN_PASSWORD
        exec ${lib.getExe pkgs.pingap} --cp --strict
      '';
    };
  };
}
