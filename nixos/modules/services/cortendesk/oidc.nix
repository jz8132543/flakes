{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.cortendesk;
  reconcile = pkgs.writeShellApplication {
    name = "cortendesk-keycloak-reconcile";
    text = ''
      exec ${pkgs.python3}/bin/python3 ${./scripts/keycloak-client.py} \
        --issuer ${lib.escapeShellArg cfg.oidc.issuer} \
        --origin ${lib.escapeShellArg "https://${cfg.domain}"} \
        --client-id ${lib.escapeShellArg cfg.oidc.clientId} \
        --client-secret-file ${
          lib.escapeShellArg config.sops.secrets."cortendesk/oidc_client_secret".path
        } \
        "$@"
    '';
  };
in
{
  # realmFiles skips existing realms. Neither the temporary bootstrap admin nor
  # an application/LDAP password is a configuration credential. Until a genuine
  # admin credential is provisioned, reconciliation is an explicit operator step:
  # sudo cortendesk-keycloak-reconcile --admin-token-file /run/private/token
  # The file must contain only a short-lived authorized bearer token, mode 0600,
  # owned by the invoking user. Obtain it separately using an existing supported
  # Keycloak admin login; do not put a token/password in argv or the Nix store.
  environment.systemPackages = [ reconcile ];
}
