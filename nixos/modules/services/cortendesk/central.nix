{
  config,
  lib,
  pkgs,
  nixosModules,
  ...
}:
let
  cfg = config.services.cortendesk;
  port = config.ports.rustdesk-api;
  backend = config.virtualisation.oci-containers.backend;
  containerUnit = "${backend}-cortendesk";
  engine =
    if backend == "podman" then
      config.virtualisation.podman.package
    else
      config.virtualisation.docker.package;
  python = pkgs.python3.withPackages (ps: [ ps.cryptography ]);
  runtime = "/run/cortendesk-console";
  settings = pkgs.writeText "cortendesk-bootstrap-settings.json" (
    builtins.toJSON {
      inherit (cfg) iceServers;
      inherit (cfg.oidc) issuer clientId adminEmail;
      idServer = "${cfg.domain}:${toString config.ports.rustdesk-signal}";
      relayServer = "${cfg.relayHost}:${toString cfg.relayHttpsPort}";
    }
  );
  secretNames = {
    app-key = "cortendesk/app_key";
    oidc-secret = "cortendesk/oidc_client_secret";
    server-secret = "cortendesk/server_secret";
    admin-password = "password";
    public-key = "cortendesk/server_public_key";
  };
in
{
  imports = [
    ./settings.nix
    ./signal.nix
    ./oidc.nix
    nixosModules.services.traefik
  ];

  assertions = [
    {
      assertion = config.networking.nftables.enable;
      message = "CortenDesk's host-network console requires nftables loopback isolation.";
    }
  ];

  sops.secrets = lib.genAttrs (builtins.attrValues secretNames) (name: {
    sopsFile =
      if lib.hasPrefix "cortendesk/" name then
        config.sops-file.namespace "cortendesk"
      else
        config.sops-file.get "common.yaml";
    restartUnits = [ "${containerUnit}.service" ];
  });

  systemd.tmpfiles.rules = [
    "d /var/lib/cortendesk 0700 root root -"
    "d ${runtime} 0711 root root -"
  ];

  virtualisation.oci-containers.containers.cortendesk = {
    # GHCR registry API index digest for stable 1.24.0, checked 2026-12-13.
    image = "ghcr.io/marcpope/cortendesk:1.24.0@sha256:299554001668ecff9eb862bc5fe7b26308da3a56fbddbadd74603ce68a625dce";
    pull = "missing";
    labels."io.containers.autoupdate" = lib.mkForce "";
    environment = {
      APP_URL = "https://${cfg.domain}";
      APP_DEBUG = "false";
      DB_CONNECTION = "sqlite";
      DB_DATABASE = "/data/database.sqlite";
      SESSION_DRIVER = "database";
      SESSION_SECURE_COOKIE = "true";
      TRUSTED_PROXIES = "127.0.0.1,::1";
      CORTENDESK_ADMIN_USER = "i";
      CORTENDESK_EMBEDDED_SERVER = "false";
      CORTENDESK_HTTP_PORT = toString port;
      CORTENDESK_ID_SERVER = "${cfg.domain}:${toString config.ports.rustdesk-signal}";
      CORTENDESK_RELAY_SERVER = "${cfg.relayHost}:${toString cfg.relayHttpsPort}";
      CORTENDESK_NATIVE_WEBCLIENT = "true";
      CORTENDESK_WS_ID_URL = "wss://${cfg.domain}/ws/id";
      CORTENDESK_WS_RELAY_URL = "wss://${cfg.relayHost}:${toString cfg.relayHttpsPort}/ws/relay";
      CORTENDESK_WEBCLIENT_AB_PASSWORDS = "false";
      CORTENDESK_UPDATE_CHECK = "false";
      CORTENDESK_RDGEN_URL = "";
      RUSTDESK_WS_HOST = "127.0.0.1";
    };
    # The supported entrypoint needs root for chown and generated PHP/nginx
    # config, then supervisord starts www-data workers. No private key mount.
    entrypoint = "/bin/sh";
    cmd = [
      "-ec"
      ". /run/cortendesk/environment.sh; exec /entrypoint.sh"
    ];
    volumes = [
      "/var/lib/cortendesk:/data"
      "${runtime}:/run/cortendesk:ro"
      "${./scripts/bootstrap.php}:/cortendesk-bootstrap.php:ro"
    ];
    extraOptions = [
      "--network=host"
      "--security-opt=no-new-privileges"
      "--ulimit=nofile=65536:65536"
      "--memory=1g"
      "--pids-limit=256"
    ];
  };

  systemd.services.${containerUnit} = {
    after = [
      "sops-install-secrets.service"
    ];
    requires = [
      "sops-install-secrets.service"
    ];
    wants = [ "cortendesk-bootstrap.service" ];
    restartTriggers = [
      settings
      ./scripts/bootstrap.php
      ./scripts/console-runtime.py
    ];
    serviceConfig = {
      UMask = "0077";
      LimitNOFILE = 65536;
      LoadCredential = lib.mapAttrsToList (
        name: key: "${name}:${config.sops.secrets.${key}.path}"
      ) secretNames;
      ExecStartPre = lib.mkAfter [
        (lib.escapeShellArgs [
          "${python}/bin/python3"
          "${./scripts/console-runtime.py}"
          "${settings}"
          runtime
          "${../rustdesk-server/runtime.py}"
        ])
      ];
    };
  };

  systemd.services.cortendesk-bootstrap = {
    description = "Reconcile the pinned CortenDesk administrator and approved-only policy";
    # A container restart stops this unit and its dependent hbbs. Pull hbbs back
    # in only after the new bootstrap has succeeded (hbbs orders itself after us).
    wants = [ "rustdesk-signal.service" ];
    after = [ "${containerUnit}.service" ];
    requires = [ "${containerUnit}.service" ];
    bindsTo = [ "${containerUnit}.service" ];
    partOf = [ "${containerUnit}.service" ];
    path = [
      engine
      pkgs.curl
      pkgs.coreutils
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = 360;
      UMask = "0077";
      NoNewPrivileges = true;
    };
    script = ''
      set -euo pipefail
      healthy=false
      for attempt in $(seq 1 60); do
        if curl --noproxy '*' --fail --silent --max-time 3 \
          http://127.0.0.1:${toString port}/health/live >/dev/null; then
          healthy=true
          break
        fi
        sleep 3
      done
      if [ "$healthy" != true ]; then
        echo 'CortenDesk did not become live after migrations; refusing bootstrap' >&2
        exit 1
      fi
      ${backend} exec --user www-data cortendesk php /cortendesk-bootstrap.php
    '';
  };

  networking.nftables.tables.cortendesk-central = {
    family = "inet";
    content = ''
      chain input {
        type filter hook input priority -20; policy accept;
        iifname != "lo" tcp dport { ${toString port}, 9000 } drop
      }
    '';
  };

  services.traefik.proxies.cortendesk = {
    rule = "Host(`${cfg.domain}`) && !Path(`/ws/relay`)";
    entryPoints = [ "https" ];
    target = "http://127.0.0.1:${toString port}";
  };
}
