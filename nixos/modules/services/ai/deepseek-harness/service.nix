{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.ai.deepseek-harness;
  gateway = config.services.workbuddy2api-hub;
  home = "/var/lib/dsh/home";
  workspace = "/var/lib/dsh/workspace";
  runtime = import ../../../../../pkgs/deepseek-harness/runtime.nix {
    inherit pkgs;
    src = inputs.dsh;
  };
  profile = import ../../../../../pkgs/deepseek-harness/profile.nix {
    inherit pkgs;
    src = inputs.dsh;
    inherit (cfg) domain workbuddyModel;
    port = config.ports.dsh;
    workbuddyUrl = "http://127.0.0.1:${toString gateway.port}/v1";
  };
  kaogongPort = toString config.ports.dsh-kaogong;
in
{
  options.services.ai.deepseek-harness = {
    enable = lib.mkEnableOption "DeepSeek Harness Web with SQLite and WorkBuddy";
    domain = lib.mkOption {
      type = lib.types.strMatching "[a-z0-9.-]+";
      default = "dsh.${config.networking.domain}";
      description = "HTTPS hostname for the Keycloak-protected Web profile.";
    };
    workbuddyModel = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = "deepseek-v4.1-flash";
      description = "Model ID served by the local WorkBuddy gateway.";
    };
  };

  config = lib.mkMerge [
    {
      # Build and audit the exact production profile even before provisioning.
      system.build.dshRuntime = runtime;
      system.build.dshProfile = profile;
    }
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = gateway.enable && config.networking.nftables.enable;
          message = "DSH requires the local WorkBuddy gateway and nftables for Kaogong isolation.";
        }
      ];
      users.groups.dsh = { };
      users.users.dsh = {
        isSystemUser = true;
        group = "dsh";
        home = "/var/lib/dsh";
      };
      environment.global-persistence.directories = [ "/var/lib/dsh" ];
      systemd.tmpfiles.rules = [
        "d /var/lib/dsh 0700 dsh dsh -"
        "d ${workspace} 0700 dsh dsh -"
        "d ${home} 0700 dsh dsh -"
        "d ${home}/profiles 0700 dsh dsh -"
        "d ${home}/profiles/web 0700 dsh dsh -"
        "f /var/lib/dsh/cordis.yml 0600 dsh dsh -"
      ];
      sops.secrets = {
        "password".restartUnits = [ "dsh-admin.service" ];
        ${gateway.apiKeySecretKey} = { };
      };
      sops.templates."dsh-workbuddy.env" = {
        mode = "0400";
        restartUnits = [ "deepseek-harness.service" ];
        content = ''
          DSH_WORKBUDDY_API_KEY=${config.sops.placeholder.${gateway.apiKeySecretKey}}
        '';
      };

      # Kaogong also binds an unauthenticated fallback. Only its in-process
      # tools need it; browsers must use the authenticated /kaogong route.
      networking.nftables.tables.dsh = {
        family = "inet";
        content = ''
          chain output {
            type filter hook output priority -20; policy accept;
            ip daddr 127.0.0.1 tcp dport ${kaogongPort} meta skuid != "dsh" reject
          }
        '';
      };
      networking.nftables.preCheckRuleset = ''
        substitute ruleset.conf ruleset.conf --replace-fail 'meta skuid != "dsh"' 'meta skuid != 1'
      '';

      systemd.services.deepseek-harness = {
        description = "DeepSeek Harness Web";
        wantedBy = [ "multi-user.target" ];
        requires = [
          "nftables.service"
          "sops-install-secrets.service"
        ];
        after = [
          "nftables.service"
          "sops-install-secrets.service"
          "systemd-tmpfiles-setup.service"
        ];
        path = [
          pkgs.systemd
          pkgs.git
          pkgs.bash
        ];
        environment = {
          HOME = "/var/lib/dsh";
          DSH_HOME = home;
          DSH_TELEMETRY_DISABLED = "1";
          KG_PORT = kaogongPort;
        };
        preStart = ''
          test -n "''${DSH_WORKBUDDY_API_KEY:-}"
          test -s "$CREDENTIALS_DIRECTORY/proxy-auth"
          test -r "$DSH_HOME/profiles/web/node_modules/dsh-proxy-auth/index.js"
        '';
        serviceConfig = {
          Type = "notify";
          NotifyAccess = "all";
          TimeoutStartSec = "90s";
          User = "dsh";
          Group = "dsh";
          StateDirectory = "dsh";
          StateDirectoryMode = "0700";
          WorkingDirectory = workspace;
          UMask = "0077";
          ExecStart = "${runtime}/bin/dsh web --no-open";
          Restart = "on-failure";
          RestartSec = "10s";
          EnvironmentFile = config.sops.templates."dsh-workbuddy.env".path;
          LoadCredential = [ "proxy-auth:${config.sops.secrets."dsh/proxy_auth".path}" ];
          # The CLI rewrites only the empty composition root on every boot.
          BindReadOnlyPaths = [
            "${profile}:${home}/profiles/web"
            "${profile}/empty.yml:${home}/cordis.patch.yml"
          ];
          BindPaths = [ "/var/lib/dsh/cordis.yml:${home}/profiles/web/cordis.yml" ];
          InaccessiblePaths = [
            "-/run/secrets"
            "-/run/secrets.d"
            "-/run/koofr"
          ];
          NoNewPrivileges = true;
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          ProtectProc = "invisible";
          ProtectKernelTunables = true;
          ProtectControlGroups = true;
          CapabilityBoundingSet = "";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
          # Do not let Kaogong retry on an unprotected adjacent port.
          SocketBindDeny = "any";
          SocketBindAllow = [
            "ipv4:tcp:${toString config.ports.dsh}"
            "ipv4:tcp:${kaogongPort}"
          ];
        };
      };
    })
  ];
}
