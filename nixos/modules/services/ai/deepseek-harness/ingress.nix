{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.ai.deepseek-harness;
  inherit (config) ports;
  upstream = "http://127.0.0.1:${toString ports.dsh}";
  proxyCredential = "proxy-auth:${config.sops.secrets."dsh/proxy_auth".path}";
  sandbox = {
    DynamicUser = true;
    Restart = "on-failure";
    RestartSec = "15s";
    UMask = "0077";
    NoNewPrivileges = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectHome = true;
    ProtectSystem = "strict";
    InaccessiblePaths = [
      "-/run/secrets"
      "-/run/secrets.d"
    ];
    CapabilityBoundingSet = "";
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
  };
  dependencies = [
    "sops-install-secrets.service"
    "deepseek-harness.service"
  ];
  allowed = pkgs.writeText "dsh-allowed-emails" "i@${config.networking.domain}\n";
  # Alpha config supports credential files for injected request headers;
  # the NixOS oauth2-proxy module emits mutually exclusive legacy flags.
  oauth = pkgs.writeText "dsh-oauth.yaml" (
    builtins.toJSON {
      server.bindAddress = "127.0.0.1:${toString ports.dsh-oauth}";
      providers = [
        {
          id = "keycloak";
          provider = "keycloak-oidc";
          clientID = "deepseek-harness";
          clientSecretFile = "\${CREDENTIALS_DIRECTORY}/client-secret";
          code_challenge_method = "S256";
          scope = "openid email profile";
          oidcConfig = {
            issuerURL = "https://sso.dora.im/realms/users";
            insecureSkipNonce = false;
            insecureAllowUnverifiedEmail = false;
          };
        }
      ];
      upstreamConfig.upstreams = [
        {
          id = "dsh";
          path = "/";
          uri = upstream;
          passHostHeader = true;
          proxyWebSockets = true;
          timeout = "1h";
          flushInterval = "1ms";
        }
      ];
      injectRequestHeaders = [
        {
          name = "X-Dsh-Proxy-Auth";
          preserveRequestValue = false;
          values = [ { secretSource.fromFile = "\${CREDENTIALS_DIRECTORY}/proxy-auth"; } ];
        }
      ];
    }
  );
  oauthFlags = [
    "--redirect-url=https://${cfg.domain}/oauth2/callback"
    "--authenticated-emails-file=${allowed}"
    "--skip-provider-button=true"
    "--api-route=^/api(/|$)"
    "--cookie-name=__Host-dsh"
    "--cookie-secure=true"
    "--cookie-httponly=true"
    "--cookie-samesite=lax"
    "--session-cookie-minimal=true"
    "--reverse-proxy=true"
    "--trusted-proxy-ip=127.0.0.1/32"
    "--request-logging=false"
    "--auth-logging=false"
    "--standard-logging=false"
  ];
  adminConfig = pkgs.writeText "dsh-admin-nginx.conf" ''
    daemon off;
    pid nginx.pid;
    error_log stderr crit;
    events {}
    http {
      access_log off;
      client_body_temp_path body;
      proxy_temp_path proxy;
      fastcgi_temp_path fastcgi;
      uwsgi_temp_path uwsgi;
      scgi_temp_path scgi;
      map $http_upgrade $connection_upgrade { default upgrade; "" close; }
      server {
        listen 127.0.0.1:${toString ports.dsh-admin};
        server_name localhost 127.0.0.1;
        if ($host !~ ^(localhost|127[.]0[.]0[.]1)$) { return 403; }
        location / {
          auth_basic "DSH local administrator";
          auth_basic_user_file users;
          include proxy-header.conf;
          proxy_set_header Authorization "";
          proxy_set_header Cookie "";
          proxy_set_header Host ${cfg.domain};
          proxy_set_header Origin https://${cfg.domain};
          proxy_set_header Upgrade $http_upgrade;
          proxy_set_header Connection $connection_upgrade;
          proxy_http_version 1.1;
          proxy_buffering off;
          proxy_read_timeout 1h;
          proxy_pass ${upstream};
        }
      }
    }
  '';
  startAdmin = pkgs.writeShellScript "dsh-admin-start" ''
    set -euo pipefail
    umask 077
    cd "$RUNTIME_DIRECTORY"
    shared=$(<"$CREDENTIALS_DIRECTORY/proxy-auth")
    [[ $shared =~ ^[a-f0-9]{64}$ ]]
    test -s "$CREDENTIALS_DIRECTORY/admin"
    ${pkgs.apacheHttpd}/bin/htpasswd -iBC 10 -c users i < "$CREDENTIALS_DIRECTORY/admin"
    printf 'proxy_set_header X-Dsh-Proxy-Auth "%s";\n' "$shared" > proxy-header.conf
    ${pkgs.coreutils}/bin/install -m 0600 ${adminConfig} nginx.conf
    exec ${pkgs.nginx}/bin/nginx -e stderr -p "$RUNTIME_DIRECTORY/" -c nginx.conf
  '';
in
{
  config = lib.mkIf cfg.enable {
    system.build.dshOAuthConfig = oauth;
    system.build.dshAdminNginxConfig = adminConfig;
    systemd.services.dsh-admin = {
      description = "DSH emergency administrator (loopback only)";
      wantedBy = [ "multi-user.target" ];
      after = dependencies;
      requires = dependencies;
      partOf = [ "deepseek-harness.service" ];
      serviceConfig = sandbox // {
        RuntimeDirectory = "dsh-admin";
        RuntimeDirectoryMode = "0700";
        LoadCredential = [
          proxyCredential
          "admin:${config.sops.secrets."password".path}"
        ];
        ExecStart = startAdmin;
      };
    };
    systemd.services.dsh-oauth = {
      description = "DSH Keycloak ingress";
      wantedBy = [ "multi-user.target" ];
      wants = [
        "network-online.target"
        "keycloak.service"
      ];
      after = dependencies ++ [
        "network-online.target"
        "keycloak.service"
      ];
      requires = dependencies;
      partOf = [ "deepseek-harness.service" ];
      serviceConfig = sandbox // {
        LoadCredential = [
          proxyCredential
          "client-secret:${config.sops.secrets."dsh/oidc_client_secret".path}"
          "cookie-secret:${config.sops.secrets."dsh/oauth_cookie_secret".path}"
        ];
        ExecStart = lib.escapeShellArgs (
          [
            "${pkgs.oauth2-proxy}/bin/oauth2-proxy"
            "--alpha-config=${oauth}"
            "--cookie-secret-file=%d/cookie-secret"
          ]
          ++ oauthFlags
        );
      };
    };
    services.traefik.proxies.dsh = {
      rule = "Host(`${cfg.domain}`)";
      target = "http://127.0.0.1:${toString ports.dsh-oauth}";
      entryPoints = [ "https" ];
      middlewares = [ "dsh-headers" ];
    };
    services.traefik.dynamicConfigOptions.http = {
      middlewares.dsh-headers.headers = {
        customRequestHeaders = {
          X-Dsh-Proxy-Auth = "";
          Authorization = "";
          X-Forwarded-Host = cfg.domain;
          X-Forwarded-Proto = "https";
          X-Auth-Request-Redirect = "";
        };
        customResponseHeaders.Cache-Control = "no-store";
        referrerPolicy = "no-referrer";
        contentTypeNosniff = true;
      };
      services.dsh.loadBalancer = {
        serversTransport = "dsh-stream";
        responseForwarding.flushInterval = "1ms";
      };
      serversTransports.dsh-stream.forwardingTimeouts = {
        dialTimeout = "10s";
        responseHeaderTimeout = "1h";
        idleConnTimeout = "1h";
      };
    };
  };
}
