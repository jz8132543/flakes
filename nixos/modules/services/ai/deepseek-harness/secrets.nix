{
  config,
  lib,
  ...
}:
let
  cfg = config.services.ai.deepseek-harness;
  secretFile = config.sops-file.namespace "dsh";
in
{
  config = lib.mkIf cfg.enable {
    sops.secrets = {
      "dsh/proxy_auth" = {
        sopsFile = secretFile;
        mode = "0400";
        restartUnits = [
          "deepseek-harness.service"
          "dsh-oauth.service"
          "dsh-admin.service"
        ];
      };
      "dsh/oidc_client_secret" = {
        sopsFile = secretFile;
        mode = "0400";
        restartUnits = [ "dsh-oauth.service" ];
      };
      "dsh/oauth_cookie_secret" = {
        sopsFile = secretFile;
        mode = "0400";
        restartUnits = [ "dsh-oauth.service" ];
      };
    };
  };
}
