{
  lib,
  ...
}:
let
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
      ];
    };
  };
}
