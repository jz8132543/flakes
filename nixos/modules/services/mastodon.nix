{
  PG ? "postgres.ts",
  ...
}:
{ config, ... }:
{
  services.mastodon = {
    enable = true;
    localDomain = "dora.im";
    # enableUnixSocket = false;
    mediaAutoRemove.olderThanDays = 3;
    streamingProcesses = 3;
    vapidPublicKeyFile = config.sops.secrets."mastodon/VAPID_PUBLIC_KEY".path;
    vapidPrivateKeyFile = config.sops.secrets."mastodon/VAPID_PRIVATE_KEY".path;
    secretKeyBaseFile = config.sops.secrets."mastodon/SECRET_KEY_BASE".path;
    # otpSecretFile = config.sops.secrets."mastodon/OTP_SECRET".path;
    smtp = {
      host = config.environment.smtp_host;
      port = config.environment.smtp_port;
      passwordFile = config.sops.secrets."mail/services".path;
      fromAddress = "services@dora.im";
    };
    extraConfig = {
      WEB_DOMAIN = "zone.dora.im";
      DB_HOST = PG;
      DB_PORT = "5432";
      OMNIAUTH_ONLY = "true";
      OIDC_ENABLED = "true";
      OIDC_DISPLAY_NAME = "sso.dora.im";
      # OIDC_ISSUER = "https://sso.dora.im/application/o/mastodon/";
      OIDC_ISSUER = "https://sso.dora.im/realms/users";
      OIDC_DISCOVERY = "true";
      OIDC_SCOPE = "openid,profile,email";
      OIDC_UID_FIELD = "preferred_username";
      OIDC_REDIRECT_URI = "https://${config.services.mastodon.extraConfig.WEB_DOMAIN}/auth/auth/openid_connect/callback";
      OIDC_SECURITY_ASSUME_EMAIL_IS_VERIFIED = "true";
      OIDC_CLIENT_ID = "mastodon";
      # S3_ENABLED = "true";
      # S3_BUCKET = config.lib.self.data.mastodon.media.name;
      # S3_ENDPOINT = config.lib.self.data.mastodon.media.host;
      # S3_REGION = config.lib.self.data.mastodon.media.region.value;
      # S3_ALIAS_HOST = "b2.dora.im/file/${config.lib.self.data.mastodon.media.name}";
      RAILS_DEVELOPMENT_HOSTS = "zone.dora.im";
      LOCAL_DOMAIN_WHITELIST = "zone.dora.im";
      TRUSTED_PROXY_IP = "127.0.0.1,::1";
      ALLOWED_HOSTS = "zone.dora.im";
    };
    extraEnvFiles = [ config.sops.templates."mastodon-env".path ];
  };

  sops.templates."mastodon-env" = {
    content = ''
      OIDC_CLIENT_SECRET=${config.sops.placeholder."mastodon/oidc-secret"}
      DEEPL_API_KEY = ${config.sops.placeholder."mastodon/deepl"}
    '';
  };
  sops.secrets = {
    "mail/services" = {
      owner = config.services.mastodon.user;
    };

    "mastodon/VAPID_PUBLIC_KEY" = {
      sopsFile = config.sops-file.namespace "mastodon";
      owner = config.services.mastodon.user;
    };
    "mastodon/VAPID_PRIVATE_KEY" = {
      sopsFile = config.sops-file.namespace "mastodon";
      owner = config.services.mastodon.user;
    };
    "mastodon/SECRET_KEY_BASE" = {
      sopsFile = config.sops-file.namespace "mastodon";
      owner = config.services.mastodon.user;
    };
    "mastodon/OTP_SECRET" = {
      sopsFile = config.sops-file.namespace "mastodon";
      owner = config.services.mastodon.user;
    };
    "mastodon/oidc-secret" = {
      sopsFile = config.sops-file.namespace "mastodon";
      owner = config.services.mastodon.user;
    };
    "mastodon/deepl" = {
      sopsFile = config.sops-file.namespace "mastodon";
      owner = config.services.mastodon.user;
    };
  };

  services.nginx = {
    enable = true;
    defaultHTTPListenPort = config.ports.nginx;
    virtualHosts."${config.services.mastodon.extraConfig.WEB_DOMAIN}" = {
      root = "${config.services.mastodon.package}/public/";
      locations."/system/".alias = "/var/lib/mastodon/public-system/";
      locations."/" = {
        tryFiles = "$uri @proxy";
      };
      locations."@proxy" = {
        proxyPass = "http://unix:/run/mastodon-web/web.socket";
        proxyWebsockets = true;
        extraConfig = ''
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto https;
          proxy_set_header X-Forwarded-Ssl on;
          proxy_set_header X-Forwarded-Scheme https;
          proxy_set_header X-Forwarded-Port 443;
          proxy_set_header X-Forwarded-Host "";
          proxy_set_header Proxy "";
        '';
      };
      locations."/api/v1/streaming/" = {
        proxyPass = "http://unix:/run/mastodon-streaming/streaming.socket";
        proxyWebsockets = true;
        extraConfig = ''
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto https;
          proxy_set_header X-Forwarded-Port 443;
          proxy_set_header X-Forwarded-Host "";
          proxy_set_header Proxy "";
        '';
      };
    };
  };
  systemd.services.nginx.serviceConfig.SupplementaryGroups = [
    config.services.mastodon.group
  ];
  systemd.services.mastodon-init-db = {
    after = [
      "postgresql.service"
      "tailscaled.service"
    ];
  };
  services.traefik.proxies.mastodon = {
    rule = "Host(`${config.services.mastodon.extraConfig.WEB_DOMAIN}`)";
    target = "http://localhost:${toString config.ports.nginx}";
  };

  services.rustic.backups.borgbase.paths = [
    "/var/lib/mastodon/secrets"
  ];
}
