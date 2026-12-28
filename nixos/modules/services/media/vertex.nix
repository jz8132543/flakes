{
  config,
  lib,
  pkgs,
  ...
}:
let
  uploadFirstRuleId = "b7d4e9a1";
  uploadFirstRule = pkgs.writeText "vertex-upload-first-delete-rule.json" (
    builtins.toJSON {
      id = uploadFirstRuleId;
      alias = "Upload-first seed retention";
      priority = 100;
      type = "javascript";
      fitTime = "60";
      deleteNum = 1;
      code = builtins.readFile ./vertex-delete-rule.js;
    }
  );
  syncUploadFirstRule = pkgs.writeShellScript "vertex-sync-upload-first-rule" ''
    set -euo pipefail

    ruleDir=/data/.state/vertex/data/rule/delete
    clientDir=/data/.state/vertex/data/client
    install -d "$ruleDir" "$clientDir"
    install -m 0664 ${uploadFirstRule} "$ruleDir/${uploadFirstRuleId}.json"

    for client in "$clientDir"/*.json; do
      [ -f "$client" ] || continue
      if ${pkgs.jq}/bin/jq -e '.type == "qBittorrent"' "$client" >/dev/null; then
        temporary="$client.tmp.$$"
        trap 'rm -f "$temporary"' EXIT
        ${pkgs.jq}/bin/jq \
          --arg ruleId "${uploadFirstRuleId}" \
          --arg clientUrl "http://127.0.0.1:${toString config.ports.qbittorrent}" \
          'if .type == "qBittorrent" then .deleteRules = [$ruleId] | .minFreeSpace = "50" | .minFreeSpaceUnit = "GiB" | .clientUrl = $clientUrl | .cron = "*/15 * * * * *" else . end' \
          "$client" > "$temporary"
        ${pkgs.coreutils}/bin/chmod --reference="$client" "$temporary"
        ${pkgs.coreutils}/bin/chown --reference="$client" "$temporary"
        ${pkgs.coreutils}/bin/mv "$temporary" "$client"
        trap - EXIT
      fi
    done
  '';
in
{
  config = {
    sops.templates."vertex-env" = {
      content = ''
        PASSWORD=${config.sops.placeholder.password}
      '';
    };

    virtualisation.oci-containers.containers.vertex = {
      image = "docker.io/lswl/vertex:latest";
      volumes = [
        "/data/.state/vertex:/vertex"
        "/data/downloads/torrents:/data/downloads/torrents"
        "/data/.state/vertex/qb-patched.js:/app/vertex/app/libs/client/qb.js"
      ];
      environment = {
        TZ = "Asia/Shanghai";
        PORT = toString config.ports.vertex;
        BASE_PATH = "";
        USERNAME = "i";
        HOST = "0.0.0.0";
      };
      environmentFiles = [ config.sops.templates."vertex-env".path ];
      extraOptions = [ "--network=host" ];
    };

    # Keep Vertex's mutable rule and client selection aligned before its
    # container starts. The old rules remain on disk for rollback, but are no
    # longer selected by the qBittorrent client.
    systemd.services.podman-vertex = lib.mkIf (config.networking.hostName == "fra0") {
      serviceConfig.ExecStartPre = lib.mkAfter [ syncUploadFirstRule ];
      restartTriggers = [
        uploadFirstRule
        syncUploadFirstRule
      ];
    };

    services.haproxy.proxies.nixflix-apps-vertex = {
      rule = "Host(`vertex.${config.networking.domain}`) || Host(`vertex.${config.networking.fqdn}`)";
      target = "http://127.0.0.1:${toString config.ports.vertex}";
    };

    services.rustic.backups.borgbase.paths = [
      "/data/.state/vertex/config"
      "/data/.state/vertex/db/sql.db"
      "/data/.state/vertex/qb-patched.js"
      "/data/.state/vertex/data/rule/delete/${uploadFirstRuleId}.json"
    ];
  };
}
