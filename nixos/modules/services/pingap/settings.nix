{ lib }:
let
  inherit ((lib.importJSON ../../../../lib/data/data.json)) cdn;
  control = lib.head cdn.controlNodeNames;
  services = removeAttrs cdn.services cdn.originOnlyServices;
  edges = {
    hkg0 = {
      shared = true;
      weight = 1;
    };
    lax0 = {
      shared = true;
      weight = 2;
    };
    sjc0 = {
      shared = true;
      weight = 5;
    };
    sjc1 = {
      shared = true;
      weight = 4;
    };
  };
  # Prepare the control plane first, then individual edges. DNS publication is
  # a separate decision, after checking the real services on each machine.
  prepared = [ ];
  published = [ ];
  prefix = "/pingap";
  activeEdges = lib.filterAttrs (name: _: lib.elem name published) edges;
  routes =
    domain: lib.mapAttrs' (name: origin: lib.nameValuePair "${name}.${domain}" origin) services;
in
assert lib.length cdn.controlNodeNames == 1 && !(edges ? ${control});
assert map (node: node.name) cdn.controlNodes == cdn.controlNodeNames;
assert services ? m && lib.all (origin: origin == control) (lib.attrValues services);
assert prepared == [ ] || lib.elem control prepared;
assert lib.all (name: name == control || edges ? ${name}) prepared;
assert lib.all (name: edges ? ${name} && lib.elem name prepared) published;
{
  inherit
    control
    edges
    activeEdges
    routes
    prepared
    published
    prefix
    ;
  probe = {
    service = "m";
    path = "/_matrix/client/versions";
  };

  # Only listener addresses vary by host. Keep the references intact in etcd.
  listeners = ports: shared: {
    PINGAP_EDGE_ADDR =
      if shared then "127.0.0.1:${toString ports.pingap-stream}" else "[::]:${toString ports.https}";
    PINGAP_HTTP_ADDR =
      if shared then "127.0.0.1:${toString ports.pingap-http}" else "[::]:${toString ports.http}";
  };
  clientUrl =
    endpoint: cert: key:
    "etcd://${endpoint}${prefix}?tls=true&connect_timeout=5s&timeout=10s&cert=${cert}&key=${key}";
  resources = small: {
    MemoryHigh = if small then "72M" else "112M";
    MemoryMax = if small then "96M" else "160M";
    TasksMax = 48;
    LimitNOFILE = 4096;
    LogRateLimitIntervalSec = "30s";
    LogRateLimitBurst = 30;
  };
  settings = domain: ports: {
    basic = {
      name = "dora-cdn";
      threads = 1;
      max_blocking_threads = 4;
      log_level = "warn";
      grace_period = "20s";
      graceful_shutdown_timeout = "5s";
      auto_restart_check_interval = "30s";
    };
    upstreams.${control} = {
      # Never resolve a service alias here: it could point straight back to us.
      addrs = [ "${(lib.head cdn.controlNodes).ipv4}:${toString ports.https}" ];
      health_check = "tcp://${control}?connection_timeout=3s&check_frequency=15s&success=1&failure=2";
    };
    streams.cdn = {
      addr = "$ENV:PINGAP_EDGE_ADDR";
      sni_routes = routes domain;
      # No default upstream: absent, malformed and unlisted SNI must not reach the origin.
      sni_read_timeout = "3s";
      connect_timeout = "4s";
      idle_timeout = "15m";
      max_connections = 256;
      tcp_idle = "90s";
      tcp_interval = "15s";
      tcp_probe_count = 4;
    };
    servers.http = {
      addr = "$ENV:PINGAP_HTTP_ADDR";
      locations = [ "redirect" ];
    };
    locations.redirect = {
      host = lib.concatStringsSep "," (lib.attrNames (routes domain));
      plugins = [ "redirect" ];
    };
    plugins.redirect = {
      category = "redirect";
      http_to_https = true;
    };
    servers.metrics = {
      addr = "127.0.0.1:${toString ports.cdn-haproxy-metrics}";
      prometheus_metrics = "/metrics";
      locations = [ "health" ];
    };
    locations.health.plugins = [ "health" ];
    plugins.health = {
      category = "ping";
      path = "/ping";
    };
  };
}
