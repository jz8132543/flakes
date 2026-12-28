{ lib }:
let
  inherit ((lib.importJSON ../../../../lib/data/data.json)) cdn;
  origin = lib.head cdn.controlNodes;
  control = origin.name;
  services = removeAttrs cdn.services cdn.originOnlyServices;
  # Public ingress/egress addresses, not the private or DN42 interfaces.
  edges = {
    hkg0 = {
      shared = true;
      weight = 1;
      ipv4 = "154.51.28.186";
      ipv6 = null;
    };
    hkg5 = {
      shared = true;
      weight = 1;
      ipv4 = "216.23.94.148";
      ipv6 = "2401:2660:2:93::a";
    };
    lax0 = {
      shared = false;
      weight = 2;
      ipv4 = "68.164.14.193";
      ipv6 = "2602:f32b:2:35ff:8941:ad70:d779:1d11";
    };
    fra1 = {
      shared = false;
      weight = 1;
      ipv4 = "213.145.82.205";
      ipv6 = "2a12:6e40:eff7:36::a";
    };
    sjc0 = {
      shared = true;
      weight = 5;
      ipv4 = "45.143.130.230";
      ipv6 = "2604:a840:101:2d9::a";
    };
    sjc1 = {
      shared = false;
      weight = 4;
      ipv4 = "107.148.211.96";
      ipv6 = null;
    };
    sjc2 = {
      shared = false;
      weight = 2;
      ipv4 = "204.202.1.141";
      ipv6 = null;
    };
    tyo0 = {
      shared = false;
      weight = 1;
      ipv4 = "45.66.130.158";
      ipv6 = null;
    };
    tyo1 = {
      shared = false;
      weight = 1;
      ipv4 = "13.141.79.159";
      ipv6 = "2a12:4041:7:1dd::a";
    };
  };
  # Canary the control host and sjc0 first. DNS publication follows validation.
  prepared = [
    "fra0"
    "sjc0"
  ];
  published = [ ];
  upstreams = ports: {
    ${control} = {
      inherit (origin) ipv4 ipv6;
      port = ports.https;
      check_seconds = 15;
    };
  };
in
assert cdn.controlNodeNames == [ control ] && !(edges ? ${control});
assert services ? m && lib.all (name: name == control) (lib.attrValues services);
assert prepared == [ ] || lib.elem control prepared;
assert lib.all (name: name == control || edges ? ${name}) prepared;
assert lib.all (name: edges ? ${name} && lib.elem name prepared) published;
{
  inherit
    control
    edges
    prepared
    published
    upstreams
    ;
  activeEdges = lib.getAttrs published edges;
  trustedProxies =
    names:
    lib.concatMap (
      name:
      let
        edge = edges.${name};
      in
      [ "${edge.ipv4}/32" ] ++ lib.optional (edge.ipv6 != null) "${edge.ipv6}/128"
    ) (lib.remove control names);
  probe = {
    service = "m";
    path = "/_cdn_healthz";
  };
  release = domain: ports: {
    upstreams = upstreams ports;
    nodes = lib.filter (name: name != control) prepared;
    sni = lib.mapAttrs' (
      service: upstream:
      lib.nameValuePair "${service}.${domain}" {
        inherit upstream;
        enabled = true;
        maintenance = false;
      }
    ) services;
  };
  socket = "/run/haproxy/haproxy.sock";
  map = "/var/lib/cdn-haproxy/routes.map";
  sandbox = {
    NoNewPrivileges = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectHome = true;
    ProtectSystem = "strict";
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
  };
}
