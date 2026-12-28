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
  mihomoSmartConfig =
    mihomoConfig
    // {
      allow-lan = false;
      bind-address = "127.0.0.1";
      external-controller = "0.0.0.0:9090";
      proxy-groups = map (
        rawGroup:
        let
          internalPriority = rawGroup._mihomoSmartPolicyPriority or "";
          group = lib.removeAttrs rawGroup [ "_mihomoSmartPolicyPriority" ];
          groupWithVisibility =
            lib.removeAttrs group [ "visibility" ]
            // lib.optionalAttrs ((group.visibility or null) == "intermediate") { hidden = true; };
        in
        if internalPriority != "" then
          groupWithVisibility
          // {
            type = "smart";
            prefer-asn = cfg.smartLearning.preferASN;
            uselightgbm = cfg.smartLearning.useLightGBM;
            policy-priority = internalPriority;
          }
        else if cfg.smartGroupType == "smart" && (group.type or "") == "url-test" then
          groupWithVisibility
          // {
            type = "smart";
            prefer-asn = cfg.smartLearning.preferASN;
            uselightgbm = cfg.smartLearning.useLightGBM;
          }
          // lib.optionalAttrs cfg.smartLearning.collectData { collectdata = true; }
          // lib.optionalAttrs ((generated.mkPolicyPriority (group.proxies or [ ])) != "") {
            policy-priority = generated.mkPolicyPriority (group.proxies or [ ]);
          }
        else
          groupWithVisibility
      ) generated.proxyGroupDefs;
    }
    // lib.optionalAttrs cfg.smartLearning.enable {
      geo-auto-update = true;
      geo-update-interval = 24;
      lgbm-auto-update = true;
      lgbm-update-interval = 72;
      profile = {
        store-selected = true;
        store-fake-ip = true;
        smart-collector-size = cfg.smartLearning.collectorSize;
      };
    };
  file = generated.validateMihomoYaml "mihomo-smart.yaml" pkgs.nur.repos.zerozawa.mihomo-smart (
    generated.yamlFormat.generate "mihomo-smart.yaml" mihomoSmartConfig
  );
in
{
  config = lib.mkIf cfg.enable {
    sops.templates."subscription/mihomo-smart.yaml" = {
      owner = "nginx";
      mode = "0400";
      inherit file;
    };
  };
}
