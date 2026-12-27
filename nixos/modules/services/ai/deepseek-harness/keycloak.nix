{
  config,
  lib,
  pkgs,
  ...
}:
let
  clientId = "deepseek-harness";
  clientName = "DeepSeek Harness";
  cfg = config.services.ai.deepseek-harness;
  issuer = "https://sso.dora.im/realms/users";
  origin = "https://${cfg.domain}";
  callback = "${origin}/oauth2/callback";
  reconcile = pkgs.writeShellApplication {
    name = "dsh-keycloak-reconcile";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec ${pkgs.python3}/bin/python3 ${../../cortendesk/scripts/keycloak-client.py} \
        --issuer ${lib.escapeShellArg issuer} \
        --origin ${lib.escapeShellArg origin} \
        --client-id ${lib.escapeShellArg clientId} \
        --client-name ${lib.escapeShellArg clientName} \
        --redirect-uri ${lib.escapeShellArg callback} \
        --preserve-client-scopes \
        --omit-post-logout-redirect-uri \
        --client-secret-file ${lib.escapeShellArg config.sops.secrets."dsh/oidc_client_secret".path} \
        "$@"
    '';
  };
in
{
  config = lib.mkIf cfg.enable {
    # Reconciliation is an explicit operator action; no admin token is stored.
    environment.systemPackages = [ reconcile ];
  };
}
