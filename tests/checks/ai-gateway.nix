{
  config,
  lib,
  fra0Pkgs,
  ...
}:
{
  ai-authentication-test =
    let
      cfg = config.flake.nixosConfigurations.fra0.config;
      containers = cfg.virtualisation.oci-containers.containers;
      newApiScript = cfg.systemd.services.new-api-bootstrap.script;
      realm = builtins.fromJSON cfg.sops.templates."keycloak-realm-dora".content;
      keycloakReconcile = cfg.systemd.services.keycloak-ldap-reconcile.script;
      openhands = cfg.systemd.services.openhands-oauth2-proxy.serviceConfig.ExecStart;
      inherit (realm) clients;
      openhandsClient = lib.findFirst (client: client.clientId == "openhands") null clients;
      results = {
        newApi =
          lib.hasInfix ''upsert_opt "RegisterEnabled" "false"'' newApiScript
          && lib.hasInfix ''upsert_opt "PasswordRegisterEnabled" "false"'' newApiScript
          && lib.hasInfix ''upsert_opt "PasswordLoginEnabled" "true"'' newApiScript;
        contextforgeRemoved =
          !(containers ? contextforge)
          && !(cfg.systemd.services ? podman-contextforge)
          && !(cfg.systemd.services ? contextforge-db-init)
          && !(cfg.systemd.services ? contextforge-bootstrap)
          && !(cfg.services.haproxy.proxies ? contextforge)
          && !(cfg.ports ? mcp-contextforge-api)
          && !(cfg.sops.templates ? "contextforge-secret.env")
          && !(cfg.sops.secrets ? "contextforge/mcp_api_key")
          && !(lib.any (client: client.clientId == "mcp-gateway") clients)
          && lib.hasInfix "client_id = 'mcp-gateway'" keycloakReconcile
          && !(lib.hasInfix "mcp-contextforge-api" (
            builtins.readFile ../../nixos/modules/services/vscode.nix
          ));
        keycloakRealm = realm.realm == "users" && !realm.registrationAllowed;
        keycloakExistingRealm =
          lib.hasInfix "registration_allowed = false" cfg.systemd.services.keycloak-ldap-reconcile.script
          && builtins.elem "postgresql-ready.target" cfg.systemd.services.keycloak-ldap-reconcile.after
          && builtins.elem "keycloak-ldap-reconcile.service" cfg.systemd.services.keycloak.requires;
        openhandsOidc =
          lib.hasInfix "openhands-oauth2-proxy-start" openhands
          && builtins.elem "podman-openhands.service" cfg.systemd.services.openhands-oauth2-proxy.after
          && builtins.elem "haproxy.service" cfg.systemd.services.openhands-oauth2-proxy.requires
          && openhandsClient != null
          && openhandsClient.standardFlowEnabled
          && !openhandsClient.directAccessGrantsEnabled;
        openhandsDedicatedSecrets =
          lib.any (lib.hasPrefix "gateway-key:") cfg.systemd.services.openhands-bootstrap.serviceConfig.LoadCredential
          && cfg.sops.secrets ? "openai_api_key"
          &&
            lib.hasInfix cfg.sops.placeholder."openhands/backend_api_key"
              cfg.sops.templates."openhands-gateway.env".content
          &&
            lib.hasInfix cfg.sops.placeholder."openhands/oidc-secret"
              cfg.sops.templates."openhands-oauth2-proxy.env".content;
        difyRemoved =
          !(containers ? dify-api)
          && !(cfg.ports ? dify-api)
          && !(cfg.systemd.services ? dify-bootstrap)
          && !(lib.any (client: client.clientId == "dify") clients);
        openhandsIngressRestricted =
          containers.openhands.ports == [ ]
          && lib.elem "--ip=${cfg.services.ai.openhands.network.containerAddress}" containers.openhands.extraOptions
          &&
            cfg.services.haproxy.proxies.openhands.target
            == "http://127.0.0.1:${toString cfg.ports.openhands-oauth}"
          && lib.hasInfix "openhands-oauth2-proxy-start" openhands
          && cfg.systemd.services.openhands-oauth2-proxy.serviceConfig.DynamicUser;
        oidcCanonicalForwardedPort =
          lib.hasInfix "http-request set-header X-Forwarded-Port 443" cfg.services.haproxy.frontends.ingress-tls-http
          && lib.elem cfg.environment.etc."haproxy.cfg".source cfg.systemd.services.haproxy.restartTriggers;
        openhandsContainerRestricted =
          lib.elem "--security-opt=no-new-privileges" containers.openhands.extraOptions
          && lib.elem "--cap-drop=ALL" containers.openhands.extraOptions
          && lib.elem "--pids-limit=256" containers.openhands.extraOptions
          && containers.openhands.environment.AGENT_CANVAS_ALLOW_LAN_SESSION_KEY == "true"
          && !(lib.any (volume: lib.hasInfix "/run/docker.sock" volume) containers.openhands.volumes);
        openhandsEgressRestricted =
          cfg.services.ai.openhands.network.enable
          && lib.elem "--network=openhands" containers.openhands.extraOptions
          && lib.hasInfix "iifname \"openhands0\" ip saddr 10.231.48.0/28 ip daddr 10.231.48.1 tcp dport 3280" cfg.networking.firewall.extraInputRules
          && lib.hasInfix "169.254.0.0/16" cfg.networking.nftables.tables.openhands.content
          && lib.hasInfix "192.168.0.0/16" cfg.networking.nftables.tables.openhands.content
          && lib.hasInfix "oifname \"eth0\" tcp dport { 80, 443 } accept" cfg.networking.nftables.tables.openhands.content
          && lib.hasInfix "10.231.48.1:3280/v1" cfg.services.ai.openhands.gatewayBaseUrl;
        openhandsLegacyEntryRedirects =
          let
            alias = cfg.services.haproxy.proxies.openhands-aliases;
          in
          alias.rule == "Host(`chat.dora.im`)"
          && alias.service == "noop@internal"
          && alias.middlewares == [ "openhands-canonical-domain" ]
          &&
            cfg.services.haproxy.middlewares.openhands-canonical-domain.redirectTo
            == "https://openhands.dora.im"
          && openhandsClient.redirectUris == [ "https://openhands.dora.im/oauth2/callback" ];
      };
      failed = lib.attrNames (lib.filterAttrs (_: passed: !passed) results);
    in
    assert lib.assertMsg (
      failed == [ ]
    ) "fra0 AI authentication checks failed: ${lib.concatStringsSep ", " failed}";
    fra0Pkgs.runCommand "ai-authentication-test" { result = builtins.toJSON results; } ''
      grep -Fq -- '--http-address=127.0.0.1:${toString cfg.ports.openhands-oauth}' ${openhands}
      grep -Fq -- '--upstream=http://${cfg.services.ai.openhands.network.containerAddress}:8000/' ${openhands}
      printf '%s\n' "$result" > "$out"
    '';

  new-api-responses-policy-test =
    let
      host = config.flake.nixosConfigurations.fra0;
      cfg = host.config;
      policy = cfg.services.new-api.chatCompletionsToResponses;
      variant =
        value:
        (host.extendModules {
          modules = [ { services.new-api.chatCompletionsToResponses = lib.mkForce value; } ];
        }).config;
      valid =
        value:
        lib.all (
          item: item.assertion || !(lib.hasPrefix "services.new-api.chatCompletionsToResponses:" item.message)
        ) (variant value).assertions;
      unmanaged = variant null;
      disabled = variant { enable = false; };
      defaults = variant { };
      custom = variant {
        enable = true;
        allChannels = false;
        channelIds = [ 17 ];
        channelTypes = [ 1 ];
        modelPatterns = policy.modelPatterns ++ [
          "^alias's[.]name\\\\path\"[$](suffix)?$"
          "^alias[\n\t]$"
        ];
      };
      invalidRegex = variant {
        enable = true;
        modelPatterns = [ "(?=unsupported-lookahead)" ];
      };
      fixture = conf: {
        policy = conf.services.new-api.chatCompletionsToResponses;
        # Only test the emitted text, not builds referenced by unrelated bootstrap steps.
        script = builtins.unsafeDiscardStringContext conf.systemd.services.new-api-bootstrap.script;
      };
      script = cfg.systemd.services.new-api-bootstrap.script;
    in
    assert cfg.services.new-api.enable && !(cfg.services.ai.litellm.enable or false);
    assert !(builtins.hasAttr "litellm" cfg.virtualisation.oci-containers.containers);
    assert cfg.services.new-api.domain == "metapi.dora.im";
    assert host.options.services.new-api.chatCompletionsToResponses.default == { };
    assert policy.enable && policy.allChannels;
    assert policy.channelIds == [ ] && policy.channelTypes == [ ];
    assert policy == defaults.services.new-api.chatCompletionsToResponses;
    assert builtins.length policy.modelPatterns == 4;
    assert valid null && valid { } && valid { enable = true; };
    assert valid {
      enable = true;
      allChannels = false;
      channelIds = [ 17 ];
    };
    assert valid {
      enable = true;
      allChannels = false;
      channelTypes = [ 1 ];
    };
    assert
      !(valid {
        enable = true;
        allChannels = false;
      });
    assert lib.all
      (
        patterns:
        !(valid {
          enable = true;
          modelPatterns = patterns;
        })
      )
      [
        [ ]
        [ "" ]
        [ " \t\r\n" ]
        [
          "^valid$"
          " "
        ]
      ];
    assert valid {
      enable = false;
      allChannels = false;
      modelPatterns = [ ];
    };
    assert lib.all (text: lib.hasInfix text script) [
      ''upsert_opt "RegisterEnabled" "false"''
      ''upsert_opt "PasswordRegisterEnabled" "false"''
      ''upsert_opt "PasswordLoginEnabled" "true"''
      "SYNC_FREQUENCY"
    ];
    assert !(lib.hasInfix "systemctl restart" script);
    fra0Pkgs.runCommand "new-api-responses-policy-test"
      {
        nativeBuildInputs = [
          fra0Pkgs.go
          cfg.services.postgresql.package
        ];
        fixtures = fra0Pkgs.writeText "new-api-responses-policy-fixtures.json" (
          builtins.toJSON (
            lib.mapAttrs (_: fixture) {
              fra0 = cfg;
              inherit
                unmanaged
                disabled
                custom
                invalidRegex
                defaults
                ;
            }
          )
        );
      }
      ''
        export HOME="$TMPDIR" GOCACHE="$TMPDIR/go-cache" GO111MODULE=off
        export PGHOST="$PWD" PGPORT=55432 PGDATABASE=new_api
        initdb -D pg --auth=trust --no-locale >/dev/null
        trap 'pg_ctl -D pg -m immediate -w stop >/dev/null' EXIT
        pg_ctl -D pg -o "-k $PWD -h \"\" -p $PGPORT" -w start >/dev/null
        createdb new_api
        go run ${../new-api-responses-policy-test.go} "$fixtures"
        touch "$out"
      '';

  workbuddy2api-hub-test =
    let
      cfg = config.flake.nixosConfigurations.fra0.config;
      gateway = cfg.services.workbuddy2api-hub;
      container = cfg.virtualisation.oci-containers.containers.workbuddy2api-hub;
      proxy = cfg.services.haproxy.proxies.workbuddy2api-hub;
      env = cfg.sops.templates."workbuddy2api-hub-env";
    in
    assert lib.assertMsg (
      gateway.enable
      && gateway.domain == "workbuddy.dora.im"
      && container.ports == [ "127.0.0.1:${toString gateway.port}:8788" ]
      && lib.hasInfix "--lan >/dev/null" (lib.concatStringsSep " " container.cmd)
      && container.environment.WB_MEDIA_DIR == "/app/usage/media"
      && container.environmentFiles == [ env.path ]
      && env.mode == "0600"
      && lib.hasInfix cfg.sops.placeholder.openai_api_key env.content
      && proxy.rule == "Host(`${gateway.domain}`)"
      && proxy.target == "http://127.0.0.1:${toString gateway.port}"
      && builtins.elem "https://${gateway.domain}/health" cfg.services.cluster-monitoring.server.publicEndpoints
      && builtins.elem gateway.dataDir cfg.environment.global-persistence.directories
      && builtins.elem gateway.dataDir cfg.services.rustic.backups.borgbase.paths
    ) "WorkBuddy must use SOPS credentials, loopback-only publishing and persistent data";
    fra0Pkgs.runCommand "workbuddy2api-hub-test" { nativeBuildInputs = [ fra0Pkgs.python3 ]; } ''
      mkdir -p tests nixos/modules/services/ai/gateway
      cp ${../test-workbuddy2api-hub.py} tests/test-workbuddy2api-hub.py
      cp ${../../nixos/modules/services/ai/gateway/workbuddy2api-hub-init.py} nixos/modules/services/ai/gateway/workbuddy2api-hub-init.py
      python3 -B tests/test-workbuddy2api-hub.py -v
      touch "$out"
    '';
}
