{ lib }:
let
  data = lib.importJSON ../../../../lib/data/data.json;
  hostIp = name: family: (data.hosts.${name} or { }).${family} or null;

  controls = [ "fra0" ];
  primaryControl = builtins.head controls;
  specialSuffixes = [
    ".ts"
    ".dn42"
  ];

  rawEdges = {
    hkg0 = {
      shared = true;
      weight = 2;
    };
    hkg5 = {
      shared = true;
    };
    lax0 = {
      weight = 4;
    };
    fra1 = { };
    sjc0 = {
      shared = true;
      weight = 8;
    };
    sjc1 = {
      weight = 4;
    };
    sjc2 = {
      weight = 2;
    };
    tyo0 = { };
    tyo1 = { };
  };
  normalizeEdge = name: cfg: {
    shared = cfg.shared or false;
    weight = cfg.weight or 1;
    ipv4 = cfg.ipv4 or (hostIp name "ipv4");
    ipv6 = cfg.ipv6 or (hostIp name "ipv6");
  };
  edges = lib.mapAttrs normalizeEdge rawEdges;
  controlNodes = map (name: {
    inherit name;
    ipv4 = hostIp name "ipv4";
    ipv6 = hostIp name "ipv6";
  }) controls;
  aliasesFor =
    nodes:
    if builtins.length nodes == 1 then
      [ ((builtins.head nodes) // { label = "ctrl"; }) ]
    else
      lib.imap1 (index: node: node // { label = "ctrl${toString index}"; }) nodes;
  controlAliases = aliasesFor controlNodes;
  services = {
    jellyfin = primaryControl;
    zone = primaryControl;
    alist = primaryControl;
    office = primaryControl;
    code = primaryControl;
    monitor = primaryControl;
    cloud = primaryControl;
    m = primaryControl;
    mcp = primaryControl;
    s = primaryControl;
    bot = primaryControl;
    napcat = primaryControl;
  };

  resolveTarget =
    domain: rawTarget:
    let
      matchedSuffix = lib.findFirst (suffix: lib.hasSuffix suffix rawTarget) null specialSuffixes;
      isSpecial = matchedSuffix != null;
      hasDot = lib.hasInfix "." rawTarget;
      isInternalShort = !hasDot;
      isExternal = hasDot && !isSpecial;
      internalHost =
        if isInternalShort then
          rawTarget
        else if isSpecial then
          lib.removeSuffix matchedSuffix rawTarget
        else
          null;
      fqdn = if isInternalShort then "${rawTarget}.${domain}" else rawTarget;
      hasIpv6 = internalHost != null && hostIp internalHost "ipv6" != null;
    in
    {
      raw = rawTarget;
      inherit
        fqdn
        isInternalShort
        isSpecial
        isExternal
        hasIpv6
        ;
      backendName = "cdn_${lib.replaceStrings [ "." "-" ] [ "_" "_" ] rawTarget}";
      sendProxyV2 = !isExternal;
    };
in
assert controls != [ ];
assert lib.all (node: node.ipv4 != null && !(edges ? ${node.name})) controlNodes;
assert services ? m;
assert lib.all (edge: builtins.isInt edge.weight && edge.weight >= 1 && edge.ipv4 != null) (
  lib.attrValues edges
);
{
  inherit
    controls
    controlNodes
    controlAliases
    edges
    services
    specialSuffixes
    resolveTarget
    aliasesFor
    ;
  control = primaryControl;
  origin = builtins.head controlNodes;
}
