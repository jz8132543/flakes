{
  config,
  inputs,
  lib,
  nixosModules,
  pkgs,
  ...
}:
let
  cfg = config.services.magpie;
  unit = "magpie.service";
  magpieEnv = {
    HOME = "${cfg.dataDir}/home";
    XDG_CONFIG_HOME = cfg.dataDir;
    XDG_CACHE_HOME = "${cfg.dataDir}/cache";
    XDG_DATA_HOME = "${cfg.dataDir}/data";
    XDG_STATE_HOME = "${cfg.dataDir}/state";
    NPM_CONFIG_UPDATE_NOTIFIER = "false";
    MAGPIE_BUN = lib.getExe pkgs.bun;
    MAGPIE_ADDR = cfg.address;
    MAGPIE_PUBLIC_URL = "https://${cfg.domain}";
    MAGPIE_WEB_URL = "https://${cfg.domain}";
    TZ = config.time.timeZone;
  };
  prepareDataDir = pkgs.writeShellScript "magpie-prepare-datadir" ''
    set -euo pipefail
    ${pkgs.coreutils}/bin/install -d -m 0700 -o magpie -g magpie \
      ${lib.escapeShellArg cfg.dataDir} \
      ${lib.escapeShellArg "${cfg.dataDir}/home"} \
      ${lib.escapeShellArg "${cfg.dataDir}/cache"} \
      ${lib.escapeShellArg "${cfg.dataDir}/data"} \
      ${lib.escapeShellArg "${cfg.dataDir}/state"} \
      ${lib.escapeShellArg "${cfg.dataDir}/magpie"}
    ${pkgs.coreutils}/bin/chown -R magpie:magpie ${lib.escapeShellArg cfg.dataDir}
  '';
  startMagpie = pkgs.writeShellScript "magpie-start" ''
    set -euo pipefail
    pass="$(${pkgs.coreutils}/bin/tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/password")"
    if [ -z "$pass" ]; then
      echo "Magpie password secret (${cfg.passwordSecretKey}) is empty" >&2
      exit 1
    fi

    # Repeat SOPS password twice so MAGPIE_WEB_KEY satisfies upstream >=16 character rule.
    web_key="''${pass}''${pass}"
    unset pass
    if [ "''${#web_key}" -lt 16 ] || ! printf '%s' "$web_key" | ${pkgs.gnugrep}/bin/grep -Eq '^[A-Za-z0-9._~-]+$'; then
      unset web_key
      echo "Magpie MAGPIE_WEB_KEY derived from ${cfg.passwordSecretKey} must be at least 16 characters of [A-Za-z0-9._~-]" >&2
      exit 1
    fi

    ${lib.getExe cfg.package} lan on >/dev/null
    export MAGPIE_WEB_KEY="$web_key"
    unset web_key

    exec ${lib.getExe cfg.package} serve \
      ${lib.optionalString cfg.web.enable "--web=${lib.escapeShellArg "${cfg.web.bind}:${toString cfg.web.port}"}"}
  '';
  defaultModelContext = pkgs.writeShellApplication {
    name = "magpie-default-model-context";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      models=""
      for attempt in {1..20}; do
        if models="$(curl -fsS \
          -H 'Authorization: Bearer magpie' \
          ${lib.escapeShellArg "http://${cfg.address}/v1/models"} 2>/dev/null)"; then
          break
        fi
        if [ "$attempt" -eq 20 ]; then
          echo "Magpie model API did not become ready; cannot apply default context window" >&2
          exit 1
        fi
        sleep 1
      done

      providers="$(jq -r '
        [ .data[]?.id? | select(type == "string") | split("/") | select(length > 1) | .[0] ]
        | unique[]
      ' <<< "$models")"

      if [ -z "$providers" ]; then
        echo "Magpie has no served models; default context window will be applied when providers are available" >&2
        exit 0
      fi

      while IFS= read -r provider; do
        [ -n "$provider" ] || continue
        ${lib.getExe cfg.package} model context \
          "$provider/*" ${toString cfg.defaultModelContextWindow}
      done <<< "$providers"
    '';
  };
in
{
  imports = [
    nixosModules.services.traefik
    nixosModules.services.restic
  ];

  options.services.magpie = {
    enable = lib.mkEnableOption "the Magpie gateway and web UI service";

    package =
      lib.mkPackageOption inputs.magpie.packages.${pkgs.stdenv.hostPlatform.system} "magpie-cli"
        { };

    domain = lib.mkOption {
      type = lib.types.str;
      default = "api.${config.networking.domain}";
      description = "Public hostname for the Magpie web UI and unified gateway.";
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1:3425";
      description = "MAGPIE_ADDR for the local gateway listener.";
    };

    web = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Serve the browser UI and reverse-proxied client routes from `magpie serve --web`.";
      };

      bind = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "Loopback address passed to `magpie serve --web`.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = config.ports.magpie;
        description = "Port passed to `magpie serve --web` and exposed to Traefik.";
      };
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/magpie";
      description = "Persistent Magpie configuration, credentials, cache, and usage state.";
    };

    passwordSecretKey = lib.mkOption {
      type = lib.types.str;
      default = "password";
      description = "SOPS secret path whose value is repeated twice to form MAGPIE_WEB_KEY.";
    };

    defaultModelContextWindow = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1048576;
      description = "Default context window in tokens applied to every Magpie provider model; explicit per-model limits remain higher priority.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.hasInfix ":" cfg.address;
        message = "services.magpie.address must be host:port.";
      }
    ];

    users.groups.magpie = { };
    users.users.magpie = {
      isSystemUser = true;
      group = "magpie";
      home = "${cfg.dataDir}/home";
    };

    sops.secrets.${cfg.passwordSecretKey} = {
      restartUnits = [ unit ];
    };

    systemd.services.magpie = {
      description = "Magpie unified AI gateway and web UI";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "systemd-tmpfiles-setup.service"
        "sops-install-secrets.service"
      ];
      requires = [ "sops-install-secrets.service" ];
      unitConfig.RequiresMountsFor = [ cfg.dataDir ];
      path = [
        pkgs.bash
        pkgs.coreutils
        pkgs.curl
        pkgs.nodejs
        pkgs.uv
        pkgs.bun
      ];
      environment = magpieEnv;
      serviceConfig = {
        Type = "simple";
        User = "magpie";
        Group = "magpie";
        LoadCredential = "password:${config.sops.secrets.${cfg.passwordSecretKey}.path}";
        ExecStartPre = [ "+${prepareDataDir}" ];
        ExecStart = startMagpie;
        # Upstream prints the web login URL with ?k=<MAGPIE_WEB_KEY> on stdout at startup; keep stderr logs only.
        StandardOutput = "null";
        StandardError = "journal";
        Restart = "on-failure";
        RestartSec = 5;
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = [ cfg.dataDir ];
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
      };
    };

    systemd.services.magpie-context-defaults = {
      description = "Apply the NixOS-managed default model context window to Magpie providers";
      wantedBy = [ "multi-user.target" ];
      requires = [ unit ];
      after = [ unit ];
      partOf = [ unit ];
      environment = magpieEnv;
      serviceConfig = {
        Type = "oneshot";
        User = "magpie";
        Group = "magpie";
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = [ cfg.dataDir ];
      };
      script = "${defaultModelContext}/bin/magpie-default-model-context";
    };

    services.traefik.proxies.magpie = lib.mkIf cfg.web.enable {
      rule = "Host(`${cfg.domain}`)";
      target = "http://${cfg.web.bind}:${toString cfg.web.port}";
    };

    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir} 0700 magpie magpie -"
    ];
    environment.global-persistence.directories = [ cfg.dataDir ];
    services.restic.backups.borgbase.paths = [ cfg.dataDir ];
  };
}
