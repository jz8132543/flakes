{
  config,
  pkgs,
  lib,
  nixosModules,
  ...
}:
let
  networkUsers = {
    servers = "s@";
    personal = "u@";
  };
  publicTcpPorts = [
    443
    1022
  ];
  routedDatabasePorts = [
    3306
    5432
  ];
  acls = [
    {
      action = "accept";
      src = [ "group:s" ];
      dst = [
        "group:s:*"
        "group:u:*"
        "tag:laptop:*"
      ];
    }
    {
      action = "accept";
      src = [ "group:u" ];
      dst = [
        "group:u:*"
        "tag:laptop:*"
      ];
    }
    {
      action = "accept";
      src = [ "tag:laptop" ];
      dst = [
        "group:s:*"
        "group:u:*"
        "tag:laptop:*"
      ];
    }
  ]
  ++ map (port: {
    action = "accept";
    src = [ "*" ];
    dst = [ "*:${toString port}" ];
    proto = "tcp";
  }) publicTcpPorts
  ++ [
    {
      action = "accept";
      src = [
        "group:s"
        "tag:laptop"
      ];
      dst = map (port: "10.222.222.1:${toString port}") routedDatabasePorts;
      proto = "tcp";
    }
  ];
  defaultPolicy = {
    tagOwners = {
      "tag:laptop" = [ "group:s" ];
    };
    groups = {
      "group:s" = [ networkUsers.servers ];
      "group:u" = [ networkUsers.personal ];
    };
    inherit acls;
    grants = [
      {
        src = [ "*" ];
        dst = [ "*" ];
        app."tailscale.com/cap/relay" = [ ];
      }
    ];
    tests = [
      {
        src = "s@";
        accept = [ "100.64.0.17:21118" ];
      }
      {
        src = "u@";
        deny = [ "100.64.0.1:21118" ];
      }
    ];
  };
  policyFile =
    (pkgs.formats.json { }).generate "headscale-policy.hujson"
      config.services.headscale.policy;
  headscaleConfig = {
    disable_check_updates = true;
    unix_socket = "/run/headscale/headscale.sock";
    server_url = "https://ts.${config.networking.domain}";
    listen_addr = "127.0.0.1:${toString config.ports.headscale}";
    metrics_listen_addr = "localhost:${toString config.ports.headscale_metrics}";
    grpc_listen_addr = "localhost:${toString config.ports.headscale_grpc}";
    grpc_allow_insecure = true;
    node = {
      ephemeral = {
        inactivity_timeout = "30m";
      };
    };
    node_update_check_interval = "10s";
    noise.private_key_path = "/var/lib/headscale/noise_private.key";
    database = {
      debug = true;
      type = "sqlite3";
      sqlite.path = "/var/lib/headscale/db.sqlite";
    };
    dns = {
      override_local_dns = false;
      base_domain = "ts";
      magic_dns = true;
      inherit (config.environment) domains;
      nameservers.global = [
        "1.1.1.1"
        "9.9.9.9"
      ];
      extra_records = [
        {
          name = "postgres.ts";
          type = "A";
          value = "10.222.222.1";
        }
        {
          name = "mysql.ts";
          type = "A";
          value = "10.222.222.1";
        }
      ];
    };
    logtail = {
      enabled = false;
    };
    log = {
      level = "warn";
      format = "text";
    };
    prefixes = {
      # allocation 决定分配策略，保持 sequential（顺序分配）
      allocation = "sequential";

      # v4: 使用包含列表的字符串数组，巧妙避开 100.0.0.0 和 100.0.0.1
      v4 = "100.64.0.0/24";

      # v6: 根据需要配置，或者保持默认的 ULA 范围
      v6 = "fd7a:115c:a1e0::/48";
    };
    derp = {
      paths = [ "/run/credentials/headscale.service/map.yaml" ];
      urls = [ ];
      auto_update_enabled = true;
      update_frequency = "24h";
      server.private_key_path = "/var/lib/headscale/derp_server_private.key";
    };
    policy = {
      mode = "file";
      path = policyFile;
    };
    tls_letsencrypt_cache_dir = "/var/lib/headscale/.cache";
    tls_letsencrypt_challenge_type = "HTTP-01";
    tls_letsencrypt_hostname = "";
    tls_letsencrypt_listen = ":http";
  };
  settingsFormat = pkgs.formats.yaml { };
  headscaleConfigFile = settingsFormat.generate "headscale.yaml" headscaleConfig;
in
with lib.strings;
{
  imports = [
    nixosModules.services.derp
    {
      options.services.headscale.policy = lib.mkOption {
        type = lib.types.attrsOf lib.types.unspecified;
        default = defaultPolicy;
        description = "Headscale HuJSON policy, declared as NixOS options.";
      };
    }
  ];
  systemd.services.derper.serviceConfig.Environment =
    lib.mkForce "HOSTNAME=ts.${config.networking.domain}";
  services = {
    headscale = {
      enable = true;
      # To generate a pre-auth key for automatic login (user: s):
      # sudo headscale preauthkeys c --reusable --ephemeral -e 99y -u 1
      port = config.ports.headscale;
      # group = "acme";
      settings = {
        # TODO
        server_url = "https://ts.${config.networking.domain}";
        metrics_listen_addr = "localhost:${toString config.ports.headscale_metrics}";
        grpc_listen_addr = "localhost:${toString config.ports.headscale_grpc}";
        grpc_allow_insecure = true;
        disable_check_updates = true;
        node.ephemeral.inactivity_timeout = "30m";
        node_update_check_interval = "10s";
        # tls_cert_path = "${config.security.acme.certs.\"main\".directory}/full.pem";
        # tls_key_path = "${config.security.acme.certs.\"main\".directory}/key.pem";
        database = {
          debug = true;
          type = "sqlite3";
          sqlite.path = "/var/lib/headscale/db.sqlite";
        };
        dns = {
          override_local_dns = false;
          base_domain = "ts";
          magic_dns = true;
          inherit (config.environment) domains;
          nameservers.global = [
            "1.1.1.1"
            "9.9.9.9"
          ];
        };
        logtail = {
          enabled = false;
        };
        log = {
          level = "warn";
        };
        prefixes = {
          v4 = "100.64.0.0/10";
          v6 = "fd7a:115c:a1e0::/48";
        };
        derp = {
          paths = [ "/run/credentials/headscale.service/map.yaml" ];
          urls = [ ];
          # server = {
          #   enabled = true;
          #   region_id = 900;
          #   hostname = "ts.${config.networking.domain}";
          #   region_code = "HS";
          #   region_name = "HeadScale";
          #   stunonly = false;
          # };
        };
        policy.path = policyFile;
      };
    };
  };
  services.traefik.proxies = {
    headscale = {
      rule = "Host(`ts.${config.networking.domain}`)";
      target = "http://localhost:${toString config.services.headscale.port}";
    };
    headscale_metrics = {
      rule = "Host(`ts.${config.networking.domain}`) && PathPrefix(`/metrics`)";
      target = "http://${config.services.headscale.settings.metrics_listen_addr}";
    };
  };
  systemd.services.headscale.serviceConfig = {
    TimeoutStopSec = "5s";
    # ExecStartPre = [
    #   "${pkgs.bash}/bin/bash -euc 'install -d -m 0755 /etc/headscale; if [ ! -f /etc/headscale/map.yaml ]; then cat > /etc/headscale/map.yaml <<\"EOF\"\nregions: {}\nEOF\nfi; if [ ! -f /etc/headscale/acl.json ]; then cat > /etc/headscale/acl.json <<\"EOF\"\n{\n  \"acls\": [\n    {\n      \"action\": \"accept\",\n      \"src\": [\"*\"],\n      \"dst\": [\"*:*\"]\n    }\n  ]\n}\nEOF\nfi'"
    #   "${pkgs.bash}/bin/bash -euc 'db=/var/lib/headscale/db.sqlite; [ -f \"$db\" ] || exit 0; if [ \"$(${pkgs.sqlite}/bin/sqlite3 \"$db\" \"SELECT COUNT(*) FROM sqlite_master WHERE type = ''table'' AND name IN (''routes'', ''nodes'');\")\" -eq 2 ]; then ${pkgs.sqlite}/bin/sqlite3 \"$db\" \"DELETE FROM routes WHERE node_id IS NOT NULL AND node_id NOT IN (SELECT id FROM nodes);\"; fi'"
    # ];
    LoadCredential = [
      "map.yaml:/etc/headscale/map.yaml"
    ];
  };
  systemd.services.headscale.restartTriggers = [ policyFile ];
  environment.etc."headscale/config.yaml".source = lib.mkForce headscaleConfigFile;
  systemd.services.headscale.script = lib.mkForce ''
    exec ${lib.getExe config.services.headscale.package} serve --config ${headscaleConfigFile}
  '';
  environment.systemPackages = [
    config.services.headscale.package
    pkgs.sqlite
  ];
  services.restic.backups.borgbase.paths = [
    "/etc/headscale/map.yaml"
    "/var/lib/headscale"
  ];
  environment.global-persistence = {
    directories = [
      "/etc/headscale"
    ];
  };
}
