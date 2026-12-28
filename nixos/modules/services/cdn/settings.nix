{ lib }:
let
  control = "fra0";
  origin = {
    name = control;
    ipv4 = "94.249.174.75";
    ipv6 = "2a0e:6a80:3:b60::";
  };
  services = {
    jellyfin = control;
    zone = control;
    alist = control;
    office = control;
    code = control;
    cloud = control;
    m = control;
    chat = control;
    mcp = control;
    s = control;
    bot = control;
    napcat = control;
  };
  originOnlyServices = [ "chat" ];
  routedServices = removeAttrs services originOnlyServices;
  # Public ingress/egress addresses, not the private or DN42 interfaces.
  edges = {
    hkg0 = {
      shared = true;
      weight = 2;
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
      weight = 4;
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
      weight = 8;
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
  prepared = [ control ] ++ lib.attrNames edges;
  published = lib.attrNames edges;
  upstreams = ports: {
    ${control} = {
      inherit (origin) ipv4 ipv6;
      port = ports.https;
      check_seconds = 15;
    };
  };
in
assert origin.name == control && !(edges ? ${control});
assert services ? m && lib.all (name: name == control) (lib.attrValues services);
assert lib.all (name: services ? ${name}) originOnlyServices;
assert lib.all (edge: builtins.isInt edge.weight && edge.weight >= 1) (lib.attrValues edges);
assert lib.elem control prepared;
assert lib.all (name: name == control || edges ? ${name}) prepared;
assert lib.all (name: edges ? ${name} && lib.elem name prepared) published;
{
  inherit
    control
    origin
    services
    originOnlyServices
    edges
    prepared
    published
    upstreams
    ;
  activeEdges = lib.getAttrs published edges;
  routesMapText =
    domain:
    lib.concatStringsSep "\n" (
      map (name: "${name}.${domain} cdn_${services.${name}}") (lib.attrNames routedServices)
    );
  tfExport = {
    controlNodes = [ control ];
    inherit services originOnlyServices;
  };
  powerDnsZone =
    domain:
    let
      zone = "cdn.${domain}";
      edgeAddresses =
        family:
        lib.concatMap (
          name:
          let
            edge = edges.${name};
          in
          lib.genList (_: edge.${family}) edge.weight
        ) (lib.filter (name: edges.${name}.${family} != null) published);
      poolRecord =
        family:
        let
          recordType = if family == "ipv4" then "A" else "AAAA";
          edgePool = edgeAddresses family;
          originAddress = origin.${family};
          parts = [
            "ifurlup('https://m.${domain}/_cdn_healthz', {{"
          ]
          ++ map (address: "'${address}',") edgePool
          ++ [
            "}, {'${originAddress}'}}, {interval=15, timeout=4, minimumFailures=2, stringmatch=string.char(34)..'status'..string.char(34)..':'..string.char(34)..'ok'..string.char(34), selector='random'})"
          ];
          encoded = lib.concatStringsSep " " (map builtins.toJSON parts);
        in
        if originAddress == null then
          ""
        else if edgePool == [ ] then
          "pool 30 IN ${recordType} ${originAddress}"
        else
          "pool 30 IN LUA ${recordType} (${encoded})";
      originRecords = name: ''
        ${name} 30 IN A ${origin.ipv4}
        ${lib.optionalString (origin.ipv6 != null) "${name} 30 IN AAAA ${origin.ipv6}"}
      '';
      serviceRecords = lib.concatMapStringsSep "\n" (
        name:
        if lib.elem name originOnlyServices then originRecords name else "${name} 30 IN CNAME pool.${zone}."
      ) (lib.attrNames services);
      originAaaa = lib.optionalString (origin.ipv6 != null) "@ 30 IN AAAA ${origin.ipv6}";
    in
    ''
      $ORIGIN ${zone}.
      $TTL 30
      @ 30 IN SOA ${control}.${domain}. hostmaster.${domain}. (
        1 3600 600 86400 60
      )
      @ 30 IN NS ${control}.${domain}.
      @ 30 IN A ${origin.ipv4}
      ${originAaaa}
      ${poolRecord "ipv4"}
      ${poolRecord "ipv6"}
      ${serviceRecords}
    '';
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
}
