{ config, ... }:
{
  sops.secrets = {
    "xray/uuid" = {
      sopsFile = config.sops-file.namespace "xray";
      mode = "0400";
    };
    "xray/private_key" = {
      sopsFile = config.sops-file.namespace "xray";
      mode = "0400";
    };
    "xray/short_id" = {
      sopsFile = config.sops-file.namespace "xray";
      mode = "0400";
    };
    "xray/cf_tunnel_token" = {
      sopsFile = config.sops-file.namespace "xray";
      mode = "0400";
    };
    "xray/public_key" = {
      sopsFile = config.sops-file.namespace "xray";
      mode = "0400";
    };
  };
}
