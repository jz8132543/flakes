{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = import ./settings.nix { inherit lib; };
  inherit (config) ports;
  inherit (config.networking) domain;
  zone = "cdn.${domain}";
  zoneFile = pkgs.writeText "${zone}.zone" (cfg.powerDnsZone domain);
  namedConf = pkgs.writeText "cdn-named.conf" ''
    zone "${zone}" {
      type master;
      file "${zoneFile}";
    };
  '';
  listenAddresses = [ cfg.origin.ipv4 ] ++ lib.optional (cfg.origin.ipv6 != null) cfg.origin.ipv6;
in
{
  imports = [
    ./options.nix
    ../atc/tuning.nix
    ./grafana.nix
  ];
  services.cdn-haproxy = {
    enable = true;
    control = true;
    trustedProxies = cfg.trustedProxies cfg.prepared;
  };
  services.haproxy.trustedProxyCIDRs = lib.mkDefault (cfg.trustedProxies cfg.prepared);
  services.atc.tuning.enable = lib.mkDefault true;
  services.powerdns = {
    enable = true;
    extraConfig = ''
      launch=bind
      bind-config=${namedConf}
      local-address=${lib.concatStringsSep "," listenAddresses}
      local-port=53
      enable-lua-records=yes
      lua-health-checks-interval=15
      cache-ttl=0
      query-cache-ttl=0
      webserver=yes
      webserver-address=127.0.0.1
      webserver-port=${toString ports.cdn-pdns-metrics}
      api=no
    '';
  };
  systemd.services.pdns.restartTriggers = [
    namedConf
    zoneFile
  ];
  networking.firewall.allowedUDPPorts = [ 53 ];
  networking.firewall.allowedTCPPorts = [ 53 ];
  services.cluster-monitoring.client.extraScrapeTargets = [
    {
      job_name = "cdn-powerdns";
      static_configs = [
        {
          targets = [ "127.0.0.1:${toString ports.cdn-pdns-metrics}" ];
          labels.instance = config.networking.hostName;
        }
      ];
    }
  ];
  assertions = [
    {
      assertion = config.services.nginx.enable && listenAddresses != [ ];
      message = "CDN control requires nginx for the local health endpoint and public host addresses.";
    }
  ];
  # This endpoint is independent of Matrix/Synapse and is the only health URL
  # used by the PowerDNS per-address edge checks.
  services.nginx.virtualHosts."m.${domain}" = {
    listen = [
      {
        addr = "127.0.0.1";
        port = ports.cdn-health;
      }
    ];
    locations."= /_cdn_healthz" = {
      return = ''200 '{"status":"ok"}' '';
      extraConfig = "default_type application/json; add_header Cache-Control no-store;";
    };
  };
  services.haproxy.proxies.cdn-health = {
    rule = "Host(`m.${domain}`) && Path(`/_cdn_healthz`)";
    target = "http://127.0.0.1:${toString ports.cdn-health}";
    entryPoints = [ "https" ];
    priority = 2000;
  };
}
