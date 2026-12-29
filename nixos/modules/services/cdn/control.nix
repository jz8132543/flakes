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
  hostName = config.networking.hostName;
  selfControl = lib.findFirst (
    node: node.name == hostName
  ) (throw "CDN control host '${hostName}' not found in cdn.controlNodes") cfg.controlNodes;
  controlAddresses =
    family: lib.filter (address: address != null) (map (node: node.${family}) cfg.controlNodes);
  edgeAddresses =
    family:
    lib.concatMap (
      name:
      let
        edge = cfg.edges.${name};
      in
      lib.genList (_: edge.${family}) edge.weight
    ) (lib.filter (name: cfg.edges.${name}.${family} != null) (lib.attrNames cfg.edges));
  addressSet = values: "{${lib.concatStringsSep ", " (map (value: "'${value}'") values)}}";
  poolRecord =
    family:
    let
      recordType = if family == "ipv4" then "A" else "AAAA";
      pool = edgeAddresses family;
      fallback = controlAddresses family;
      groups = lib.optional (pool != [ ]) pool ++ lib.optional (fallback != [ ]) fallback;
      encodedGroups = "{${lib.concatStringsSep ", " (map addressSet groups)}}";
      health = "ifurlup('https://m.${domain}/_cdn_healthz', ${encodedGroups}, {interval=10, timeout=3, minimumFailures=2, stringmatch='ok', selector='random'})";
      chunks = builtins.genList (index: builtins.substring (index * 160) 160 health) (
        (builtins.stringLength health + 159) / 160
      );
      encoded = lib.concatStringsSep " " (map builtins.toJSON chunks);
    in
    if fallback == [ ] then
      ""
    else if pool == [ ] then
      lib.concatMapStringsSep "\n" (address: "pool 30 IN ${recordType} ${address}") fallback
    else
      "pool 30 IN LUA ${recordType} (${encoded})";
  apexRecords = lib.concatMapStringsSep "\n" (node: ''
    @ 30 IN A ${node.ipv4}
    ${lib.optionalString (node.ipv6 != null) "@ 30 IN AAAA ${node.ipv6}"}
  '') cfg.controlNodes;
  nsRecords = lib.concatMapStringsSep "\n" (
    node: "@ 30 IN NS ${node.name}.${domain}."
  ) cfg.controlNodes;
  aliasRecords = lib.concatMapStringsSep "\n" (node: ''
    ${node.label} 30 IN A ${node.ipv4}
    ${lib.optionalString (node.ipv6 != null) "${node.label} 30 IN AAAA ${node.ipv6}"}
  '') cfg.controlAliases;
  zoneText = ''
    $ORIGIN ${zone}.
    $TTL 30
    @ 30 IN SOA ${cfg.control}.${domain}. hostmaster.${domain}. (
      1 3600 600 86400 60
    )
    ${nsRecords}
    ${aliasRecords}
    ${apexRecords}
    ${poolRecord "ipv4"}
    ${poolRecord "ipv6"}
  '';
  zoneFile = pkgs.writeText "${zone}.zone" zoneText;
  namedConf = pkgs.writeText "cdn-named.conf" ''
    zone "${zone}" {
      type master;
      file "${zoneFile}";
    };
  '';
  listenAddresses = [ selfControl.ipv4 ] ++ lib.optional (selfControl.ipv6 != null) selfControl.ipv6;
  trustedProxyAddresses = lib.concatMap (
    edge: [ "${edge.ipv4}/32" ] ++ lib.optional (edge.ipv6 != null) "${edge.ipv6}/128"
  ) (lib.attrValues cfg.edges);
in
{
  imports = [
    ./options.nix
    ./tuning.nix
    ./grafana.nix
  ];
  services.cdn.tuning.enable = lib.mkDefault true;
  services.cdn-haproxy = {
    enable = true;
    control = true;
  };
  services.haproxy.trustedProxyCIDRs = lib.mkDefault trustedProxyAddresses;
  services.haproxy.timeouts = {
    # The Tailscale proxy pool uses a shorter mkDefault; CDN tunnels must keep
    # long-lived client/server connections open at the origin.
    client = "15m";
    server = "15m";
  };
  # ifurlup uses the same hostname for TLS SNI but must reach the source
  # directly, not the CDN wildcard/pool served by this PowerDNS instance.
  networking.hosts.${cfg.origin.ipv4} = [ "m.${domain}" ];
  services.powerdns = {
    enable = true;
    extraConfig = ''
      launch=bind
      bind-config=${namedConf}
      local-address=${lib.concatStringsSep "," listenAddresses}
      local-port=53
      enable-lua-records=yes
      lua-health-checks-interval=10
      cache-ttl=0
      query-cache-ttl=0
      webserver=yes
      webserver-address=127.0.0.1
      webserver-port=${toString ports.cdn-pdns-metrics}
      api=no
    '';
  };
  boot.kernel.sysctl."net.ipv6.ip_nonlocal_bind" = lib.mkDefault 1;
  systemd.services.pdns = {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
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
      return = "200 'ok'";
      extraConfig = "default_type text/plain; add_header Cache-Control no-store;";
    };
  };
  services.haproxy.proxies.cdn-health = {
    rule = lib.mkForce "Host(`m.${domain}`) && Path(`/_cdn_healthz`)";
    target = "http://127.0.0.1:${toString ports.cdn-health}";
    entryPoints = [ "https" ];
    priority = 2000;
  };
}
