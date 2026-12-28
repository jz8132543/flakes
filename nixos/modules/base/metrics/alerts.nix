{
  lib,
  ...
}:
let
  cdn = import ../../services/cdn/settings.nix { inherit lib; };
  # 离线告警判定等待时间（服务器/服务重启或维护在此时间内恢复则不报警）
  # 可根据需要自由修改，例如 "10m", "15m", "30m"
  offlineDuration = "10m";

  # 排除的桌面/笔记本主机名正则（不监控其 HostDown 离线状态）
  excludedDesktopHosts = "arx8|surface";
  coreServicePattern = "^(alist|fail2ban|haproxy|koofr-mount|postgresql|restic-backups-.*|rustic-backups-.*|tailscaled)\\\\.service$";
in
{
  options.services.cluster-monitoring.alertRules = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    description = "Alert rules declaration for vmalert";
    default = {
      groups = [
        {
          name = "host_alerts";
          rules = [
            {
              alert = "HostDown";
              expr = ''time() - max_over_time(timestamp(node_time_seconds{instance!~"${excludedDesktopHosts}"})[30d]) > 180'';
              for = offlineDuration;
              labels = {
                severity = "critical";
              };
              annotations = {
                summary = "Host {{ $labels.instance }} is down";
                description = "Host {{ $labels.instance }} heartbeat stopped for more than ${offlineDuration}.";
              };
            }
          ];
        }
        {
          name = "core_infrastructure_alerts";
          rules = [
            {
              alert = "CoreServiceFailed";
              expr = ''node_systemd_unit_state{name=~"${coreServicePattern}",state="failed"} > 0'';
              for = offlineDuration;
              labels = {
                severity = "critical";
              };
              annotations = {
                summary = "Core service {{ $labels.name }} failed on {{ $labels.instance }}";
                description = "A selected infrastructure service has remained failed for more than ${offlineDuration}.";
              };
            }
          ];
        }
        {
          name = "cdn_edge_alerts";
          rules = lib.optionals (cdn.published != [ ]) [
            {
              alert = "CdnEdgePoolLow";
              expr = ''sum by (instance) (atc_dns_edge_records{family="ipv4",node=~"${lib.concatStringsSep "|" cdn.published}"}) <= 1'';
              for = "5m";
              labels.severity = "critical";
              annotations = {
                summary = "CDN edge pool is down to one or fewer nodes on {{ $labels.instance }}";
                description = "The authoritative DNS scheduler has at most one admitted IPv4 CDN edge for five minutes.";
              };
            }
            {
              alert = "CdnAllTrafficAtOrigin";
              expr = ''sum by (instance) (atc_dns_edge_records{family="ipv4",node=~"${lib.concatStringsSep "|" cdn.published}"}) == 0'';
              for = "2m";
              labels.severity = "critical";
              annotations = {
                summary = "All CDN traffic is falling back to the origin on {{ $labels.instance }}";
                description = "No published IPv4 edge has been admitted for more than two minutes.";
              };
            }
            {
              alert = "CdnEdgeSyncHeartbeatStale";
              expr = ''(time() - cdn_sync_heartbeat{instance=~"${lib.concatStringsSep "|" cdn.published}"} > 300) or (node_uname_info{instance=~"${lib.concatStringsSep "|" cdn.published}"} unless on (instance) cdn_sync_heartbeat)'';
              labels.severity = "critical";
              annotations = {
                summary = "CDN etcd sync heartbeat is stale on {{ $labels.instance }}";
                description = "The edge reconciler has not reported a heartbeat for more than five minutes.";
              };
            }
          ];
        }
      ];
    };
  };
}
