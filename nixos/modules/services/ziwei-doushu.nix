{ config, pkgs, ... }:
let
  package = pkgs.ziwei-doushu;
in
{
  systemd.services.ziwei-doushu = {
    description = "Zi Wei Dou Shu local charting demo";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      Type = "exec";
      DynamicUser = true;
      StateDirectory = "ziwei-doushu";
      WorkingDirectory = "${package}/app";
      Environment = [
        "NODE_ENV=production"
        "NEXT_TELEMETRY_DISABLED=1"
        "HOSTNAME=0.0.0.0"
        "PORT=${toString config.ports.ziwei-doushu}"
      ];
      ExecStart = "${pkgs.nodejs_22}/bin/node ${package}/app/node_modules/next/dist/bin/next start -H 0.0.0.0 -p ${toString config.ports.ziwei-doushu}";
      Restart = "on-failure";
      RestartSec = "5s";
      StateDirectoryMode = "0750";
      UMask = "0027";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      ReadWritePaths = [ "/var/lib/ziwei-doushu" ];
      BindPaths = [ "/var/lib/ziwei-doushu:${package}/app/.next/cache" ];
    };
  };

  services.traefik.proxies.ziwei-doushu = {
    rule = "Host(`ziwei-doushu.ts`)";
    target = "http://127.0.0.1:${toString config.ports.ziwei-doushu}";
    homepage = {
      title = "紫微斗数";
      category = "Tools";
      icon = "mdi-zodiac-virgo";
      description = "本地紫微斗数排盘 Demo";
      href = "http://arx8.ts:${toString config.ports.ziwei-doushu}";
    };
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ config.ports.ziwei-doushu ];
}
