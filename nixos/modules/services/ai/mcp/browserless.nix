{ config, lib, ... }:
let
  cfg = config.services.ai.mcp;
in
{
  config = lib.mkIf cfg.enable {
    virtualisation.oci-containers.containers.browserless = {
      image = "docker.io/browserless/chrome:latest";
      autoStart = true;
      extraOptions = [ "--network=host" ];
      environment = {
        PORT = toString config.ports.browserless;
        HOST = "127.0.0.1";
        CONCURRENT = "5";
        KEEP_ALIVE = "true";
        WORKSPACE_DELETE_EXPIRED = "true";
        DEFAULT_BLOCK_ADS = "true";
        DEFAULT_STEALTH = "true";
        DEFAULT_IGNORE_HTTPS_ERRORS = "true";
      };
      environmentFiles = [ config.sops.templates."browserless-secret.env".path ];
    };

    systemd.services.podman-browserless = {
      after = [
        "sops-install-secrets.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
    };
  };
}
