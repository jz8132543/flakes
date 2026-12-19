{
  config,
  lib,
  nixosModules,
  ...
}:
let
  cfg = config.services.ai.mcp;
in
{
  imports = [ nixosModules.services.podman ];

  options.services.ai.mcp.enable = lib.mkEnableOption "the local AI MCP bridge services";

  config = lib.mkIf cfg.enable {
    sops.secrets."password" = { };
    sops.templates."browserless-secret.env".content = ''
      TOKEN=${config.sops.placeholder."password"}
    '';
  };
}
