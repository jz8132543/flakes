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
    OPENCODE_CONFIG_DIR = "${cfg.dataDir}/opencode";
    OPENCODE_DISABLE_AUTOUPDATE = "1";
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
  modelRouting = pkgs.writeShellApplication {
    name = "magpie-model-routing";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
      pkgs.opencode
      cfg.package
    ];
    text = ''
      models="$(curl -fsS --retry 10 --retry-connrefused --retry-delay 1 --max-time 5 \
        -H 'Authorization: Bearer magpie' "http://$MAGPIE_ADDR/v1/models" | jq -c '
          [.data[] | select(.id | strings | test("^[^/[:cntrl:]-][^/[:cntrl:]]*/[^[:cntrl:]]+$"))]
        ')"

      # Magpie reports the effective native endpoints, including existing per-model choices.
      # A model with a single endpoint already uses it for callers of either API.
      dual="$(jq -r '
        .[]
        | select(.id | startswith("auto/") or startswith("group/") | not)
        | select(.native_endpoints | arrays | contains(["/v1/chat/completions", "/v1/responses"]))
        | .id
      ' <<< "$models")"
      failed=0
      if [[ -n "$dual" ]]; then
        mapfile -t ids <<< "$dual"
        # Magpie rejects the entire batch if one model disappeared during refresh.
        if ! magpie model api "''${ids[@]}" responses >/dev/null; then
          for id in "''${ids[@]}"; do
            magpie model api "$id" responses >/dev/null || failed=1
          done
        fi
      fi

      magpie visible opencode all >/dev/null
      magpie opencode protocol openai-responses >/dev/null
      # Choosing a model connects OpenCode and installs Magpie's native dynamic catalog plugin.
      # Keep an existing selection across catalog refreshes.
      selected="$(magpie opencode model)"
      if [[ "$selected" == 'OpenCode model default' ]]; then
        first="$(jq -r '.[0].id // empty' <<< "$models")"
        if [[ -n "$first" ]]; then
          magpie opencode "$first" >/dev/null
        fi
      fi
      exit "$failed"
    '';
  };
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

      model_ids="$(jq -r '
        .data[]?.id?
        | select(type == "string" and length > 0)
        | select(startswith("auto/") or startswith("group/") | not)
      ' <<< "$models")"
      providers="$(jq -r '
        .data[]?.id?
        | select(type == "string")
        | split("/")
        | select(length > 1)
        | .[0]
        | select(. != "auto" and . != "group")
      ' <<< "$models" | sort -u)"

      buffered_providers=(${lib.escapeShellArgs cfg.providersWithoutUpstreamStreaming})
      for provider in "''${buffered_providers[@]}"; do
        ${lib.getExe cfg.package} provider set "$provider" stream=off errors=magpie patience=4m
        ${lib.getExe cfg.package} provider retry-in-place "$provider" yes
        ${lib.getExe cfg.package} provider rest-cap "$provider" off
      done

      if [ -z "$providers" ]; then
        echo "Magpie currently serves no provider-qualified models; model overrides were not applied" >&2
        exit 0
      fi

      while IFS= read -r model; do
        [ -n "$model" ] || continue
        ${lib.getExe cfg.package} model spec "$model" \
          --context ${toString cfg.defaultModelContextWindow} \
          --reasoning-override none,low,medium,high,xhigh,max
      done <<< "$model_ids"

      while IFS= read -r provider; do
        [ -n "$provider" ] || continue
        ${lib.getExe cfg.package} model spec "''${provider}/*" \
          --context ${toString cfg.defaultModelContextWindow}
      done <<< "$providers"
    '';
  };
  ensureGatewayKey = pkgs.writeShellApplication {
    name = "magpie-ensure-gateway-key";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      name=${lib.escapeShellArg cfg.apiKeyName}
      magpie="''${MAGPIE_BIN:-${lib.getExe cfg.package}}"
      file="''${MAGPIE_CALLER_KEYS:-${cfg.dataDir}/magpie/caller-keys.json}"

      key="$(head -n1 "$CREDENTIALS_DIRECTORY/openai_api_key" | tr -d '\r\n')"
      if [ "''${#key}" -lt 8 ] || [ "''${#key}" -gt 256 ]; then
        echo "Magpie gateway key secret (${cfg.apiKeySecretKey}) must be 8-256 characters" >&2
        exit 1
      fi

      find_id() {
        [ -f "$file" ] || return 0
        jq -r --arg n "$name" '[.[] | select(.name == $n)][0].id // empty' "$file"
      }

      id="$(find_id)"
      if [ -z "$id" ]; then
        printf '%s\n' "$key" | timeout 30 "$magpie" gateway-key add "$name" --key - >/dev/null 2>&1 || true
        id="$(find_id)"
        if [ -z "$id" ]; then
          echo "Magpie gateway key $name was not created" >&2
          exit 1
        fi
      else
        cur="$(jq -r --arg i "$id" '.[] | select(.id == $i) | .secret' "$file")"
        if [ "$cur" != "$key" ]; then
          printf '%s\n' "$key" | timeout 30 "$magpie" gateway-key rotate "$id" --key - >/dev/null
        fi
        unset cur
      fi

      if ! jq -e --arg n "$name" --arg k "$key" 'any(.[]; .name == $n and .secret == $k)' "$file" >/dev/null; then
        echo "Magpie gateway key $name does not match the SOPS secret" >&2
        exit 1
      fi
      unset key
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

    apiKeySecretKey = lib.mkOption {
      type = lib.types.str;
      default = "openai_api_key";
      description = "SOPS secret whose first line becomes the default Magpie gateway key.";
    };

    apiKeyName = lib.mkOption {
      type = lib.types.str;
      default = "sops-openai";
      description = "Name of the Magpie gateway key managed from the SOPS secret.";
    };

    defaultModelContextWindow = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1048576;
      description = "Default context window in tokens applied to every Magpie provider model; explicit per-model limits remain higher priority.";
    };

    providersWithoutUpstreamStreaming = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Magpie providers whose replies are buffered before streaming to clients, with native in-place retries, a four-minute patience window after initial failures, and no rest after transient failures. Provider enablement is unchanged.";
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
    sops.secrets.${cfg.apiKeySecretKey}.restartUnits = [ "magpie-gateway-key.service" ];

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
        pkgs.opencode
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

    systemd.paths.magpie-model-routing = {
      description = "Watch Magpie provider edits and model catalog refreshes";
      wantedBy = [ unit ];
      partOf = [ unit ];
      pathConfig.PathChanged = [
        "${cfg.dataDir}/magpie/providers.json"
        "${cfg.dataDir}/magpie/plugin-providers.json"
        "${cfg.dataDir}/cache/magpie/models"
        "${cfg.dataDir}/cache/magpie/models.json"
      ];
    };

    systemd.services.magpie-model-routing = {
      description = "Connect OpenCode and prefer Responses for dual-protocol Magpie models";
      wantedBy = [ unit ];
      requires = [ unit ];
      after = [ unit ];
      before = [ "magpie-context-defaults.service" ];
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
        ExecStart = lib.getExe modelRouting;
        TimeoutStartSec = "90s";
      };
    };

    systemd.services.magpie-context-defaults = {
      description = "Apply the NixOS-managed default model context window to Magpie providers";
      wantedBy = [ "multi-user.target" ];
      requires = [ unit ];
      after = [ unit ];
      partOf = [ unit ];
      environment = magpieEnv;
      path = [ pkgs.opencode ];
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

    systemd.services.magpie-gateway-key = {
      description = "Ensure the SOPS-managed default Magpie gateway key exists";
      wantedBy = [ "multi-user.target" ];
      requires = [ unit ];
      after = [ unit ];
      partOf = [ unit ];
      environment = magpieEnv;
      serviceConfig = {
        Type = "oneshot";
        User = "magpie";
        Group = "magpie";
        LoadCredential = "openai_api_key:${config.sops.secrets.${cfg.apiKeySecretKey}.path}";
        ExecStart = lib.getExe ensureGatewayKey;
        StandardOutput = "null";
        UMask = "0077";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = [ cfg.dataDir ];
      };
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
    services.restic.backups.borgbase.exclude = lib.mkAfter [
      "${cfg.dataDir}/cache/**"
      "${cfg.dataDir}/magpie/icons/**"
      "${cfg.dataDir}/magpie/plugin-icons.json"
      "${cfg.dataDir}/magpie/*.lock"
    ];
    services.restic.backups.koofr = {
      paths = lib.mkForce [ cfg.dataDir ];
      timerConfig.OnCalendar = lib.mkForce "daily";
    };
  };
}
