{
  config,
  lib,
  self,
  fra0Pkgs,
  ...
}:
{
  matrix-admin-path-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      nginx = fra0.services.nginx.virtualHosts."m.*";
      admin = nginx.locations."/admin/";
      homepage = fra0.services.homepage-dashboard.services;
      apps = (builtins.head (lib.filter (section: section ? Apps) homepage)).Apps;
      social = (builtins.head (lib.filter (group: group ? Social) apps)).Social;
      adminCard = (builtins.head (lib.filter (card: card ? "Matrix Admin") social))."Matrix Admin";
    in
    assert nginx.locations."= /admin".return == "301 https://m.dora.im/admin/";
    assert admin.alias == "${fra0Pkgs.ketesa}/";
    assert admin.index == "index.html";
    assert admin.tryFiles == "$uri $uri/ /admin/index.html";
    assert adminCard.href == "https://m.dora.im/admin/";
    assert !(fra0.services.haproxy.proxies ? matrix-admin);
    fra0Pkgs.runCommand "matrix-admin-path-test" { } ''touch "$out"'';

  nextcloud-notify-push-proxy-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      push = fra0.systemd.services.nextcloud-notify_push;
      setup = fra0.systemd.services.nextcloud-notify_push_setup;
      setupScript = builtins.readFile setup.serviceConfig.ExecStart;
    in
    assert push.environment.NEXTCLOUD_URL == "http://cloud.dora.im:${toString fra0.ports.nginx}";
    assert lib.hasInfix "notify_push:setup http://cloud.dora.im:${toString fra0.ports.nginx}/push"
      setupScript;
    assert lib.hasInfix "config:app:set notify_push base_endpoint --value" setupScript;
    assert lib.hasInfix "https://cloud.dora.im/push" setupScript;
    fra0Pkgs.runCommand "nextcloud-notify-push-proxy-test" { } ''touch "$out"'';

  recyclarr-ipv4-egress-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
    in
    assert fra0.systemd.services.recyclarr.serviceConfig.RestrictAddressFamilies == [ "AF_INET" ];
    fra0Pkgs.runCommand "recyclarr-ipv4-egress-test" { } ''touch "$out"'';

  nextcloud-talk-nats-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      certificate = fra0.security.acme.certs.main;
      credentials = fra0.sops.placeholder."nextcloud/nats-credentials";
      natsConfig = fra0Pkgs.writeText "nats-test.conf" (
        builtins.replaceStrings
          [
            credentials
            "${certificate.directory}/fullchain.pem"
            "${certificate.directory}/key.pem"
          ]
          [
            "nats-test-password"
            "@NATS_CERT@"
            "@NATS_KEY@"
          ]
          fra0.sops.templates."nats.conf".content
      );
      natsService = fra0.systemd.services.nats;
    in
    assert lib.elem certificate.group natsService.serviceConfig.SupplementaryGroups;
    assert fra0.sops.templates."nats.conf".owner == "nats";
    assert fra0.sops.templates."nats.conf".mode == "0400";
    fra0Pkgs.runCommand "nextcloud-talk-nats-test"
      {
        nativeBuildInputs = [
          fra0Pkgs.nats-server
          fra0Pkgs.openssl
        ];
      }
      ''
        openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 1 \
          -subj /CN=nats-config-test \
          -keyout key.pem -out fullchain.pem >/dev/null 2>&1
        sed \
          -e "s|@NATS_CERT@|$PWD/fullchain.pem|g" \
          -e "s|@NATS_KEY@|$PWD/key.pem|g" \
          ${natsConfig} > nats.conf
        nats-server -t -c "$PWD/nats.conf"
        touch "$out"
      '';

  matrix-livekit-retired-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      sjc0 = config.flake.nixosConfigurations.sjc0.config;
    in
    assert !(fra0.services ? "matrix-rtc");
    assert !(fra0.systemd.services ? "matrix-rtc-livekit");
    assert !(fra0.systemd.services ? "matrix-rtc-jwt");
    assert !(fra0.systemd.services ? "livekit-suite-sfu");
    assert !(fra0.systemd.services ? "livekit-suite-turn");
    assert fra0.services.coturn.enable;
    assert fra0.services.matrix.turnHosts == [ "m" ];
    assert sjc0.services.nextcloud-talk-edge.enable;
    assert !(sjc0.systemd.services ? "livekit-suite-sfu");
    assert
      !(lib.hasInfix "org.matrix.msc4143.rtc_foci" (
        builtins.readFile ../../nixos/modules/services/doraim.nix
      ));
    fra0Pkgs.runCommand "matrix-livekit-retired-test" { } ''touch "$out"'';

  sonarr-anime-migration-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      sonarr = fra0.nixflix.sonarr;
      seerrSonarr = fra0.nixflix.seerr.sonarr.Sonarr;
      prowlarrSonarr = lib.findFirst (
        application: application.name == "Sonarr"
      ) null fra0.nixflix.prowlarr.config.applications;
    in
    assert sonarr.anime.enable;
    assert sonarr.anime.mediaDirs == [ "/data/media/anime" ];
    assert
      (map (folder: toString folder.path) sonarr.config.rootFolders) == [
        "/data/media/tv"
        "/data/media/anime"
      ];
    assert seerrSonarr.animeSeriesType == "anime";
    assert seerrSonarr.activeAnimeDirectory == "/data/media/anime";
    assert seerrSonarr.activeAnimeProfileName == "[Anime] Remux-1080p";
    assert
      prowlarrSonarr.syncCategories == [
        5000
        5010
        5030
        5040
        5070
      ];
    assert !(fra0.systemd.services ? "sonarr-anime");
    assert !(fra0.services.haproxy.proxies ? "sonarr-anime");
    assert !(fra0.ports ? "sonarr-anime");
    assert
      fra0.nixflix.torrentClients.qbittorrent.categories."sonarr-anime"
      == "/data/downloads/torrents/sonarr-anime";
    assert
      !(lib.any (warning: lib.hasInfix "nixflix.sonarr-anime is deprecated" warning) fra0.warnings);
    fra0Pkgs.runCommand "sonarr-anime-migration-test" { } ''touch "$out"'';

  memos-retired-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      realm = builtins.fromJSON fra0.sops.templates."keycloak-realm-dora".content;
      bridge = builtins.readFile ../../nixos/modules/services/ai/mcp/lifeos-bridge.nix;
      keycloakReconcile = fra0.systemd.services.keycloak-ldap-reconcile.script;
    in
    assert !(fra0.systemd.services ? memos);
    assert !(fra0.services.haproxy.proxies ? memos);
    assert !(fra0.ports ? memos);
    assert !(fra0.sops.secrets ? "memos/oidc_client_secret");
    assert !(lib.any (client: client.clientId == "memos") realm.clients);
    assert lib.all (table: lib.hasInfix "delete from ${table}" keycloakReconcile) [
      "client_attributes"
      "client_node_registrations"
      "protocol_mapper"
      "redirect_uris"
      "scope_mapping"
      "web_origins"
    ];
    assert lib.hasInfix "client_id = 'memos'" keycloakReconcile;
    assert !(lib.hasInfix "MEMOS_URL" bridge);
    assert !(lib.hasInfix "memos_list_recent" bridge);
    assert !(lib.hasInfix "memos_create_note" bridge);
    assert !(lib.elem "https://memos.dora.im" fra0.services.cluster-monitoring.server.publicEndpoints);
    assert !(lib.elem "memos" fra0.services.postgresql.ensureDatabases);
    fra0Pkgs.runCommand "memos-retired-test" { } ''touch "$out"'';

  cortendesk-cluster-test = import ../cortendesk-cluster-test.nix {
    pkgs = fra0Pkgs;
    configurations = config.flake.nixosConfigurations;
  };

  cortendesk-client-ws-test = import ../cortendesk-client-ws-test.nix { pkgs = fra0Pkgs; };

  cortendesk-network-test = import ../cortendesk-network-test.nix {
    pkgs = fra0Pkgs;
    configurations = config.flake.nixosConfigurations;
  };

  host-independence-test =
    let
      result = import ../ssh-host-independence-test.nix {
        inherit self lib;
        configurations = config.flake.nixosConfigurations;
      };
    in
    assert lib.assertMsg (
      result.sshArtifactsUnchanged && result.extensionControlUnchanged && result.systemToplevelsUnchanged
    ) "Adding a host inventory entry changed an existing system derivation.";
    fra0Pkgs.runCommand "host-independence-test" { result = builtins.toJSON result; } ''
      printf '%s\n' "$result" > "$out"
    '';

  grafana-runtime-hosts-test =
    fra0Pkgs.runCommand "grafana-runtime-hosts-test"
      {
        nativeBuildInputs = [ fra0Pkgs.python3 ];
        dashboard =
          config.flake.nixosConfigurations.fra0.config.services.grafana.settings.dashboards.default_home_dashboard_path;
      }
      ''
        python3 -c 'import json,os; v=json.load(open(os.environ["dashboard"]))["templating"]["list"][0]; assert v["type"] == "query"; assert v["query"] == "label_values(up{job=\"node\"}, instance)"; assert v["options"] == []; assert v["refresh"] == 1; assert v["datasource"]["uid"] == "prometheus-default"'
        touch "$out"
      '';

  komari-theme-bootstrap-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      service = fra0.systemd.services.komari;
      komari = service.serviceConfig;
      preStart = service.serviceConfig.ExecStartPre;
      themeBootstrap = builtins.elemAt preStart 1;
      pingBootstrap = builtins.elemAt preStart 2;
      routeProbePluginBootstrap = builtins.elemAt preStart 3;
      themeArchive = fra0.environment.etc."komari/themes/komari-theme-Transit-v1.4.5.zip".source;
      routeProbePluginArchive = fra0Pkgs.komari-transit-route-probe;
    in
    assert fra0.pkgs.komari.version == "1.7.0";
    assert builtins.length preStart >= 4;
    assert komari.DynamicUser && komari.NoNewPrivileges;
    assert komari.PrivateDevices && komari.ProtectSystem == "strict" && komari.ProtectHome;
    assert komari.CapabilityBoundingSet == [ ] && komari.AmbientCapabilities == [ ];
    assert
      komari.ProtectClock
      && komari.ProtectControlGroups
      && komari.ProtectHostname
      && komari.ProtectKernelLogs
      && komari.ProtectKernelModules
      && komari.ProtectKernelTunables
      && komari.ProtectProc == "invisible";
    assert
      komari.RestrictAddressFamilies == [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
      ];
    assert
      komari.RestrictNamespaces
      && komari.RestrictRealtime
      && komari.RestrictSUIDSGID
      && komari.LockPersonality
      && komari.MemoryDenyWriteExecute;
    assert lib.hasSuffix "komari-theme-Transit-v1.4.5.zip" (toString themeArchive);
    assert !(fra0.services ? komariNetworkProbe);
    fra0Pkgs.runCommand "komari-theme-bootstrap-test"
      {
        nativeBuildInputs = [
          fra0Pkgs.sqlite
          fra0Pkgs.unzip
          fra0Pkgs.jq
        ];
        inherit
          themeBootstrap
          themeArchive
          pingBootstrap
          routeProbePluginBootstrap
          routeProbePluginArchive
          ;
      }
      ''
        set -euo pipefail

        database_for() {
          local directory="$1"
          mkdir -p "$directory/data/theme"
          sqlite3 "$directory/komari.db" <<'SQL'
          CREATE TABLE configs (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
          CREATE TABLE theme_configurations (short TEXT PRIMARY KEY NOT NULL, data TEXT NOT NULL DEFAULT '{}');
          CREATE TABLE clients (uuid TEXT PRIMARY KEY, name TEXT, version TEXT, hidden NUMERIC DEFAULT false);
        CREATE TABLE ping_tasks (
          id INTEGER PRIMARY KEY AUTOINCREMENT, weight INTEGER NOT NULL DEFAULT 0,
          name TEXT NOT NULL, clients TEXT, all_clients NUMERIC NOT NULL DEFAULT false,
          type TEXT NOT NULL, target TEXT NOT NULL, interval INTEGER NOT NULL
        );
        SQL
        }

        run_bootstrap() {
          STATE_DIRECTORY="$1" bash "$themeBootstrap"
          STATE_DIRECTORY="$1" bash "$pingBootstrap"
          STATE_DIRECTORY="$1" bash "$routeProbePluginBootstrap"
        }

        fresh="$TMPDIR/fresh"
        database_for "$fresh"
        sqlite3 "$fresh/komari.db" "INSERT INTO configs VALUES ('theme', '\"default\"');"
        run_bootstrap "$fresh"
        test "$(sqlite3 "$fresh/komari.db" "SELECT value FROM configs WHERE key='theme';")" = '"Transit"'
        test "$(sqlite3 "$fresh/komari.db" "SELECT data FROM theme_configurations WHERE short='Transit';")" = '{}'
        test -s "$fresh/data/theme/Transit/komari-theme.json"
        test "$(jq -r '.short + "|" + .version + "|" + (.permissions.allowRoutes|tostring) + "|" + ((.permissions.allowExec // false)|tostring)' "$fresh/data/plugin/transit-route-probe/komari-plugin.json")" = 'transit-route-probe|1.4.5|true|false'
        test "$(jq -r '.plugins["transit-route-probe"].enabled' "$fresh/data/plugin/state.json")" = true
        test "$(jq -r '.plugins["transit-route-probe"].approved_permissions_hash' "$fresh/data/plugin/state.json")" = 'sha256:c530891c54a2e953302825e2f95fbb3a1495b90108c004822a4777658110e3ab'
        run_bootstrap "$fresh"
        test "$(sqlite3 "$fresh/komari.db" "SELECT count(*) FROM theme_configurations;")" = 1
        test "$(sqlite3 "$fresh/komari.db" "SELECT count(*) FROM ping_tasks WHERE clients='[]' AND all_clients=1;")" = 3
        jq '.plugins["transit-route-probe"].enabled = false' "$fresh/data/plugin/state.json" > "$fresh/data/plugin/state.json.tmp"
        mv "$fresh/data/plugin/state.json.tmp" "$fresh/data/plugin/state.json"
        run_bootstrap "$fresh"
        test "$(jq -r '.plugins["transit-route-probe"].enabled' "$fresh/data/plugin/state.json")" = false
        test "$(jq -r '.plugins["komari-network-quality"].enabled' "$fresh/data/plugin/state.json")" = null

        unconfigured="$TMPDIR/unconfigured"
        database_for "$unconfigured"
        sqlite3 "$unconfigured/komari.db" <<'SQL'
        INSERT INTO configs VALUES ('theme', '"Glassmorphism"');
        INSERT INTO theme_configurations VALUES ('Glassmorphism', '{"alertEnabled":false,"alertTitle":"","alertContent":"","threeNetPingEnabled":true,"customSetting":"keep"}');
        INSERT INTO clients(uuid,version,hidden) VALUES ('b','1.6.20',0), ('a','1.6.20',0), ('unused',NULL,0), ('hidden','1.6.20',1);
        SQL
        mkdir -p "$unconfigured/data/theme/Glassmorphism"
        printf 'preserved\n' > "$unconfigured/data/theme/Glassmorphism/marker"
        mkdir -p "$unconfigured/data/plugin/komari-network-quality"
        printf 'preserved\n' > "$unconfigured/data/plugin/komari-network-quality/marker"
        jq -n '{plugins:{"komari-network-quality":{enabled:false,approved_permissions_hash:"existing-approval",last_error:"",updated_at:"2026-01-01T00:00:00Z"}}}' > "$unconfigured/data/plugin/state.json"
        run_bootstrap "$unconfigured"
        test "$(sqlite3 "$unconfigured/komari.db" "SELECT value FROM configs WHERE key='theme';")" = '"Transit"'
        test "$(sqlite3 "$unconfigured/komari.db" "SELECT json_extract(data, '$.alertEnabled') FROM theme_configurations WHERE short='Glassmorphism';")" = 0
        test "$(sqlite3 "$unconfigured/komari.db" "SELECT json_extract(data, '$.threeNetPingEnabled') FROM theme_configurations WHERE short='Glassmorphism';")" = 1
        test "$(sqlite3 "$unconfigured/komari.db" "SELECT json_extract(data, '$.customSetting') FROM theme_configurations WHERE short='Glassmorphism';")" = keep
        test "$(sqlite3 "$unconfigured/komari.db" "SELECT name,target FROM ping_tasks ORDER BY weight;")" = '北京电信|220.181.38.150
        北京联通|202.106.50.1
        北京移动|221.130.33.52'
        test "$(sqlite3 "$unconfigured/komari.db" "SELECT count(*) FROM ping_tasks WHERE clients='[\"a\",\"b\"]' AND type='icmp' AND interval=30 AND all_clients=1;")" = 3
        sqlite3 "$unconfigured/komari.db" "UPDATE ping_tasks SET interval=90 WHERE name='北京移动'; DELETE FROM ping_tasks WHERE name='北京电信';"
        run_bootstrap "$unconfigured"
        test "$(sqlite3 "$unconfigured/komari.db" 'SELECT count(*),max(interval) FROM ping_tasks;')" = '2|90'
        test "$(sqlite3 "$unconfigured/komari.db" "SELECT count(*) FROM theme_configurations;")" = 2
        test -s "$unconfigured/data/theme/Glassmorphism/marker"
        test ! -e "$unconfigured/data/plugin/komari-network-quality"
        test -s "$unconfigured/data/plugin-disabled/komari-network-quality/marker"
        test "$(jq -r '.plugins["komari-network-quality"].approved_permissions_hash' "$unconfigured/data/plugin/state.json")" = existing-approval
        test "$(jq -r '.plugins["transit-route-probe"].enabled' "$unconfigured/data/plugin/state.json")" = true

        customized="$TMPDIR/customized"
        database_for "$customized"
        sqlite3 "$customized/komari.db" <<'SQL'
        INSERT INTO configs VALUES ('theme', '"Glassmorphism"');
        INSERT INTO theme_configurations VALUES ('Glassmorphism', '{"alertEnabled":false,"alertTitle":"Custom title","alertContent":"Custom content","threeNetPingEnabled":false}');
        INSERT INTO ping_tasks(weight,name,clients,type,target,interval) VALUES (9,'北京联通','["a"]','tcp','example.org:443',60);
        SQL
        run_bootstrap "$customized"
        test "$(sqlite3 "$customized/komari.db" 'SELECT count(*),min(weight) FROM ping_tasks;')" = '3|9'
        test "$(sqlite3 "$customized/komari.db" "SELECT type,target,interval,all_clients,clients FROM ping_tasks WHERE name='北京联通';")" = 'tcp|example.org:443|60|0|["a"]'
        test "$(sqlite3 "$customized/komari.db" "SELECT value FROM configs WHERE key='theme';")" = '"Transit"'
        test "$(sqlite3 "$customized/komari.db" "SELECT json_extract(data, '$.alertEnabled') FROM theme_configurations WHERE short='Glassmorphism';")" = 0
        test "$(sqlite3 "$customized/komari.db" "SELECT json_extract(data, '$.alertTitle') FROM theme_configurations WHERE short='Glassmorphism';")" = 'Custom title'
        test "$(sqlite3 "$customized/komari.db" "SELECT json_extract(data, '$.alertContent') FROM theme_configurations WHERE short='Glassmorphism';")" = 'Custom content'
        test "$(sqlite3 "$customized/komari.db" "SELECT json_extract(data, '$.threeNetPingEnabled') FROM theme_configurations WHERE short='Glassmorphism';")" = 0
        test "$(sqlite3 "$customized/komari.db" "SELECT count(*) FROM theme_configurations WHERE short='Transit';")" = 1

        retry="$TMPDIR/retry"
        database_for "$retry"
        sqlite3 "$retry/komari.db" "CREATE TRIGGER fail BEFORE INSERT ON ping_tasks WHEN NEW.name='北京移动' BEGIN SELECT raise(FAIL, 'interrupted'); END;"
        if STATE_DIRECTORY="$retry" bash "$pingBootstrap" 2>/dev/null; then exit 1; fi
        test "$(sqlite3 "$retry/komari.db" 'SELECT count(*) FROM ping_tasks;')" = 0
        sqlite3 "$retry/komari.db" 'DROP TRIGGER fail;'
        run_bootstrap "$retry"
        test "$(sqlite3 "$retry/komari.db" 'SELECT count(*) FROM ping_tasks;')" = 3
        touch "$out"
      '';

  monitoring-alert-policy-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      rules = lib.concatLists (
        map (group: group.rules) fra0.services.cluster-monitoring.alertRules.groups
      );
      alertNames = map (rule: rule.alert) rules;
      coreServiceAlert = lib.findFirst (rule: rule.alert == "CoreServiceFailed") null rules;
      telegram = builtins.head fra0.services.prometheus.alertmanager.configuration.receivers;
      dashboardPath =
        (builtins.head fra0.services.grafana.provision.dashboards.settings.providers).options.path
        + "/network-quality.json";
      dashboard = lib.importJSON dashboardPath;
      machineRow = builtins.head dashboard.panels;
      latencyPanel = builtins.head machineRow.panels;
    in
    assert
      alertNames == [
        "HostDown"
        "CoreServiceFailed"
      ];
    assert lib.hasInfix "postgresql" coreServiceAlert.expr;
    assert lib.hasInfix "koofr-mount" coreServiceAlert.expr;
    assert lib.hasInfix "alist" coreServiceAlert.expr;
    assert lib.hasInfix "rustic-backups" coreServiceAlert.expr;
    assert lib.hasInfix "\\\\.service" coreServiceAlert.expr;
    assert fra0.services.prometheus.alertmanager.configuration.route.repeat_interval == "24h";
    assert !(builtins.head telegram.telegram_configs).send_resolved;
    assert machineRow.repeat == "host";
    assert latencyPanel.title == "TCP 建连延迟";
    assert !(lib.hasInfix "failure ratio" dashboard.description);
    assert !(lib.any (panel: panel.title == "TCP 失败率") machineRow.panels);
    fra0Pkgs.runCommand "monitoring-alert-policy-test" { } ''touch "$out"'';

  network-quality-probe-script-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      probeCommand = fra0.systemd.services.network-quality-probe.serviceConfig.ExecStart;
      probeScript = builtins.elemAt (lib.splitString " " probeCommand) 1;
    in
    fra0Pkgs.runCommand "network-quality-probe-script-test"
      {
        nativeBuildInputs = [ fra0Pkgs.python3 ];
      }
      ''
        python3 -c 'import pathlib,sys; path=sys.argv[1]; compile(pathlib.Path(path).read_text(), path, "exec")' ${lib.escapeShellArg probeScript}
        touch "$out"
      '';

  vertex-delete-rule-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      vertexService = fra0.systemd.services.podman-vertex;
      preStart = vertexService.serviceConfig.ExecStartPre;
      syncRule = builtins.readFile (builtins.elemAt preStart 1);
      qb = fra0.nixflix.torrentClients.qbittorrent;
    in
    assert lib.any (script: lib.hasInfix "vertex-sync-upload-first-rule" (toString script)) preStart;
    assert lib.hasInfix ".minFreeSpace = \"50\"" syncRule;
    assert lib.hasInfix ".minFreeSpaceUnit = \"GiB\"" syncRule;
    assert lib.hasInfix ".clientUrl = $clientUrl" syncRule;
    assert lib.hasInfix "http://127.0.0.1:${toString fra0.ports.qbittorrent}" syncRule;
    assert lib.hasInfix ".cron = \"*/15 * * * * *\"" syncRule;
    assert lib.elem (builtins.elemAt preStart 1) vertexService.restartTriggers;
    assert qb.serverConfig.BitTorrent.Session.DHTEnabled == false;
    assert qb.serverConfig.BitTorrent.Session.PeXEnabled == false;
    assert qb.serverConfig.BitTorrent.Session.LSDEnabled == false;
    assert qb.serverConfig.Network.Proxy.Type == "SOCKS5";
    fra0Pkgs.runCommand "vertex-delete-rule-test"
      {
        nativeBuildInputs = [ fra0Pkgs.nodejs ];
        rule = ../../nixos/modules/services/media/vertex-delete-rule.js;
      }
      ''
        node ${../vertex-delete-rule-test.mjs} "$rule"
        touch "$out"
      '';
}
