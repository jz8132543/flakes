{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.ai.openhands;
  proxyPort = config.ports.openhands-oauth;
  appUrl =
    if cfg.network.enable then
      "http://${cfg.network.containerAddress}:8000/"
    else
      "http://127.0.0.1:${toString config.ports.openhands}/";
  oauth2Proxy = lib.escapeShellArgs [
    "${pkgs.oauth2-proxy}/bin/oauth2-proxy"
    "--provider=keycloak-oidc"
    "--oidc-issuer-url=https://sso.${config.networking.domain}/realms/users"
    "--client-id=${cfg.oidc.clientId}"
    "--http-address=127.0.0.1:${toString proxyPort}"
    "--upstream=${appUrl}"
    "--redirect-url=https://${cfg.domain}/oauth2/callback"
    "--authenticated-emails-file=${allowedUsers}"
    "--reverse-proxy=true"
    "--trusted-proxy-ip=127.0.0.1/32"
    "--code-challenge-method=S256"
    "--insecure-oidc-skip-nonce=false"
    "--pass-basic-auth=false"
    "--pass-user-headers=false"
    "--cookie-secure=true"
    "--cookie-samesite=lax"
    "--cookie-name=__Host-openhands_auth"
    "--session-cookie-minimal=true"
    "--exclude-logging-path=/oauth2/callback"
    "--skip-provider-button=true"
    "--proxy-websockets=true"
    "--upstream-timeout=1h"
    "--flush-interval=100ms"
    "--scope=openid email profile"
  ];
  startProxy = pkgs.writeShellScript "openhands-oauth2-proxy-start" ''
    if [ "''${#OAUTH2_PROXY_COOKIE_SECRET}" -gt 32 ]; then
      export OAUTH2_PROXY_COOKIE_SECRET="''${OAUTH2_PROXY_COOKIE_SECRET:0:32}"
    fi
    exec ${oauth2Proxy}
  '';
  allowedUsers = pkgs.writeText "openhands-oidc-users" ''
    i@${config.networking.domain}
  '';
in
{
  config = lib.mkIf cfg.enable {
    systemd.services.openhands-oauth2-proxy = {
      description = "Keycloak OIDC ingress for OpenHands";
      wantedBy = [ "multi-user.target" ];
      after = [
        "network-online.target"
        "sops-install-secrets.service"
        "podman-openhands.service"
        "haproxy.service"
      ];
      wants = [ "network-online.target" ];
      requires = [
        "sops-install-secrets.service"
        "haproxy.service"
      ];
      serviceConfig = {
        DynamicUser = true;
        EnvironmentFile = config.sops.templates."openhands-oauth2-proxy.env".path;
        ExecStart = startProxy;
        Restart = "on-failure";
        RestartSec = "5s";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        SystemCallFilter = [ "@system-service" ];
        MemoryMax = "128M";
        TasksMax = 64;
      };
    };

    services.haproxy.proxies.openhands = {
      rule = "Host(`${cfg.domain}`)";
      target = "http://127.0.0.1:${toString proxyPort}";
      entryPoints = [ "https" ];
      middlewares = [ "openhands-security" ];
    };

    services.haproxy.proxies.openhands-aliases = lib.mkIf (cfg.aliasDomains != [ ]) {
      rule = lib.concatStringsSep " || " (map (domain: "Host(`${domain}`)") cfg.aliasDomains);
      target = null;
      service = "noop@internal";
      entryPoints = [ "https" ];
      middlewares = [ "openhands-canonical-domain" ];
    };
    services.haproxy.middlewares = {
      openhands-canonical-domain.redirectTo = "https://${cfg.domain}";
      openhands-security.responseHeaders = {
        Cache-Control = "no-store";
        Referrer-Policy = "no-referrer";
        Strict-Transport-Security = "max-age=31536000";
        X-Content-Type-Options = "nosniff";
      };
    };
    services.haproxy.backends.route_openhands = lib.mkAfter ''
      timeout server 1h
      option http-keep-alive
    '';
  };
}
