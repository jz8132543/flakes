{ lib, config }:
let
  probeConfig = config.services.komariNetworkProbe or { };
  nodeProbes = lib.filter (probe: (probe.node or null) != null && (probe.node_name or null) != null) (
    probeConfig.registryProbes or [ ]
  );
in
{
  # Evidence: observability/komari.nix names the Beijing IPv4 targets; cu/default.nix
  # labels the two provider paths and cu/hardware-configuration.nix assigns /64s.
  # No general China ISP CIDR feed is stored locally; avoid broad ASN ranges.
  cidrs = {
    ct = [ "220.181.38.150/32" ];
    cu = [
      "202.106.50.1/32"
      "2408:8207:25b1:2701::/64"
    ];
    cm = [
      "221.130.33.52/32"
      "2409:8a00:272a:2361::/64"
    ];
  };

  komari = {
    host = "127.0.0.1";
    port = config.ports.komari;
    path = "/komari-network-quality/v1/public/summary";
    nodes = map (probe: {
      edge = probe.node_name;
      id = probe.node;
      name = probe.node_name;
    }) nodeProbes;
    timeout = 1.0;
    socket_timeout = 0.25;
    max_age = 600;
  };
}
