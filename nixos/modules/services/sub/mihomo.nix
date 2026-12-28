{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.subscriptionPublisher;
  generated = cfg._generated;
  file = generated.validateMihomoYaml "mihomo.yaml" pkgs.mihomo (
    generated.yamlFormat.generate "mihomo.yaml" generated.mihomoMainConfig
  );
in
{
  config = lib.mkIf cfg.enable {
    sops.templates."subscription/mihomo.yaml" = {
      owner = "nginx";
      mode = "0400";
      inherit file;
    };
  };
}
