{ config, pkgs, ... }:
let
  hostName = "monitor.${config.networking.domain}";
  stateDir = "/var/lib/komari";
in
{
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
