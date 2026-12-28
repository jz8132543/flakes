{ ... }:

{
  # imports = [
  #   inputs.authentik-nix.nixosModules.default
  # ];
  # services = {
  #   authentik = {
  #     enable = true;
  #     createDatabase = false;
  #     nginx.enable = false;
  #     environmentFile = config.sops.templates.authentik-env.path;
  #
  #     settings = {
  #       email = {
  #         host = config.environment.smtp_host;
  #         port = config.environment.smtp_port;
  #         use_ssl = true;
  #         from = "authentik@dora.im";
  #         username = "authentik@dora.im";
  #         # username and password are in the secrets
  #       };
  #
  #       postgresql = {
  #         host = "localhost";
  #         name = "authentik";
  #         user = "authentik";
  #         port = 5432;
  #       };
  #
  #       redis = {
  #         db = 1;
  #       };
  #
  #       error_reporting = {
  #         enabled = false;
  #       };
  #       disable_startup_analytics = true;
  #       disable_update_check = true;
  #     };
  #   };
  # };
  # sops.templates."authentik-env" = {
  #   content = ''
  #     AUTHENTIK_SECRET_KEY=${config.sops.placeholder."authentik/SECRET_KEY"}
  #     AUTHENTIK_EMAIL__PASSWORD=${config.sops.placeholder."authentik/EMAIL_PASSWORD"}
  #   '';
  # };
  # sops.secrets = {
  #   "authentik/EMAIL_PASSWORD" = { };
  #   "authentik/SECRET_KEY" = { };
  # };
}
