{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.subscriptionPublisher;
  generated = cfg._generated;
  inherit (generated) mihomoConfig;
  inherit (generated) mihomoMainConfig;
  nameserverWithMeowProxySyntax = map (
    server:
    if server == "ts://Tailscale" then
      "100.100.100.100:53"
    else
      lib.replaceStrings [ "#PROXY" ] [ "?proxy=PROXY" ] server
  );
  meowConfig = (removeAttrs mihomoMainConfig [ "udp" ]) // {
    proxies = lib.filter (proxy: (proxy.type or "") != "tailscale") mihomoMainConfig.proxies;
    rules = map (rule: lib.replaceStrings [ "Tailscale" ] [ "DIRECT" ] rule) mihomoMainConfig.rules;
    tun = removeAttrs mihomoConfig.tun [
      "auto-redirect"
      "auto-detect-interface"
      "route-exclude-address"
      "exclude-uid"
      "exclude-interface"
      "inet4_route_address"
      "inet6_route_address"
    ];
    sniffer = {
      enable = mihomoConfig.sniffer.enable;
      skip-domain = mihomoConfig.sniffer.skip-domain;
      sniff = {
        TLS.ports = [ 443 ];
        HTTP.ports = [ 80 ];
      };
    };
    dns =
      (removeAttrs mihomoConfig.dns [
        "ipv6"
        "prefer-ipv4"
      ])
      // {
        nameserver = nameserverWithMeowProxySyntax mihomoConfig.dns.nameserver;
        nameserver-policy = lib.mapAttrs (
          _: nameserverWithMeowProxySyntax
        ) mihomoConfig.dns.nameserver-policy;
      };
    geodata = { };
    geox-url = removeAttrs mihomoConfig.geox-url [ "geoip" ];
  };
  file = generated.validateMihomoYaml "meow.yaml" pkgs.meow-rs (
    generated.yamlFormat.generate "meow.yaml" meowConfig
  );
in
{
  config = lib.mkIf cfg.enable {
    sops.templates."subscription/meow.yaml" = {
      owner = "nginx";
      mode = "0400";
      inherit file;
    };
  };
}
