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
  asterConfig = mihomoConfig // {
    allow-lan = false;
    bind-address = "127.0.0.1";
    proxies = map (
      proxy:
      if (proxy.type or "") == "hysteria2" then
        (lib.removeAttrs proxy [ "sni" ])
        // {
          type = "tsubasa";
          paths = 1;
          mtu = 1452;
          fec = true;
          obfs = false;
          transport = "udp";
          udp = true;
        }
      else
        proxy
    ) mihomoConfig.proxies;
    proxy-groups = map (
      group:
      let
        groupWithVisibility =
          lib.removeAttrs group [ "visibility" ]
          // lib.optionalAttrs ((group.visibility or null) == "intermediate") { hidden = true; };
      in
      (lib.removeAttrs groupWithVisibility [
        "policy-priority"
        "prefer-asn"
        "uselightgbm"
        "collectdata"
        "_mihomoSmartPolicyPriority"
      ])
      // lib.optionalAttrs ((group.type or "") == "smart") { type = "url-test"; }
    ) generated.proxyGroupDefs;
  };
  source = generated.yamlFormat.generate "aster.yaml" asterConfig;
  file = generated.validateMihomoYaml "aster.yaml" pkgs.aster-core source;
in
{
  config = lib.mkIf cfg.enable {
    sops.templates."subscription/aster.yaml" = {
      owner = "nginx";
      mode = "0400";
      inherit file;
    };
  };
}
