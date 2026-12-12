{ config, pkgs, ... }:
let
  hostName = "monitor.${config.networking.domain}";
  stateDir = "/var/lib/komari";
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
in
{
  sops.secrets.password = { };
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
        "admin-password:${config.sops.secrets.password.path}"
        "agent-auto-discovery-key:${config.sops.secrets."komari/agent-auto-discovery-key".path}"
      ];
      ExecStartPre = bootstrap;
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

  environment.etc."komari/themes/Glassmorphism-Enhanced-v1.3.22.zip".source =
    pkgs.komari-theme-enhanced;
}
