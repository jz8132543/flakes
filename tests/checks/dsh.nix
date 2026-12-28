{
  config,
  lib,
  fra0Pkgs,
  ...
}:
let
  cfg = config.flake.nixosConfigurations.fra0.config;
  dsh = cfg.services.ai.deepseek-harness;
  testHost = config.flake.nixosConfigurations.fra0.extendModules {
    modules = [
      (
        { lib, pkgs, ... }:
        {
          services.ai.deepseek-harness.enable = true;
          sops-file.host = lib.mkForce (pkgs.writeText "dsh-test-host-secrets.yaml" "{}\n");
        }
      )
    ];
  };
  testCfg = testHost.config;
  oauthConfig = testCfg.system.build.dshOAuthConfig;
  adminConfig = testCfg.system.build.dshAdminNginxConfig;
  ingressSource = builtins.readFile ../../nixos/modules/services/ai/deepseek-harness/ingress.nix;
  integration = {
    serviceSecrets =
      builtins.all (name: builtins.hasAttr name testCfg.sops.secrets) [
        "dsh/proxy_auth"
        "dsh/oidc_client_secret"
        "dsh/oauth_cookie_secret"
      ]
      && builtins.all (name: testCfg.sops.secrets.${name}.sopsFile == testCfg.sops-file.namespace "dsh") [
        "dsh/proxy_auth"
        "dsh/oidc_client_secret"
        "dsh/oauth_cookie_secret"
      ];
    dshLoopback =
      testCfg.systemd.services.deepseek-harness.serviceConfig.SocketBindAllow == [
        "ipv4:tcp:${toString testCfg.ports.dsh}"
        "ipv4:tcp:${toString testCfg.ports.dsh-kaogong}"
      ];
    oauthLoopback = testCfg.system.build ? dshOAuthConfig;
    oauthWaitsForHaproxy = builtins.elem "haproxy.service" testCfg.systemd.services.dsh-oauth.after;
    oauthKeepsStandardLogging =
      !(lib.hasInfix "--standard-logging=false" testCfg.systemd.services.dsh-oauth.serviceConfig.ExecStart);
    adminLoopback = testCfg.system.build ? dshAdminNginxConfig;
    injectedCredential =
      lib.hasInfix "secretSource.fromFile" ingressSource
      && lib.hasInfix "CREDENTIALS_DIRECTORY}/proxy-auth" ingressSource;
    haproxyLoopback =
      testCfg.services.haproxy.proxies.dsh.target
      == "http://127.0.0.1:${toString testCfg.ports.dsh-oauth}";
    spoofedHeadersCleared =
      builtins.elem "X-Dsh-Proxy-Auth" testCfg.services.haproxy.middlewares.dsh-headers.removeRequestHeaders
      && builtins.elem "Authorization" testCfg.services.haproxy.middlewares.dsh-headers.removeRequestHeaders;
    backupIsolated =
      testCfg.services.restic.backups.dsh.repository == "/mnt/koofr/Services/restic/fra0/deepseek-harness"
      && builtins.elem "/var/lib/dsh/home/sessions/.segments/sessions.sqlite" testCfg.services.restic.backups.dsh.exclude
      && builtins.elem "deepseek-harness.service" testCfg.systemd.services.restic-backups-dsh.requires;
  };
  failedIntegration = lib.attrNames (lib.filterAttrs (_: passed: !passed) integration);
  integrationScript = fra0Pkgs.writeText "dsh-module-integration-test.py" ''
    import json
    import sys

    config = json.load(open(sys.argv[1]))
    assert config["server"]["bindAddress"] == f"127.0.0.1:{sys.argv[3]}"
    provider = config["providers"][0]
    assert provider["clientID"] == "deepseek-harness"
    assert provider["provider"] == "keycloak-oidc"
    assert provider["code_challenge_method"] == "S256"
    assert provider["oidcConfig"]["issuerURL"] == "https://sso.dora.im/realms/users"
    upstream = config["upstreamConfig"]["upstreams"][0]
    assert upstream["uri"] == f"http://127.0.0.1:{sys.argv[2]}"
    assert upstream["proxyWebSockets"] is True
    assert upstream["timeout"] == "1h"
    header = config["injectRequestHeaders"][0]
    assert header["preserveRequestValue"] is False
    assert header["values"][0]["secretSource"]["fromFile"] == "''${CREDENTIALS_DIRECTORY}/proxy-auth"
    admin = open(sys.argv[4]).read()
    assert f"listen 127.0.0.1:{sys.argv[5]};" in admin
    assert "proxy_set_header Host dsh.dora.im;" in admin
    assert "proxy_set_header Origin https://dsh.dora.im;" in admin
  '';
  oauthProxy = lib.getExe fra0Pkgs.oauth2-proxy;
  allowedEmails = fra0Pkgs.writeText "dsh-test-allowed-emails" "admin@example.invalid\n";
  backupTools = import ../../pkgs/deepseek-harness/backup.nix {
    pkgs = fra0Pkgs;
    repository = "/unused/test/repository";
    passwordFile = "/run/secrets/restic/RESTIC_PASSWORD";
  };
in
{
  dsh-runtime-test =
    assert cfg.system.build ? dshRuntime && cfg.system.build ? dshProfile;
    fra0Pkgs.runCommand "dsh-runtime-test" { nativeBuildInputs = [ fra0Pkgs.python3 ]; } ''
      python3 -B ${../dsh-runtime-test.py} \
        ${cfg.system.build.dshRuntime}/bin/dsh \
        ${cfg.system.build.dshProfile} \
        ${lib.escapeShellArg dsh.domain} \
        ${toString cfg.ports.dsh} \
        ${toString cfg.ports.dsh-kaogong} \
        ${toString cfg.services.workbuddy2api-hub.port} \
        ${lib.escapeShellArg dsh.workbuddyModel}
      touch "$out"
    '';

  dsh-keycloak-test =
    fra0Pkgs.runCommand "dsh-keycloak-test"
      {
        nativeBuildInputs = [ fra0Pkgs.python3 ];
      }
      ''
        mkdir -p tests nixos/modules/services/cortendesk/scripts
        cp ${../dsh-keycloak-test.py} tests/dsh-keycloak-test.py
        cp ${../../nixos/modules/services/cortendesk/scripts/keycloak-client.py} \
          nixos/modules/services/cortendesk/scripts/keycloak-client.py
        python3 -B tests/dsh-keycloak-test.py -v
        touch "$out"
      '';

  dsh-backup-test =
    fra0Pkgs.runCommand "dsh-backup-test"
      {
        nativeBuildInputs = [
          fra0Pkgs.python3
          fra0Pkgs.restic
        ];
      }
      ''
        python3 -B ${../dsh-backup-test.py} \
          ${lib.getExe backupTools.snapshot} \
          ${lib.getExe backupTools.restore} \
          ${lib.getExe fra0Pkgs.restic}
        touch "$out"
      '';

  dsh-module-integration-test =
    assert lib.assertMsg (
      failedIntegration == [ ]
    ) "DSH module integration checks failed: ${lib.concatStringsSep ", " failedIntegration}";
    fra0Pkgs.runCommand "dsh-module-integration-test"
      {
        nativeBuildInputs = [
          fra0Pkgs.apacheHttpd
          fra0Pkgs.nginx
          fra0Pkgs.oauth2-proxy
          fra0Pkgs.python3
        ];
        inherit
          adminConfig
          oauthConfig
          oauthProxy
          allowedEmails
          ;
        dshPort = toString testCfg.ports.dsh;
        oauthPort = toString testCfg.ports.dsh-oauth;
        adminPort = toString testCfg.ports.dsh-admin;
        result = builtins.toJSON integration;
      }
      ''
        mkdir -m 0700 credentials
        printf 'test-client-secret\n' > credentials/client-secret
        printf 'test-proxy-credential\n' > credentials/proxy-auth
        python3 -c 'import base64; print(base64.b64encode(bytes(32)).decode(), end="")' \
          > credentials/cookie-secret
        chmod 0600 credentials/*
        export CREDENTIALS_DIRECTORY="$PWD/credentials"
        test "$(wc -c < "$CREDENTIALS_DIRECTORY/cookie-secret")" -eq 44
        "$oauthProxy" --config-test --alpha-config="$oauthConfig" \
          --cookie-secret-file="$CREDENTIALS_DIRECTORY/cookie-secret" \
          --redirect-url=https://dsh.dora.im/oauth2/callback \
          --authenticated-emails-file="$allowedEmails" \
          --skip-provider-button=true \
          --api-route='^/api(/|$)' \
          --cookie-name=__Host-dsh \
          --cookie-secure=true \
          --cookie-httponly=true \
          --cookie-samesite=lax \
          --session-cookie-minimal=true \
          --reverse-proxy=true \
          --trusted-proxy-ip=127.0.0.1/32
        mkdir -p body proxy fastcgi uwsgi scgi
        printf 'proxy_set_header X-Dsh-Proxy-Auth "dsh-test-proxy-credential";\n' > proxy-header.conf
        htpasswd -Bbc users i dsh-integration-test-only
        cp "$adminConfig" nginx.conf
        nginx -t -e stderr -p "$PWD/" -c "$PWD/nginx.conf"
        python3 -B ${integrationScript} "$oauthConfig" "$dshPort" "$oauthPort" "$adminConfig" "$adminPort"
        printf '%s\n' "$result" > "$out"
      '';
}
