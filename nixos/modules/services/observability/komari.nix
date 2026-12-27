{ config, pkgs, ... }:
let
  hostName = "monitor.${config.networking.domain}";
  stateDir = "/var/lib/komari";
  themeName = "Transit";
  themeVersion = "1.4.5";
  themeArchiveName = "komari-theme-${themeName}-v${themeVersion}.zip";
  bootstrap = pkgs.writeShellScript "komari-bootstrap" ''
    set -euo pipefail

    database=${stateDir}/komari.db
    marker=${stateDir}/.komari-admin-bootstrap
    if [ -s "$database" ]; then
      user_count="$(${pkgs.sqlite}/bin/sqlite3 "$database" 'SELECT COUNT(*) FROM users;' 2>/dev/null || true)"
      if [[ "$user_count" =~ ^[0-9]+$ ]] && [ "$user_count" -gt 0 ]; then
        marker_state="$(<"$marker" 2>/dev/null || true)"
        if [ "$marker_state" != pending ]; then
          exit 0
        fi
      else
        user_count=0
      fi
    else
      user_count=0
    fi

    admin_password="$(${pkgs.coreutils}/bin/tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/admin-password")"
    if [ -z "$admin_password" ]; then
      echo "SOPS password is empty; refusing to initialize Komari" >&2
      exit 1
    fi
    discovery_key="$(${pkgs.coreutils}/bin/tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/agent-auto-discovery-key")"
    if [ "''${#discovery_key}" -lt 12 ]; then
      echo "Komari auto-discovery key must be at least 12 characters" >&2
      exit 1
    fi

    if [ "$user_count" -eq 0 ]; then
      printf 'pending\n' > "$marker"
    ${pkgs.coreutils}/bin/install -d -m0750 ${stateDir}/data
    ${pkgs.komari}/bin/komari server -l 127.0.0.1:25775 -d "$database" &
    server_pid=$!
    cleanup() {
      if [ -n "''${server_pid:-}" ]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
      fi
    }
    trap cleanup EXIT

    ready=false
    for _ in $(${pkgs.coreutils}/bin/seq 1 60); do
      if ${pkgs.curl}/bin/curl --silent --fail http://127.0.0.1:25775/api/install/status >/dev/null; then
        ready=true
        break
      fi
      if ! kill -0 "$server_pid" 2>/dev/null; then
        echo "Temporary Komari installer exited before becoming ready" >&2
        exit 1
      fi
      ${pkgs.coreutils}/bin/sleep 1
    done
    if [ "$ready" != true ]; then
      echo "Timed out waiting for the temporary Komari installer" >&2
      exit 1
    fi

    bootstrap_password="Aa1$(${pkgs.openssl}/bin/openssl rand -hex 24)"
    payload="$(printf %s "$bootstrap_password" | ${pkgs.jq}/bin/jq -Rs \
      --arg dsn ./data/metrics.db \
      '{username:"i",password:.,sitename:"Komari",description:"Self-hosted server monitoring",metric_dsn:$dsn}')"

    status="$(printf %s "$payload" | ${pkgs.curl}/bin/curl --silent --show-error --output /dev/null \
      --write-out '%{http_code}' --request POST \
      --header 'Content-Type: application/json' \
      --data-binary @- http://127.0.0.1:25775/api/install/complete)"
    unset payload
    if [ "$status" != 200 ]; then
      echo "Komari first-run initialization failed (HTTP $status)" >&2
      exit 1
    fi
    unset payload bootstrap_password
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
    server_pid=
    fi

    if ! ${pkgs.komari}/bin/komari --database "$database" chpasswd --password "$admin_password" >/dev/null 2>&1; then
      echo "Unable to set the Komari administrator password from SOPS" >&2
      exit 1
    fi
    unset admin_password

    discovery_json="$(printf %s "$discovery_key" | ${pkgs.jq}/bin/jq -Rs .)"
    unset discovery_key
    discovery_hex="$(printf %s "$discovery_json" | ${pkgs.coreutils}/bin/od -An -v -tx1 | ${pkgs.coreutils}/bin/tr -d ' \n')"
    unset discovery_json
    printf "INSERT INTO configs(key,value) VALUES('auto_discovery_key',CAST(X'%s' AS TEXT)) ON CONFLICT(key) DO UPDATE SET value=excluded.value;\n" \
      "$discovery_hex" | ${pkgs.sqlite}/bin/sqlite3 "$database"
    unset discovery_hex
    printf 'complete\n' > "$marker"

  '';
  themeBootstrap = pkgs.writeShellScript "komari-theme-bootstrap" ''
    set -euo pipefail

    database="$STATE_DIRECTORY/komari.db"
    theme_archive=${pkgs.komari-theme-transit}
    theme_dir="$STATE_DIRECTORY/data/theme/${themeName}"
    theme_marker="$STATE_DIRECTORY/data/.komari-theme-${themeName}-${themeVersion}"

    # Install Transit beside existing themes and preserve their files/settings.
    if [ ! -s "$theme_marker" ] || [ ! -s "$theme_dir/komari-theme.json" ]; then
      theme_tmp="$STATE_DIRECTORY/data/theme/.${themeName}.tmp"
      ${pkgs.coreutils}/bin/rm -rf "$theme_tmp"
      ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$theme_tmp")"
      ${pkgs.coreutils}/bin/mkdir -p "$theme_tmp"
      ${pkgs.unzip}/bin/unzip -q -o "$theme_archive" -d "$theme_tmp"
      if ! ${pkgs.jq}/bin/jq -e '.short == "Transit" and .version == "1.4.5"' "$theme_tmp/komari-theme.json" >/dev/null; then
        echo "Komari Transit theme archive has an unexpected manifest" >&2
        exit 1
      fi
      ${pkgs.coreutils}/bin/rm -rf "$theme_dir"
      ${pkgs.coreutils}/bin/mv "$theme_tmp" "$theme_dir"

      printf '%s\n' '${themeVersion}' > "$theme_marker"
    fi

    activation_marker="$STATE_DIRECTORY/data/.komari-theme-transit-activated-v1"
    if [ ! -s "$activation_marker" ]; then
      ${pkgs.sqlite}/bin/sqlite3 -bail "$database" <<'SQL'
    CREATE TABLE IF NOT EXISTS theme_configurations (
      short TEXT PRIMARY KEY NOT NULL,
      data TEXT NOT NULL DEFAULT '{}'
    );
    INSERT INTO configs(key,value) VALUES ('theme', '"${themeName}"')
      ON CONFLICT(key) DO UPDATE SET value=excluded.value;
    INSERT INTO theme_configurations(short,data) VALUES ('${themeName}', '{}')
      ON CONFLICT(short) DO NOTHING;
    SQL
      printf '%s\n' 1 > "$activation_marker"
    fi

    ${
      if config.services.komariNetworkProbe.gateway.enable or false then
        ""
      else
        ''
          active_plugin="$STATE_DIRECTORY/data/plugin/komari-network-quality"
          if [ -d "$active_plugin" ]; then
            disabled_root="$STATE_DIRECTORY/data/plugin-disabled"
            disabled_plugin="$disabled_root/komari-network-quality"
            ${pkgs.coreutils}/bin/mkdir -p "$disabled_root"
            if [ -e "$disabled_plugin" ]; then
              disabled_plugin="$disabled_plugin-$(${pkgs.coreutils}/bin/date +%s%N)"
            fi
            ${pkgs.coreutils}/bin/mv "$active_plugin" "$disabled_plugin"
          fi
        ''
    }
  '';
  pingBootstrap = pkgs.writeShellScript "komari-transit-ping-bootstrap" ''
    set -euo pipefail

    marker="$STATE_DIRECTORY/data/.komari-transit-ping-v1"
    if [ -s "$marker" ]; then
      exit 0
    fi

    # Komari 1.6.2 schedules only explicit UUIDs. all_clients adds future
    # registrations, but does not backfill agents that have already reported.
    ${pkgs.sqlite}/bin/sqlite3 -bail "$STATE_DIRECTORY/komari.db" <<'SQL'
    BEGIN IMMEDIATE;
    WITH presets(position, name, target) AS (VALUES
      (1, '北京电信', '220.181.38.150'),
      (2, '北京联通', '202.106.50.1'),
      (3, '北京移动', '221.130.33.52')
    ), agents AS (
      SELECT json_group_array(uuid ORDER BY uuid) AS ids FROM clients
      WHERE length(uuid) > 0 AND length(version) > 0 AND NOT hidden
    )
    INSERT INTO ping_tasks(weight, name, clients, all_clients, type, target, interval)
    SELECT (SELECT coalesce(max(weight), 0) FROM ping_tasks) + p.position,
           p.name, agents.ids, 1, 'icmp', p.target, 30
    FROM presets p CROSS JOIN agents
    WHERE NOT EXISTS (SELECT 1 FROM ping_tasks WHERE trim(name) = p.name)
    ORDER BY p.position;
    COMMIT;
    SQL

    # Subsequent edits and deletions belong to the Komari administrator.
    printf '1\n' > "$marker"
  '';
  nodeBootstrap = pkgs.writeShellScript "komari-agent-node-bootstrap" ''
    set -euo pipefail

    marker="$STATE_DIRECTORY/data/.komari-agent-node-scope-v1"
    if [ -s "$marker" ]; then
      exit 0
    fi

    ${pkgs.coreutils}/bin/install -d -m0750 "$STATE_DIRECTORY/data"
    ${pkgs.sqlite}/bin/sqlite3 -bail "$STATE_DIRECTORY/komari.db" <<'SQL'
    BEGIN IMMEDIATE;
    UPDATE ping_tasks
    SET clients = (
      SELECT json_group_array(value)
      FROM json_each(ping_tasks.clients)
      WHERE value NOT IN (
        SELECT uuid FROM clients
        WHERE lower(name) IN ('auto-arx8', 'arx8', 'auto-surface', 'surface')
      )
    )
    WHERE EXISTS (
      SELECT 1 FROM json_each(ping_tasks.clients)
      WHERE value IN (
        SELECT uuid FROM clients
        WHERE lower(name) IN ('auto-arx8', 'arx8', 'auto-surface', 'surface')
      )
    );
    UPDATE clients SET hidden = 1
    WHERE lower(name) IN ('auto-arx8', 'arx8', 'auto-surface', 'surface');
    UPDATE clients SET name = substr(name, 6)
    WHERE name IN (
      'Auto-cu', 'Auto-fra0', 'Auto-fra1', 'Auto-hkg0', 'Auto-hkg5',
      'Auto-lax0', 'Auto-sjc0', 'Auto-sjc1', 'Auto-sjc2', 'Auto-tyo0', 'Auto-tyo1'
    );
    COMMIT;
    SQL

    printf '1\n' > "$marker"
  '';
  routeProbePluginBootstrap = pkgs.writeShellScript "komari-transit-route-probe-bootstrap" ''
    set -euo pipefail

    plugin_short=transit-route-probe
    plugin_version=1.4.5
    plugin_root="$STATE_DIRECTORY/data/plugin"
    plugin_dir="$plugin_root/$plugin_short"
    plugin_archive=${pkgs.komari-transit-route-probe}
    plugin_state="$plugin_root/state.json"

    ${pkgs.coreutils}/bin/install -d -m0750 "$plugin_root"
    if ! ${pkgs.jq}/bin/jq -e --arg short "$plugin_short" --arg version "$plugin_version" \
      '.short == $short and .version == $version' "$plugin_dir/komari-plugin.json" >/dev/null 2>&1 \
      || [ ! -s "$plugin_dir/script.js" ] \
      || [ ! -s "$plugin_dir/protocol.cjs" ] \
      || [ ! -s "$plugin_dir/storage.cjs" ] \
      || [ ! -s "$plugin_dir/request-limits.cjs" ]; then
      plugin_tmp="$(${pkgs.coreutils}/bin/mktemp -d "$plugin_root/.transit-route-probe.XXXXXX")"
      cleanup() { ${pkgs.coreutils}/bin/rm -rf "$plugin_tmp"; }
      trap cleanup EXIT
      ${pkgs.unzip}/bin/unzip -q -o "$plugin_archive" -d "$plugin_tmp"
      ${pkgs.jq}/bin/jq -e --arg short "$plugin_short" --arg version "$plugin_version" \
        '.short == $short and .version == $version and .permissions.allowRoutes == true and
         (.permissions.allowSystemRPC // false) == false and (.permissions.allowHooks // false) == false and
         (.permissions.allowHTMLInject // false) == false and (.permissions.allowExec // false) == false and
         (.permissions.allowListen // false) == false and (.permissions.allowAllFileAccess // false) == false' \
        "$plugin_tmp/komari-plugin.json" >/dev/null
      for file in script.js protocol.cjs storage.cjs request-limits.cjs; do
        if [ ! -s "$plugin_tmp/$file" ]; then
          echo "Transit Route Probe archive is missing $file" >&2
          exit 1
        fi
      done

      if [ -e "$plugin_dir" ]; then
        disabled_root="$STATE_DIRECTORY/data/plugin-disabled"
        ${pkgs.coreutils}/bin/install -d -m0750 "$disabled_root"
        ${pkgs.coreutils}/bin/mv "$plugin_dir" "$disabled_root/$plugin_short-$(${pkgs.coreutils}/bin/date +%s)"
      fi
      ${pkgs.coreutils}/bin/mv "$plugin_tmp" "$plugin_dir"
      trap - EXIT
    fi

    if ! ${pkgs.jq}/bin/jq -e --arg short "$plugin_short" '.plugins | has($short)' "$plugin_state" >/dev/null 2>&1; then
      # Komari hashes the approval-only fields in Go struct order, not sorted JSON-key order.
      approval_hash="$(${pkgs.coreutils}/bin/printf '%s' \
        '{"node":false,"allowSystemRPC":false,"allowRoutes":true,"allowHooks":false,"allowHTMLInject":false,"allowExec":false,"allowListen":false,"allowAllFileAccess":false,"maxHTTPBodyBytes":0,"maxChildOutputBytes":0,"timeout":0}' \
        | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d ' ' -f1)"
      state_tmp="$plugin_root/.state.json.tmp"
      if [ -s "$plugin_state" ]; then
        ${pkgs.jq}/bin/jq --arg short "$plugin_short" --arg hash "sha256:$approval_hash" \
          '.plugins = (.plugins // {}) |
           .plugins[$short] = {enabled:true, approved_permissions_hash:$hash, last_error:"", updated_at:(now|todateiso8601)}' \
          "$plugin_state" > "$state_tmp"
      else
        ${pkgs.jq}/bin/jq -n --arg short "$plugin_short" --arg hash "sha256:$approval_hash" \
          '{plugins:{($short):{enabled:true,approved_permissions_hash:$hash,last_error:"",updated_at:(now|todateiso8601)}}}' \
          > "$state_tmp"
      fi
      ${pkgs.coreutils}/bin/chmod 0644 "$state_tmp"
      ${pkgs.coreutils}/bin/mv "$state_tmp" "$plugin_state"
    fi
  '';
in
{
  sops.secrets."komari/admin-password" = {
    sopsFile = config.sops-file.get "komari-network-quality.yaml";
  };
  sops.secrets."komari/agent-auto-discovery-key" = {
    mode = "0400";
  };

  systemd.services.komari = {
    description = "Komari monitoring server";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "simple";
      DynamicUser = true;
      StateDirectory = "komari";
      StateDirectoryMode = "0750";
      WorkingDirectory = stateDir;
      LoadCredential = [
        "admin-password:${config.sops.secrets."komari/admin-password".path}"
        "agent-auto-discovery-key:${config.sops.secrets."komari/agent-auto-discovery-key".path}"
      ];
      ExecStartPre = [
        bootstrap
        themeBootstrap
        pingBootstrap
        nodeBootstrap
        routeProbePluginBootstrap
      ];
      ExecStart = "${pkgs.komari}/bin/komari server -l 127.0.0.1:${toString config.ports.komari} -d ${stateDir}/komari.db";
      Restart = "on-failure";
      RestartSec = "5s";
      UMask = "0027";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
    };
  };

  services.traefik.proxies.komari = {
    rule = "Host(`${hostName}`)";
    target = "http://127.0.0.1:${toString config.ports.komari}";
    homepage = {
      title = "Komari";
      category = "Monitoring";
      icon = "si-grafana";
      description = "Server status and network monitoring";
    };
  };

  environment.etc."komari/themes/${themeArchiveName}".source = pkgs.komari-theme-transit;
  environment.etc."komari/themes/komari-theme-Glassmorphism-v3.5.0.zip".source =
    pkgs.komari-theme-enhanced;
}
